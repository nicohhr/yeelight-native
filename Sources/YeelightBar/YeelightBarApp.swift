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

/// Transparent root container for the borderless Liquid Glass panel.
/// Renders a rounded outer shadow masked outside the glass card so `p.hasShadow = false`
/// avoids macOS 26's rectangular borderless-window shadow/stroke artifact at the corners.
private final class GlassPanelRootView: NSView {
    static let padLeft: CGFloat = 24
    static let padRight: CGFloat = 24
    static let padTop: CGFloat = 6
    static let padBottom: CGFloat = 28

    private let cornerRadius: CGFloat
    private let shadowHostLayer = CALayer()
    private let shadowCasterLayer = CALayer()
    private let shadowMaskLayer = CAShapeLayer()

    init(glassView: NSView, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        shadowHostLayer.masksToBounds = false
        shadowMaskLayer.fillRule = .evenOdd
        shadowHostLayer.mask = shadowMaskLayer

        shadowCasterLayer.backgroundColor = NSColor.clear.cgColor
        shadowCasterLayer.shadowColor = NSColor.black.cgColor
        shadowCasterLayer.shadowOpacity = 0.28
        shadowCasterLayer.shadowRadius = 14
        shadowCasterLayer.shadowOffset = CGSize(width: 0, height: -6)
        shadowHostLayer.addSublayer(shadowCasterLayer)
        layer?.addSublayer(shadowHostLayer)

        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)
        NSLayoutConstraint.activate([
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.padLeft),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.padRight),
            glassView.topAnchor.constraint(equalTo: topAnchor, constant: Self.padTop),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.padBottom)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateShadowAppearance(isDark: Bool) {
        shadowCasterLayer.shadowOpacity = isDark ? 0.44 : 0.24
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        shadowHostLayer.frame = bounds
        shadowCasterLayer.frame = bounds
        shadowMaskLayer.frame = bounds

        let cardRect = NSRect(
            x: Self.padLeft,
            y: Self.padBottom,
            width: max(0, bounds.width - Self.padLeft - Self.padRight),
            height: max(0, bounds.height - Self.padTop - Self.padBottom)
        )
        let cardPath = CGPath(
            roundedRect: cardRect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
        shadowCasterLayer.shadowPath = cardPath

        let cutout = CGMutablePath()
        cutout.addRect(bounds)
        cutout.addPath(cardPath)
        shadowMaskLayer.path = cutout

        CATransaction.commit()
    }
}

