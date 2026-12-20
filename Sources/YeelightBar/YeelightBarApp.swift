import AppKit
import Observation
import SwiftUI
import YeelightCore

@main
struct YeelightBarMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var vm: LightBarViewModel?
    private var eventMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--render-snapshot"), idx + 1 < args.count {
            let outputPath = args[idx + 1]
            let isLight = args.contains("--light")
            let deskOn = !args.contains("--desk-off")
            renderSnapshot(to: outputPath, isLight: isLight, deskOn: deskOn)
            NSApplication.shared.terminate(nil)
            return
        }

        let viewModel = LightBarViewModel(autoConnect: true)
        self.vm = viewModel

        // Native AppKit NSStatusItem + NSPopover guarantees genuine macOS rounded corners,
        // native Liquid Glass / vibrancy popover chrome, smooth dynamic sizing, and zero focus-ring bugs.
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Yeelight Bar Pro"
        }
        self.statusItem = item

        let hostingController = NSHostingController(rootView: PopoverContentView(vm: viewModel))
        hostingController.sizingOptions = [.preferredContentSize]

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = hostingController
        pop.delegate = self
        self.popover = pop

        observeMenuBarIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    private func observeMenuBarIcon() {
        guard let vm else { return }
        withObservationTracking {
            let icon = MenuBarIconRenderer.render(
                connected: vm.isConnected,
                frontOn: vm.frontOn,
                backOn: vm.backOn,
                backRGB: vm.backRGB
            )
            statusItem?.button?.image = icon
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observeMenuBarIcon()
            }
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let popover, let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Make popover key without forcing a focus ring onto the top-right refresh button
        popover.contentViewController?.view.window?.makeKey()
        popover.contentViewController?.view.window?.makeFirstResponder(nil)
    }

    func popoverWillShow(_ notification: Notification) {
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                if let pop = self?.popover, pop.isShown {
                    pop.performClose(nil)
                }
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    // MARK: - Visual Verification Snapshot

    private func renderSnapshot(to path: String, isLight: Bool, deskOn: Bool) {
        let previewVM = LightBarViewModel(autoConnect: false)
        previewVM.connection = .connected(
            YeelightDevice(id: "0x00000000305a6ef0", ip: "192.168.100.17", model: "lamp15", firmware: "38")
        )
        previewVM.frontOn = deskOn
        previewVM.frontBrightness = 80
        previewVM.frontTemperature = 4000
        previewVM.backOn = true
        previewVM.backBrightness = 72
        previewVM.selectBackHex(deskOn ? "#bd93f9" : "#a2d399", immediate: false)

        let appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
        let popoverContent = PopoverContentView(vm: previewVM)
            .environment(\.colorScheme, isLight ? .light : .dark)

        let framed = ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isLight ? Color(white: 0.96) : Color(red: 0.145, green: 0.148, blue: 0.165))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            isLight ? Color.black.opacity(0.12) : Color.white.opacity(0.16),
                            lineWidth: 0.75
                        )
                )
                .shadow(color: .black.opacity(isLight ? 0.18 : 0.45), radius: 18, x: 0, y: 8)
            popoverContent
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .padding(24)
        .background(isLight ? Color(white: 0.88) : Color(red: 0.08, green: 0.085, blue: 0.11))

        let hosting = NSHostingView(rootView: framed)
        hosting.appearance = appearance
        let size = hosting.fittingSize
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

// MARK: - Native Popover Content

