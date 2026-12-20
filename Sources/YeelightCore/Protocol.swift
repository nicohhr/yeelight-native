import Foundation

/// A single JSON-RPC value supported by the Yeelight LAN protocol.
public enum RPCParam: Sendable, Equatable {
    case string(String)
    case int(Int)

    public var jsonFragment: String {
        switch self {
        case .string(let s):
            let escaped = s
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\r", with: "\\r")
                .replacingOccurrences(of: "\n", with: "\\n")
            return "\"\(escaped)\""
        case .int(let n):
            return "\(n)"
        }
    }
}

/// Wire-level Yeelight LAN JSON-RPC command.
public struct YeelightCommand: Sendable, Equatable {
    public let method: String
    public let params: [RPCParam]

    public init(method: String, params: [RPCParam] = []) {
        self.method = method
        self.params = params
    }

    /// Encode as CRLF-terminated JSON-RPC line.
    public func encodeLine(id: Int) -> String {
        let paramsJSON = params.map(\.jsonFragment).joined(separator: ",")
        return "{\"id\":\(id),\"method\":\"\(method)\",\"params\":[\(paramsJSON)]}\r\n"
    }

    /// Encode without trailing CRLF for dry-run inspection.
    public func jsonRepresentation(id: Int) -> String {
        let paramsJSON = params.map(\.jsonFragment).joined(separator: ",")
        return "{\"id\":\(id),\"method\":\"\(method)\",\"params\":[\(paramsJSON)]}"
    }
}

public enum YeelightProtocol {
    /// Properties queried by `get_prop` to construct full `LightBarState`.
    public static let statusProperties: [String] = [
        "power",
        "main_power",
        "bright",
        "ct",
        "color_mode",
        "bg_power",
        "bg_bright",
        "bg_lmode",
        "bg_rgb",
        "bg_ct",
        "bg_hue",
        "bg_sat",
        "name",
        "model",
        "fw_ver",
        "lan_ctrl",
        "strip_lenth"
    ]

    public static func getStatus() -> YeelightCommand {
        YeelightCommand(method: "get_prop", params: statusProperties.map { .string($0) })
    }

    public static func setPower(zone: LightZone, power: PowerState, transition: Transition = .default) -> [YeelightCommand] {
        switch zone {
        case .front:
            return [YeelightCommand(method: "set_power", params: [
                .string(power.rawValue),
                .string(transition.effectName),
                .int(transition.wireDurationMs)
            ])]
        case .back:
            return [YeelightCommand(method: "bg_set_power", params: [
                .string(power.rawValue),
                .string(transition.effectName),
                .int(transition.wireDurationMs)
            ])]
        case .both:
            return [
                YeelightCommand(method: "set_power", params: [
                    .string(power.rawValue),
                    .string(transition.effectName),
                    .int(transition.wireDurationMs)
                ]),
                YeelightCommand(method: "bg_set_power", params: [
                    .string(power.rawValue),
                    .string(transition.effectName),
                    .int(transition.wireDurationMs)
                ])
            ]
        }
    }

    public static func toggle(zone: LightZone) -> YeelightCommand {
        switch zone {
        case .front: return YeelightCommand(method: "toggle")
        case .back: return YeelightCommand(method: "bg_toggle")
        case .both: return YeelightCommand(method: "dev_toggle")
        }
    }

    public static func setBrightness(zone: LightZone, brightness: Int, transition: Transition = .default) -> YeelightCommand {
        let clamped = max(1, min(100, brightness))
        let method = zone == .back ? "bg_set_bright" : "set_bright"
        return YeelightCommand(method: method, params: [
            .int(clamped),
            .string(transition.effectName),
            .int(transition.wireDurationMs)
        ])
    }

    public static func setTemperature(zone: LightZone, kelvin: Int, transition: Transition = .default) -> YeelightCommand {
        let clamped = max(FrontLightState.minKelvin, min(FrontLightState.maxKelvin, kelvin))
        let method = zone == .back ? "bg_set_ct_abx" : "set_ct_abx"
        return YeelightCommand(method: method, params: [
            .int(clamped),
            .string(transition.effectName),
            .int(transition.wireDurationMs)
        ])
    }

    public static func setBackRGB(_ color: RGBColor, transition: Transition = .default) -> YeelightCommand {
        YeelightCommand(method: "bg_set_rgb", params: [
            .int(color.packed),
            .string(transition.effectName),
            .int(transition.wireDurationMs)
        ])
    }

    public static func setBackHSV(_ hsv: HSVColor, transition: Transition = .default) -> YeelightCommand {
        YeelightCommand(method: "bg_set_hsv", params: [
            .int(hsv.hue),
            .int(hsv.saturation),
            .string(transition.effectName),
            .int(transition.wireDurationMs)
        ])
    }

    public static func setBackColorScene(_ color: RGBColor, brightness: Int) -> YeelightCommand {
        let clamped = max(1, min(100, brightness))
        return YeelightCommand(method: "bg_set_scene", params: [
            .string("color"),
            .int(color.packed),
            .int(clamped)
        ])
    }

    public static func setFrontTemperatureScene(kelvin: Int, brightness: Int) -> YeelightCommand {
        let clampedK = max(FrontLightState.minKelvin, min(FrontLightState.maxKelvin, kelvin))
        let clampedB = max(1, min(100, brightness))
        return YeelightCommand(method: "set_scene", params: [
            .string("ct"),
            .int(clampedK),
            .int(clampedB)
        ])
    }

    public static func setSegments(left: RGBColor, right: RGBColor) -> YeelightCommand {
        YeelightCommand(method: "set_segment_rgb", params: [
            .int(left.packed),
            .int(right.packed)
        ])
    }

