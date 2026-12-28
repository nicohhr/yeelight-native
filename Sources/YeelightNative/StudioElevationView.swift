import SwiftUI

/// Side-elevation physical studio view of the Yeelight Screen Light Bar Pro:
/// Wall + rear ambient bounce on the left, monitor + asymmetric front desk throw on the right.
/// Performance-split into cached static hardware layers (`.drawingGroup()`) and a lightweight
/// dynamic optical beam layer so 120Hz slider scrubbing stays instantaneous without redrawing
/// wall/desk/monitor/bar geometry.
struct StudioElevationView: View {
    let connected: Bool
    let isDragging: Bool
    let frontOn: Bool
    let frontBrightness: Int
    let frontTemperature: Int
    let frontColor: Color
    let backOn: Bool
    let backBrightness: Int
    let backHex: String
    let backColor: Color
    let onToggleBack: () -> Void
    let onToggleFront: () -> Void

    @State private var hoverBack = false
    @State private var hoverFront = false

    private var backAlpha: Double {
        guard connected && backOn else { return 0 }
        return 0.35 + (Double(backBrightness) / 100.0) * 0.65
    }

    private var frontAlpha: Double {
        guard connected && frontOn else { return 0 }
        return 0.35 + (Double(frontBrightness) / 100.0) * 0.65
    }

    var body: some View {
        ZStack {
            // Layer 1: Cached dark room background + wall strip (drawn once)
            StaticRoomBackdrop()
                .drawingGroup()

            // Layer 2: Dynamic optical beams behind hardware
            DynamicOpticsCanvas(
                backAlpha: backAlpha,
                backColor: backColor,
                frontAlpha: frontAlpha,
                frontColor: frontColor
            )
            .animation(isDragging ? nil : .easeInOut(duration: 0.22), value: backAlpha)
            .animation(isDragging ? nil : .easeInOut(duration: 0.22), value: frontAlpha)
            .animation(isDragging ? nil : .easeInOut(duration: 0.18), value: backHex)
            .animation(isDragging ? nil : .easeInOut(duration: 0.18), value: frontTemperature)

            // Layer 3: Cached static physical hardware (desk, keyboard, monitor, light bar housing)
            StaticHardwareLayer()
                .drawingGroup()

            // Layer 4: Tiny dynamic glowing diffusers on the bar housing
            DynamicDiffusersCanvas(
                backLit: connected && backOn,
                backColor: backColor,
                frontLit: connected && frontOn,
                frontColor: frontColor
            )

            // Interactive left (Ambient) and right (Desk) hit zones
            GeometryReader { geo in
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(hoverBack && connected ? Color.white.opacity(0.05) : Color.clear)
                        .frame(width: geo.size.width * 0.34)
                        .contentShape(Rectangle())
                        .onHover { hoverBack = $0 }
                        .onTapGesture {
                            if connected { onToggleBack() }
                        }
                        .help("Click to toggle ambient backlight")

                    Rectangle()
                        .fill(hoverFront && connected ? Color.white.opacity(0.04) : Color.clear)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onHover { hoverFront = $0 }
                        .onTapGesture {
                            if connected { onToggleFront() }
                        }
                        .help("Click to toggle desk light")
                }
            }
        }
        .frame(width: 308, height: 158)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
        )
    }
}

// MARK: - Cached Static Layers

private struct StaticRoomBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.145, green: 0.153, blue: 0.192), Color(red: 0.098, green: 0.102, blue: 0.130)],
                startPoint: .top,
                endPoint: .bottom
            )
            Canvas { ctx, size in
                ctx.scaleBy(x: size.width / 316.0, y: size.height / 172.0)
                ctx.fill(Path(CGRect(x: 0, y: 0, width: 40, height: 172)), with: .color(Color(red: 0.082, green: 0.086, blue: 0.106)))
                ctx.fill(Path(CGRect(x: 39, y: 0, width: 1, height: 172)), with: .color(.white.opacity(0.16)))
                ctx.fill(Path(CGRect(x: 40, y: 166, width: 276, height: 1)), with: .color(.white.opacity(0.08)))
                ctx.drawLayer { layer in
                    layer.translateBy(x: 22, y: 158)
                    layer.rotate(by: .degrees(-90))
                    let wallText = Text("WALL")
                        .font(.system(size: 7.5, weight: .semibold))
                        .tracking(1.6)
                        .foregroundStyle(.white.opacity(0.28))
                    layer.draw(wallText, at: .zero, anchor: .leading)
                }
            }
        }
    }
}

