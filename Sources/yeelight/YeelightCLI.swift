import Foundation
import YeelightCore

private let cliVersion = "0.1.0"

// MARK: - Structured JSON Output Envelopes (Agent-Friendly)

private struct StatusEnvelope: Codable {
    let ok: Bool
    let device: YeelightDevice
    let front: FrontLightState
    let back: BackLightState
    let aggregate_power: PowerState
    let lan_control_enabled: Bool

    init(state: LightBarState) {
        self.ok = true
        self.device = state.device
        self.front = state.front
        self.back = state.back
        self.aggregate_power = state.aggregatePower
        self.lan_control_enabled = state.lanControlEnabled
    }
}

private struct DiscoverEnvelope: Codable {
    let ok: Bool
    let count: Int
    let saved_default: String?
    let devices: [YeelightDevice]
}

private struct DryRunEnvelope: Codable {
    let ok: Bool
    let dry_run: Bool
    let target: String
    let commands: [String]
}

private struct PresetsEnvelope: Codable {
    let ok: Bool
    let presets: [LightPreset]
}

private struct SimpleOKEnvelope: Codable {
    let ok: Bool
    let message: String
    let device: YeelightDevice?
}

private struct ErrorEnvelope: Codable {
    struct Detail: Codable {
        let code: String
        let message: String
    }
    let ok: Bool
    let error: Detail
}

// MARK: - Global Options

private struct GlobalOptions {
    var json: Bool = false
    var ip: String? = nil
    var transitionMs: Int = 300
    var timeoutSeconds: Double = 3.0
    var dryRun: Bool = false
    var showHelp: Bool = false
    var showVersion: Bool = false
}

// MARK: - Entry Point

@main
struct YeelightCLI {
    static func main() async {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        let (globals, positional) = extractGlobalOptions(from: rawArgs)

        if globals.showVersion {
            if globals.json {
                printJSON(["ok": true, "version": cliVersion])
            } else {
                print("yeelight \(cliVersion)")
            }
            return
        }

        if globals.showHelp || positional.isEmpty || positional[0] == "help" {
            let topic = (positional.first == "help" && positional.count > 1) ? positional[1] : nil
            printUsage(topic: topic)
            return
        }

        do {
            try await runCommand(positional: positional, globals: globals)
        } catch let err as YeelightError {
            emitError(code: err.errorCode, message: err.localizedDescription, json: globals.json)
            exit(err.exitCode)
        } catch {
            emitError(code: "unexpected_error", message: error.localizedDescription, json: globals.json)
            exit(1)
        }
    }

    // MARK: - Command Dispatch

