import AppKit
import SwiftUI
import YeelightCore

@main
struct YeelightBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var vm = LightBarViewModel(autoConnect: !CommandLine.arguments.contains("--render-snapshot"))

    var body: some Scene {
        MenuBarExtra {
            PopoverContentView(vm: vm)
        } label: {
            Image(
                nsImage: MenuBarIconRenderer.render(
                    connected: vm.isConnected,
                    frontOn: vm.frontOn,
                    backOn: vm.backOn,
                    backRGB: vm.backRGB
                )
            )
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)

        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--render-snapshot"), idx + 1 < args.count {
            let outputPath = args[idx + 1]
            let isLight = args.contains("--light")
            let deskOn = !args.contains("--desk-off")
            renderSnapshot(to: outputPath, isLight: isLight, deskOn: deskOn)
            NSApplication.shared.terminate(nil)
        }
    }

    private func renderSnapshot(to path: String, isLight: Bool, deskOn: Bool) {
        let vm = LightBarViewModel(autoConnect: false)
        vm.connection = .connected(YeelightDevice(id: "0x00000000305a6ef0", ip: "192.168.100.17", model: "lamp15", firmware: "38"))
        vm.frontOn = deskOn
        vm.frontBrightness = 80
        vm.frontTemperature = 4000
        vm.backOn = true
        vm.backBrightness = 72
        vm.selectBackHex(deskOn ? "#bd93f9" : "#a2d399", immediate: false)

        let appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
        let rootView = PopoverContentView(vm: vm)
            .environment(\.colorScheme, isLight ? .light : .dark)
            .background(isLight ? Color(white: 0.94) : Color(red: 0.14, green: 0.145, blue: 0.17))

        let hosting = NSHostingView(rootView: rootView)
        hosting.appearance = appearance
        let fitting = hosting.fittingSize
        let size = NSSize(width: max(340, fitting.width), height: fitting.height)
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }
}

// MARK: - Popover Content