private struct StaticHardwareLayer: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 316.0, y: size.height / 172.0)

            // Desk + keyboard
            ctx.fill(Path(roundedRect: CGRect(x: 70, y: 140, width: 246, height: 5), cornerRadius: 1.5), with: .color(Color(red: 0.173, green: 0.180, blue: 0.212)))
            ctx.fill(Path(CGRect(x: 70, y: 140, width: 246, height: 1)), with: .color(.white.opacity(0.20)))
            ctx.fill(Path(CGRect(x: 84, y: 145, width: 4, height: 21)), with: .color(Color(red: 0.137, green: 0.145, blue: 0.173)))
            ctx.fill(Path(roundedRect: CGRect(x: 186, y: 136.6, width: 46, height: 3.4), cornerRadius: 1.5), with: .color(Color(red: 0.231, green: 0.239, blue: 0.278)))

            // Monitor stand + arm + side-elevation panel
            ctx.fill(Path(roundedRect: CGRect(x: 90, y: 135, width: 42, height: 5), cornerRadius: 2.5), with: .color(Color(red: 0.212, green: 0.220, blue: 0.259)))
            ctx.fill(Path(roundedRect: CGRect(x: 100, y: 92, width: 5, height: 44), cornerRadius: 2), with: .color(Color(red: 0.184, green: 0.192, blue: 0.224)))
            ctx.fill(Path(roundedRect: CGRect(x: 103, y: 96, width: 8, height: 6), cornerRadius: 1), with: .color(Color(red: 0.184, green: 0.192, blue: 0.224)))

            let monitorPath = Path(roundedRect: CGRect(x: 109, y: 54, width: 7, height: 72), cornerRadius: 2.5)
            ctx.fill(monitorPath, with: .color(Color(red: 0.051, green: 0.055, blue: 0.071)))
            ctx.stroke(monitorPath, with: .color(.white.opacity(0.22)), lineWidth: 1)
            ctx.fill(Path(CGRect(x: 115.4, y: 58, width: 1, height: 64)), with: .color(Color(red: 0.59, green: 0.69, blue: 1.0).opacity(0.40)))

            // Physical Yeelight Bar Pro counterweight + bracket + cylindrical head
            let barFill = Color(red: 0.239, green: 0.247, blue: 0.286)
            let barStroke = Color.white.opacity(0.22)

            let counterWeight = Path(roundedRect: CGRect(x: 99, y: 48, width: 7, height: 20), cornerRadius: 3.5)
            ctx.fill(counterWeight, with: .color(barFill))
            ctx.stroke(counterWeight, with: .color(barStroke), lineWidth: 1)

            let bracket = Path(roundedRect: CGRect(x: 102, y: 48, width: 15, height: 4.5), cornerRadius: 2)
            ctx.fill(bracket, with: .color(barFill))
            ctx.stroke(bracket, with: .color(barStroke), lineWidth: 1)

            let head = Path(ellipseIn: CGRect(x: 112.5, y: 42.5, width: 11, height: 11))
            ctx.fill(head, with: .color(barFill))
            ctx.stroke(head, with: .color(barStroke), lineWidth: 1)

            // Unlit diffuser arcs on the cylindrical bar head itself:
            // Rear RGB strip sits on the upper-back of the cylinder; front desk strip sits on the lower-front.
            var backArc = Path()
            backArc.addArc(center: CGPoint(x: 118, y: 48), radius: 5.5, startAngle: .degrees(200), endAngle: .degrees(256), clockwise: false)
            ctx.stroke(backArc, with: .color(.white.opacity(0.24)), style: StrokeStyle(lineWidth: 1.9, lineCap: .round))

            var frontArc = Path()
            frontArc.addArc(center: CGPoint(x: 118, y: 48), radius: 5.5, startAngle: .degrees(28), endAngle: .degrees(112), clockwise: false)
            ctx.stroke(frontArc, with: .color(.white.opacity(0.25)), style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Dynamic Optical Layers

private struct DynamicOpticsCanvas: View {
    let backAlpha: Double
    let backColor: Color
    let frontAlpha: Double
    let frontColor: Color

    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 316.0, y: size.height / 172.0)
            let roomClip = Path(CGRect(x: 40, y: 0, width: 276, height: 140))

            if backAlpha > 0.001 {
                ctx.drawLayer { layer in
                    layer.clip(to: roomClip)
                    layer.opacity = backAlpha

                    // Broad ambient room bounce from the upper-rear wall wash
                    drawEllipticalRadialGlow(in: &layer, center: CGPoint(x: 42, y: 34), rx: 148, ry: 110, color: backColor, peakAlpha: 0.28)

                    // Outer ambient fan originating from the upper-rear diffuser of the cylindrical bar (114, 44),
                    // angled back and slightly upward toward the wall while clearing the clamp behind the monitor.
                    var outerBackCone = Path()
                    outerBackCone.move(to: CGPoint(x: 116.5, y: 42.8))
                    outerBackCone.addLine(to: CGPoint(x: 78, y: 0))
                    outerBackCone.addLine(to: CGPoint(x: 40, y: 0))
                    outerBackCone.addLine(to: CGPoint(x: 40, y: 98))
                    outerBackCone.addLine(to: CGPoint(x: 113.0, y: 46.2))
                    outerBackCone.closeSubpath()
                    layer.fill(
                        outerBackCone,
                        with: .linearGradient(
                            Gradient(colors: [backColor.opacity(0.42), backColor.opacity(0.10)]),
                            startPoint: CGPoint(x: 114, y: 44),
                            endPoint: CGPoint(x: 40, y: 34)
                        )
                    )

                    // Core upward-rear beam axis directly out of the angled LED strip
                    var innerBackCone = Path()
                    innerBackCone.move(to: CGPoint(x: 115.8, y: 43.2))
                    innerBackCone.addLine(to: CGPoint(x: 56, y: 0))
                    innerBackCone.addLine(to: CGPoint(x: 40, y: 0))
                    innerBackCone.addLine(to: CGPoint(x: 40, y: 70))
                    innerBackCone.addLine(to: CGPoint(x: 113.4, y: 45.6))
                    innerBackCone.closeSubpath()
                    layer.fill(
                        innerBackCone,
                        with: .linearGradient(
                            Gradient(colors: [backColor.opacity(0.32), backColor.opacity(0.0)]),
                            startPoint: CGPoint(x: 114, y: 44),
                            endPoint: CGPoint(x: 40, y: 28)
                        )
                    )

                    // Wall graze hotspot positioned higher on the wall where the angled rear strip lands
                    drawEllipticalRadialGlow(in: &layer, center: CGPoint(x: 40, y: 36), rx: 52, ry: 70, color: backColor, peakAlpha: 0.78)
                    drawEllipticalRadialGlow(in: &layer, center: CGPoint(x: 41.4, y: 36), rx: 3.0, ry: 54, color: backColor, peakAlpha: 0.96)
                }
            }

            if frontAlpha > 0.001 {
                ctx.drawLayer { layer in
                    layer.clip(to: roomClip)
                    layer.opacity = frontAlpha

                    // Asymmetric front throw from the lower-front cylinder diffuser aimed at the keyboard area
                    var outerCone = Path()
                    outerCone.move(to: CGPoint(x: 116.2, y: 52.8))
                    outerCone.addLine(to: CGPoint(x: 122.8, y: 50.2))
                    outerCone.addLine(to: CGPoint(x: 278, y: 140))
                    outerCone.addLine(to: CGPoint(x: 132, y: 140))
                    outerCone.closeSubpath()
                    layer.fill(
                        outerCone,
                        with: .linearGradient(
                            Gradient(colors: [frontColor.opacity(0.44), frontColor.opacity(0.05)]),
                            startPoint: CGPoint(x: 120, y: 51),
                            endPoint: CGPoint(x: 208, y: 140)
                        )
                    )

                    var innerCone = Path()
                    innerCone.move(to: CGPoint(x: 117.5, y: 52.4))
                    innerCone.addLine(to: CGPoint(x: 121.8, y: 50.8))
                    innerCone.addLine(to: CGPoint(x: 236, y: 140))
                    innerCone.addLine(to: CGPoint(x: 158, y: 140))
                    innerCone.closeSubpath()
                    layer.fill(
                        innerCone,
                        with: .linearGradient(
                            Gradient(colors: [frontColor.opacity(0.34), frontColor.opacity(0.0)]),
                            startPoint: CGPoint(x: 120, y: 51),
                            endPoint: CGPoint(x: 204, y: 140)
                        )
                    )

                    drawEllipticalRadialGlow(in: &layer, center: CGPoint(x: 204, y: 140), rx: 100, ry: 32, color: frontColor, peakAlpha: 0.24)
                    drawEllipticalRadialGlow(in: &layer, center: CGPoint(x: 204, y: 140), rx: 74, ry: 5, color: frontColor, peakAlpha: 0.90)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func drawEllipticalRadialGlow(
        in ctx: inout GraphicsContext,
        center: CGPoint,
        rx: Double,
        ry: Double,
        color: Color,
        peakAlpha: Double
    ) {
        ctx.drawLayer { sub in
            sub.translateBy(x: center.x, y: center.y)
            sub.scaleBy(x: 1.0, y: ry / max(0.001, rx))
            let rect = CGRect(x: -rx, y: -rx, width: rx * 2, height: rx * 2)
            sub.fill(
                Path(ellipseIn: rect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: color.opacity(peakAlpha), location: 0.0),
                        .init(color: color.opacity(peakAlpha * 0.42), location: 0.45),
                        .init(color: color.opacity(0.0), location: 1.0)
                    ]),
                    center: .zero,
                    startRadius: 0,
                    endRadius: rx
                )
            )
        }
    }
}

private struct DynamicDiffusersCanvas: View {
    let backLit: Bool
    let backColor: Color
    let frontLit: Bool
    let frontColor: Color

    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 316.0, y: size.height / 172.0)
            if backLit {
                var backArc = Path()
                backArc.addArc(center: CGPoint(x: 118, y: 48), radius: 5.5, startAngle: .degrees(200), endAngle: .degrees(256), clockwise: false)
                ctx.stroke(backArc, with: .color(backColor), style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
            }
            if frontLit {
                var frontArc = Path()
                frontArc.addArc(center: CGPoint(x: 118, y: 48), radius: 5.5, startAngle: .degrees(28), endAngle: .degrees(112), clockwise: false)
                ctx.stroke(frontArc, with: .color(frontColor), style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
            }
        }
        .allowsHitTesting(false)
    }
}