    private static func runCommand(positional: [String], globals: GlobalOptions) async throws {
        let cmd = positional[0].lowercased()
        let rest = Array(positional.dropFirst())
        let configStore = ConfigStore()
        let transition = Transition(durationMs: globals.transitionMs)

        switch cmd {
        case "discover", "scan":
            let noSave = rest.contains("--no-save")
            let cachedIP = configStore.load().defaultDevice?.ip
            let devices = await YeelightDiscovery.discover(
                timeout: globals.timeoutSeconds,
                knownIPs: cachedIP.map { [$0] } ?? [],
                fallbackPortScan: true
            )
            var savedAddress: String?
            if !noSave, let preferred = YeelightDiscovery.selectPreferred(from: devices) {
                configStore.saveDefaultDevice(preferred)
                savedAddress = preferred.address
            }
            if globals.json {
                encodeAndPrint(DiscoverEnvelope(ok: true, count: devices.count, saved_default: savedAddress, devices: devices))
            } else if devices.isEmpty {
                print("No Yeelight devices found on the local network.")
            } else {
                for dev in devices {
                    let marker = (dev.address == savedAddress) ? " [default]" : ""
                    print("\(dev.displayName)\(marker)")
                    print("  address:  \(dev.address)")
                    if !dev.model.isEmpty { print("  model:    \(dev.model) (fw \(dev.firmware))") }
                    if !dev.id.isEmpty { print("  id:       \(dev.id)") }
                }
            }

        case "status", "get", "info":
            let device = try await resolveWithFallback(globals: globals, configStore: configStore)
            if globals.dryRun {
                emitDryRun(device: device, commands: [YeelightProtocol.getStatus()], json: globals.json)
                return
            }
            let state = try await executeWithAutoRediscover(globals: globals, configStore: configStore, initialDevice: device) { dev in
                try await YeelightClient.fetchStatus(device: dev, timeout: globals.timeoutSeconds)
            }
            configStore.saveDefaultDevice(state.device)
            emitState(state, json: globals.json)

        case "on":
            let patch = LightBarPatch(
                front: ZonePatch(power: .on),
                back: ZonePatch(power: .on),
                transition: transition
            )
            try await applyPatch(patch, globals: globals, configStore: configStore)

        case "off":
            let patch = LightBarPatch(
                front: ZonePatch(power: .off),
                back: ZonePatch(power: .off),
                transition: transition
            )
            try await applyPatch(patch, globals: globals, configStore: configStore)

        case "toggle":
            let commands = [YeelightProtocol.toggle(zone: .both)]
            try await executeCommands(commands, globals: globals, configStore: configStore)

        case "front", "desk":
            try await handleZoneCommand(zone: .front, args: rest, globals: globals, configStore: configStore)

        case "back", "ambient", "rear", "bg":
            try await handleZoneCommand(zone: .back, args: rest, globals: globals, configStore: configStore)

        case "set":
            let patch = try parseDeclarativeSet(args: rest, transition: transition)
            guard !patch.isEmpty else {
                throw YeelightError.invalidArgument("No changes specified. Example: yeelight set --front on --front-brightness 80 --front-temp 4000 --back on --back-color \"#bd93f9\"")
            }
            try await applyPatch(patch, globals: globals, configStore: configStore)

        case "preset", "presets":
            if rest.isEmpty || rest[0].lowercased() == "list" {
                if globals.json {
                    encodeAndPrint(PresetsEnvelope(ok: true, presets: LightPreset.builtIn))
                } else {
                    for preset in LightPreset.builtIn {
                        var summary: [String] = []
                        if preset.frontPower == .on {
                            summary.append("front \(preset.frontBrightness ?? 50)% \(preset.frontTemperature ?? 4000)K")
                        } else {
                            summary.append("front off")
                        }
                        if preset.backPower == .on {
                            summary.append("back \(preset.backBrightness ?? 50)% \(preset.backColor ?? "")")
                        } else {
                            summary.append("back off")
                        }
                        print("\(preset.name.padding(toLength: 10, withPad: " ", startingAt: 0)) \(summary.joined(separator: " | "))  - \(preset.description)")
                    }
                }
                return
            }
            guard let preset = LightPreset.find(rest[0]) else {
                let names = LightPreset.builtIn.map(\.name).joined(separator: ", ")
                throw YeelightError.invalidArgument("Unknown preset '\(rest[0])'. Available presets: \(names)")
            }
            let patch = LightBarPatch.fromPreset(preset, transition: transition)
            try await applyPatch(patch, globals: globals, configStore: configStore)

        case "save":
            let zone: LightZone
            if let raw = rest.first?.lowercased() {
                switch raw {
                case "front", "desk": zone = .front
                case "back", "ambient", "rear", "bg": zone = .back
                case "both", "all": zone = .both
                default: throw YeelightError.invalidArgument("Invalid zone '\(raw)'. Expected front, back, or both.")
                }
            } else {
                zone = .both
            }
            let cmds = YeelightProtocol.saveDefault(zone: zone)
            try await executeCommands(cmds, globals: globals, configStore: configStore)

        case "schema":
            printAgentSchema()

        default:
            throw YeelightError.invalidArgument("Unknown command '\(cmd)'. Run 'yeelight --help' to see available commands.")
        }
    }