private struct PopoverContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var vm: LightBarViewModel

    @State private var isMenuHovered = false
    @State private var isColorHeaderHovered = false
    @State private var hexDraft: String = ""
    @FocusState private var isHexFocused: Bool

    private static let leadingIconWidth: CGFloat = 16
    private static let rowSpacing: CGFloat = 8
    private static let readoutWidth: CGFloat = 50

    private static let kelvinGradient = Gradient(stops: [
        .init(color: Color(red: 255.0 / 255.0, green: 202.0 / 255.0, blue: 135.0 / 255.0), location: 0.0), // #ffca87
        .init(color: Color(red: 255.0 / 255.0, green: 241.0 / 255.0, blue: 220.0 / 255.0), location: 0.5), // #fff1dc
        .init(color: Color(red: 209.0 / 255.0, green: 232.0 / 255.0, blue: 255.0 / 255.0), location: 1.0)  // #d1e8ff
    ])

    var body: some View {
        VStack(spacing: 10) {
            headerSection
            heroSection
            deskCard
            ambientCard
        }
        .padding(12)
        .frame(width: 340)
        .fixedSize(horizontal: true, vertical: true)
        .background(.ultraThinMaterial)
        .onAppear {
            hexDraft = vm.backHex
        }
        .onChange(of: vm.backHex) { _, newHex in
            if !isHexFocused {
                hexDraft = newHex
            }
        }
        .onChange(of: isHexFocused) { _, focused in
            if !focused {
                hexDraft = vm.backHex
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Yeelight Bar Pro")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(vm.deviceSubtitle)
                    .font(.system(size: 11, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                GlassCircleButton {
                    vm.reconnect(forceDiscover: !vm.isConnected)
                } label: {
                    SpinningRefreshIcon(isSpinning: vm.isSearching)
                }
                .help("Refresh connection")

                ZStack {
                    GlassCircleLabel(isHovered: isMenuHovered) {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Menu {
                        Button("Rediscover") {
                            vm.reconnect(forceDiscover: true)
                        }
                        Toggle(
                            "Launch at Login",
                            isOn: Binding(
                                get: { vm.launchAtLogin },
                                set: { _ in vm.toggleLaunchAtLogin() }
                            )
                        )
                        Divider()
                        Button("Quit YeelightBar") {
                            NSApplication.shared.terminate(nil)
                        }
                    } label: {
                        Color.clear
                            .frame(width: 26, height: 26)
                            .contentShape(Circle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 26, height: 26)
                    .focusEffectDisabled()
                }
                .onHover { isMenuHovered = $0 }
                .help("Options")
            }
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Hero

    private var heroSection: some View {
        StudioElevationView(
            connected: vm.isConnected,
            isDragging: vm.isDragging,
            frontOn: vm.frontOn,
            frontBrightness: vm.frontBrightness,
            frontTemperature: vm.frontTemperature,
            frontColor: vm.frontColor,
            backOn: vm.backOn,
            backBrightness: vm.backBrightness,
            backHex: vm.backHex,
            backColor: vm.backColor,
            onToggleBack: { vm.toggleBack() },
            onToggleFront: { vm.toggleFront() }
        )
    }

    // MARK: - Desk Card

    private var deskCard: some View {
        let controlsOpacity: Double = !vm.isConnected ? 0.4 : (vm.frontOn ? 1.0 : 0.5)

        return GlassCard(cornerRadius: 14) {
            VStack(spacing: 9) {
                // Header
                HStack(spacing: 8) {
                    Text("Desk")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    Spacer()

                    Text(vm.frontSummary)
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    Toggle(
                        "",
                        isOn: Binding(
                            get: { vm.frontOn },
                            set: { vm.setFrontPower($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!vm.isConnected)
                }

                // Sliders + Kelvin Ticks
                VStack(spacing: 7) {
                    // Brightness Row
                    HStack(spacing: Self.rowSpacing) {
                        Image(systemName: "sun.max")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: Self.leadingIconWidth)

                        GlassSlider(
                            value: Double(vm.frontBrightness),
                            in: Double(FrontLightState.minBrightness)...Double(FrontLightState.maxBrightness),
                            step: 1,
                            trackStyle: .filled(vm.frontColor),
                            onEditingChanged: { vm.isDraggingFront = $0 },
                            onChange: { vm.editFrontBrightness(Int($0.rounded())) }
                        )

                        Text("\(vm.frontBrightness)%")
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: Self.readoutWidth, alignment: .trailing)
                    }

                    // Temperature Row + Aligned Kelvin Ticks
                    VStack(spacing: 3) {
                        HStack(spacing: Self.rowSpacing) {
                            Image(systemName: "thermometer.medium")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: Self.leadingIconWidth)

                            GlassSlider(
                                value: Double(vm.frontTemperature),
                                in: Double(FrontLightState.minKelvin)...Double(FrontLightState.maxKelvin),
                                step: 100,
                                trackStyle: .gradient(Self.kelvinGradient),
                                onEditingChanged: { vm.isDraggingFront = $0 },
                                onChange: { vm.editFrontTemperature(Int($0.rounded()), immediate: false) }
                            )

                            Text("\(String(vm.frontTemperature)) K")
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: Self.readoutWidth, alignment: .trailing)
                        }

                        KelvinTickRow(currentKelvin: vm.frontTemperature) { kelvin in
                            vm.editFrontTemperature(kelvin, immediate: true)
                        }
                        .padding(.leading, Self.leadingIconWidth + Self.rowSpacing)
                        .padding(.trailing, Self.readoutWidth + Self.rowSpacing)
                    }
                }
                .compositingGroup()
                .opacity(controlsOpacity)
                .disabled(!vm.isConnected)
                .animation(.easeInOut(duration: 0.16), value: controlsOpacity)
            }
        }
    }

    // MARK: - Ambient Card

    private var ambientCard: some View {
        let controlsOpacity: Double = !vm.isConnected ? 0.4 : (vm.backOn ? 1.0 : 0.5)

        return GlassCard(cornerRadius: 14) {
            VStack(spacing: 9) {
                // Header
                HStack(spacing: 8) {
                    Text("Ambient")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    Spacer()

                    Text(vm.backSummary)
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    Toggle(
                        "",
                        isOn: Binding(
                            get: { vm.backOn },
                            set: { vm.setBackPower($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!vm.isConnected)
                }

                // Brightness Row
                HStack(spacing: Self.rowSpacing) {
                    Image(systemName: "sun.max")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: Self.leadingIconWidth)

                    GlassSlider(
                        value: Double(vm.backBrightness),
                        in: 1...100,
                        step: 1,
                        trackStyle: .filled(vm.backColor),
                        onEditingChanged: { vm.isDraggingBack = $0 },
                        onChange: { vm.editBackBrightness(Int($0.rounded())) }
                    )

                    Text("\(vm.backBrightness)%")
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: Self.readoutWidth, alignment: .trailing)
                }
                .compositingGroup()
                .opacity(controlsOpacity)
                .disabled(!vm.isConnected)
                .animation(.easeInOut(duration: 0.16), value: controlsOpacity)

                // Collapsible Color Disclosure Button
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        vm.isColorExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(vm.backColor)
                            .frame(width: 12, height: 12)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        colorScheme == .dark
                                            ? Color.white.opacity(0.32)
                                            : Color.black.opacity(0.18),
                                        lineWidth: 0.75
                                    )
                            )

                        Text("Color")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(vm.isColorExpanded ? 90 : 0))
                    }
                    .padding(.vertical, 3)
                    .padding(.horizontal, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                isColorHeaderHovered
                                    ? (colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04))
                                    : Color.clear
                            )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .onHover { isColorHeaderHovered = $0 }
                .opacity(controlsOpacity)

                // Collapsible Color Picker + Swatches + Hex Field
                if vm.isColorExpanded {
                    VStack(spacing: 9) {
                        HueSaturationField(
                            hue: vm.backHue,
                            saturation: vm.backSaturation,
                            currentColor: vm.backColor,
                            onEditingChanged: { vm.isDraggingBack = $0 },
                            onChange: { hue, sat in
                                vm.editBackHueSaturation(hue: hue, saturation: sat)
                            }
                        )

                        HStack(spacing: 8) {
                            HStack(spacing: 7) {
                                ForEach(ColorMath.ambientSwatches, id: \.self) { hex in
                                    swatchButton(hex: hex)
                                }
                            }

                            Spacer(minLength: 4)

                            hexTextField
                        }
                    }
                    .opacity(controlsOpacity)
                    .disabled(!vm.isConnected)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    // MARK: - Swatches & Hex Input

    private func swatchButton(hex: String) -> some View {
        let isSelected = vm.backHex.caseInsensitiveCompare(hex) == .orderedSame
        let color = ColorMath.swiftUIColor(hex: hex)

        return Button {
            vm.selectBackHex(hex, immediate: true)
            hexDraft = vm.backHex
        } label: {
            ZStack {
                Circle()
                    .fill(color)
                    .frame(width: 18, height: 18)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                colorScheme == .dark
                                    ? Color.white.opacity(0.24)
                                    : Color.black.opacity(0.16),
                                lineWidth: 0.75
                            )
                    )

                if isSelected {
                    Circle()
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.92) : Color.primary.opacity(0.75),
                            lineWidth: 1.6
                        )
                        .frame(width: 23, height: 23)
                }
            }
            .frame(width: 23, height: 23)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(hex.uppercased())
    }

    private var hexTextField: some View {
        TextField("#rrggbb", text: $hexDraft)
            .textFieldStyle(.plain)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .multilineTextAlignment(.center)
            .focused($isHexFocused)
            .frame(width: 72)
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        colorScheme == .dark
                            ? Color.white.opacity(0.07)
                            : Color.black.opacity(0.05)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isHexFocused
                            ? Color.accentColor.opacity(0.85)
                            : (colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)),
                        lineWidth: isHexFocused ? 1.2 : 0.75
                    )
            )
            .onSubmit {
                commitHexInput()
            }
            .onChange(of: hexDraft) { _, newValue in
                guard isHexFocused else { return }
                if let normalized = parseSixDigitHex(newValue) {
                    vm.selectBackHex(normalized, immediate: true)
                }
            }
    }

    private func commitHexInput() {
        if let rgb = YeelightCore.RGBColor(hexOrName: hexDraft) {
            vm.selectBackHex(rgb.hexString, immediate: true)
            hexDraft = vm.backHex
        } else {
            hexDraft = vm.backHex
        }
    }

    private func parseSixDigitHex(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard stripped.count == 6,
              stripped.allSatisfy({ $0.isHexDigit }),
              let rgb = YeelightCore.RGBColor(hexOrName: "#\(stripped)") else {
            return nil
        }
        return rgb.hexString
    }
}