/// Borderless keyable floating panel matching macOS 26/27 Control Center & Sound menu panels.
private final class LiquidGlassPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        orderOut(sender)
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var panel: LiquidGlassPanel?
    private var hostingView: NSHostingView<PopoverContentView>?
    private var glassContainerView: NSView?
    private var panelRootView: GlassPanelRootView?
    private var vm: LightBarViewModel?
    private var globalMonitor: Any?
    private var localMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--render-snapshot"), idx + 1 < args.count {
            let outputPath = args[idx + 1]
            let isLight = args.contains("--light")
            let deskOn = !args.contains("--desk-off")
            let expandColor = args.contains("--expand-color")
            renderSnapshot(to: outputPath, isLight: isLight, deskOn: deskOn, expandColor: expandColor)
            NSApplication.shared.terminate(nil)
            return
        }

        let viewModel = LightBarViewModel(autoConnect: true)
        self.vm = viewModel

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Yeelight Bar Pro"
        }
        self.statusItem = item

        buildPanel(viewModel: viewModel)
        observeMenuBarIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeMonitors()
    }

    private func buildPanel(viewModel: LightBarViewModel) {
        let rootView = PopoverContentView(vm: viewModel) { [weak self] in
            self?.relayoutPanel(animated: true)
        }
        let host = NSHostingView(rootView: rootView)
        host.translatesAutoresizingMaskIntoConstraints = false
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        self.hostingView = host

        let initialSize = host.fittingSize
        let initialOuterSize = NSSize(
            width: ceil(initialSize.width) + GlassPanelRootView.padLeft + GlassPanelRootView.padRight,
            height: ceil(initialSize.height) + GlassPanelRootView.padTop + GlassPanelRootView.padBottom
        )
        let p = LiquidGlassPanel(
            contentRect: NSRect(origin: .zero, size: initialOuterSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        // Disable WindowServer's rectangular borderless shadow/stroke; GlassPanelRootView renders
        // an exact rounded drop shadow masked cleanly outside the Liquid Glass card.
        p.hasShadow = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.delegate = self

        let glassView: NSView
        let radius: CGFloat
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 22
            glass.style = .regular
            glass.contentView = host
            glassView = glass
            radius = 22
        } else {
            let vfx = NSVisualEffectView()
            vfx.material = .popover
            vfx.blendingMode = .behindWindow
            vfx.state = .active
            vfx.wantsLayer = true
            vfx.layer?.cornerRadius = 18
            vfx.layer?.masksToBounds = true
            vfx.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: vfx.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: vfx.trailingAnchor),
                host.topAnchor.constraint(equalTo: vfx.topAnchor),
                host.bottomAnchor.constraint(equalTo: vfx.bottomAnchor)
            ])
            glassView = vfx
            radius = 18
        }

        let rootContainer = GlassPanelRootView(glassView: glassView, cornerRadius: radius)
        p.contentView = rootContainer
        self.glassContainerView = glassView
        self.panelRootView = rootContainer

        self.panel = p
        syncPanelAppearance()
    }

    private func syncPanelAppearance() {
        // Clear any pinned appearance before reading NSApp's live effectiveAppearance (handles macOS Auto Dark/Light mode)
        panel?.appearance = nil
        hostingView?.appearance = nil
        glassContainerView?.appearance = nil
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        panel?.appearance = appearance
        hostingView?.appearance = appearance
        glassContainerView?.appearance = appearance
        panelRootView?.updateShadowAppearance(isDark: isDark)
        if #available(macOS 26.0, *), let glass = glassContainerView as? NSGlassEffectView {
            glass.tintColor = isDark ? NSColor(white: 0.14, alpha: 0.56) : nil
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

    @objc private func togglePanel(_ sender: AnyObject?) {
        guard let panel else { return }
        if panel.isVisible {
            closePanel()
        } else {
            openPanel()
        }
    }

    private func openPanel() {
        guard let panel, let button = statusItem?.button, let buttonWindow = button.window else { return }
        syncPanelAppearance()
        let frame = computePanelFrame(anchorButton: button, anchorWindow: buttonWindow)
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(nil)
        statusItem?.button?.highlight(true)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        installMonitors()
    }

    private func closePanel() {
        guard let panel else { return }
        removeMonitors()
        statusItem?.button?.highlight(false)
        panel.orderOut(nil)
    }

    private func relayoutPanel(animated: Bool) {
        guard let panel, panel.isVisible, let button = statusItem?.button, let buttonWindow = button.window else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            let target = self.computePanelFrame(anchorButton: button, anchorWindow: buttonWindow)
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    panel.animator().setFrame(target, display: true)
                }
            } else {
                panel.setFrame(target, display: true)
            }
        }
    }

    private func computePanelFrame(anchorButton: NSStatusBarButton, anchorWindow: NSWindow) -> NSRect {
        let size = hostingView?.fittingSize ?? NSSize(width: 336, height: 420)
        let cardWidth = ceil(size.width)
        let cardHeight = ceil(size.height)
        let buttonInWindow = anchorButton.convert(anchorButton.bounds, to: nil)
        let buttonOnScreen = anchorWindow.convertToScreen(buttonInWindow)
        let screenFrame = anchorWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let margin: CGFloat = 8
        let gapBelowBar: CGFloat = 6

        var cardX = buttonOnScreen.midX - cardWidth / 2
        cardX = min(max(screenFrame.minX + margin, cardX), screenFrame.maxX - cardWidth - margin)
        let cardY = buttonOnScreen.minY - cardHeight - gapBelowBar

        return NSRect(
            x: round(cardX - GlassPanelRootView.padLeft),
            y: round(cardY - GlassPanelRootView.padBottom),
            width: cardWidth + GlassPanelRootView.padLeft + GlassPanelRootView.padRight,
            height: cardHeight + GlassPanelRootView.padTop + GlassPanelRootView.padBottom
        )
    }

    private func installMonitors() {
        removeMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closePanel()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.type == .keyDown && event.keyCode == 53 {
                self.closePanel()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if event.window == panel, let glass = self.glassContainerView {
                    let pt = glass.convert(event.locationInWindow, from: nil)
                    if !glass.bounds.contains(pt) {
                        self.closePanel()
                        return nil
                    }
                } else if event.window != panel,
                          event.window != self.statusItem?.button?.window {
                    self.closePanel()
                }
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Keep panel open while its own native AppKit Menu is tracking, close when switching apps
        if panel?.isVisible == true && NSApp.isActive == false {
            closePanel()
        }
    }

    // MARK: - Visual Verification Snapshot

    private func renderSnapshot(to path: String, isLight: Bool, deskOn: Bool, expandColor: Bool) {
        let previewVM = LightBarViewModel(autoConnect: false)
        previewVM.connection = .connected(
            YeelightDevice(id: "0x00000000305a6ef0", ip: "192.168.100.17", model: "lamp15", firmware: "38")
        )
        previewVM.frontOn = deskOn
        previewVM.frontBrightness = 80
        previewVM.frontTemperature = 4000
        previewVM.backOn = true
        previewVM.backBrightness = 72
        previewVM.isColorExpanded = expandColor
        previewVM.selectBackHex(deskOn ? "#bd93f9" : "#a2d399", immediate: false)

        let appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
        let content = PopoverContentView(vm: previewVM, onHeightChange: {})
            .environment(\.colorScheme, isLight ? .light : .dark)

        let host = NSHostingView(rootView: content)
        host.appearance = appearance
        let contentSize = host.fittingSize
        host.frame = NSRect(origin: .zero, size: contentSize)

        let outerSize = NSSize(
            width: ceil(contentSize.width) + GlassPanelRootView.padLeft + GlassPanelRootView.padRight,
            height: ceil(contentSize.height) + GlassPanelRootView.padTop + GlassPanelRootView.padBottom
        )
        let backdrop = NSView(frame: NSRect(origin: .zero, size: outerSize))
        backdrop.appearance = appearance
        backdrop.wantsLayer = true
        backdrop.layer?.backgroundColor = (isLight ? NSColor(white: 0.86, alpha: 1) : NSColor(red: 0.11, green: 0.115, blue: 0.135, alpha: 1)).cgColor

        let glassContainer: NSView
        let radius: CGFloat
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.appearance = appearance
            glass.cornerRadius = 22
            glass.style = .regular
            glass.tintColor = isLight ? nil : NSColor(white: 0.14, alpha: 0.56)
            glass.contentView = host
            glassContainer = glass
            radius = 22
        } else {
            let vfx = NSVisualEffectView()
            vfx.appearance = appearance
            vfx.material = .popover
            vfx.wantsLayer = true
            vfx.layer?.cornerRadius = 18
            vfx.layer?.masksToBounds = true
            vfx.addSubview(host)
            glassContainer = vfx
            radius = 18
        }

        let rootContainer = GlassPanelRootView(glassView: glassContainer, cornerRadius: radius)
        rootContainer.frame = backdrop.bounds
        rootContainer.updateShadowAppearance(isDark: !isLight)
        backdrop.addSubview(rootContainer)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: outerSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.contentView = backdrop
        window.layoutIfNeeded()
        backdrop.layoutSubtreeIfNeeded()

        appearance?.performAsCurrentDrawingAppearance {
            guard let rep = backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds) else { return }
            backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
        }
    }
}