    private static func handleZoneCommand(
        zone: LightZone,
        args: [String],
        globals: GlobalOptions,
        configStore: ConfigStore
    ) async throws {
        guard let action = args.first?.lowercased() else {
            throw YeelightError.invalidArgument("Missing action for '\(zone.rawValue)'. Use: on, off, toggle, brightness, \(zone == .front ? "temp" : "color, hsv, temp, segments"), or set.")
        }
        let rest = Array(args.dropFirst())
        let transition = Transition(durationMs: globals.transitionMs)

        switch action {
        case "on":
            var zp = try parseZoneFlags(zone: zone, args: rest)
            zp.power = .on
            let patch = zone == .front
                ? LightBarPatch(front: zp, transition: transition)
                : LightBarPatch(back: zp, transition: transition)
            try await applyPatch(patch, globals: globals, configStore: configStore)

        case "off":
            let zp = ZonePatch(power: .off)
            let patch = zone == .front
                ? LightBarPatch(front: zp, transition: transition)
                : LightBarPatch(back: zp, transition: transition)
            try await applyPatch(patch, globals: globals, configStore: configStore)

        case "toggle":
            let cmd = YeelightProtocol.toggle(zone: zone)
            try await executeCommands([cmd], globals: globals, configStore: configStore)

        case "brightness", "bright", "lum", "luminosity":
            guard let raw = rest.first else {
                throw YeelightError.invalidArgument("Missing brightness value (1–100, or relative +N / -N).")
            }
            var zp = try parseZoneFlags(zone: zone, args: Array(rest.dropFirst()))
            try applyBrightnessValue(raw, to: &zp)
            let patch = zone == .front
                ? LightBarPatch(front: zp, transition: transition)
                : LightBarPatch(back: zp, transition: transition)
            try await applyPatch(patch, globals: globals, configStore: configStore)

        case "temp", "temperature", "ct", "kelvin", "warmth":
            guard let raw = rest.first else {
                throw YeelightError.invalidArgument("Missing temperature value (2700–6500, warm|neutral|cool, or relative +N / -N).")
            }
            var zp = try parseZoneFlags(zone: zone, args: Array(rest.dropFirst()))
            try applyTemperatureValue(raw, to: &zp)
            let patch = zone == .front
                ? LightBarPatch(front: zp, transition: transition)
                : LightBarPatch(back: zp, transition: transition)
            try await applyPatch(patch, globals: globals, configStore: configStore)

        case "color", "rgb":
            guard zone == .back else {
                throw YeelightError.invalidArgument("Front desk light does not support RGB colors; use 'yeelight front temp <2700-6500>' instead.")
            }
            guard let raw = rest.first else {
                throw YeelightError.invalidArgument("Missing color value (#rrggbb or color name like 'purple', 'amber', 'cyan').")
            }
            guard let rgb = RGBColor(hexOrName: raw) else {
                throw YeelightError.invalidArgument("Invalid color '\(raw)'. Use #rrggbb or a named color (\(RGBColor.namedColors.keys.sorted().joined(separator: ", "))).")
            }
            var zp = try parseZoneFlags(zone: .back, args: Array(rest.dropFirst()))
            zp.color = rgb
            let patch = LightBarPatch(back: zp, transition: transition)
            try await applyPatch(patch, globals: globals, configStore: configStore)

        case "hsv":
            guard zone == .back else {
                throw YeelightError.invalidArgument("Front desk light does not support HSV colors.")
            }
            guard rest.count >= 2, let h = Int(rest[0]), let s = Int(rest[1]) else {
                throw YeelightError.invalidArgument("Usage: yeelight back hsv <hue 0-359> <sat 0-100> [--brightness 1-100]")
            }
            guard (0...359).contains(h), (0...100).contains(s) else {
                throw YeelightError.invalidArgument("Hue must be 0–359 and saturation must be 0–100.")
            }
            var zp = try parseZoneFlags(zone: .back, args: Array(rest.dropFirst(2)))
            zp.hsv = HSVColor(hue: h, saturation: s)
            let patch = LightBarPatch(back: zp, transition: transition)
            try await applyPatch(patch, globals: globals, configStore: configStore)

        case "segments", "sectors":
            guard zone == .back else {
                throw YeelightError.invalidArgument("Segments are only supported on the rear RGB backlight.")
            }
            guard rest.count >= 2,
                  let left = RGBColor(hexOrName: rest[0]),
                  let right = RGBColor(hexOrName: rest[1]) else {
                throw YeelightError.invalidArgument("Usage: yeelight back segments <left-color> <right-color> [--brightness 1-100]")
            }
            var zp = try parseZoneFlags(zone: .back, args: Array(rest.dropFirst(2)))
            zp.segments = (left, right)
            let patch = LightBarPatch(back: zp, transition: transition)
            try await applyPatch(patch, globals: globals, configStore: configStore)

        case "set":
            let zp = try parseZoneFlags(zone: zone, args: rest)
            guard !zp.isEmpty else {
                throw YeelightError.invalidArgument("No properties specified for '\(zone.rawValue) set'.")
            }
            let patch = zone == .front
                ? LightBarPatch(front: zp, transition: transition)
                : LightBarPatch(back: zp, transition: transition)
            try await applyPatch(patch, globals: globals, configStore: configStore)

        default:
            throw YeelightError.invalidArgument("Unknown \(zone.rawValue) action '\(action)'.")
        }
    }