// MARK: - Dynamic Menu Bar Icon (22 x 16)

@MainActor
private enum MenuBarIconRenderer {
    private struct CacheKey: Equatable {
        let connected: Bool
        let frontOn: Bool
        let backOn: Bool
        let backPacked: Int
    }

    private static var lastKey: CacheKey?
    private static var lastImage: NSImage?

    static func render(
        connected: Bool,
        frontOn: Bool,
        backOn: Bool,
        backRGB: YeelightCore.RGBColor
    ) -> NSImage {
        let key = CacheKey(
            connected: connected,
            frontOn: frontOn,
            backOn: backOn,
            backPacked: backOn ? backRGB.packed : 0
        )
        if key == lastKey, let cached = lastImage {
            return cached
        }

        let size = NSSize(width: 22, height: 16)
        let showColoredRays = connected && backOn && backRGB.hsv.saturation >= 18

        let image = NSImage(size: size, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }

            let baseAlpha: CGFloat = connected ? 1.0 : 0.4
            let monochromeColor = NSColor.labelColor.withAlphaComponent(baseAlpha)

            // 1. 3 Upward Ambient Rays (when Ambient Backlight is on)
            if connected && backOn {
                let rayColor: NSColor
                if showColoredRays {
                    rayColor = NSColor(
                        srgbRed: CGFloat(backRGB.r) / 255.0,
                        green: CGFloat(backRGB.g) / 255.0,
                        blue: CGFloat(backRGB.b) / 255.0,
                        alpha: 1.0
                    )
                } else {
                    rayColor = monochromeColor
                }

                ctx.saveGState()
                ctx.setStrokeColor(rayColor.cgColor)
                ctx.setLineWidth(1.55)
                ctx.setLineCap(.round)

                // Left ray
                ctx.move(to: CGPoint(x: 6.6, y: 4.5))
                ctx.addLine(to: CGPoint(x: 5.1, y: 1.6))

                // Center ray
                ctx.move(to: CGPoint(x: 11.0, y: 4.3))
                ctx.addLine(to: CGPoint(x: 11.0, y: 1.2))

                // Right ray
                ctx.move(to: CGPoint(x: 15.4, y: 4.5))
                ctx.addLine(to: CGPoint(x: 16.9, y: 1.6))

                ctx.strokePath()
                ctx.restoreGState()
            }

            // 2. Horizontal Light Bar
            ctx.saveGState()
            let barRect = CGRect(x: 3.0, y: 6.2, width: 16.0, height: 2.6)
            let barPath = CGPath(roundedRect: barRect, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil)
            ctx.addPath(barPath)
            ctx.setFillColor(monochromeColor.cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            // 3. Downward Beam Cone (when Front Desk Light is on)
            if connected && frontOn {
                ctx.saveGState()
                let cone = CGMutablePath()
                cone.move(to: CGPoint(x: 5.2, y: 9.7))
                cone.addLine(to: CGPoint(x: 16.8, y: 9.7))
                cone.addLine(to: CGPoint(x: 20.0, y: 15.0))
                cone.addLine(to: CGPoint(x: 2.0, y: 15.0))
                cone.closeSubpath()

                ctx.addPath(cone)
                ctx.clip()

                let topColor = NSColor.labelColor.withAlphaComponent(0.58 * baseAlpha).cgColor
                let bottomColor = NSColor.labelColor.withAlphaComponent(0.10 * baseAlpha).cgColor
                let colorSpace = CGColorSpaceCreateDeviceRGB()
                if let gradient = CGGradient(
                    colorsSpace: colorSpace,
                    colors: [topColor, bottomColor] as CFArray,
                    locations: [0.0, 1.0]
                ) {
                    ctx.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: 11.0, y: 9.7),
                        end: CGPoint(x: 11.0, y: 15.0),
                        options: []
                    )
                }
                ctx.restoreGState()
            }

            return true
        }

        image.isTemplate = !showColoredRays
        lastKey = key
        lastImage = image
        return image
    }
}