// MARK: - Minimal, Single-Source-of-Truth Liquid Glass Panel Content

private struct PopoverContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var vm: LightBarViewModel
    let onHeightChange: () -> Void

    @State private var hexDraft: String = ""
    @State private var isOptionsHovered = false
    @State private var isColorHeaderHovered = false
    @FocusState private var isHexFocused: Bool

    private static let leadingIconWidth: CGFloat = 18
    private static let rowSpacing: CGFloat = 8
    private static let readoutWidth: CGFloat = 46

    private var primaryInk: Color {
        colorScheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.88)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color.white.opacity(0.58) : Color.black.opacity(0.55)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerSection
            heroSection

            Divider()
                .padding(.vertical, 1)

            deskSection

            Divider()
                .padding(.vertical, 1)

            ambientSection
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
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
        .onChange(of: vm.isColorExpanded) { _, _ in
            onHeightChange()
        }
    }

    // MARK: - Header (Title + Single Centralized Options Menu)

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Yeelight Bar Pro")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(primaryInk)
                Text(vm.deviceSubtitle)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(secondaryInk)
            }

            Spacer()

            ZStack {
                Circle()
                    .fill(
                        isOptionsHovered
                            ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                            : Color.clear
                    )
                    .frame(width: 26, height: 26)

                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(secondaryInk)

                Menu {
                    Button("Rediscover Light Bar") {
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
            .onHover { isOptionsHovered = $0 }
            .help("Options")
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Pure Physical Light Bar Hero (Zero Text Duplication)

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

    // MARK: - Desk Section (Each Metric Shown Once)

    private var deskSection: some View {
        let controlsOpacity: Double = vm.isConnected ? 1.0 : 0.38

        return VStack(spacing: 8) {
            HStack {
                Text("Desk")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(secondaryInk)

                Spacer()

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

            VStack(spacing: 6) {
                HStack(spacing: Self.rowSpacing) {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(secondaryInk)
                        .frame(width: Self.leadingIconWidth)

                    GlassSlider(
                        value: vm.frontBrightness,
                        in: FrontLightState.minBrightness...FrontLightState.maxBrightness,
                        step: 1,
                        trackStyle: .accent,
                        onEditingChanged: { vm.isDraggingFront = $0 },
                        onChange: { vm.editFrontBrightness($0) }
                    )

                    Text("\(vm.frontBrightness)%")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(secondaryInk)
                        .frame(width: Self.readoutWidth, alignment: .trailing)
                }

                HStack(spacing: Self.rowSpacing) {
                    Image(systemName: "thermometer.medium")
                        .font(.system(size: 12.5))
                        .foregroundStyle(secondaryInk)
                        .frame(width: Self.leadingIconWidth)

                    GlassSlider(
                        value: vm.frontTemperature,
                        in: FrontLightState.minKelvin...FrontLightState.maxKelvin,
                        step: 100,
                        trackStyle: .kelvinGradient,
                        onEditingChanged: { vm.isDraggingFront = $0 },
                        onChange: { vm.editFrontTemperature($0, immediate: false) }
                    )

                    Text("\(String(vm.frontTemperature)) K")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(secondaryInk)
                        .frame(width: Self.readoutWidth, alignment: .trailing)
                }

                KelvinPresetRow(currentKelvin: vm.frontTemperature) { kelvin in
                    vm.editFrontTemperature(kelvin, immediate: true)
                }
                .padding(.top, 2)
            }
            .opacity(controlsOpacity)
            .disabled(!vm.isConnected)
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Ambient Section (Color Collapsed by Default, Zero Duplication)

    private var ambientSection: some View {
        let controlsOpacity: Double = vm.isConnected ? 1.0 : 0.38

        return VStack(spacing: 8) {
            HStack {
                Text("Ambient")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(secondaryInk)

                Spacer()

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
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(secondaryInk)
                        .frame(width: Self.leadingIconWidth)

                    GlassSlider(
                        value: vm.backBrightness,
                        in: 1...100,
                        step: 1,
                        trackStyle: .accent,
                        onEditingChanged: { vm.isDraggingBack = $0 },
                        onChange: { vm.editBackBrightness($0) }
                    )

                    Text("\(vm.backBrightness)%")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(secondaryInk)
                        .frame(width: Self.readoutWidth, alignment: .trailing)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        vm.isColorExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(vm.backColor)
                            .frame(width: 12, height: 12)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
                            )
                        Text("Color")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(primaryInk)
                        Spacer()
                        if !vm.isColorExpanded {
                            Text(vm.backHex)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(secondaryInk)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(secondaryInk)
                            .rotationEffect(.degrees(vm.isColorExpanded ? 0 : -90))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                isColorHeaderHovered
                                    ? (colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                                    : Color.clear
                            )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .onHover { isColorHeaderHovered = $0 }

                if vm.isColorExpanded {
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
                }
            }
            .opacity(controlsOpacity)
            .disabled(!vm.isConnected)
        }
        .padding(.horizontal, 2)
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