    // MARK: - Execution Helpers

    private static func applyPatch(
        _ patch: LightBarPatch,
        globals: GlobalOptions,
        configStore: ConfigStore
    ) async throws {
        let device = try await resolveWithFallback(globals: globals, configStore: configStore)
        if globals.dryRun {
            let cmds = try patch.buildCommands(currentState: nil)
            emitDryRun(device: device, commands: cmds, json: globals.json)
            return
        }

        let state = try await executeWithAutoRediscover(globals: globals, configStore: configStore, initialDevice: device) { dev in
            try await YeelightClient.withSession(device: dev, timeout: globals.timeoutSeconds) { session in
                let current: LightBarState? = patch.needsCurrentState
                    ? try await session.fetchStatus(timeout: globals.timeoutSeconds)
                    : nil
                let commands = try patch.buildCommands(currentState: current)
                return try await session.sendAllAndFetchStatus(commands, timeout: globals.timeoutSeconds)
            }
        }
        configStore.saveDefaultDevice(state.device)
        emitState(state, json: globals.json)
    }

    private static func executeCommands(
        _ commands: [YeelightCommand],
        globals: GlobalOptions,
        configStore: ConfigStore
    ) async throws {
        let device = try await resolveWithFallback(globals: globals, configStore: configStore)
        if globals.dryRun {
            emitDryRun(device: device, commands: commands, json: globals.json)
            return
        }

        let state = try await executeWithAutoRediscover(globals: globals, configStore: configStore, initialDevice: device) { dev in
            guard let updated = try await YeelightClient.execute(
                commands: commands,
                on: dev,
                timeout: globals.timeoutSeconds,
                fetchAfter: true
            ) else {
                throw YeelightError.protocolError("Failed to read state after command execution.")
            }
            return updated
        }
        configStore.saveDefaultDevice(state.device)
        emitState(state, json: globals.json)
    }

    private static func resolveWithFallback(globals: GlobalOptions, configStore: ConfigStore) async throws -> YeelightDevice {
        if globals.dryRun && globals.ip == nil && configStore.load().defaultDevice == nil {
            return YeelightDevice(ip: "dry-run", port: YeelightDevice.defaultPort, model: "lamp15")
        }
        return try await YeelightDiscovery.resolveDevice(
            explicitAddress: globals.ip,
            configStore: configStore,
            timeout: globals.timeoutSeconds,
            verifyCache: false
        )
    }

