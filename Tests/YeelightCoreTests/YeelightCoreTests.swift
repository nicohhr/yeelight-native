import Darwin
import Foundation
import Testing
@testable import YeelightCore

@Suite("YeelightCore Protocol & Models")
struct YeelightCoreTests {
    @Test("RGB color parsing supports hex, short hex, and named colors")
    func rgbParsing() {
        #expect(RGBColor(hexOrName: "#a2d399")?.packed == 10671001)
        #expect(RGBColor(hexOrName: "A2D399")?.hexString == "#a2d399")
        #expect(RGBColor(hexOrName: "#f0a")?.hexString == "#ff00aa")
        #expect(RGBColor(hexOrName: "purple")?.hexString == "#bd93f9")
        #expect(RGBColor(hexOrName: "not-a-color") == nil)
    }

    @Test("Temperature parsing supports Kelvin and named presets")
    func temperatureParsing() {
        #expect(FrontLightState.parseTemperature("4000") == 4000)
        #expect(FrontLightState.parseTemperature("3800K") == 3800)
        #expect(FrontLightState.parseTemperature("warm") == 2700)
        #expect(FrontLightState.parseTemperature("neutral") == 4000)
        #expect(FrontLightState.parseTemperature("cool") == 6500)
        #expect(FrontLightState.parseTemperature("1000") == nil)
        #expect(FrontLightState.parseTemperature("9000") == nil)
    }

    @Test("SSDP response parsing extracts lamp15 metadata")
    func ssdpParsing() {
        let raw = """
        HTTP/1.1 200 OK\r
        Cache-Control: max-age=3600\r
        Location: yeelight://192.168.100.17:55443\r
        Server: POSIX UPnP/1.0 YGLC/1\r
        id: 0x00000000305a6ef0\r
        model: lamp15\r
        fw_ver: 38\r
        support: get_prop set_power bg_set_power set_segment_rgb\r
        name: \r
        """
        let dev = YeelightDiscovery.parseSSDPResponse(raw, fallbackIP: "192.168.100.17")
        #expect(dev != nil)
        #expect(dev?.ip == "192.168.100.17")
        #expect(dev?.port == 55443)
        #expect(dev?.id == "0x00000000305a6ef0")
        #expect(dev?.model == "lamp15")
        #expect(dev?.firmware == "38")
        #expect(dev?.supportsBacklight == true)
        #expect(dev?.supportsSegments == true)
    }

    @Test("lamp15 status parsing separates main_power from aggregate power")
    func lamp15StatusParsing() {
        // Real response captured from user's lamp15: aggregate power=on, main_power=off, bg_power=on
        let values = [
            "on", "off", "1", "3800", "2",
            "on", "95", "1", "10671001", "4220", "", "",
            "", "lamp15", "38", "1", "2"
        ]
        let base = YeelightDevice(id: "0x00000000305a6ef0", ip: "192.168.100.17")
        let state = YeelightProtocol.parseStatus(values: values, baseDevice: base)
        #expect(state.aggregatePower == .on)
        #expect(state.front.power == .off)
        #expect(state.front.brightness == 1)
        #expect(state.front.temperature == 3800)
        #expect(state.back.power == .on)
        #expect(state.back.brightness == 95)
        #expect(state.back.color == "#a2d399")
        #expect(state.back.mode == .rgb)
        #expect(state.back.stripLength == 2)
    }

