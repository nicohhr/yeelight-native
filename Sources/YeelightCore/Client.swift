import Darwin
import Foundation

/// A persistent, concurrency-safe TCP session to a Yeelight device.
/// Supports correlated request/response RPCs AND delivers unsolicited `props` push notifications
/// (for example when the physical wireless puck changes brightness/temperature/power).
public actor YeelightSession {
    public let device: YeelightDevice
    private var fd: Int32 = -1
    private var nextID: Int = 1
    private var readBuffer = Data()
    private var notificationHandler: (@Sendable ([String: String]) -> Void)?

    public init(device: YeelightDevice) {
        self.device = device
    }

    deinit {
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    public func setNotificationHandler(_ handler: (@Sendable ([String: String]) -> Void)?) {
        self.notificationHandler = handler
    }

    public var isConnected: Bool { fd >= 0 }

    public func connect(timeout: TimeInterval = 3.0) throws {
        if fd >= 0 { return }

        let socketFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else {
            throw YeelightError.connectionFailed("Failed to create TCP socket: \(String(cString: strerror(errno)))")
        }

        // Avoid SIGPIPE and Nagle delay; enable TCP keepalive
        var one: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(socketFD, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(socketFD, SOL_SOCKET, SO_KEEPALIVE, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(device.port).bigEndian

        var parsedAddr = inet_pton(AF_INET, device.ip, &addr.sin_addr)
        if parsedAddr != 1 {
            // Try hostname resolution
            var hints = addrinfo(
                ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil
            )
            var res: UnsafeMutablePointer<addrinfo>?
            if getaddrinfo(device.ip, "\(device.port)", &hints, &res) == 0, let first = res {
                defer { freeaddrinfo(first) }
                if let sa = first.pointee.ai_addr {
                    addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    parsedAddr = 1
                }
            }
        }
        guard parsedAddr == 1 else {
            Darwin.close(socketFD)
            throw YeelightError.invalidAddress("Could not resolve host '\(device.ip)'.")
        }

        // Non-blocking connect with poll timeout
        let origFlags = fcntl(socketFD, F_GETFL, 0)
        _ = fcntl(socketFD, F_SETFL, origFlags | O_NONBLOCK)

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(socketFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if rc != 0 {
            guard errno == EINPROGRESS else {
                let msg = String(cString: strerror(errno))
                Darwin.close(socketFD)
                throw YeelightError.connectionFailed("Could not connect to \(device.address): \(msg)")
            }

            var pfd = pollfd(fd: socketFD, events: Int16(POLLOUT), revents: 0)
            let timeoutMs = Int32(max(100, timeout * 1000))
            let ready = Darwin.poll(&pfd, 1, timeoutMs)
            if ready == 0 {
                Darwin.close(socketFD)
                throw YeelightError.timeout("Timed out connecting to \(device.address).")
            } else if ready < 0 {
                let msg = String(cString: strerror(errno))
                Darwin.close(socketFD)
                throw YeelightError.connectionFailed("Connection poll failed for \(device.address): \(msg)")
            }

            var soError: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(socketFD, SOL_SOCKET, SO_ERROR, &soError, &len)
            if soError != 0 {
                let msg = String(cString: strerror(soError))
                Darwin.close(socketFD)
                throw YeelightError.connectionFailed("Could not connect to \(device.address): \(msg)")
            }
        }

        self.fd = socketFD
        self.readBuffer.removeAll(keepingCapacity: true)
    }

    public func disconnect() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
        readBuffer.removeAll(keepingCapacity: false)
    }

    @discardableResult
    public func send(_ command: YeelightCommand, timeout: TimeInterval = 3.0) throws -> [String] {
        if fd < 0 {
            try connect(timeout: timeout)
        }
        let id = nextID
        nextID += 1
        let line = command.encodeLine(id: id)
        try writeAll(Data(line.utf8), timeout: timeout)

        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                throw YeelightError.timeout("Timed out waiting for response to '\(command.method)' from \(device.address).")
            }
            let rawLine = try readLine(timeout: remaining)
            let message = try YeelightProtocol.parseLine(rawLine)
            switch message {
            case .propsNotification(let props):
                notificationHandler?(props)
                continue
            case .result(let replyID, let values):
                if replyID == id {
                    return values
                }
            case .error(let replyID, let code, let msg):
                if replyID == id {
                    throw YeelightError.deviceError(code: code, message: msg)
                }
            }
        }
    }

    /// Sends a batch of commands pipelined in a single TCP write, then reads all correlated replies.
    /// Cuts multi-command Wi-Fi round trips significantly (e.g. declarative `set` + status).
    public func sendAll(_ commands: [YeelightCommand], timeout: TimeInterval = 3.0) throws {
        guard !commands.isEmpty else { return }
        if commands.count == 1 {
            _ = try send(commands[0], timeout: timeout)
            return
        }
        if fd < 0 {
            try connect(timeout: timeout)
        }

        var expectedIDs: Set<Int> = []
        var payload = String()
        payload.reserveCapacity(commands.count * 72)
        for command in commands {
            let id = nextID
            nextID += 1
            expectedIDs.insert(id)
            payload.append(command.encodeLine(id: id))
        }
        try writeAll(Data(payload.utf8), timeout: timeout)

        let deadline = Date().addingTimeInterval(timeout)
        while !expectedIDs.isEmpty {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                throw YeelightError.timeout("Timed out waiting for pipelined responses from \(device.address).")
            }
            let rawLine = try readLine(timeout: remaining)
            let message = try YeelightProtocol.parseLine(rawLine)
            switch message {
            case .propsNotification(let props):
                notificationHandler?(props)
            case .result(let replyID, _):
                expectedIDs.remove(replyID)
            case .error(let replyID, let code, let msg):
                if expectedIDs.remove(replyID) != nil {
                    throw YeelightError.deviceError(code: code, message: msg)
                }
            }
        }
    }

    /// Sends commands (pipelined), waits for firmware acknowledgment of every mutation,
    /// then fetches committed status via `get_prop`.
    /// Note: `lamp15` fw 38 can answer a pipelined `get_prop` before a preceding `set_power`/`set_scene`
    /// commits its internal state, so `get_prop` is intentionally sent after mutation acks.
    public func sendAllAndFetchStatus(_ commands: [YeelightCommand], timeout: TimeInterval = 3.0) throws -> LightBarState {
        if !commands.isEmpty {
            try sendAll(commands, timeout: timeout)
        }
        return try fetchStatus(timeout: timeout)
    }

    public func fetchStatus(timeout: TimeInterval = 3.0) throws -> LightBarState {
        let values = try send(YeelightProtocol.getStatus(), timeout: timeout)
        return YeelightProtocol.parseStatus(values: values, baseDevice: device)
    }

    /// Poll once for unsolicited `props` notifications (useful for persistent menu bar listener loops).
    public func pollNotification(timeout: TimeInterval = 0.25) throws -> [String: String]? {
        guard fd >= 0 else { return nil }
        if let buffered = extractBufferedLine() {
            if case .propsNotification(let map) = try YeelightProtocol.parseLine(buffered) {
                notificationHandler?(map)
                return map
            }
            return nil
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = Darwin.poll(&pfd, 1, Int32(max(10, timeout * 1000)))
        if ready == 0 { return nil }
        if ready < 0 {
            disconnect()
            throw YeelightError.connectionFailed("Socket poll error: \(String(cString: strerror(errno)))")
        }
        if (pfd.revents & Int16(POLLHUP | POLLERR)) != 0 {
            disconnect()
            throw YeelightError.connectionFailed("Device closed the connection.")
        }
        try readMoreBytes()
        if let line = extractBufferedLine() {
            if case .propsNotification(let map) = try YeelightProtocol.parseLine(line) {
                notificationHandler?(map)
                return map
            }
        }
        return nil
    }

    // MARK: - Low-level Socket I/O

    private func writeAll(_ data: Data, timeout: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(timeout)
        var offset = 0
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while offset < data.count {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 {
                    disconnect()
                    throw YeelightError.timeout("Timed out writing to \(device.address).")
                }
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = Darwin.poll(&pfd, 1, Int32(max(50, remaining * 1000)))
                if ready <= 0 {
                    disconnect()
                    throw YeelightError.timeout("Timed out writing to \(device.address).")
                }
                let written = Darwin.send(fd, base.advanced(by: offset), data.count - offset, 0)
                if written < 0 {
                    if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { continue }
                    let msg = String(cString: strerror(errno))
                    disconnect()
                    throw YeelightError.connectionFailed("Write failed to \(device.address): \(msg)")
                }
                offset += written
            }
        }
    }

    private func readLine(timeout: TimeInterval) throws -> String {
        if let existing = extractBufferedLine() {
            return existing
        }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                throw YeelightError.timeout("Timed out reading response from \(device.address).")
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, Int32(max(20, remaining * 1000)))
            if ready == 0 {
                throw YeelightError.timeout("Timed out reading response from \(device.address).")
            }
            if ready < 0 {
                if errno == EINTR { continue }
                let msg = String(cString: strerror(errno))
                disconnect()
                throw YeelightError.connectionFailed("Read poll failed: \(msg)")
            }
            try readMoreBytes()
            if let line = extractBufferedLine() {
                return line
            }
            if readBuffer.count > 65536 {
                disconnect()
                throw YeelightError.protocolError("Response exceeded 64 KiB without newline.")
            }
        }
    }

    private func readMoreBytes() throws {
        var temp = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.recv(fd, &temp, temp.count, 0)
        if n > 0 {
            readBuffer.append(contentsOf: temp[0..<n])
        } else if n == 0 {
            disconnect()
            throw YeelightError.connectionFailed("Connection closed by \(device.address).")
        } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
            let msg = String(cString: strerror(errno))
            disconnect()
            throw YeelightError.connectionFailed("Read failed from \(device.address): \(msg)")
        }
    }

    private func extractBufferedLine() -> String? {
        guard let nlIndex = readBuffer.firstIndex(of: 0x0A) else { return nil }
        let lineData = readBuffer.subdata(in: 0..<nlIndex)
        readBuffer.removeSubrange(0...nlIndex)
        return String(decoding: lineData, as: UTF8.self)
    }
}

