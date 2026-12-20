import Darwin
import Foundation

public enum YeelightDiscovery {
    private static let multicastAddress = "239.255.255.250"
    private static let ssdpPort: UInt16 = 1982
    private static let searchPayload =
        "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1982\r\nMAN: \"ssdp:discover\"\r\nST: wifi_bulb\r\n"

    /// Discover Yeelight devices on the local network.
    /// Sends staggered SSDP multicast probes (plus unicast to any cached IP),
    /// and optionally falls back to checking ARP neighbors / local /24 for port 55443 if multicast yields nothing.
    public static func discover(
        timeout: TimeInterval = 2.5,
        knownIPs: [String] = [],
        fallbackPortScan: Bool = true
    ) async -> [YeelightDevice] {
        let clampedTimeout = max(0.4, min(15.0, timeout))
        var devices = await Task.detached(priority: .userInitiated) {
            ssdpDiscoverSync(timeout: clampedTimeout, knownIPs: knownIPs)
        }.value

        if devices.isEmpty && fallbackPortScan {
            let candidates = await findPort55443Hosts(knownIPs: knownIPs)
            for ip in candidates {
                // First try unicast SSDP to get full metadata (id, model, support)
                let unicast = await Task.detached(priority: .userInitiated) {
                    ssdpDiscoverSync(timeout: 0.8, knownIPs: [ip], sendMulticast: false)
                }.value
                if !unicast.isEmpty {
                    devices.append(contentsOf: unicast)
                } else {
                    // Fallback: query TCP get_prop directly
                    let base = YeelightDevice(ip: ip, port: YeelightDevice.defaultPort)
                    if let state = try? await YeelightClient.fetchStatus(device: base, timeout: 1.5) {
                        devices.append(state.device)
                    }
                }
            }
        }

        return deduplicateAndSort(devices)
    }

    /// Resolve a target device using explicit override -> environment -> cached config -> auto-discovery.
    public static func resolveDevice(
        explicitAddress: String? = nil,
        configStore: ConfigStore = ConfigStore(),
        timeout: TimeInterval = 2.5,
        verifyCache: Bool = false
    ) async throws -> YeelightDevice {
        if let raw = explicitAddress, !raw.isEmpty {
            return try parseAddress(raw)
        }

        let env = ProcessInfo.processInfo.environment
        if let raw = env["YEELIGHT_IP"] ?? env["LIGHTBAR_IP"], !raw.isEmpty {
            return try parseAddress(raw)
        }

        let cached = configStore.load().defaultDevice
        if let cached {
            if !verifyCache {
                return cached
            }
            if (try? await YeelightClient.fetchStatus(device: cached, timeout: 1.2)) != nil {
                return cached
            }
        }

        let knownIPs = cached.map { [$0.ip] } ?? []
        let found = await discover(timeout: timeout, knownIPs: knownIPs, fallbackPortScan: true)
        guard let preferred = selectPreferred(from: found, preferredID: cached?.id) else {
            throw YeelightError.deviceNotFound(
                "No Yeelight light bar found on the local network. Ensure LAN Control is enabled and your Mac is on the same Wi-Fi, or pass --ip <address>."
            )
        }
        configStore.saveDefaultDevice(preferred)
        return preferred
    }

