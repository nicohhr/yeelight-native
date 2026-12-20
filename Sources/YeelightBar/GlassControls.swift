import SwiftUI

// MARK: - GlassCard

struct GlassCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    private let cornerRadius: CGFloat
    private let content: Content

    init(cornerRadius: CGFloat = 14, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(
                        colorScheme == .dark
                            ? Color.white.opacity(0.035)
                            : Color.white.opacity(0.46)
                    )
                }
            }
            .clipShape(shape)
            .overlay {
                // Subtle outer hairline border
                shape.strokeBorder(
                    colorScheme == .dark
                        ? Color.white.opacity(0.10)
                        : Color.black.opacity(0.08),
                    lineWidth: 0.75
                )
            }
            .overlay {
                // Top specular glass highlight
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(
                                color: colorScheme == .dark
                                    ? Color.white.opacity(0.24)
                                    : Color.white.opacity(0.90),
                                location: 0.0
                            ),
                            .init(
                                color: colorScheme == .dark
                                    ? Color.white.opacity(0.04)
                                    : Color.white.opacity(0.22),
                                location: 0.28
                            ),
                            .init(color: .clear, location: 0.55)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.0
                )
                .allowsHitTesting(false)
            }
            .shadow(
                color: colorScheme == .dark
                    ? Color.black.opacity(0.24)
                    : Color.black.opacity(0.05),
                radius: 6,
                x: 0,
                y: 2
            )
    }
}

// MARK: - Circular Glass Chrome

struct GlassCircleLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    let isHovered: Bool
    let content: AnyView

    init<V: View>(isHovered: Bool = false, @ViewBuilder content: () -> V) {
        self.isHovered = isHovered
        self.content = AnyView(content())
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
            Circle()
                .fill(
                    colorScheme == .dark
                        ? Color.white.opacity(isHovered ? 0.12 : 0.05)
                        : Color.white.opacity(isHovered ? 0.85 : 0.58)
                )
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            colorScheme == .dark ? Color.white.opacity(0.24) : Color.white.opacity(0.95),
                            colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.10)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            content
        }
        .frame(width: 26, height: 26)
        .shadow(
            color: colorScheme == .dark ? Color.black.opacity(0.22) : Color.black.opacity(0.06),
            radius: 3,
            x: 0,
            y: 1
        )
    }
}

struct GlassCircleButton<Label: View>: View {
    let action: () -> Void
    let label: Label
    @State private var isHovered = false

    init(action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
    }

    var body: some View {
        Button(action: action) {
            GlassCircleLabel(isHovered: isHovered) {
                label
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

struct SpinningRefreshIcon: View {
    let isSpinning: Bool
    @State private var angle: Double = 0

    var body: some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(angle))
            .onAppear {
                updateSpin(isSpinning)
            }
            .onChange(of: isSpinning) { _, spinning in
                updateSpin(spinning)
            }
    }

    private func updateSpin(_ spinning: Bool) {
        if spinning {
            angle = 0
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                angle = 360
            }
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                angle = 0
            }
        }
    }
}

// MARK: - GlassSlider

enum GlassSliderTrackStyle {
    case filled(Color)
    case gradient(Gradient)
}