/// High-level convenience client for one-shot operations (used by the CLI and quick actions).
/// Includes automatic single retry on transient connection failure and optional cache-invalidation rediscovery.
public enum YeelightClient {
    public static func fetchStatus(device: YeelightDevice, timeout: TimeInterval = 3.0) async throws -> LightBarState {
        try await withSession(device: device, timeout: timeout) { session in
            try await session.fetchStatus(timeout: timeout)
        }
    }

    public static func execute(
        commands: [YeelightCommand],
        on device: YeelightDevice,
        timeout: TimeInterval = 3.0,
        fetchAfter: Bool = true
    ) async throws -> LightBarState? {
        try await withSession(device: device, timeout: timeout) { session in
            if fetchAfter {
                return try await session.sendAllAndFetchStatus(commands, timeout: timeout)
            }
            try await session.sendAll(commands, timeout: timeout)
            return nil
        }
    }

    public static func withSession<T: Sendable>(
        device: YeelightDevice,
        timeout: TimeInterval = 3.0,
        retries: Int = 1,
        body: @Sendable (YeelightSession) async throws -> T
    ) async throws -> T {
        var lastError: Error?
        for attempt in 0...retries {
            let session = YeelightSession(device: device)
            do {
                try await session.connect(timeout: timeout)
                let result = try await body(session)
                await session.disconnect()
                return result
            } catch let err as YeelightError {
                await session.disconnect()
                // Don't retry explicit device rejections or invalid arguments
                switch err {
                case .deviceError, .invalidArgument, .invalidAddress:
                    throw err
                default:
                    lastError = err
                    if attempt < retries {
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
            } catch {
                await session.disconnect()
                lastError = error
                if attempt < retries {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }
        throw lastError ?? YeelightError.connectionFailed("Failed to communicate with \(device.address).")
    }
}
