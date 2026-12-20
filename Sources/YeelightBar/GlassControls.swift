import SwiftUI

// MARK: - Kelvin Spectrum Bar + Simple Preset Pills (Warm / Neutral / Cool)

struct KelvinPresetRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    let currentKelvin: Int
    let onSelect: (Int) -> Void

    @State private var hoveredKelvin: Int?

    private static let kelvinGradient = LinearGradient(
        stops: [
            .init(color: Color(red: 255.0 / 255.0, green: 202.0 / 255.0, blue: 135.0 / 255.0), location: 0.0),
            .init(color: Color(red: 255.0 / 255.0, green: 241.0 / 255.0, blue: 220.0 / 255.0), location: 0.5),
            .init(color: Color(red: 209.0 / 255.0, green: 232.0 / 255.0, blue: 255.0 / 255.0), location: 1.0)
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    private struct Stop {
        let title: String
        let kelvin: Int
    }

    private static let stops: [Stop] = [
        Stop(title: "Warm", kelvin: 2700),
        Stop(title: "Neutral", kelvin: 4000),
        Stop(title: "Cool", kelvin: 6500)
    ]

    var body: some View {
        VStack(spacing: 6) {
            Capsule(style: .continuous)
                .fill(Self.kelvinGradient)
                .frame(height: 3)
                .opacity(0.85)

            HStack(spacing: 6) {
                ForEach(Self.stops, id: \.kelvin) { stop in
                    let selected = abs(currentKelvin - stop.kelvin) <= 50
                    let hovered = hoveredKelvin == stop.kelvin
                    Button {
                        guard isEnabled else { return }
                        onSelect(stop.kelvin)
                    } label: {
                        Text(stop.title)
                            .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                            .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.88))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(pillFill(selected: selected, hovered: hovered))
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .help("\(String(stop.kelvin)) K")
                    .onHover { over in
                        hoveredKelvin = over ? stop.kelvin : (hoveredKelvin == stop.kelvin ? nil : hoveredKelvin)
                    }
                }
            }
        }
    }

    private func pillFill(selected: Bool, hovered: Bool) -> Color {
        if selected {
            return colorScheme == .dark ? Color.white.opacity(0.20) : Color.black.opacity(0.12)
        }
        if hovered {
            return colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.07)
        }
        return colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04)
    }
}

// MARK: - 2D Hue × Saturation Field

struct HueSaturationField: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    let hue: Double        // 0...359
    let saturation: Double // 0...100
    let currentColor: Color
    let onEditingChanged: (Bool) -> Void
    let onChange: (Double, Double) -> Void

    @State private var isDragging = false

    private static let rainbowStops: [Color] = [
        Color(hue: 0.0 / 6.0, saturation: 1, brightness: 1),
        Color(hue: 1.0 / 6.0, saturation: 1, brightness: 1),
        Color(hue: 2.0 / 6.0, saturation: 1, brightness: 1),
        Color(hue: 3.0 / 6.0, saturation: 1, brightness: 1),
        Color(hue: 4.0 / 6.0, saturation: 1, brightness: 1),
        Color(hue: 5.0 / 6.0, saturation: 1, brightness: 1),
        Color(hue: 1.0, saturation: 1, brightness: 1)
    ]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let reticleX = CGFloat(max(0, min(1, hue / 359.0))) * w
            let reticleY = CGFloat(max(0, min(1, 1.0 - (saturation / 100.0)))) * h

            ZStack {
                ZStack {
                    LinearGradient(
                        colors: Self.rainbowStops,
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    LinearGradient(
                        colors: [Color.white.opacity(0.0), Color.white],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .clipShape(shape)
                .drawingGroup()
                .overlay(
                    shape.strokeBorder(
                        Color(nsColor: .separatorColor).opacity(colorScheme == .dark ? 0.5 : 0.35),
                        lineWidth: 0.5
                    )
                )

                reticle
                    .position(x: reticleX, y: reticleY)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard isEnabled else { return }
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let fx = max(0, min(1, Double(gesture.location.x / w)))
                        let fy = max(0, min(1, Double(gesture.location.y / h)))
                        onChange(fx * 359.0, (1.0 - fy) * 100.0)
                    }
                    .onEnded { _ in
                        guard isDragging else { return }
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 88)
    }

    private var reticle: some View {
        let diameter: CGFloat = isDragging ? 20 : 17
        return ZStack {
            Circle()
                .fill(currentColor)
                .padding(2.2)
            Circle()
                .strokeBorder(Color.white, lineWidth: 2.2)
            Circle()
                .strokeBorder(Color.black.opacity(0.32), lineWidth: 0.6)
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: Color.black.opacity(0.32), radius: 2.5, x: 0, y: 1)
        .animation(.easeOut(duration: 0.12), value: isDragging)
    }
}