    @Test("Declarative patch collapses dual-zone power+value edits into atomic scenes and rejects front RGB")
    func declarativePatch() throws {
        let patch = LightBarPatch(
            front: ZonePatch(power: .on, brightness: 80, temperature: 4000),
            back: ZonePatch(power: .on, brightness: 50, color: RGBColor(hexOrName: "#bd93f9")),
            transition: Transition(durationMs: 300)
        )
        let cmds = try patch.buildCommands()
        #expect(cmds.map(\.method) == ["set_scene", "bg_set_scene"])

        let partial = LightBarPatch(
            front: ZonePatch(brightness: 65),
            back: ZonePatch(color: RGBColor(hexOrName: "#65cfff")),
            transition: Transition(durationMs: 300)
        )
        let partialCmds = try partial.buildCommands()
        #expect(partialCmds.map(\.method) == ["set_bright", "bg_set_rgb"])

        let invalid = LightBarPatch(front: ZonePatch(color: RGBColor(hexOrName: "#ff0000")))
        #expect(throws: YeelightError.self) {
            _ = try invalid.buildCommands()
        }
    }

    @Test("TCP session handles unsolicited props notifications while correlating reply IDs")
    func mockTCPSession() async throws {
        let listenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(listenFD >= 0)
        defer { Darwin.close(listenFD) }

        var yes: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(listenFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bindRC == 0)
        #expect(Darwin.listen(listenFD, 2) == 0)

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(listenFD, sa, &boundLen)
            }
        }
        let port = Int(UInt16(bigEndian: boundAddr.sin_port))

        let serverTask = Task.detached {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(listenFD, sa, &clientLen)
                }
            }
            guard clientFD >= 0 else { return }
            defer { Darwin.close(clientFD) }

            var buf = [UInt8](repeating: 0, count: 1024)
            _ = Darwin.recv(clientFD, &buf, buf.count, 0)

            // Send unsolicited props notification first, then the correlated reply for id=1
            let reply =
                "{\"method\":\"props\",\"params\":{\"bright\":77}}\r\n" +
                "{\"id\":1,\"result\":[\"on\",\"on\",\"77\",\"4200\",\"2\",\"on\",\"60\",\"1\",\"12424185\",\"4000\",\"265\",\"41\",\"\",\"lamp15\",\"38\",\"1\",\"2\"]}\r\n"
            let bytes = Array(reply.utf8)
            _ = Darwin.send(clientFD, bytes, bytes.count, 0)
        }

        let device = YeelightDevice(id: "0xtest", ip: "127.0.0.1", port: port)
        let state = try await YeelightClient.fetchStatus(device: device, timeout: 2.0)
        await serverTask.value

        #expect(state.front.power == .on)
        #expect(state.front.brightness == 77)
        #expect(state.front.temperature == 4200)
        #expect(state.back.power == .on)
        #expect(state.back.brightness == 60)
        #expect(state.back.color == "#bd93f9")
    }

    @Test("YeelightLiveClient delivers kqueue push props and dispatches commands without actor blocking")
    func liveClientEventDrivenPushAndLatency() async throws {
        let listenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(listenFD >= 0)
        defer { Darwin.close(listenFD) }

        var yes: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(listenFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bindRC == 0)
        #expect(Darwin.listen(listenFD, 2) == 0)

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(listenFD, sa, &boundLen)
            }
        }
        let port = Int(UInt16(bigEndian: boundAddr.sin_port))

        let serverTask = Task.detached {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(listenFD, sa, &clientLen)
                }
            }
            guard clientFD >= 0 else { return }
            defer { Darwin.close(clientFD) }

            var buf = [UInt8](repeating: 0, count: 2048)
            // 1. Reply to initial get_prop (id=1)
            _ = Darwin.recv(clientFD, &buf, buf.count, 0)
            let initReply = "{\"id\":1,\"result\":[\"on\",\"off\",\"20\",\"3800\",\"2\",\"on\",\"50\",\"1\",\"10671001\",\"4000\",\"111\",\"27\",\"\",\"lamp15\",\"38\",\"1\",\"2\"]}\r\n"
            _ = Darwin.send(clientFD, Array(initReply.utf8), initReply.utf8.count, 0)

            // 2. Push unsolicited props notification (simulating physical wireless puck turn)
            try? await Task.sleep(for: .milliseconds(30))
            let push = "{\"method\":\"props\",\"params\":{\"main_power\":\"on\",\"bright\":88,\"ct\":4500}}\r\n"
            _ = Darwin.send(clientFD, Array(push.utf8), push.utf8.count, 0)

            // 3. Reply immediately to outgoing command (id=2)
            let n = Darwin.recv(clientFD, &buf, buf.count, 0)
            if n > 0 {
                let ok = "{\"id\":2,\"result\":[\"ok\"]}\r\n"
                _ = Darwin.send(clientFD, Array(ok.utf8), ok.utf8.count, 0)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }

        let tempConfig = FileManager.default.temporaryDirectory
            .appendingPathComponent("yeelight-live-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempConfig) }
        let store = ConfigStore(fileURL: tempConfig)
        store.saveDefaultDevice(YeelightDevice(id: "0xlive", ip: "127.0.0.1", port: port, model: "lamp15"))

        let client = YeelightLiveClient(configStore: store)
        let stream = await client.events()
        let initial = try await client.connectAndFetch(forceDiscover: false, timeout: 2.0)
        #expect(initial.front.power == .off)
        #expect(initial.back.brightness == 50)

        // Verify unsolicited props arrives immediately via kqueue AsyncStream
        var pushedState: LightBarState?
        for await event in stream {
            if case .stateUpdated(let s) = event {
                pushedState = s
                break
            }
        }
        #expect(pushedState?.front.power == .on)
        #expect(pushedState?.front.brightness == 88)
        #expect(pushedState?.front.temperature == 4500)

        // Verify outgoing command dispatches immediately (<50ms, no 350ms poll block)
        let clock = ContinuousClock()
        let t0 = clock.now
        try await client.send(YeelightProtocol.setBrightness(zone: .front, brightness: 90), timeout: 2.0)
        let elapsed = t0.duration(to: clock.now)
        #expect(elapsed < .milliseconds(100))

        await client.disconnect()
        await serverTask.value
    }

    @Test("Live hardware push sync via YeelightLiveClient (opt-in via YEELIGHT_LIVE_TEST=1)")
    func liveHardwarePushSync() async throws {
        guard ProcessInfo.processInfo.environment["YEELIGHT_LIVE_TEST"] == "1" else { return }

        let client = YeelightLiveClient()
        let stream = await client.events()
        let original = try await client.connectAndFetch(forceDiscover: false, timeout: 3.0)
        defer { Task { await client.disconnect() } }

        // Ensure backlight is ON so bg_set_bright is accepted by lamp15 firmware
        if original.back.power == .off {
            try await client.send(
                YeelightProtocol.setPower(zone: .back, power: .on, transition: .sudden)[0],
                timeout: 3.0
            )
        }

        // Open a second independent TCP command (simulating CLI / external controller)
        // and verify our persistent kqueue YeelightLiveClient receives the hardware `props` push.
        let targetBright = original.back.brightness == 95 ? 85 : 95
        let t0 = ContinuousClock().now
        _ = try await YeelightClient.execute(
            commands: [YeelightProtocol.setBrightness(zone: .back, brightness: targetBright, transition: .sudden)],
            on: original.device,
            timeout: 3.0,
            fetchAfter: false
        )

        var receivedPush = false
        for await event in stream {
            if case .stateUpdated(let updated) = event, updated.back.brightness == targetBright {
                let pushLatency = t0.duration(to: ContinuousClock().now)
                print("[LIVE HARDWARE PUSH] YeelightLiveClient received bg_bright=\(targetBright) in \(pushLatency)")
                receivedPush = true
                break
            }
        }
        #expect(receivedPush)

        // Restore exact original brightness
        try await client.send(
            YeelightProtocol.setBrightness(zone: .back, brightness: original.back.brightness, transition: .sudden),
            timeout: 3.0
        )

        // Rapid front & back on/off toggle sequence to verify power state never drifts or bounces
        let toggleSequence: [(LightZone, PowerState)] = [
            (.front, .on), (.front, .off), (.front, .on), (.front, .off),
            (.back, .on), (.back, .off), (.back, original.back.power),
            (.front, original.front.power)
        ]
        for (zone, target) in toggleSequence {
            let cmd = YeelightProtocol.setPower(zone: zone, power: target, transition: .sudden)[0]
            try await client.send(cmd, timeout: 3.0)
        }
        let finalState = try await client.refreshStatus(timeout: 3.0)
        #expect(finalState.front.power == original.front.power)
        #expect(finalState.back.power == original.back.power)

        await client.disconnect()
    }

    @Test("PendingCommandQueue coalesces rapid updates and alternates brightness with temperature/RGB")
    func pendingCommandQueueCoalescingAndAlternation() {
        var queue = PendingCommandQueue()
        #expect(queue.isEmpty)
        #expect(queue.popNext() == nil)

        let transition = Transition(durationMs: 120)

        // Rapid overwrites coalesce to the latest values for each property
        queue.frontBrightness = 20
        queue.frontBrightness = 45
        queue.frontBrightness = 80
        queue.frontTemperature = 3000
        queue.frontTemperature = 4500
        #expect(!queue.isEmpty)

        // First pop sends brightness, second alternates to temperature
        let first = queue.popNext(transition: transition)
        #expect(first == YeelightCommand(method: "set_bright", params: [.int(80), .string("smooth"), .int(120)]))

        // Even if another rapid brightness update arrives immediately, temperature still goes next (no starvation)
        queue.frontBrightness = 90
        let second = queue.popNext(transition: transition)
        #expect(second == YeelightCommand(method: "set_ct_abx", params: [.int(4500), .string("smooth"), .int(120)]))

        // Next pop returns the newly queued brightness
        let third = queue.popNext(transition: transition)
        #expect(third == YeelightCommand(method: "set_bright", params: [.int(90), .string("smooth"), .int(120)]))
        #expect(queue.isEmpty)

        // Backlight brightness and RGB also coalesce and alternate without starving either
        let purple = RGBColor(r: 189, g: 147, b: 249)
        let cyan = RGBColor(r: 101, g: 207, b: 255)
        queue.backBrightness = 30
        queue.backBrightness = 65
        queue.backRGB = purple
        queue.backRGB = cyan

        // preferSecondaryNext was set after third pop, so RGB pops first, then brightness
        let fourth = queue.popNext(transition: transition)
        #expect(fourth == YeelightCommand(method: "bg_set_rgb", params: [.int(cyan.packed), .string("smooth"), .int(120)]))

        queue.backRGB = purple
        let fifth = queue.popNext(transition: transition)
        #expect(fifth == YeelightCommand(method: "bg_set_bright", params: [.int(65), .string("smooth"), .int(120)]))

        let sixth = queue.popNext(transition: transition)
        #expect(sixth == YeelightCommand(method: "bg_set_rgb", params: [.int(purple.packed), .string("smooth"), .int(120)]))
        #expect(queue.isEmpty)

        // clear() drops all queued items
        queue.frontBrightness = 50
        queue.backRGB = cyan
        queue.clear()
        #expect(queue.isEmpty)
        #expect(queue.popNext() == nil)
    }

    @Test("YeelightProtocol.apply(notification:to:) updates pushed fields without clobbering untouched state")
    func applyPropsNotification() {
        let device = YeelightDevice(
            id: "0x00000000305a6ef0",
            ip: "192.168.100.17",
            port: 55443,
            model: "lamp15",
            firmware: "38",
            name: "Desk Bar",
            support: ["get_prop", "set_power", "bg_set_power"]
        )
        let initial = LightBarState(
            device: device,
            front: FrontLightState(power: .off, brightness: 40, temperature: 3500),
            back: BackLightState(
                power: .on,
                brightness: 70,
                rgb: 0xA2D399,
                temperature: 4200,
                mode: .rgb,
                stripLength: 2
            ),
            aggregatePower: .on,
            lanControlEnabled: true
        )

        // Partial front-only notification leaves back and metadata untouched
        let afterFront = YeelightProtocol.apply(
            notification: [
                "main_power": "on",
                "bright": "85",
                "ct": "4800"
            ],
            to: initial
        )
        #expect(afterFront.front.power == .on)
        #expect(afterFront.front.brightness == 85)
        #expect(afterFront.front.temperature == 4800)
        #expect(afterFront.back == initial.back)
        #expect(afterFront.device == device)
        #expect(afterFront.aggregatePower == .on)
        #expect(afterFront.lanControlEnabled == true)

        // Partial back-only notification updates bg_power, bg_bright, and bg_rgb (plus derived hex/HSV)
        // without clobbering front state or untouched back metadata
        let expectedRGB = RGBColor(r: 189, g: 147, b: 249) // #bd93f9
        let afterBack = YeelightProtocol.apply(
            notification: [
                "bg_power": "off",
                "bg_bright": "25",
                "bg_rgb": "\(expectedRGB.packed)"
            ],
            to: afterFront
        )
        #expect(afterBack.front == afterFront.front)
        #expect(afterBack.back.power == .off)
        #expect(afterBack.back.brightness == 25)
        #expect(afterBack.back.rgb == expectedRGB.packed)
        #expect(afterBack.back.color == "#bd93f9")
        #expect(afterBack.back.hue == expectedRGB.hsv.hue)
        #expect(afterBack.back.saturation == expectedRGB.hsv.saturation)
        #expect(afterBack.back.temperature == 4200)
        #expect(afterBack.back.mode == .rgb)
        #expect(afterBack.back.stripLength == 2)
        #expect(afterBack.device == device)
        #expect(afterBack.aggregatePower == .on)
    }

    @Test("ConfigStore saves and loads config round-trip using a temporary path in /tmp")
    func configStoreRoundTrip() throws {
        let tempDir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("yeelight-cli-tests-\(UUID().uuidString)", isDirectory: true)
        let configFile = tempDir.appendingPathComponent("config.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ConfigStore(fileURL: configFile)

        // Loading before file exists returns an empty config
        #expect(store.load() == YeelightConfig())

        let device = YeelightDevice(
            id: "0x00000000305a6ef0",
            ip: "192.168.100.17",
            port: 55443,
            model: "lamp15",
            firmware: "38",
            name: "Studio Bar",
            support: ["get_prop", "set_power", "bg_set_power", "set_segment_rgb"]
        )
        let timestamp = Date(timeIntervalSince1970: 1_735_787_045)
        let saved = YeelightConfig(defaultDevice: device, lastDiscoveredAt: timestamp)

        try store.save(saved)
        #expect(FileManager.default.fileExists(atPath: configFile.path))

        let loaded = store.load()
        #expect(loaded == saved)

        // saveDefaultDevice updates defaultDevice and records a discovery timestamp
        let updatedDevice = YeelightDevice(
            id: "0x00000000305a6ef0",
            ip: "192.168.100.25",
            port: 55443,
            model: "lamp15",
            firmware: "39"
        )
        store.saveDefaultDevice(updatedDevice)
        let reloaded = store.load()
        #expect(reloaded.defaultDevice == updatedDevice)
        #expect(reloaded.lastDiscoveredAt != nil)
    }
}
