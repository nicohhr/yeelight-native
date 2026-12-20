import Foundation

public struct ZonePatch: Sendable, Equatable {
    public var power: PowerState?
    public var brightness: Int?
    public var brightnessDelta: Int?
    public var temperature: Int?
    public var temperatureDelta: Int?
    public var color: RGBColor?
    public var hsv: HSVColor?
    public var segments: (RGBColor, RGBColor)?

    public init(
        power: PowerState? = nil,
        brightness: Int? = nil,
        brightnessDelta: Int? = nil,
        temperature: Int? = nil,
        temperatureDelta: Int? = nil,
        color: RGBColor? = nil,
        hsv: HSVColor? = nil,
        segments: (RGBColor, RGBColor)? = nil
    ) {
        self.power = power
        self.brightness = brightness
        self.brightnessDelta = brightnessDelta
        self.temperature = temperature
        self.temperatureDelta = temperatureDelta
        self.color = color
        self.hsv = hsv
        self.segments = segments
    }

    public var isEmpty: Bool {
        power == nil && brightness == nil && brightnessDelta == nil &&
        temperature == nil && temperatureDelta == nil &&
        color == nil && hsv == nil && segments == nil
    }

    public static func == (lhs: ZonePatch, rhs: ZonePatch) -> Bool {
        lhs.power == rhs.power &&
        lhs.brightness == rhs.brightness &&
        lhs.brightnessDelta == rhs.brightnessDelta &&
        lhs.temperature == rhs.temperature &&
        lhs.temperatureDelta == rhs.temperatureDelta &&
        lhs.color == rhs.color &&
        lhs.hsv == rhs.hsv &&
        lhs.segments?.0 == rhs.segments?.0 &&
        lhs.segments?.1 == rhs.segments?.1
    }
}

public struct LightBarPatch: Sendable, Equatable {
    public var front: ZonePatch
    public var back: ZonePatch
    public var transition: Transition

    public init(front: ZonePatch = ZonePatch(), back: ZonePatch = ZonePatch(), transition: Transition = .default) {
        self.front = front
        self.back = back
        self.transition = transition
    }

    public var needsCurrentState: Bool {
        front.brightnessDelta != nil || front.temperatureDelta != nil ||
        back.brightnessDelta != nil || back.temperatureDelta != nil
    }

    public var isEmpty: Bool {
        front.isEmpty && back.isEmpty
    }

    public func buildCommands(currentState: LightBarState? = nil) throws -> [YeelightCommand] {
        var commands: [YeelightCommand] = []

        // Front zone
        if !front.isEmpty {
            if front.color != nil || front.hsv != nil || front.segments != nil {
                throw YeelightError.invalidArgument("The front desk light is tunable white only (2700–6500 K) and does not support RGB/HSV color.")
            }

            let targetBrightness: Int? = {
                if let b = front.brightness { return max(1, min(100, b)) }
                if let delta = front.brightnessDelta {
                    let base = currentState?.front.brightness ?? 50
                    return max(1, min(100, base + delta))
                }
                return nil
            }()

            let targetTemp: Int? = {
                if let t = front.temperature { return max(FrontLightState.minKelvin, min(FrontLightState.maxKelvin, t)) }
                if let delta = front.temperatureDelta {
                    let base = currentState?.front.temperature ?? 4000
                    return max(FrontLightState.minKelvin, min(FrontLightState.maxKelvin, base + delta))
                }
                return nil
            }()

            if front.power == .off {
                commands.append(contentsOf: YeelightProtocol.setPower(zone: .front, power: .off, transition: transition))
            } else if front.power == .on, let k = targetTemp, let b = targetBrightness {
                // Single atomic scene command turns front on + sets Kelvin + sets brightness in 1 round trip
                commands.append(YeelightProtocol.setFrontTemperatureScene(kelvin: k, brightness: b))
            } else {
                // On lamp15, brightness/ct changes require power on if currently off; if power == .on, send power first
                if front.power == .on {
                    commands.append(contentsOf: YeelightProtocol.setPower(zone: .front, power: .on, transition: transition))
                }
                if let k = targetTemp {
                    commands.append(YeelightProtocol.setTemperature(zone: .front, kelvin: k, transition: transition))
                }
                if let b = targetBrightness {
                    commands.append(YeelightProtocol.setBrightness(zone: .front, brightness: b, transition: transition))
                }
            }
        }

        // Back zone
        if !back.isEmpty {
            let targetBrightness: Int? = {
                if let b = back.brightness { return max(1, min(100, b)) }
                if let delta = back.brightnessDelta {
                    let base = currentState?.back.brightness ?? 50
                    return max(1, min(100, base + delta))
                }
                return nil
            }()

            let targetTemp: Int? = {
                if let t = back.temperature { return max(BackLightState.minKelvin, min(BackLightState.maxKelvin, t)) }
                if let delta = back.temperatureDelta {
                    let base = currentState?.back.temperature ?? 4000
                    return max(BackLightState.minKelvin, min(BackLightState.maxKelvin, base + delta))
                }
                return nil
            }()

            if back.power == .off {
                commands.append(contentsOf: YeelightProtocol.setPower(zone: .back, power: .off, transition: transition))
            } else if back.power == .on, back.segments == nil, let rgb = back.color, let b = targetBrightness {
                // Single atomic scene command turns backlight on + sets RGB + sets brightness in 1 round trip
                commands.append(YeelightProtocol.setBackColorScene(rgb, brightness: b))
            } else {
                if back.power == .on {
                    commands.append(contentsOf: YeelightProtocol.setPower(zone: .back, power: .on, transition: transition))
                }
                if let (left, right) = back.segments {
                    if back.power == nil {
                        commands.append(contentsOf: YeelightProtocol.setPower(zone: .back, power: .on, transition: transition))
                    }
                    commands.append(YeelightProtocol.setSegments(left: left, right: right))
                } else if let rgb = back.color {
                    commands.append(YeelightProtocol.setBackRGB(rgb, transition: transition))
                } else if let hsv = back.hsv {
                    commands.append(YeelightProtocol.setBackHSV(hsv, transition: transition))
                } else if let k = targetTemp {
                    commands.append(YeelightProtocol.setTemperature(zone: .back, kelvin: k, transition: transition))
                }
                if let b = targetBrightness {
                    commands.append(YeelightProtocol.setBrightness(zone: .back, brightness: b, transition: transition))
                }
            }
        }

        return commands
    }

    public static func fromPreset(_ preset: LightPreset, transition: Transition = .default) -> LightBarPatch {
        let backColor = preset.backColor.flatMap { RGBColor(hexOrName: $0) }
        return LightBarPatch(
            front: ZonePatch(
                power: preset.frontPower,
                brightness: preset.frontBrightness,
                temperature: preset.frontTemperature
            ),
            back: ZonePatch(
                power: preset.backPower,
                brightness: preset.backBrightness,
                color: backColor
            ),
            transition: transition
        )
    }
}