    /// Runs a network operation against `initialDevice`. If it came from cache (not explicit `--ip`) and fails
    /// due to a stale IP (DHCP change), transparently re-runs auto-discovery once and retries.
    private static func executeWithAutoRediscover<T: Sendable>(
        globals: GlobalOptions,
        configStore: ConfigStore,
        initialDevice: YeelightDevice,
        operation: @Sendable (YeelightDevice) async throws -> T
    ) async throws -> T {
        do {
            return try await operation(initialDevice)
        } catch let err as YeelightError {
            let canRediscover = (globals.ip == nil) &&
                (ProcessInfo.processInfo.environment["YEELIGHT_IP"] == nil) &&
                (ProcessInfo.processInfo.environment["LIGHTBAR_IP"] == nil)
            switch err {
            case .connectionFailed where canRediscover, .timeout where canRediscover:
                let found = await YeelightDiscovery.discover(
                    timeout: globals.timeoutSeconds,
                    knownIPs: [initialDevice.ip],
                    fallbackPortScan: true
                )
                if let refreshed = YeelightDiscovery.selectPreferred(from: found, preferredID: initialDevice.id),
                   refreshed.address != initialDevice.address {
                    configStore.saveDefaultDevice(refreshed)
                    return try await operation(refreshed)
                }
                throw err
            default:
                throw err
            }
        }
    }

    // MARK: - Argument Parsing

