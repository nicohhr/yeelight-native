import Darwin
import Dispatch
import Foundation

/// Connection lifecycle state for long-lived clients (such as the macOS menu bar app).
public enum ConnectionStatus: Sendable, Equatable {
    case searching
    case connected(YeelightDevice)
    case offline(String?)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var device: YeelightDevice? {
        if case .connected(let d) = self { return d }
        return nil
    }
}

/// Coalesces rapid UI slider drags into rate-limit-safe Yeelight commands.
/// Yeelight LAN firmware enforces ~60 commands/min per TCP connection, so continuous
/// scrubbing is debounced and alternated between properties so neither brightness nor
/// temperature/color starves the other.
public struct PendingCommandQueue: Sendable {
    public var frontBrightness: Int?
    public var frontTemperature: Int?
    public var backBrightness: Int?
    public var backRGB: RGBColor?
    private var preferSecondaryNext: Bool = false

    public init() {}

    public var isEmpty: Bool {
        frontBrightness == nil && frontTemperature == nil && backBrightness == nil && backRGB == nil
    }

    public mutating func clear() {
        frontBrightness = nil
        frontTemperature = nil
        backBrightness = nil
        backRGB = nil
    }

    /// Pops one next command to send, alternating between brightness and color/temperature
    /// so simultaneous drags stay responsive within Yeelight's 60 req/min quota.
    public mutating func popNext(transition: Transition = Transition(durationMs: 120)) -> YeelightCommand? {
        if preferSecondaryNext {
            preferSecondaryNext = false
            if let k = frontTemperature {
                frontTemperature = nil
                return YeelightProtocol.setTemperature(zone: .front, kelvin: k, transition: transition)
            }
            if let rgb = backRGB {
                backRGB = nil
                return YeelightProtocol.setBackRGB(rgb, transition: transition)
            }
        }
        if let b = frontBrightness {
            frontBrightness = nil
            preferSecondaryNext = true
            return YeelightProtocol.setBrightness(zone: .front, brightness: b, transition: transition)
        }
        if let b = backBrightness {
            backBrightness = nil
            preferSecondaryNext = true
            return YeelightProtocol.setBrightness(zone: .back, brightness: b, transition: transition)
        }
        if let k = frontTemperature {
            frontTemperature = nil
            return YeelightProtocol.setTemperature(zone: .front, kelvin: k, transition: transition)
        }
        if let rgb = backRGB {
            backRGB = nil
            return YeelightProtocol.setBackRGB(rgb, transition: transition)
        }
        return nil
    }
}

/// Event pushed by `YeelightLiveClient` over its zero-polling `kqueue` read source.
public enum LiveClientEvent: Sendable {
    case stateUpdated(LightBarState)
    case disconnected(String)
}

/// Non-blocking, `DispatchSourceRead` (`kqueue`) single-socket TCP connection.
/// - 0.0% idle CPU: no polling loops; the kernel wakes our serial queue only when bytes arrive.
/// - <1ms command dispatch: writes never block behind a polling receive loop.
/// - `TCP_NODELAY` + `SO_KEEPALIVE` enabled for immediate command delivery and dead-link detection.
private final class EventDrivenSocket: @unchecked Sendable {
    let device: YeelightDevice
    private let queue = DispatchQueue(label: "com.nicohhr.yeelight.socket", qos: .userInteractive)
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var readBuffer = Data()
    private var nextID: Int = 1
    private var pendingReplies: [Int: CheckedContinuation<[String], Error>] = [:]
    private var onProps: (@Sendable ([String: String]) -> Void)?
    private var onDisconnect: (@Sendable (String) -> Void)?
    private var closed = false

    init(
        device: YeelightDevice,
        onProps: @escaping @Sendable ([String: String]) -> Void,
        onDisconnect: @escaping @Sendable (String) -> Void
    ) {
        self.device = device
        self.onProps = onProps
        self.onDisconnect = onDisconnect
    }

    deinit {
        closeSync(reason: nil)
    }

