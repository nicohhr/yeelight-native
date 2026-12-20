import Foundation

public enum LightZone: String, Codable, Sendable, CaseIterable {
    case front
    case back
    case both
}

public enum PowerState: String, Codable, Sendable {
    case on
    case off

    public var isOn: Bool { self == .on }
    public var toggled: PowerState { self == .on ? .off : .on }
}

public enum BacklightColorMode: String, Codable, Sendable {
    case rgb
    case temperature
    case hsv
    case unknown

    public init(yeelightMode: Int?) {
        switch yeelightMode {
        case 1: self = .rgb
        case 2: self = .temperature
        case 3: self = .hsv
        default: self = .unknown
        }
    }
}

public struct Transition: Codable, Sendable, Equatable {
    public let durationMs: Int

    public static let sudden = Transition(durationMs: 0)
    public static let `default` = Transition(durationMs: 300)

    public init(durationMs: Int) {
        if durationMs <= 0 {
            self.durationMs = 0
        } else {
            self.durationMs = max(30, durationMs)
        }
    }

    public var effectName: String {
        durationMs == 0 ? "sudden" : "smooth"
    }

    public var wireDurationMs: Int {
        durationMs == 0 ? 0 : max(30, durationMs)
    }
}

public struct RGBColor: Codable, Sendable, Equatable, CustomStringConvertible {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(packed: Int) {
        let clamped = max(0, min(0xFFFFFF, packed))
        self.r = UInt8((clamped >> 16) & 0xFF)
        self.g = UInt8((clamped >> 8) & 0xFF)
        self.b = UInt8(clamped & 0xFF)
    }

    public init?(hexOrName input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let named = Self.namedColors[trimmed] {
            self = named
            return
        }
        let cleaned = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        let expanded: String
        if cleaned.count == 3 {
            expanded = cleaned.map { "\($0)\($0)" }.joined()
        } else if cleaned.count == 6 {
            expanded = cleaned
        } else {
            return nil
        }
        guard let value = Int(expanded, radix: 16), value >= 0, value <= 0xFFFFFF else {
            return nil
        }
        self.init(packed: value)
    }

    public var packed: Int {
        (Int(r) << 16) | (Int(g) << 8) | Int(b)
    }

    public var hexString: String {
        String(format: "#%02x%02x%02x", r, g, b)
    }

    public var description: String { hexString }