private struct PopoverContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var vm: LightBarViewModel

    @State private var hexDraft: String = ""
    @FocusState private var isHexFocused: Bool

    private static let leadingIconWidth: CGFloat = 16
    private static let rowSpacing: CGFloat = 8
    private static let readoutWidth: CGFloat = 46

    var body: some View {
        // Zero custom outer background: native NSPopover provides macOS rounded corners,
        // Liquid Glass / vibrancy chrome, and dynamic shadow natively.
        VStack(spacing: 12) {
            headerSection
            heroSection
            deskSection
            ambientSection
        }
        .padding(14)
        .frame(width: 336)
        .fixedSize(horizontal: true, vertical: true)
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
                Text(vm.deviceSubtitle)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    vm.reconnect(forceDiscover: !vm.isConnected)
                } label: {
                    SpinningRefreshIcon(isSpinning: vm.isSearching)
                        .frame(width: 24, height: 24)
                        .background(
                            Circle()
                                .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 0.5)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("Refresh connection")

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
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 16, height: 16)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 0.5)
                )
                .fixedSize()
                .focusEffectDisabled()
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

    // MARK: - Desk Section (Native macOS Slider + Switch)

    private var deskSection: some View {
        let controlsOpacity: Double = !vm.isConnected ? 0.4 : (vm.frontOn ? 1.0 : 0.52)

        return NativeSectionCard {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text("Desk")
                        .font(.system(size: 13, weight: .semibold))

                    Spacer()

                    Text(vm.frontSummary)
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    Toggle(
                        "Desk light",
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

                VStack(spacing: 8) {
                    HStack(spacing: Self.rowSpacing) {
                        Image(systemName: "sun.max")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: Self.leadingIconWidth)

                        Slider(
                            value: Binding(
                                get: { Double(vm.frontBrightness) },
                                set: { vm.editFrontBrightness(Int($0.rounded())) }
                            ),
                            in: Double(FrontLightState.minBrightness)...Double(FrontLightState.maxBrightness),
                            onEditingChanged: { vm.isDraggingFront = $0 }
                        )
                        .tint(vm.frontColor)
                        .controlSize(.small)

                        Text("\(vm.frontBrightness)%")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: Self.readoutWidth, alignment: .trailing)
                    }

                    HStack(spacing: Self.rowSpacing) {
                        Image(systemName: "thermometer.medium")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: Self.leadingIconWidth)

                        Slider(
                            value: Binding(
                                get: { Double(vm.frontTemperature) },
                                set: {
                                    let snapped = Int(($0 / 100.0).rounded()) * 100
                                    vm.editFrontTemperature(snapped, immediate: false)
                                }
                            ),
                            in: Double(FrontLightState.minKelvin)...Double(FrontLightState.maxKelvin),
                            onEditingChanged: { vm.isDraggingFront = $0 }
                        )
                        .tint(vm.frontColor)
                        .controlSize(.small)

                        Text("\(String(vm.frontTemperature)) K")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: Self.readoutWidth, alignment: .trailing)
                    }

                    KelvinPresetRow(currentKelvin: vm.frontTemperature) { kelvin in
                        vm.editFrontTemperature(kelvin, immediate: true)
                    }
                }
                .compositingGroup()
                .opacity(controlsOpacity)
                .disabled(!vm.isConnected)
                .animation(.easeInOut(duration: 0.15), value: controlsOpacity)
            }
        }
    }

    // MARK: - Ambient Section (Native macOS Slider + Switch + DisclosureGroup)

    private var ambientSection: some View {
        let controlsOpacity: Double = !vm.isConnected ? 0.4 : (vm.backOn ? 1.0 : 0.52)

        return NativeSectionCard {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text("Ambient")
                        .font(.system(size: 13, weight: .semibold))

                    Spacer()

                    Text(vm.backSummary)
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    Toggle(
                        "Ambient light",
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

                VStack(spacing: 8) {
                    HStack(spacing: Self.rowSpacing) {
                        Image(systemName: "sun.max")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: Self.leadingIconWidth)

                        Slider(
                            value: Binding(
                                get: { Double(vm.backBrightness) },
                                set: { vm.editBackBrightness(Int($0.rounded())) }
                            ),
                            in: 1...100,
                            onEditingChanged: { vm.isDraggingBack = $0 }
                        )
                        .tint(vm.backColor)
                        .controlSize(.small)

                        Text("\(vm.backBrightness)%")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: Self.readoutWidth, alignment: .trailing)
                    }

                    DisclosureGroup(isExpanded: $vm.isColorExpanded) {
                        VStack(spacing: 8) {
                            HueSaturationField(
                                hue: vm.backHue,
                                saturation: vm.backSaturation,
                                currentColor: vm.backColor,
                                onEditingChanged: { vm.isDraggingBack = $0 },
                                onChange: { hue, sat in
                                    vm.editBackHueSaturation(hue: hue, saturation: sat)
                                }
                            )
                            .padding(.top, 6)

                            HStack(spacing: 6) {
                                HStack(spacing: 6) {
                                    ForEach(ColorMath.ambientSwatches, id: \.self) { hex in
                                        swatchButton(hex: hex)
                                    }
                                }

                                Spacer(minLength: 4)

                                hexTextField
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(vm.backColor)
                                .frame(width: 11, height: 11)
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            Color(nsColor: .separatorColor).opacity(0.6),
                                            lineWidth: 0.5
                                        )
                                )
                            Text("Color")
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                    .focusEffectDisabled()
                }
                .compositingGroup()
                .opacity(controlsOpacity)
                .disabled(!vm.isConnected)
                .animation(.easeInOut(duration: 0.15), value: controlsOpacity)
            }
        }
    }

    // MARK: - Swatches & Native Hex Input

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
                                lineWidth: 0.6
                            )
                    )

                if isSelected {
                    Circle()
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.92) : Color.primary.opacity(0.75),
                            lineWidth: 1.5
                        )
                        .frame(width: 22, height: 22)
                }
            }
            .frame(width: 22, height: 22)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(hex.uppercased())
    }

    private var hexTextField: some View {
        TextField("#rrggbb", text: $hexDraft)
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .multilineTextAlignment(.center)
            .focused($isHexFocused)
            .frame(width: 76)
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

// MARK: - Dynamic Menu Bar Icon (22 x 16, Memoized)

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

                ctx.move(to: CGPoint(x: 6.6, y: 4.5))
                ctx.addLine(to: CGPoint(x: 5.1, y: 1.6))

                ctx.move(to: CGPoint(x: 11.0, y: 4.3))
                ctx.addLine(to: CGPoint(x: 11.0, y: 1.2))

                ctx.move(to: CGPoint(x: 15.4, y: 4.5))
                ctx.addLine(to: CGPoint(x: 16.9, y: 1.6))

                ctx.strokePath()
                ctx.restoreGState()
            }

            ctx.saveGState()
            let barRect = CGRect(x: 3.0, y: 6.2, width: 16.0, height: 2.6)
            let barPath = CGPath(roundedRect: barRect, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil)
            ctx.addPath(barPath)
            ctx.setFillColor(monochromeColor.cgColor)
            ctx.fillPath()
            ctx.restoreGState()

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
