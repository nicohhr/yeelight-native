import SwiftUI

// MARK: - Unified Native-Matched Slider (Pure White Thumb + Accent or Kelvin Track)

struct GlassSlider: View {
    enum TrackStyle {
        case accent
        case kelvinGradient
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    let value: Int
    let range: ClosedRange<Int>
    let step: Int
    let trackStyle: TrackStyle
    let onEditingChanged: (Bool) -> Void
    let onChange: (Int) -> Void

    @State private var displayValue: Double
    @State private var isDragging: Bool = false

    private static let thumbWidth: CGFloat = 22
    private static let thumbHeight: CGFloat = 18
    private static let trackHeight: CGFloat = 4.5

    // 2700 K (0.0) -> 4000 K (~0.35) -> 6500 K (1.0)
    private static let kelvinGradient = LinearGradient(
        stops: [
            .init(color: Color(red: 1.0, green: 0.62, blue: 0.22), location: 0.0),
            .init(color: Color(red: 1.0, green: 0.87, blue: 0.64), location: 0.35),
            .init(color: Color(red: 0.90, green: 0.94, blue: 0.99), location: 0.62),
            .init(color: Color(red: 0.34, green: 0.70, blue: 1.0), location: 1.0)
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    init(
        value: Int,
        in range: ClosedRange<Int>,
        step: Int = 1,
        trackStyle: TrackStyle = .accent,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onChange: @escaping (Int) -> Void
    ) {
        self.value = value
        self.range = range
        self.step = max(1, step)
        self.trackStyle = trackStyle
        self.onEditingChanged = onEditingChanged
        self.onChange = onChange
        self._displayValue = State(initialValue: Double(value))
    }

    private var normalizedFraction: CGFloat {
        let span = Double(range.upperBound - range.lowerBound)
        guard span > 0 else { return 0 }
        let clamped = min(max(displayValue, Double(range.lowerBound)), Double(range.upperBound))
        return CGFloat((clamped - Double(range.lowerBound)) / span)
    }

    var body: some View {
        GeometryReader { geo in
            let radius = Self.thumbWidth / 2
            let travel = max(1, geo.size.width - Self.thumbWidth)
            let thumbX = radius + normalizedFraction * travel

            ZStack(alignment: .leading) {
                trackView(totalWidth: geo.size.width, fillWidth: thumbX)

                thumbView
                    .position(x: thumbX, y: geo.size.height / 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard isEnabled else { return }
                        let rawFraction = Double((gesture.location.x - radius) / travel)
                        let clamped = min(max(rawFraction, 0.0), 1.0)
                        let rawVal = Double(range.lowerBound) + clamped * Double(range.upperBound - range.lowerBound)
                        let snapped = Int((rawVal / Double(step)).rounded()) * step
                        let bounded = min(max(snapped, range.lowerBound), range.upperBound)

                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                            withAnimation(.easeOut(duration: 0.12)) {
                                displayValue = rawVal
                            }
                        } else {
                            displayValue = rawVal
                        }

                        if bounded != value {
                            onChange(bounded)
                        }
                    }
                    .onEnded { gesture in
                        guard isDragging else { return }
                        let rawFraction = Double((gesture.location.x - radius) / travel)
                        let clamped = min(max(rawFraction, 0.0), 1.0)
                        let rawVal = Double(range.lowerBound) + clamped * Double(range.upperBound - range.lowerBound)
                        let snapped = Int((rawVal / Double(step)).rounded()) * step
                        let bounded = min(max(snapped, range.lowerBound), range.upperBound)

                        isDragging = false
                        onEditingChanged(false)
                        if bounded != value {
                            onChange(bounded)
                        }
                        withAnimation(.easeOut(duration: 0.12)) {
                            displayValue = Double(bounded)
                        }
                    }
            )
        }
        .frame(height: 22)
        .onChange(of: value) { _, newValue in
            guard !isDragging else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                displayValue = Double(newValue)
            }
        }
    }

    @ViewBuilder
    private var thumbView: some View {
        let width: CGFloat = isDragging ? 26 : Self.thumbWidth
        let height: CGFloat = isDragging ? 20 : Self.thumbHeight

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Capsule(style: .continuous)
                .fill(
                    isDragging
                        ? Color.white.opacity(0.32)
                        : Color.white.opacity(0.92)
                )
                .frame(width: width, height: height)
                .glassEffect(
                    isDragging
                        ? .clear
                        : .regular.tint(.white.opacity(0.85)),
                    in: Capsule(style: .continuous)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isDragging ? 0.85 : 0.98),
                                    Color.black.opacity(colorScheme == .dark ? 0.22 : 0.12)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.65
                        )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.16),
                    radius: isDragging ? 3.2 : 1.8,
                    x: 0,
                    y: isDragging ? 1.5 : 0.9
                )
                .animation(.spring(response: 0.24, dampingFraction: 0.72), value: isDragging)
        } else {
            fallbackThumb(width: width, height: height)
        }
        #else
        fallbackThumb(width: width, height: height)
        #endif
    }

    private func fallbackThumb(width: CGFloat, height: CGFloat) -> some View {
        Capsule(style: .continuous)
            .fill(Color.white)
            .frame(width: width, height: height)
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark
                            ? Color.black.opacity(0.28)
                            : Color.black.opacity(0.16),
                        lineWidth: 0.5
                    )
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.32 : 0.14),
                radius: isDragging ? 2.4 : 1.5,
                x: 0,
                y: 0.75
            )
            .animation(.easeOut(duration: 0.14), value: isDragging)
    }

    @ViewBuilder
    private func trackView(totalWidth: CGFloat, fillWidth: CGFloat) -> some View {
        switch trackStyle {
        case .accent:
            let unfilled = colorScheme == .dark
                ? Color.white.opacity(0.20)
                : Color.black.opacity(0.18)

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(unfilled)
                    .frame(width: totalWidth, height: Self.trackHeight)

                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: max(0, min(totalWidth, fillWidth)), height: Self.trackHeight)
            }
            .clipShape(Capsule(style: .continuous))
            .frame(height: Self.trackHeight)

        case .kelvinGradient:
            Capsule(style: .continuous)
                .fill(Self.kelvinGradient)
                .frame(height: Self.trackHeight)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(0.16)
                                : Color.black.opacity(0.12),
                            lineWidth: 0.5
                        )
                )
        }
    }
}

// MARK: - Simple Preset Pills (Warm / Neutral / Cool)

struct KelvinPresetRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    let currentKelvin: Int
    let onSelect: (Int) -> Void

    @State private var hoveredKelvin: Int?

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
        .animation(.easeInOut(duration: 0.18), value: currentKelvin)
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