    func connect(timeout: TimeInterval = 2.5) async throws {
        let targetDevice = self.device
        let socketFD: Int32 = try await Task.detached(priority: .userInitiated) {
            try Self.openSocket(device: targetDevice, timeout: timeout)
        }.value

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self, !self.closed else {
                    Darwin.close(socketFD)
                    cont.resume(throwing: YeelightError.connectionFailed("Connection cancelled."))
                    return
                }
                self.fd = socketFD
                let source = DispatchSource.makeReadSource(fileDescriptor: socketFD, queue: self.queue)
                source.setEventHandler { [weak self] in
                    self?.handleReadable()
                }
                source.setCancelHandler {
                    Darwin.close(socketFD)
                }
                self.readSource = source
                source.resume()
                cont.resume()
            }
        }
    }

    func send(_ command: YeelightCommand, timeout: TimeInterval = 2.5) async throws -> [String] {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [weak self] in
                guard let self, !self.closed, self.fd >= 0 else {
                    cont.resume(throwing: YeelightError.connectionFailed("Not connected to \(self?.device.address ?? "device")."))
                    return
                }
                let id = self.nextID
                self.nextID += 1
                self.pendingReplies[id] = cont

                let line = command.encodeLine(id: id)
                do {
                    try self.writeNonBlocking(Data(line.utf8))
                } catch {
                    self.pendingReplies.removeValue(forKey: id)
                    cont.resume(throwing: error)
                    self.closeLocked(reason: error.localizedDescription)
                    return
                }

                // Timeout guard on the same serial queue
                self.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    guard let self, let pending = self.pendingReplies.removeValue(forKey: id) else { return }
                    pending.resume(throwing: YeelightError.timeout("Timed out waiting for '\(command.method)' reply."))
                }
            }
        }
    }

    func close() {
        queue.async { [weak self] in
            self?.closeLocked(reason: nil)
        }
    }

    private func closeSync(reason: String?) {
        if !closed {
            closeLocked(reason: reason)
        }
    }

    private func closeLocked(reason: String?) {
        guard !closed else { return }
        closed = true

        if let source = readSource {
            readSource = nil
            fd = -1 // cancel handler closes fd
            source.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }

        let err = YeelightError.connectionFailed(reason ?? "Disconnected from \(device.address).")
        let replies = pendingReplies
        pendingReplies.removeAll()
        for (_, cont) in replies {
            cont.resume(throwing: err)
        }

        let disconnectCB = onDisconnect
        onDisconnect = nil
        onProps = nil
        if let reason {
            disconnectCB?(reason)
        }
    }

    private func writeNonBlocking(_ data: Data) throws {
        var offset = 0
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while offset < data.count {
                let n = Darwin.send(fd, base.advanced(by: offset), data.count - offset, 0)
                if n > 0 {
                    offset += n
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let ready = Darwin.poll(&pfd, 1, 200)
                    if ready <= 0 {
                        throw YeelightError.timeout("Timed out writing to \(device.address).")
                    }
                } else if errno == EINTR {
                    continue
                } else {
                    throw YeelightError.connectionFailed("Write failed to \(device.address): \(String(cString: strerror(errno)))")
                }
            }
        }
    }

    private func handleReadable() {
        guard !closed, fd >= 0 else { return }
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n > 0 {
                readBuffer.append(contentsOf: chunk[0..<n])
                if readBuffer.count > 65536 {
                    closeLocked(reason: "Protocol buffer overflow.")
                    return
                }
            } else if n == 0 {
                closeLocked(reason: "Device closed the connection.")
                return
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            } else if errno == EINTR {
                continue
            } else {
                closeLocked(reason: "Read error: \(String(cString: strerror(errno)))")
                return
            }
        }

        while let nl = readBuffer.firstIndex(of: 0x0A) {
            let lineData = readBuffer.subdata(in: 0..<nl)
            readBuffer.removeSubrange(0...nl)
            let line = String(decoding: lineData, as: UTF8.self)
            guard let msg = try? YeelightProtocol.parseLine(line) else { continue }
            switch msg {
            case .propsNotification(let map):
                onProps?(map)
            case .result(let id, let values):
                if let cont = pendingReplies.removeValue(forKey: id) {
                    cont.resume(returning: values)
                }
            case .error(let id, let code, let message):
                if let cont = pendingReplies.removeValue(forKey: id) {
                    cont.resume(throwing: YeelightError.deviceError(code: code, message: message))
                }
            }
        }
    }

    private static func openSocket(device: YeelightDevice, timeout: TimeInterval) throws -> Int32 {
        let socketFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else {
            throw YeelightError.connectionFailed("Failed to create socket: \(String(cString: strerror(errno)))")
        }

        var one: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(socketFD, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(socketFD, SOL_SOCKET, SO_KEEPALIVE, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(device.port).bigEndian
        guard inet_pton(AF_INET, device.ip, &addr.sin_addr) == 1 else {
            Darwin.close(socketFD)
            throw YeelightError.invalidAddress("Invalid IP '\(device.ip)'.")
        }

        let origFlags = fcntl(socketFD, F_GETFL, 0)
        _ = fcntl(socketFD, F_SETFL, origFlags | O_NONBLOCK)

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(socketFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 {
            let err = errno
            if err != EINPROGRESS {
                Darwin.close(socketFD)
                if err == EHOSTUNREACH || err == EPERM {
                    throw YeelightError.connectionFailed("Local Network access blocked or host unreachable (\(device.address)).")
                }
                throw YeelightError.connectionFailed("Could not connect to \(device.address): \(String(cString: strerror(err)))")
            }
            var pfd = pollfd(fd: socketFD, events: Int16(POLLOUT), revents: 0)
            let ready = Darwin.poll(&pfd, 1, Int32(max(100, timeout * 1000)))
            if ready <= 0 {
                Darwin.close(socketFD)
                throw YeelightError.timeout("Timed out connecting to \(device.address).")
            }
            var soError: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(socketFD, SOL_SOCKET, SO_ERROR, &soError, &len)
            if soError != 0 {
                Darwin.close(socketFD)
                if soError == EHOSTUNREACH || soError == EPERM {
                    throw YeelightError.connectionFailed("Local Network access blocked or host unreachable (\(device.address)).")
                }
                throw YeelightError.connectionFailed("Could not connect to \(device.address): \(String(cString: strerror(soError)))")
            }
        }
        return socketFD
    }
}

/// Persistent single-socket manager for the menu bar app.
/// Uses an event-driven `kqueue` socket so:
/// - Idle CPU is 0.0% (zero polling wakes)
/// - Outgoing commands never wait on an incoming poll timeout (<1ms dispatch)
/// - Unsolicited `props` push notifications from the physical puck or CLI arrive immediately.
public actor YeelightLiveClient {
    private let configStore: ConfigStore
    private var socket: EventDrivenSocket?
    private var currentState: LightBarState?
    private var eventContinuation: AsyncStream<LiveClientEvent>.Continuation?

    public init(configStore: ConfigStore = ConfigStore()) {
        self.configStore = configStore
    }

    public func events() -> AsyncStream<LiveClientEvent> {
        eventContinuation?.finish()
        let (stream, continuation) = AsyncStream<LiveClientEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        self.eventContinuation = continuation
        return stream
    }

    public func connectAndFetch(forceDiscover: Bool = false, timeout: TimeInterval = 2.5) async throws -> LightBarState {
        disconnect()

        let device: YeelightDevice
        if forceDiscover {
            let cached = configStore.load().defaultDevice
            let found = await YeelightDiscovery.discover(
                timeout: timeout,
                knownIPs: cached.map { [$0.ip] } ?? [],
                fallbackPortScan: true
            )
            guard let picked = YeelightDiscovery.selectPreferred(from: found, preferredID: cached?.id) else {
                throw YeelightError.deviceNotFound("No Yeelight light bar found on the local network.")
            }
            configStore.saveDefaultDevice(picked)
            device = picked
        } else {
            device = try await YeelightDiscovery.resolveDevice(
                configStore: configStore,
                timeout: timeout,
                verifyCache: false
            )
        }

        do {
            return try await openConnection(for: device, timeout: timeout)
        } catch {
            if !forceDiscover {
                let found = await YeelightDiscovery.discover(
                    timeout: timeout,
                    knownIPs: [device.ip],
                    fallbackPortScan: true
                )
                if let refreshed = YeelightDiscovery.selectPreferred(from: found, preferredID: device.id) {
                    configStore.saveDefaultDevice(refreshed)
                    return try await openConnection(for: refreshed, timeout: timeout)
                }
            }
            throw error
        }
    }

    private func openConnection(for device: YeelightDevice, timeout: TimeInterval) async throws -> LightBarState {
        let sock = EventDrivenSocket(
            device: device,
            onProps: { [weak self] props in
                Task { await self?.handleIncomingProps(props) }
            },
            onDisconnect: { [weak self] reason in
                Task { await self?.handleSocketClosed(reason: reason) }
            }
        )
        try await sock.connect(timeout: timeout)
        let values = try await sock.send(YeelightProtocol.getStatus(), timeout: timeout)
        let state = YeelightProtocol.parseStatus(values: values, baseDevice: device)
        self.socket = sock
        self.currentState = state
        configStore.saveDefaultDevice(state.device)
        return state
    }

    private func handleIncomingProps(_ props: [String: String]) {
        guard let existing = currentState else { return }
        let updated = YeelightProtocol.apply(notification: props, to: existing)
        currentState = updated
        eventContinuation?.yield(.stateUpdated(updated))
    }

    private func handleSocketClosed(reason: String) {
        socket = nil
        eventContinuation?.yield(.disconnected(reason))
    }

    public func disconnect() {
        socket?.close()
        socket = nil
    }

    public func send(_ command: YeelightCommand, timeout: TimeInterval = 2.5) async throws {
        guard let socket else {
            throw YeelightError.connectionFailed("Not connected to light bar.")
        }
        _ = try await socket.send(command, timeout: timeout)
        applySentCommandLocally(command)
    }

    /// Keep `currentState` synchronized with commands we just acknowledged so that a
    /// subsequent partial `props` notification (e.g. only `bright`) cannot re-emit a stale
    /// `main_power` or `bg_power` and flip the UI toggle backward.
    private func applySentCommandLocally(_ command: YeelightCommand) {
        guard var state = currentState else { return }
        switch command.method {
        case "set_power":
            if case .string(let v)? = command.params.first {
                state.front.power = (v == "on") ? .on : .off
                state.aggregatePower = (state.front.power == .on || state.back.power == .on) ? .on : .off
            }
        case "bg_set_power":
            if case .string(let v)? = command.params.first {
                state.back.power = (v == "on") ? .on : .off
                state.aggregatePower = (state.front.power == .on || state.back.power == .on) ? .on : .off
            }
        case "set_bright":
            if case .int(let b)? = command.params.first {
                state.front.brightness = max(1, min(100, b))
            }
        case "set_ct_abx":
            if case .int(let k)? = command.params.first {
                state.front.temperature = max(FrontLightState.minKelvin, min(FrontLightState.maxKelvin, k))
            }
        case "bg_set_bright":
            if case .int(let b)? = command.params.first {
                state.back.brightness = max(1, min(100, b))
            }
        case "bg_set_rgb":
            if case .int(let packed)? = command.params.first {
                let rgb = RGBColor(packed: packed)
                state.back.rgb = rgb.packed
                state.back.color = rgb.hexString
                let hsv = rgb.hsv
                state.back.hue = hsv.hue
                state.back.saturation = hsv.saturation
            }
        default:
            break
        }
        currentState = state
    }

    public func refreshStatus(timeout: TimeInterval = 2.5) async throws -> LightBarState {
        guard let socket else {
            return try await connectAndFetch(forceDiscover: false, timeout: timeout)
        }
        let values = try await socket.send(YeelightProtocol.getStatus(), timeout: timeout)
        let state = YeelightProtocol.parseStatus(values: values, baseDevice: socket.device)
        self.currentState = state
        return state
    }
}