    private static func extractGlobalOptions(from args: [String]) -> (GlobalOptions, [String]) {
        var opts = GlobalOptions()
        var remaining: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--json":
                opts.json = true
            case "--dry-run":
                opts.dryRun = true
            case "-h", "--help":
                opts.showHelp = true
            case "--version", "-V":
                opts.showVersion = true
            case "--ip":
                if i + 1 < args.count {
                    opts.ip = args[i + 1]
                    i += 1
                }
            case "--transition":
                if i + 1 < args.count, let ms = parseDurationMs(args[i + 1]) {
                    opts.transitionMs = ms
                    i += 1
                }
            case "--timeout":
                if i + 1 < args.count, let sec = Double(args[i + 1]), sec > 0 {
                    opts.timeoutSeconds = sec
                    i += 1
                }
            default:
                if arg.hasPrefix("--ip=") {
                    opts.ip = String(arg.dropFirst("--ip=".count))
                } else if arg.hasPrefix("--transition="), let ms = parseDurationMs(String(arg.dropFirst("--transition=".count))) {
                    opts.transitionMs = ms
                } else if arg.hasPrefix("--timeout="), let sec = Double(arg.dropFirst("--timeout=".count)), sec > 0 {
                    opts.timeoutSeconds = sec
                } else {
                    remaining.append(arg)
                }
            }
            i += 1
        }
        return (opts, remaining)
    }

    private static func parseDurationMs(_ raw: String) -> Int? {
        let lower = raw.lowercased()
        if lower.hasSuffix("ms"), let n = Int(lower.dropLast(2)) { return max(0, n) }
        if lower.hasSuffix("s"), let s = Double(lower.dropLast(1)) { return max(0, Int((s * 1000).rounded())) }
        if let n = Int(lower) { return max(0, n) }
        return nil
    }

    private static func parseZoneFlags(zone: LightZone, args: [String]) throws -> ZonePatch {
        var patch = ZonePatch()
        var i = 0
        while i < args.count {
            let token = args[i]
            let (flag, inlineVal) = splitFlag(token)
            func nextValue() throws -> String {
                if let inlineVal { return inlineVal }
                guard i + 1 < args.count else {
                    throw YeelightError.invalidArgument("Missing value for flag '\(flag)'.")
                }
                i += 1
                return args[i]
            }

            switch flag {
            case "--power":
                patch.power = try parsePower(try nextValue())
            case "--on":
                patch.power = .on
            case "--off":
                patch.power = .off
            case "--brightness", "--bright", "-b":
                try applyBrightnessValue(try nextValue(), to: &patch)
            case "--temp", "--temperature", "--ct", "--warmth", "-t":
                try applyTemperatureValue(try nextValue(), to: &patch)
            case "--color", "--rgb", "-c":
                guard zone == .back else {
                    throw YeelightError.invalidArgument("Front desk light does not support --color.")
                }
                let raw = try nextValue()
                guard let rgb = RGBColor(hexOrName: raw) else {
                    throw YeelightError.invalidArgument("Invalid color '\(raw)'.")
                }
                patch.color = rgb
            case "--hsv":
                guard zone == .back else {
                    throw YeelightError.invalidArgument("Front desk light does not support --hsv.")
                }
                patch.hsv = try parseHSVPair(try nextValue())
            default:
                throw YeelightError.invalidArgument("Unknown option '\(token)'.")
            }
            i += 1
        }
        return patch
    }

    private static func parseDeclarativeSet(args: [String], transition: Transition) throws -> LightBarPatch {
        var front = ZonePatch()
        var back = ZonePatch()
        var i = 0
        while i < args.count {
            let token = args[i]
            let (flag, inlineVal) = splitFlag(token)
            func nextValue() throws -> String {
                if let inlineVal { return inlineVal }
                guard i + 1 < args.count else {
                    throw YeelightError.invalidArgument("Missing value for flag '\(flag)'.")
                }
                i += 1
                return args[i]
            }

            switch flag {
            case "--front", "--front-power", "--desk":
                front.power = try parsePower(try nextValue())
            case "--front-brightness", "--front-bright", "--desk-brightness":
                try applyBrightnessValue(try nextValue(), to: &front)
            case "--front-temp", "--front-temperature", "--front-ct", "--desk-temp":
                try applyTemperatureValue(try nextValue(), to: &front)
            case "--back", "--back-power", "--ambient":
                back.power = try parsePower(try nextValue())
            case "--back-brightness", "--back-bright", "--ambient-brightness":
                try applyBrightnessValue(try nextValue(), to: &back)
            case "--back-color", "--back-rgb", "--ambient-color":
                let raw = try nextValue()
                guard let rgb = RGBColor(hexOrName: raw) else {
                    throw YeelightError.invalidArgument("Invalid color '\(raw)'.")
                }
                back.color = rgb
            case "--back-hsv", "--ambient-hsv":
                back.hsv = try parseHSVPair(try nextValue())
            case "--back-temp", "--back-ct":
                try applyTemperatureValue(try nextValue(), to: &back)
            case "--back-segments":
                let raw = try nextValue()
                let parts = raw.split(separator: ",").map(String.init)
                guard parts.count == 2,
                      let left = RGBColor(hexOrName: parts[0]),
                      let right = RGBColor(hexOrName: parts[1]) else {
                    throw YeelightError.invalidArgument("Invalid --back-segments '\(raw)'. Expected '<left>,<right>' (e.g. '#ff0000,#0000ff').")
                }
                back.segments = (left, right)
            default:
                throw YeelightError.invalidArgument("Unknown option '\(token)' for 'set'.")
            }
            i += 1
        }
        return LightBarPatch(front: front, back: back, transition: transition)
    }

    private static func splitFlag(_ token: String) -> (String, String?) {
        if let eq = token.firstIndex(of: "=") {
            return (String(token[..<eq]), String(token[token.index(after: eq)...]))
        }
        return (token, nil)
    }

    private static func parsePower(_ raw: String) throws -> PowerState {
        switch raw.lowercased() {
        case "on", "true", "1": return .on
        case "off", "false", "0": return .off
        default: throw YeelightError.invalidArgument("Invalid power value '\(raw)'. Expected 'on' or 'off'.")
        }
    }

    private static func applyBrightnessValue(_ raw: String, to patch: inout ZonePatch) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "%", with: "")
        if trimmed.hasPrefix("+") || trimmed.hasPrefix("-") {
            guard let delta = Int(trimmed), delta != 0, (-99...99).contains(delta) else {
                throw YeelightError.invalidArgument("Invalid relative brightness '\(raw)'. Expected +N or -N (e.g. +10, -15).")
            }
            patch.brightnessDelta = delta
        } else {
            guard let value = Int(trimmed), (1...100).contains(value) else {
                throw YeelightError.invalidArgument("Invalid brightness '\(raw)'. Expected integer 1–100 or relative +N / -N.")
            }
            patch.brightness = value
        }
    }

    private static func applyTemperatureValue(_ raw: String, to patch: inout ZonePatch) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("+") || trimmed.hasPrefix("-") {
            let cleaned = trimmed.lowercased().hasSuffix("k") ? String(trimmed.dropLast()) : trimmed
            guard let delta = Int(cleaned), delta != 0, (-3800...3800).contains(delta) else {
                throw YeelightError.invalidArgument("Invalid relative temperature '\(raw)'. Expected +N or -N kelvin (e.g. +500, -300).")
            }
            patch.temperatureDelta = delta
        } else if let kelvin = FrontLightState.parseTemperature(trimmed) {
            patch.temperature = kelvin
        } else {
            throw YeelightError.invalidArgument("Invalid temperature '\(raw)'. Expected 2700–6500 K or warm|cozy|neutral|crisp|cool.")
        }
    }

    private static func parseHSVPair(_ raw: String) throws -> HSVColor {
        let parts = raw.split(separator: ",").map(String.init)
        guard parts.count == 2, let h = Int(parts[0]), let s = Int(parts[1]),
              (0...359).contains(h), (0...100).contains(s) else {
            throw YeelightError.invalidArgument("Invalid HSV '\(raw)'. Expected '<hue 0-359>,<sat 0-100>' (e.g. '210,80').")
        }
        return HSVColor(hue: h, saturation: s)
    }

    // MARK: - Output Formatting

    private static func emitState(_ state: LightBarState, json: Bool) {
        if json {
            encodeAndPrint(StatusEnvelope(state: state))
            return
        }
        let dev = state.device
        print("\(dev.displayName) (\(dev.address))")
        let frontStatus = state.front.power == .on
            ? "ON   \(state.front.brightness)%  \(state.front.temperature) K"
            : "OFF  (\(state.front.brightness)%, \(state.front.temperature) K)"
        let backStatus = state.back.power == .on
            ? "ON   \(state.back.brightness)%  \(state.back.color)"
            : "OFF  (\(state.back.brightness)%, \(state.back.color))"
        print("  Front (desk):    \(frontStatus)")
        print("  Back (ambient):  \(backStatus)")
    }

    private static func emitDryRun(device: YeelightDevice, commands: [YeelightCommand], json: Bool) {
        let rendered = commands.enumerated().map { idx, cmd in cmd.jsonRepresentation(id: idx + 1) }
        if json {
            encodeAndPrint(DryRunEnvelope(ok: true, dry_run: true, target: device.address, commands: rendered))
        } else {
            print("Dry run -> \(device.address):")
            for line in rendered {
                print("  \(line)")
            }
        }
    }

    private static func emitError(code: String, message: String, json: Bool) {
        if json {
            encodeAndPrint(ErrorEnvelope(ok: false, error: .init(code: code, message: message)))
        } else {
            FileHandle.standardError.write(Data("error [\(code)]: \(message)\n".utf8))
        }
    }

    private static func encodeAndPrint<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }

    private static func printJSON(_ object: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }

    private static func printAgentSchema() {
        let schema: [String: Any] = [
            "ok": true,
            "cli": "yeelight",
            "version": cliVersion,
            "zones": [
                "front": [
                    "aliases": ["desk"],
                    "brightness": ["min": 1, "max": 100, "relative": true],
                    "temperature_kelvin": ["min": 2700, "max": 6500, "presets": ["warm": 2700, "cozy": 3200, "neutral": 4000, "crisp": 5000, "cool": 6500], "relative": true],
                    "rgb_supported": false
                ],
                "back": [
                    "aliases": ["ambient", "rear", "bg"],
                    "brightness": ["min": 1, "max": 100, "relative": true],
                    "color": ["hex": "#rrggbb", "named": RGBColor.namedColors.keys.sorted()],
                    "hsv": ["hue": [0, 359], "saturation": [0, 100]],
                    "segments": 2
                ]
            ],
            "presets": LightPreset.builtIn.map { ["name": $0.name, "description": $0.description] },
            "global_flags": ["--json", "--ip <ip[:port]>", "--transition <ms>", "--timeout <sec>", "--dry-run"],
            "exit_codes": ["0": "ok", "1": "network_or_device_error", "2": "invalid_arguments", "3": "device_not_found"]
        ]
        printJSON(schema)
    }

    private static func printUsage(topic: String?) {
        print("""
        yeelight \(cliVersion) - Control Yeelight Screen Light Bar Pro (front desk + rear RGB ambient)

        USAGE:
          yeelight <command> [options]

        COMMANDS:
          discover [--no-save]          Auto-discover light bars on LAN and cache the default
          status                        Show live front & back light state
          on | off | toggle             Control both front and back lights together

          front <action>                Control front desk light (alias: desk)
            front on [--brightness N] [--temp K|warm|neutral|cool]
            front off
            front toggle
            front brightness <1-100 | +N | -N>
            front temp <2700-6500 | warm|cozy|neutral|crisp|cool | +N | -N>
            front set [--power on|off] [--brightness N] [--temp K]

          back <action>                 Control rear RGB ambient light (aliases: ambient, rear, bg)
            back on [--brightness N] [--color #rrggbb|name]
            back off
            back toggle
            back brightness <1-100 | +N | -N>
            back color <#rrggbb | name> [--on] [--brightness N]
            back hsv <hue 0-359> <sat 0-100> [--on] [--brightness N]
            back temp <2700-6500 | warm|neutral|cool> [--on] [--brightness N]
            back segments <left-color> <right-color> [--brightness N]
            back set [--power on|off] [--brightness N] [--color C] [--hsv H,S]

          set [flags...]                Declarative one-shot update for both zones
            --front on|off  --front-brightness 1-100|+N|-N  --front-temp 2700-6500|warm|neutral|cool
            --back on|off   --back-brightness 1-100|+N|-N   --back-color #rrggbb|name  --back-hsv H,S

          preset [list | <name>]        Apply a built-in mood preset (focus, work, warm, relax, ambient, movie, night, off)
          save [front|back|both]        Save current light state as hardware power-on default
          schema                        Print machine-readable capability schema as JSON

        GLOBAL FLAGS (accepted anywhere):
          --json                        Machine-readable JSON output (including errors)
          --ip <ip[:port]>              Override target IP (also reads YEELIGHT_IP / LIGHTBAR_IP)
          --transition <ms|s>           Transition duration (default: 300ms; 0 = instant)
          --timeout <seconds>           Network/discovery timeout (default: 3.0)
          --dry-run                     Print JSON-RPC wire commands without sending them
          -h, --help                    Show help
          --version                     Show version

        EXAMPLES:
          yeelight discover --json
          yeelight status --json
          yeelight front on --brightness 80 --temp 4000 --json
          yeelight back on --color "#bd93f9" --brightness 50 --json
          yeelight set --front on --front-temp warm --front-brightness 60 --back on --back-color amber --back-brightness 40 --json
          yeelight preset focus --json
        """)
    }
}