    public var hsv: HSVColor {
        let rf = Double(r) / 255.0
        let gf = Double(g) / 255.0
        let bf = Double(b) / 255.0
        let maxC = max(rf, gf, bf)
        let minC = min(rf, gf, bf)
        let delta = maxC - minC

        var hue = 0.0
        if delta > 0 {
            if maxC == rf {
                hue = 60.0 * (((gf - bf) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == gf {
                hue = 60.0 * (((bf - rf) / delta) + 2.0)
            } else {
                hue = 60.0 * (((rf - gf) / delta) + 4.0)
            }
            if hue < 0 { hue += 360.0 }
        }
        let sat = maxC == 0 ? 0.0 : (delta / maxC) * 100.0
        return HSVColor(
            hue: max(0, min(359, Int(hue.rounded()) % 360)),
            saturation: max(0, min(100, Int(sat.rounded())))
        )
    }

    public static let namedColors: [String: RGBColor] = [
        "red": RGBColor(r: 255, g: 59, b: 48),
        "coral": RGBColor(r: 255, g: 107, b: 138),
        "orange": RGBColor(r: 255, g: 149, b: 0),
        "amber": RGBColor(r: 255, g: 184, b: 108),
        "warm": RGBColor(r: 255, g: 196, b: 130),
        "yellow": RGBColor(r: 255, g: 214, b: 10),
        "green": RGBColor(r: 52, g: 199, b: 89),
        "mint": RGBColor(r: 140, g: 230, b: 176),
        "sage": RGBColor(r: 162, g: 211, b: 153),
        "teal": RGBColor(r: 48, g: 176, b: 199),
        "cyan": RGBColor(r: 101, g: 207, b: 255),
        "sky": RGBColor(r: 101, g: 207, b: 255),
        "blue": RGBColor(r: 10, g: 132, b: 255),
        "indigo": RGBColor(r: 94, g: 92, b: 230),
        "purple": RGBColor(r: 189, g: 147, b: 249),
        "lavender": RGBColor(r: 189, g: 147, b: 249),
        "pink": RGBColor(r: 255, g: 133, b: 179),
        "rose": RGBColor(r: 255, g: 107, b: 138),
        "magenta": RGBColor(r: 255, g: 45, b: 85),
        "white": RGBColor(r: 255, g: 255, b: 255)
    ]
}

public struct HSVColor: Codable, Sendable, Equatable {
    public let hue: Int        // 0..359
    public let saturation: Int // 0..100

    public init(hue: Int, saturation: Int) {
        self.hue = ((hue % 360) + 360) % 360
        self.saturation = max(0, min(100, saturation))
    }

    public var rgb: RGBColor {
        let h = Double(hue)
        let s = Double(saturation) / 100.0
        let v = 1.0
        let c = v * s
        let x = c * (1.0 - abs((h / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = v - c
        let (r1, g1, b1): (Double, Double, Double)
        switch h {
        case 0..<60: (r1, g1, b1) = (c, x, 0)
        case 60..<120: (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return RGBColor(
            r: UInt8(((r1 + m) * 255.0).rounded()),
            g: UInt8(((g1 + m) * 255.0).rounded()),
            b: UInt8(((b1 + m) * 255.0).rounded())
        )
    }
}

public struct YeelightDevice: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let ip: String
    public let port: Int
    public let model: String
    public let firmware: String
    public let name: String
    public let support: [String]

    public static let defaultPort = 55443

    public init(
        id: String = "",
        ip: String,
        port: Int = YeelightDevice.defaultPort,
        model: String = "",
        firmware: String = "",
        name: String = "",
        support: [String] = []
    ) {
        self.id = id
        self.ip = ip
        self.port = port
        self.model = model
        self.firmware = firmware
        self.name = name
        self.support = support
    }

    public var address: String { "\(ip):\(port)" }

    public var displayName: String {
        if !name.isEmpty { return name }
        if model == "lamp15" { return "Yeelight Screen Light Bar Pro" }
        if !model.isEmpty { return "Yeelight \(model)" }
        return "Yeelight (\(ip))"
    }

    public var supportsBacklight: Bool {
        support.isEmpty || support.contains("bg_set_power")
    }

    public var supportsSegments: Bool {
        support.contains("set_segment_rgb")
    }
}

public struct FrontLightState: Codable, Sendable, Equatable {
    public static let minKelvin = 2700
    public static let maxKelvin = 6500
    public static let minBrightness = 1
    public static let maxBrightness = 100

    public var power: PowerState
    public var brightness: Int  // 1..100
    public var temperature: Int // 2700..6500 K

    public init(power: PowerState = .off, brightness: Int = 50, temperature: Int = 4000) {
        self.power = power
        self.brightness = max(Self.minBrightness, min(Self.maxBrightness, brightness))
        self.temperature = max(Self.minKelvin, min(Self.maxKelvin, temperature))
    }

    public static func parseTemperature(_ input: String) -> Int? {
        let lower = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "warm": return 2700
        case "cozy", "soft": return 3200
        case "neutral", "daylight": return 4000
        case "crisp", "bright": return 5000
        case "cool", "cold": return 6500
        default:
            let stripped = lower.hasSuffix("k") ? String(lower.dropLast()) : lower
            guard let kelvin = Int(stripped), kelvin >= minKelvin, kelvin <= maxKelvin else {
                return nil
            }
            return kelvin
        }
    }
}

public struct BackLightState: Codable, Sendable, Equatable {
    public static let minBrightness = 1
    public static let maxBrightness = 100
    public static let minKelvin = 2700
    public static let maxKelvin = 6500

    public var power: PowerState
    public var brightness: Int // 1..100
    public var color: String   // #rrggbb
    public var rgb: Int
    public var hue: Int
    public var saturation: Int
    public var temperature: Int
    public var mode: BacklightColorMode
    public var stripLength: Int?

    public init(
        power: PowerState = .off,
        brightness: Int = 50,
        rgb: Int = 0xFFFFFF,
        hue: Int? = nil,
        saturation: Int? = nil,
        temperature: Int = 4000,
        mode: BacklightColorMode = .rgb,
        stripLength: Int? = nil
    ) {
        let rgbColor = RGBColor(packed: rgb)
        let derivedHSV = rgbColor.hsv
        self.power = power
        self.brightness = max(Self.minBrightness, min(Self.maxBrightness, brightness))
        self.rgb = rgbColor.packed
        self.color = rgbColor.hexString
        self.hue = hue ?? derivedHSV.hue
        self.saturation = saturation ?? derivedHSV.saturation
        self.temperature = max(Self.minKelvin, min(Self.maxKelvin, temperature))
        self.mode = mode
        self.stripLength = stripLength
    }

    public var rgbColor: RGBColor { RGBColor(packed: rgb) }
}

public struct LightBarState: Codable, Sendable, Equatable {
    public var device: YeelightDevice
    public var front: FrontLightState
    public var back: BackLightState
    public var aggregatePower: PowerState
    public var lanControlEnabled: Bool

    public init(
        device: YeelightDevice,
        front: FrontLightState,
        back: BackLightState,
        aggregatePower: PowerState,
        lanControlEnabled: Bool = true
    ) {
        self.device = device
        self.front = front
        self.back = back
        self.aggregatePower = aggregatePower
        self.lanControlEnabled = lanControlEnabled
    }
}

public struct LightPreset: Codable, Sendable, Equatable {
    public let name: String
    public let description: String
    public let frontPower: PowerState
    public let frontBrightness: Int?
    public let frontTemperature: Int?
    public let backPower: PowerState
    public let backBrightness: Int?
    public let backColor: String?

    public static let builtIn: [LightPreset] = [
        LightPreset(
            name: "focus",
            description: "Crisp neutral desk light with subtle cool-blue ambient glow",
            frontPower: .on, frontBrightness: 85, frontTemperature: 4500,
            backPower: .on, backBrightness: 35, backColor: "#65cfff"
        ),
        LightPreset(
            name: "work",
            description: "Bright balanced desk light, backlight off",
            frontPower: .on, frontBrightness: 90, frontTemperature: 4000,
            backPower: .off, backBrightness: nil, backColor: nil
        ),
        LightPreset(
            name: "warm",
            description: "Warm 2700K desk light with soft amber ambient glow",
            frontPower: .on, frontBrightness: 55, frontTemperature: 2700,
            backPower: .on, backBrightness: 40, backColor: "#ffb86c"
        ),
        LightPreset(
            name: "relax",
            description: "Low warm desk light with cozy lavender ambient backlight",
            frontPower: .on, frontBrightness: 25, frontTemperature: 2700,
            backPower: .on, backBrightness: 45, backColor: "#bd93f9"
        ),
        LightPreset(
            name: "ambient",
            description: "Desk light off, soft sage green ambient backlight",
            frontPower: .off, frontBrightness: nil, frontTemperature: nil,
            backPower: .on, backBrightness: 60, backColor: "#a2d399"
        ),
        LightPreset(
            name: "movie",
            description: "Desk light off, dim warm-rose bias lighting behind monitor",
            frontPower: .off, frontBrightness: nil, frontTemperature: nil,
            backPower: .on, backBrightness: 20, backColor: "#ff6b8a"
        ),
        LightPreset(
            name: "night",
            description: "Minimal 5% warm 2700K front light, backlight off",
            frontPower: .on, frontBrightness: 5, frontTemperature: 2700,
            backPower: .off, backBrightness: nil, backColor: nil
        ),
        LightPreset(
            name: "off",
            description: "Turn both front and ambient lights off",
            frontPower: .off, frontBrightness: nil, frontTemperature: nil,
            backPower: .off, backBrightness: nil, backColor: nil
        )
    ]

    public static func find(_ name: String) -> LightPreset? {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return builtIn.first { $0.name == lower }
    }
}

public enum YeelightError: Error, LocalizedError, Sendable {
    case deviceNotFound(String)
    case invalidAddress(String)
    case invalidArgument(String)
    case connectionFailed(String)
    case timeout(String)
    case protocolError(String)
    case deviceError(code: Int, message: String)

    public var errorCode: String {
        switch self {
        case .deviceNotFound: return "device_not_found"
        case .invalidAddress: return "invalid_address"
        case .invalidArgument: return "invalid_argument"
        case .connectionFailed: return "connection_failed"
        case .timeout: return "timeout"
        case .protocolError: return "protocol_error"
        case .deviceError: return "device_error"
        }
    }

    public var exitCode: Int32 {
        switch self {
        case .invalidArgument, .invalidAddress: return 2
        case .deviceNotFound: return 3
        case .connectionFailed, .timeout, .protocolError, .deviceError: return 1
        }
    }

    public var errorDescription: String? {
        switch self {
        case .deviceNotFound(let msg): return msg
        case .invalidAddress(let msg): return msg
        case .invalidArgument(let msg): return msg
        case .connectionFailed(let msg): return msg
        case .timeout(let msg): return msg
        case .protocolError(let msg): return msg
        case .deviceError(let code, let msg): return "Device error (\(code)): \(msg)"
        }
    }
}
