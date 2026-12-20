import SwiftUI
import YeelightCore

enum ColorMath {
    static let ambientSwatches: [String] = [
        "#ffb86c",
        "#ff6b8a",
        "#bd93f9",
        "#65cfff",
        "#8ce6b0",
        "#ffffff"
    ]

    /// Interpolates 2700K (#ffca87) -> 4600K (#fff1dc) -> 6500K (#d1e8ff),
    /// matching the warm-to-cool lamp color curve from the Arch QML & Studio Glass design.
    static func kelvinColor(_ kelvin: Int) -> Color {
        let clamped = Double(max(FrontLightState.minKelvin, min(FrontLightState.maxKelvin, kelvin)))
        let t = (clamped - 2700.0) / 3800.0 * 2.0
        let stops: [(Double, Double, Double)] = [
            (255.0 / 255.0, 202.0 / 255.0, 135.0 / 255.0), // #ffca87
            (255.0 / 255.0, 241.0 / 255.0, 220.0 / 255.0), // #fff1dc
            (209.0 / 255.0, 232.0 / 255.0, 255.0 / 255.0)  // #d1e8ff
        ]
        let idx = t < 1.0 ? 0 : 1
        let frac = t - Double(idx)
        let a = stops[idx]
        let b = stops[idx + 1]
        return Color(
            red: a.0 + (b.0 - a.0) * frac,
            green: a.1 + (b.1 - a.1) * frac,
            blue: a.2 + (b.2 - a.2) * frac
        )
    }

    static func swiftUIColor(from rgb: YeelightCore.RGBColor) -> Color {
        Color(
            red: Double(rgb.r) / 255.0,
            green: Double(rgb.g) / 255.0,
            blue: Double(rgb.b) / 255.0
        )
    }

    static func swiftUIColor(hex: String) -> Color {
        if let rgb = YeelightCore.RGBColor(hexOrName: hex) {
            return swiftUIColor(from: rgb)
        }
        return Color(red: 189.0 / 255.0, green: 147.0 / 255.0, blue: 249.0 / 255.0)
    }
}