    public static func parseAddress(_ raw: String) throws -> YeelightDevice {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "yeelight://", with: "")
        guard !trimmed.isEmpty else {
            throw YeelightError.invalidAddress("Empty device address.")
        }
        let parts = trimmed.split(separator: ":", maxSplits: 1)
        let host = String(parts[0])
        let port: Int
        if parts.count == 2 {
            guard let parsed = Int(parts[1]), parsed > 0, parsed <= 65535 else {
                throw YeelightError.invalidAddress("Invalid port in address '\(raw)'.")
            }
            port = parsed
        } else {
            port = YeelightDevice.defaultPort
        }
        return YeelightDevice(ip: host, port: port)
    }

    public static func parseSSDPResponse(_ response: String, fallbackIP: String) -> YeelightDevice? {
        let lines = response.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n")
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        var ip = fallbackIP
        var port = YeelightDevice.defaultPort
        if let loc = headers["location"] {
            let cleaned = loc.replacingOccurrences(of: "yeelight://", with: "")
            let parts = cleaned.split(separator: ":", maxSplits: 1)
            if !parts.isEmpty {
                ip = String(parts[0])
            }
            if parts.count == 2, let parsedPort = Int(parts[1]) {
                port = parsedPort
            }
        }

        guard !ip.isEmpty else { return nil }
        let id = headers["id"] ?? ""
        let model = headers["model"] ?? ""
        let fw = headers["fw_ver"] ?? ""
        let name = headers["name"] ?? ""
        let support = (headers["support"] ?? "")
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        // Ensure it looks like a Yeelight response
        if headers["location"]?.hasPrefix("yeelight://") != true && model.isEmpty && id.isEmpty {
            return nil
        }

        return YeelightDevice(
            id: id,
            ip: ip,
            port: port,
            model: model,
            firmware: fw,
            name: name,
            support: support
        )
    }

    public static func selectPreferred(from devices: [YeelightDevice], preferredID: String? = nil) -> YeelightDevice? {
        if let preferredID, !preferredID.isEmpty,
           let exact = devices.first(where: { $0.id == preferredID }) {
            return exact
        }
        if let lamp15 = devices.first(where: { $0.model == "lamp15" }) {
            return lamp15
        }
        return devices.first
    }

    // MARK: - Private Networking

    private static func ssdpDiscoverSync(
        timeout: TimeInterval,
        knownIPs: [String],
        sendMulticast: Bool = true
    ) -> [YeelightDevice] {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { Darwin.close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        // Bind to ephemeral local port
        var localAddr = sockaddr_in()
        localAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        localAddr.sin_family = sa_family_t(AF_INET)
        localAddr.sin_port = 0
        localAddr.sin_addr = in_addr(s_addr: INADDR_ANY)
        _ = withUnsafePointer(to: &localAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        let localIPs = localIPv4Interfaces()
        let payloadBytes = Array(searchPayload.utf8)
        var deadline = Date().addingTimeInterval(timeout)
        let probeOffsets: [TimeInterval] = [0.0, 0.25, 0.65]
        let startTime = Date()
        var probesSent = 0
        var found: [YeelightDevice] = []
        var shortenedForHit = false

        var buffer = [UInt8](repeating: 0, count: 4096)

        while Date() < deadline {
            let now = Date()
            if !shortenedForHit && probesSent < probeOffsets.count && now.timeIntervalSince(startTime) >= probeOffsets[probesSent] {
                if sendMulticast {
                    // Send on each active non-loopback IPv4 interface to avoid VPN/utun routing traps
                    if localIPs.isEmpty {
                        sendUDP(fd: fd, bytes: payloadBytes, ip: multicastAddress, port: ssdpPort)
                    } else {
                        for ifaceIP in localIPs {
                            var addr = in_addr()
                            if inet_pton(AF_INET, ifaceIP, &addr) == 1 {
                                setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &addr, socklen_t(MemoryLayout<in_addr>.size))
                                sendUDP(fd: fd, bytes: payloadBytes, ip: multicastAddress, port: ssdpPort)
                            }
                        }
                    }
                }
                for ip in knownIPs {
                    sendUDP(fd: fd, bytes: payloadBytes, ip: ip, port: ssdpPort)
                }
                probesSent += 1
            }

            let remaining = max(0.02, min(0.12, deadline.timeIntervalSinceNow))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, Int32(remaining * 1000))
            if ready > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                var senderAddr = sockaddr_in()
                var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let received = withUnsafeMutablePointer(to: &senderAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        Darwin.recvfrom(fd, &buffer, buffer.count, 0, sa, &senderLen)
                    }
                }
                if received > 0 {
                    var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    var addrCopy = senderAddr.sin_addr
                    inet_ntop(AF_INET, &addrCopy, &ipBuf, socklen_t(INET_ADDRSTRLEN))
                    let senderIP = ipBuf.withUnsafeBufferPointer { buf in
                        String(cString: buf.baseAddress!)
                    }
                    let text = String(decoding: buffer[0..<received], as: UTF8.self)
                    if let device = parseSSDPResponse(text, fallbackIP: senderIP) {
                        found.append(device)
                        if !sendMulticast {
                            break
                        }
                        // Early-exit optimization: once a device answers, wait only a brief
                        // 160ms grace window for any additional bars on the LAN instead of the full timeout.
                        if !shortenedForHit {
                            shortenedForHit = true
                            let graceDeadline = Date().addingTimeInterval(0.16)
                            if graceDeadline < deadline {
                                deadline = graceDeadline
                            }
                        }
                    }
                }
            }
        }

        return found
    }

    private static func sendUDP(fd: Int32, bytes: [UInt8], ip: String, port: UInt16) {
        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &dest.sin_addr) == 1 else { return }
        _ = withUnsafePointer(to: &dest) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.sendto(fd, bytes, bytes.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private static func localIPv4Interfaces() -> [String] {
        var result: [String] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(first) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && isRunning && !isLoopback,
               let sa = current.pointee.ifa_addr,
               sa.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: current.pointee.ifa_name)
                // Prefer en* Wi-Fi/Ethernet interfaces over utun* VPN tunnels
                if name.hasPrefix("en") || name.hasPrefix("bridge") {
                    var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let ip = buf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                        if !ip.hasPrefix("169.254.") {
                            result.append(ip)
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return result
    }

    private static func findPort55443Hosts(knownIPs: [String]) async -> [String] {
        var candidates: [String] = knownIPs
        for localIP in localIPv4Interfaces() {
            let octets = localIP.split(separator: ".")
            guard octets.count == 4 else { continue }
            let prefix = "\(octets[0]).\(octets[1]).\(octets[2])"
            for last in 1...254 {
                let ip = "\(prefix).\(last)"
                if ip != localIP && !candidates.contains(ip) {
                    candidates.append(ip)
                }
            }
        }

        // Probe in bounded batches so we never exhaust file descriptors
        var hits: [String] = []
        let batchSize = 48
        var index = 0
        while index < candidates.count {
            let end = min(index + batchSize, candidates.count)
            let batch = Array(candidates[index..<end])
            index = end

            let batchHits = await withTaskGroup(of: String?.self) { group in
                for ip in batch {
                    group.addTask {
                        probeTCPPort(ip: ip, port: YeelightDevice.defaultPort, timeoutMs: 250) ? ip : nil
                    }
                }
                var found: [String] = []
                for await hit in group {
                    if let hit { found.append(hit) }
                }
                return found
            }
            hits.append(contentsOf: batchHits)
            if !hits.isEmpty { break }
        }
        return hits
    }

    private static func probeTCPPort(ip: String, port: Int, timeoutMs: Int32) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return false }

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = Darwin.poll(&pfd, 1, timeoutMs)
        guard ready > 0 && (pfd.revents & Int16(POLLOUT)) != 0 else { return false }

        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 else { return false }
        return soError == 0
    }

    private static func deduplicateAndSort(_ devices: [YeelightDevice]) -> [YeelightDevice] {
        var byKey: [String: YeelightDevice] = [:]
        for dev in devices {
            let key = dev.id.isEmpty ? dev.address : dev.id
            if let existing = byKey[key] {
                // Keep whichever has richer metadata
                if dev.support.count > existing.support.count || (!dev.model.isEmpty && existing.model.isEmpty) {
                    byKey[key] = dev
                }
            } else {
                byKey[key] = dev
            }
        }
        return byKey.values.sorted { a, b in
            if (a.model == "lamp15") != (b.model == "lamp15") {
                return a.model == "lamp15"
            }
            return a.ip < b.ip
        }
    }
}