struct GlassSlider: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let trackStyle: GlassSliderTrackStyle
    let onEditingChanged: (Bool) -> Void
    let onChange: (Double) -> Void

    @State private var isDragging = false
    @State private var isHovered = false

    static let thumbWidth: CGFloat = 30
    static let thumbHeight: CGFloat = 20
    private static let trackHeight: CGFloat = 8

    init(
        value: Double,
        in range: ClosedRange<Double>,
        step: Double = 1,
        trackStyle: GlassSliderTrackStyle,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onChange: @escaping (Double) -> Void
    ) {
        self.value = value
        self.range = range
        self.step = step
        self.trackStyle = trackStyle
        self.onEditingChanged = onEditingChanged
        self.onChange = onChange
    }

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        let clamped = max(range.lowerBound, min(range.upperBound, value))
        return (clamped - range.lowerBound) / span
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(Self.thumbWidth, geo.size.width)
            let usableWidth = max(1, width - Self.thumbWidth)
            let thumbCenterX = (Self.thumbWidth / 2) + CGFloat(fraction) * usableWidth
            let trackShape = Capsule(style: .continuous)

            ZStack(alignment: .leading) {
                // Track trough
                trackShape
                    .fill(
                        colorScheme == .dark
                            ? Color.white.opacity(0.10)
                            : Color.black.opacity(0.08)
                    )
                    .frame(height: Self.trackHeight)

                // Active track fill or full gradient
                switch trackStyle {
                case .filled(let fillColor):
                    trackShape
                        .fill(
                            LinearGradient(
                                colors: [fillColor.opacity(0.86), fillColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(
                            width: max(Self.trackHeight, thumbCenterX),
                            height: Self.trackHeight
                        )
                        .overlay(
                            trackShape
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                        )

                case .gradient(let gradient):
                    trackShape
                        .fill(
                            LinearGradient(
                                gradient: gradient,
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: Self.trackHeight)
                }

                // Subtle track inner rim for definition in both Light & Dark Mode
                trackShape
                    .strokeBorder(
                        colorScheme == .dark
                            ? Color.white.opacity(0.12)
                            : Color.black.opacity(0.12),
                        lineWidth: 0.6
                    )
                    .frame(height: Self.trackHeight)

                // Studio Glass pill thumb (30 x 20)
                pillThumb
                    .position(x: thumbCenterX, y: geo.size.height / 2)
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard isEnabled else { return }
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let rawFraction = (gesture.location.x - Self.thumbWidth / 2) / usableWidth
                        let clampedFraction = max(0, min(1, Double(rawFraction)))
                        let rawValue = range.lowerBound + clampedFraction * (range.upperBound - range.lowerBound)
                        let steppedValue = quantized(rawValue)
                        onChange(steppedValue)
                    }
                    .onEnded { _ in
                        guard isDragging else { return }
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityValue("\(Int(value.rounded()))")
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            let delta = max(step, 1)
            switch direction {
            case .increment:
                onChange(quantized(min(range.upperBound, value + delta)))
            case .decrement:
                onChange(quantized(max(range.lowerBound, value - delta)))
            @unknown default:
                break
            }
        }
    }

    private var pillThumb: some View {
        let pill = Capsule(style: .continuous)
        return ZStack {
            pill
                .fill(
                    colorScheme == .dark
                        ? LinearGradient(
                            colors: [
                                Color.white.opacity(isDragging ? 0.98 : 0.90),
                                Color.white.opacity(isDragging ? 0.82 : 0.72)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        : LinearGradient(
                            colors: [
                                Color.white,
                                Color(white: 0.95)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                )
            pill
                .strokeBorder(
                    colorScheme == .dark
                        ? Color.white.opacity(0.65)
                        : Color.black.opacity(0.14),
                    lineWidth: 0.75
                )
            // Subtle center grip specular sheen
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.65), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .padding(1.5)
        }
        .frame(width: Self.thumbWidth, height: Self.thumbHeight)
        .scaleEffect(isDragging ? 1.04 : (isHovered ? 1.015 : 1.0))
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.18),
            radius: isDragging ? 4 : 2.5,
            x: 0,
            y: 1
        )
        .animation(.easeOut(duration: 0.12), value: isDragging)
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    private func quantized(_ raw: Double) -> Double {
        guard step > 0 else {
            return max(range.lowerBound, min(range.upperBound, raw))
        }
        let snapped = (raw / step).rounded() * step
        return max(range.lowerBound, min(range.upperBound, snapped))
    }
}

// MARK: - KelvinTickRow

struct KelvinTickRow: View {
    @Environment(\.isEnabled) private var isEnabled

    let currentKelvin: Int
    let onSelect: (Int) -> Void

    @State private var hoveredKelvin: Int?

    private struct Stop {
        let title: String
        let kelvin: Int
        let fraction: Double
    }

    private static let stops: [Stop] = [
        Stop(title: "Warm", kelvin: 2700, fraction: 0.0),
        Stop(title: "Neutral", kelvin: 4000, fraction: (4000.0 - 2700.0) / 3800.0),
        Stop(title: "Cool", kelvin: 6500, fraction: 1.0)
    ]

    var body: some View {
        GeometryReader { geo in
            let width = max(GlassSlider.thumbWidth, geo.size.width)
            let usable = max(1, width - GlassSlider.thumbWidth)
            let neutralX = (GlassSlider.thumbWidth / 2) + CGFloat(Self.stops[1].fraction) * usable

            ZStack(alignment: .top) {
                // Subtle aligned tick marks matching exact thumb centers
                ForEach(Self.stops, id: \.kelvin) { stop in
                    let x = (GlassSlider.thumbWidth / 2) + CGFloat(stop.fraction) * usable
                    let active = isSelected(stop.kelvin)
                    Capsule()
                        .fill(active ? ColorMath.kelvinColor(stop.kelvin) : Color.secondary.opacity(0.35))
                        .frame(width: active ? 2 : 1, height: 3.5)
                        .position(x: x, y: 2)
                }

                // Left: Warm 2700K
                HStack {
                    tickButton(Self.stops[0], alignment: .leading)
                    Spacer()
                }
                .padding(.top, 5)

                // ~34%: Neutral 4000K centered on its exact thumb position
                tickButton(Self.stops[1], alignment: .center)
                    .fixedSize()
                    .position(x: neutralX, y: 16.5)

                // Right: Cool 6500K
                HStack {
                    Spacer()
                    tickButton(Self.stops[2], alignment: .trailing)
                }
                .padding(.top, 5)
            }
        }
        .frame(height: 27)
    }

    private func isSelected(_ kelvin: Int) -> Bool {
        abs(currentKelvin - kelvin) <= 50
    }

    private func tickButton(_ stop: Stop, alignment: HorizontalAlignment) -> some View {
        let selected = isSelected(stop.kelvin)
        let hovered = hoveredKelvin == stop.kelvin

        return Button {
            guard isEnabled else { return }
            onSelect(stop.kelvin)
        } label: {
            VStack(alignment: alignment, spacing: 0.5) {
                Text(stop.title)
                    .font(.system(size: 9.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected || hovered ? .primary : .secondary)
                Text("\(stop.kelvin)K")
                    .font(.system(size: 8.5, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(selected ? .secondary : .tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(stop.title) \(stop.kelvin)K")
        .onHover { isOver in
            hoveredKelvin = isOver ? stop.kelvin : (hoveredKelvin == stop.kelvin ? nil : hoveredKelvin)
        }
    }
}

// MARK: - HueSaturationField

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
                // Horizontal rainbow hue + vivid top to soft white bottom (cached via Metal drawingGroup)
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
                        colorScheme == .dark
                            ? Color.white.opacity(0.16)
                            : Color.black.opacity(0.12),
                        lineWidth: 0.75
                    )
                )

                // Live draggable glass-ring reticle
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
        .frame(height: 104)
    }

    private var reticle: some View {
        let diameter: CGFloat = isDragging ? 21 : 18
        return ZStack {
            Circle()
                .fill(currentColor)
                .padding(2.5)
            Circle()
                .strokeBorder(Color.white.opacity(0.95), lineWidth: 2.2)
            Circle()
                .strokeBorder(Color.black.opacity(0.32), lineWidth: 0.65)
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: Color.black.opacity(0.35), radius: 3, x: 0, y: 1)
        .animation(.easeOut(duration: 0.12), value: isDragging)
    }
}