    public static func saveDefault(zone: LightZone) -> [YeelightCommand] {
        switch zone {
        case .front: return [YeelightCommand(method: "set_default")]
        case .back: return [YeelightCommand(method: "bg_set_default")]
        case .both: return [YeelightCommand(method: "set_default"), YeelightCommand(method: "bg_set_default")]
        }
    }

    /// Parse a single CRLF JSON line from the Yeelight socket.
    public enum IncomingMessage: Sendable, Equatable {
        case result(id: Int, values: [String])
        case error(id: Int, code: Int, message: String)
        case propsNotification([String: String])
    }

    public static func parseLine(_ line: String) throws -> IncomingMessage {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YeelightError.protocolError("Invalid JSON response from device: \(trimmed)")
        }

        if let method = raw["method"] as? String, method == "props",
           let params = raw["params"] as? [String: Any] {
            var map: [String: String] = [:]
            for (k, v) in params {
                map[k] = stringify(v)
            }
            return .propsNotification(map)
        }

        guard let id = raw["id"] as? Int else {
            throw YeelightError.protocolError("Response missing id: \(trimmed)")
        }

        if let err = raw["error"] as? [String: Any] {
            let code = err["code"] as? Int ?? -1
            let msg = err["message"] as? String ?? "Unknown device error"
            return .error(id: id, code: code, message: msg)
        }

        if let result = raw["result"] as? [Any] {
            return .result(id: id, values: result.map(stringify))
        }

        throw YeelightError.protocolError("Unexpected response shape: \(trimmed)")
    }

    public static func parseStatus(values: [String], baseDevice: YeelightDevice) -> LightBarState {
        var props: [String: String] = [:]
        for (idx, key) in statusProperties.enumerated() where idx < values.count {
            props[key] = values[idx]
        }

        let aggregatePower: PowerState = props["power"] == "on" ? .on : .off
        // Important lamp15 quirk: `power` is aggregate; `main_power` is specifically the front desk light.
        let frontPower: PowerState
        if let mainPower = props["main_power"], !mainPower.isEmpty {
            frontPower = mainPower == "on" ? .on : .off
        } else {
            frontPower = aggregatePower
        }

        let frontBright = Int(props["bright"] ?? "") ?? 50
        let frontCT = Int(props["ct"] ?? "") ?? 4000

        let backPower: PowerState = props["bg_power"] == "on" ? .on : .off
        let backBright = Int(props["bg_bright"] ?? "") ?? 50
        let backRGB = Int(props["bg_rgb"] ?? "") ?? 0xFFFFFF
        let backCT = Int(props["bg_ct"] ?? "") ?? 4000
        let backMode = BacklightColorMode(yeelightMode: Int(props["bg_lmode"] ?? ""))
        let backHue = Int(props["bg_hue"] ?? "")
        let backSat = Int(props["bg_sat"] ?? "")
        let stripLen = Int(props["strip_lenth"] ?? "")

        let device = YeelightDevice(
            id: baseDevice.id,
            ip: baseDevice.ip,
            port: baseDevice.port,
            model: nonEmpty(props["model"]) ?? baseDevice.model,
            firmware: nonEmpty(props["fw_ver"]) ?? baseDevice.firmware,
            name: nonEmpty(props["name"]) ?? baseDevice.name,
            support: baseDevice.support
        )

        return LightBarState(
            device: device,
            front: FrontLightState(power: frontPower, brightness: frontBright, temperature: frontCT),
            back: BackLightState(
                power: backPower,
                brightness: backBright,
                rgb: backRGB,
                hue: backHue,
                saturation: backSat,
                temperature: backCT,
                mode: backMode,
                stripLength: stripLen
            ),
            aggregatePower: aggregatePower,
            lanControlEnabled: props["lan_ctrl"] != "0"
        )
    }

    /// Apply incremental `props` push notification onto an existing state.
    public static func apply(notification: [String: String], to state: LightBarState) -> LightBarState {
        var next = state
        if let p = notification["power"] {
            next.aggregatePower = (p == "on") ? .on : .off
        }
        if let mp = notification["main_power"] {
            next.front.power = (mp == "on") ? .on : .off
        }
        if let b = notification["bright"], let val = Int(b) {
            next.front.brightness = max(1, min(100, val))
        }
        if let ct = notification["ct"], let val = Int(ct) {
            next.front.temperature = max(FrontLightState.minKelvin, min(FrontLightState.maxKelvin, val))
        }
        if let bp = notification["bg_power"] {
            next.back.power = (bp == "on") ? .on : .off
        }
        if let bb = notification["bg_bright"], let val = Int(bb) {
            next.back.brightness = max(1, min(100, val))
        }
        if let brgb = notification["bg_rgb"], let val = Int(brgb) {
            let color = RGBColor(packed: val)
            next.back.rgb = color.packed
            next.back.color = color.hexString
            let hsv = color.hsv
            next.back.hue = hsv.hue
            next.back.saturation = hsv.saturation
        }
        if let bhue = notification["bg_hue"], let val = Int(bhue) {
            next.back.hue = ((val % 360) + 360) % 360
        }
        if let bsat = notification["bg_sat"], let val = Int(bsat) {
            next.back.saturation = max(0, min(100, val))
        }
        if let bct = notification["bg_ct"], let val = Int(bct) {
            next.back.temperature = max(BackLightState.minKelvin, min(BackLightState.maxKelvin, val))
        }
        if let blm = notification["bg_lmode"], let val = Int(blm) {
            next.back.mode = BacklightColorMode(yeelightMode: val)
        }
        return next
    }

    private static func stringify(_ value: Any) -> String {
        switch value {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return "\(value)"
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let v = value, !v.isEmpty else { return nil }
        return v
    }
}
