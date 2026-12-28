import AppKit
import Observation
import SwiftUI
import YeelightCore

@main
struct YeelightNativeMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

/// Transparent root container for the borderless Liquid Glass panel.
/// Keeps the card pinned to the top edge and smoothly grows/shrinks ONLY its bottom edge
/// via a critically-damped spring on `CADisplayLink`, so the window never resizes,
/// top controls never shift or flicker, and the rounded outer shadow stays locked at 120fps.
private final class GlassPanelRootView: NSView {
    static let padLeft: CGFloat = 64
    static let padRight: CGFloat = 64
    static let padTop: CGFloat = 6
    static let padBottom: CGFloat = 72

    private let glassView: NSView
    private let cornerRadius: CGFloat
    private let glassHeightConstraint: NSLayoutConstraint
    private let shadowHostLayer = CALayer()
    private let keyShadowLayer = CALayer()
    private let contactShadowLayer = CALayer()
    private let shadowMaskLayer = CAShapeLayer()

    private var currentHeight: CGFloat
    private var targetHeight: CGFloat
    private var velocity: CGFloat = 0
    private var heightDisplayLink: CADisplayLink?

    init(glassView: NSView, cornerRadius: CGFloat, initialHeight: CGFloat) {
        self.glassView = glassView
        self.cornerRadius = cornerRadius
        self.currentHeight = initialHeight
        self.targetHeight = initialHeight
        self.glassHeightConstraint = glassView.heightAnchor.constraint(equalToConstant: initialHeight)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        shadowHostLayer.masksToBounds = false
        shadowMaskLayer.fillRule = .evenOdd
        shadowHostLayer.mask = shadowMaskLayer

        // Dual-layer macOS popover shadow: wide airy key bloom + subtle tight contact edge
        keyShadowLayer.backgroundColor = NSColor.clear.cgColor
        keyShadowLayer.shadowColor = NSColor.black.cgColor
        keyShadowLayer.shadowOpacity = 0.20
        keyShadowLayer.shadowRadius = 22
        keyShadowLayer.shadowOffset = CGSize(width: 0, height: -9)

        contactShadowLayer.backgroundColor = NSColor.clear.cgColor
        contactShadowLayer.shadowColor = NSColor.black.cgColor
        contactShadowLayer.shadowOpacity = 0.08
        contactShadowLayer.shadowRadius = 4
        contactShadowLayer.shadowOffset = CGSize(width: 0, height: -1.5)

        shadowHostLayer.addSublayer(keyShadowLayer)
        shadowHostLayer.addSublayer(contactShadowLayer)
        layer?.addSublayer(shadowHostLayer)

        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)
        NSLayoutConstraint.activate([
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.padLeft),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.padRight),
            glassView.topAnchor.constraint(equalTo: topAnchor, constant: Self.padTop),
            glassHeightConstraint
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateShadowAppearance(isDark: Bool) {
        keyShadowLayer.shadowOpacity = isDark ? 0.21 : 0.17
        contactShadowLayer.shadowOpacity = isDark ? 0.09 : 0.07
    }

    func stopAnimations() {
        heightDisplayLink?.invalidate()
        heightDisplayLink = nil
        velocity = 0
    }

    func setCardHeight(_ target: CGFloat, animated: Bool) {
        let clamped = max(1, target)
        targetHeight = clamped
        if !animated {
            stopAnimations()
            currentHeight = clamped
            applyHeight(clamped)
            return
        }
        guard abs(currentHeight - targetHeight) > 0.25 else {
            stopAnimations()
            currentHeight = clamped
            applyHeight(clamped)
            return
        }
        if heightDisplayLink == nil {
            let link = displayLink(target: self, selector: #selector(stepHeightAnimation(_:)))
            link.add(to: .main, forMode: .common)
            heightDisplayLink = link
        }
    }

    @objc private func stepHeightAnimation(_ link: CADisplayLink) {
        let rawDt = link.targetTimestamp - link.timestamp
        let dt = CGFloat(min(max(rawDt, 1.0 / 240.0), 1.0 / 30.0))

        // Critically damped spring: silky, natural deceleration with zero bounce
        let stiffness: CGFloat = 420.0
        let damping: CGFloat = 41.0
        let displacement = currentHeight - targetHeight
        let acceleration = -stiffness * displacement - damping * velocity
        velocity += acceleration * dt
        currentHeight += velocity * dt

        if abs(currentHeight - targetHeight) < 0.2 && abs(velocity) < 1.0 {
            currentHeight = targetHeight
            stopAnimations()
        }

        applyHeight(currentHeight)
    }

    private func applyHeight(_ height: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glassHeightConstraint.constant = height
        layoutSubtreeIfNeeded()
        updateShadowGeometry(cardHeight: height)
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard glassView.frame.contains(point) else { return nil }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateShadowGeometry(cardHeight: currentHeight)
        CATransaction.commit()
    }

    private func updateShadowGeometry(cardHeight: CGFloat) {
        shadowHostLayer.frame = bounds
        keyShadowLayer.frame = bounds
        contactShadowLayer.frame = bounds
        shadowMaskLayer.frame = bounds

        let cardWidth = max(0, bounds.width - Self.padLeft - Self.padRight)
        let cardY = bounds.height - Self.padTop - cardHeight
        let cardRect = NSRect(x: Self.padLeft, y: cardY, width: cardWidth, height: max(0, cardHeight))
        let cardPath = CGPath(
            roundedRect: cardRect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
        keyShadowLayer.shadowPath = cardPath
        contactShadowLayer.shadowPath = cardPath

        let cutout = CGMutablePath()
        cutout.addRect(bounds)
        cutout.addPath(cardPath)
        shadowMaskLayer.path = cutout
    }
}

/// Borderless keyable floating panel matching macOS Control Center & Sound menu panels.
private final class LiquidGlassPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // Allow transparent shadow padding to extend past screen edges while card itself stays clamped
        frameRect
    }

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
    private var expandedCardHeight: CGFloat = 560
    private var collapsedCardHeight: CGFloat = 432
    private var vm: LightBarViewModel?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var lastAutoClosedAt: ContinuousClock.Instant?
    private var isClosing: Bool = false
    private var closeGeneration: Int = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--render-snapshot"), idx + 1 < args.count {
            let outputPath = args[idx + 1]
            let isLight = args.contains("--light")
            let deskOn = !args.contains("--desk-off")
            let expandColor = args.contains("--expand-color")
            let whiteBg = args.contains("--white-bg")
            renderSnapshot(to: outputPath, isLight: isLight, deskOn: deskOn, expandColor: expandColor, whiteBg: whiteBg)
            NSApplication.shared.terminate(nil)
            return
        }
        if let idx = args.firstIndex(of: "--render-showcase"), idx + 1 < args.count {
            let outputPath = args[idx + 1]
            let isLight = args.contains("--light")
            let deskOn = !args.contains("--desk-off")
            let expandColor = args.contains("--expand-color")
            renderShowcase(to: outputPath, isLight: isLight, deskOn: deskOn, expandColor: expandColor)
            return
        }

        let viewModel = LightBarViewModel(autoConnect: true)
        self.vm = viewModel

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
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
        let rootView = PopoverContentView(vm: viewModel) { [weak self] expanded in
            self?.animateCardHeight(expanded: expanded, animated: true)
        }
        let host = NSHostingView(rootView: rootView)
        host.translatesAutoresizingMaskIntoConstraints = false
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        self.hostingView = host

        let fullSize = host.fittingSize
        let cardWidth = ceil(fullSize.width)
        let expandedHeight = ceil(fullSize.height)
        let collapsedHeight = max(200, expandedHeight - PopoverContentView.colorDrawerDelta)
        self.expandedCardHeight = expandedHeight
        self.collapsedCardHeight = collapsedHeight

        // Window stays fixed at the expanded outer size so expanding/collapsing never resizes
        // or repositions the NSWindow; only the top-pinned Liquid Glass card grows smoothly downward.
        let fixedOuterSize = NSSize(
            width: cardWidth + GlassPanelRootView.padLeft + GlassPanelRootView.padRight,
            height: expandedHeight + GlassPanelRootView.padTop + GlassPanelRootView.padBottom
        )
        let p = LiquidGlassPanel(
            contentRect: NSRect(origin: .zero, size: fixedOuterSize),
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
        p.animationBehavior = .none
        p.delegate = self

        // Pin NSHostingView strictly to the TOP of a clipping container so top controls stay
        // rock-solid while the glass card grows/shrinks from its bottom edge.
        let contentClipView = NSView()
        contentClipView.wantsLayer = true
        contentClipView.layer?.masksToBounds = true
        contentClipView.layer?.backgroundColor = NSColor.clear.cgColor
        contentClipView.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: contentClipView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: contentClipView.trailingAnchor),
            host.topAnchor.constraint(equalTo: contentClipView.topAnchor)
        ])

        let glassView: NSView
        let radius: CGFloat
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 22
            glass.style = .regular
            glass.contentView = contentClipView
            glassView = glass
            radius = 22
        } else {
            let vfx = makeFallbackVisualEffectView(wrapping: contentClipView)
            glassView = vfx
            radius = 18
        }
        #else
        let vfx = makeFallbackVisualEffectView(wrapping: contentClipView)
        glassView = vfx
        radius = 18
        #endif

        let initialCardHeight = viewModel.isColorExpanded ? expandedHeight : collapsedHeight
        let rootContainer = GlassPanelRootView(
            glassView: glassView,
            cornerRadius: radius,
            initialHeight: initialCardHeight
        )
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
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = glassContainerView as? NSGlassEffectView {
            glass.tintColor = nil
        }
        #endif
    }

    private func makeFallbackVisualEffectView(wrapping content: NSView, appearance: NSAppearance? = nil) -> NSVisualEffectView {
        let vfx = NSVisualEffectView()
        if let appearance {
            vfx.appearance = appearance
        }
        vfx.material = .popover
        vfx.blendingMode = .behindWindow
        vfx.state = .active
        vfx.wantsLayer = true
        vfx.layer?.cornerRadius = 18
        vfx.layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        vfx.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: vfx.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: vfx.trailingAnchor),
            content.topAnchor.constraint(equalTo: vfx.topAnchor),
            content.bottomAnchor.constraint(equalTo: vfx.bottomAnchor)
        ])
        return vfx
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
        if panel.isVisible && !isClosing {
            closePanel(autoDismiss: false)
        } else {
            // Belt-and-suspenders: if an outside-click/resignKey handler closed the panel
            // moments ago on this same status-item click, stay closed instead of reopening.
            if let lastAutoClosedAt,
               ContinuousClock.now - lastAutoClosedAt < .milliseconds(250) {
                self.lastAutoClosedAt = nil
                setStatusButtonHighlighted(false)
                return
            }
            openPanel()
        }
    }

    private func isMouseInsideStatusButton() -> Bool {
        guard let button = statusItem?.button, let buttonWindow = button.window else { return false }
        let rectInWindow = button.convert(button.bounds, to: nil)
        let rectOnScreen = buttonWindow.convertToScreen(rectInWindow)
        return rectOnScreen.contains(NSEvent.mouseLocation)
    }

    private func setStatusButtonHighlighted(_ highlighted: Bool) {
        statusItem?.button?.highlight(highlighted)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let shouldHighlight = (self.panel?.isVisible == true) && !self.isClosing
            self.statusItem?.button?.highlight(shouldHighlight)
        }
    }

    private func openPanel() {
        guard let panel, let button = statusItem?.button, let buttonWindow = button.window else { return }
        closeGeneration += 1
        isClosing = false
        lastAutoClosedAt = nil
        syncPanelAppearance()
        animateCardHeight(expanded: vm?.isColorExpanded ?? false, animated: false)
        let frame = computePanelFrame(anchorButton: button, anchorWindow: buttonWindow)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            ctx.allowsImplicitAnimation = false
            panel.animator().alphaValue = 1
            panel.setFrame(frame, display: true)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(nil)
        setStatusButtonHighlighted(true)
        installMonitors()
    }

    private func closePanel(autoDismiss: Bool = true) {
        guard let panel, panel.isVisible, !isClosing else { return }
        isClosing = true
        closeGeneration += 1
        let gen = closeGeneration
        if autoDismiss {
            lastAutoClosedAt = ContinuousClock.now
        }
        panelRootView?.stopAnimations()
        removeMonitors()
        setStatusButtonHighlighted(false)

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.closeGeneration == gen else { return }
                self.isClosing = false
                panel.orderOut(nil)
                panel.alphaValue = 1
            }
        })
    }

    private func animateCardHeight(expanded: Bool, animated: Bool) {
        let target = expanded ? expandedCardHeight : collapsedCardHeight
        panelRootView?.setCardHeight(target, animated: animated)
    }

    private func computePanelFrame(anchorButton: NSStatusBarButton, anchorWindow: NSWindow) -> NSRect {
        let cardWidth = ceil(hostingView?.fittingSize.width ?? 336)
        let maxCardHeight = expandedCardHeight
        let buttonInWindow = anchorButton.convert(anchorButton.bounds, to: nil)
        let buttonOnScreen = anchorWindow.convertToScreen(buttonInWindow)
        let screenFrame = anchorWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let margin: CGFloat = 8
        let gapBelowBar: CGFloat = 6

        var cardX = buttonOnScreen.midX - cardWidth / 2
        cardX = min(max(screenFrame.minX + margin, cardX), screenFrame.maxX - cardWidth - margin)
        let cardTop = buttonOnScreen.minY - gapBelowBar
        let windowMinY = cardTop - maxCardHeight - GlassPanelRootView.padBottom

        return NSRect(
            x: round(cardX - GlassPanelRootView.padLeft),
            y: round(windowMinY),
            width: cardWidth + GlassPanelRootView.padLeft + GlassPanelRootView.padRight,
            height: maxCardHeight + GlassPanelRootView.padTop + GlassPanelRootView.padBottom
        )
    }

    private func installMonitors() {
        removeMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isMouseInsideStatusButton() else { return }
                self.closePanel(autoDismiss: true)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.type == .keyDown && event.keyCode == 53 {
                self.closePanel(autoDismiss: false)
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if self.isMouseInsideStatusButton() {
                    return event
                }
                if event.window == panel, let glass = self.glassContainerView {
                    let pt = glass.convert(event.locationInWindow, from: nil)
                    if !glass.bounds.contains(pt) {
                        self.closePanel(autoDismiss: true)
                        return nil
                    }
                } else if event.window != panel,
                          event.window != self.statusItem?.button?.window {
                    self.closePanel(autoDismiss: true)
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
        // Keep panel open while its own native AppKit Menu is tracking, and let togglePanel
        // handle clicks on the status bar button itself without closing-then-reopening.
        guard !isMouseInsideStatusButton() else { return }
        if panel?.isVisible == true && NSApp.isActive == false {
            closePanel(autoDismiss: true)
        }
    }

    // MARK: - Visual Verification Snapshot

    private func applyPreviewBackColor(_ hex: String, to vm: LightBarViewModel) {
        guard let rgb = YeelightCore.RGBColor(hexOrName: hex) else { return }
        vm.backHex = rgb.hexString
        let hsv = rgb.hsv
        if hsv.saturation > 0 {
            vm.backHue = Double(hsv.hue)
        }
        vm.backSaturation = Double(hsv.saturation)
    }

    private func renderSnapshot(to path: String, isLight: Bool, deskOn: Bool, expandColor: Bool, whiteBg: Bool = false) {
        let previewVM = LightBarViewModel(autoConnect: false)
        previewVM.connection = .connected(
            YeelightDevice(id: "0x0000000001234567", ip: "192.168.1.42", model: "lamp15", firmware: "38")
        )
        previewVM.frontOn = deskOn
        previewVM.frontBrightness = 80
        previewVM.frontTemperature = 4000
        previewVM.backOn = true
        previewVM.backBrightness = 72
        previewVM.isColorExpanded = expandColor
        applyPreviewBackColor(deskOn ? "#bd93f9" : "#a2d399", to: previewVM)

        let appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
        let content = PopoverContentView(vm: previewVM, onToggleColorExpanded: { _ in })
            .environment(\.colorScheme, isLight ? .light : .dark)

        let host = NSHostingView(rootView: content)
        host.translatesAutoresizingMaskIntoConstraints = false
        host.appearance = appearance
        let fullSize = host.fittingSize
        let cardWidth = ceil(fullSize.width)
        let expandedHeight = ceil(fullSize.height)
        let cardHeight = expandColor
            ? expandedHeight
            : max(200, expandedHeight - PopoverContentView.colorDrawerDelta)

        let outerSize = NSSize(
            width: cardWidth + GlassPanelRootView.padLeft + GlassPanelRootView.padRight,
            height: cardHeight + GlassPanelRootView.padTop + GlassPanelRootView.padBottom
        )
        let backdrop = NSView(frame: NSRect(origin: .zero, size: outerSize))
        backdrop.appearance = appearance
        backdrop.wantsLayer = true
        backdrop.layer?.backgroundColor = (
            whiteBg
                ? NSColor.white
                : (isLight ? NSColor(white: 0.86, alpha: 1) : NSColor(red: 0.11, green: 0.115, blue: 0.135, alpha: 1))
        ).cgColor

        let contentClipView = NSView()
        contentClipView.wantsLayer = true
        contentClipView.layer?.masksToBounds = true
        contentClipView.layer?.backgroundColor = NSColor.clear.cgColor
        contentClipView.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: contentClipView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: contentClipView.trailingAnchor),
            host.topAnchor.constraint(equalTo: contentClipView.topAnchor)
        ])

        let glassContainer: NSView
        let radius: CGFloat
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.appearance = appearance
            glass.cornerRadius = 22
            glass.style = .regular
            glass.tintColor = nil
            glass.contentView = contentClipView
            glassContainer = glass
            radius = 22
        } else {
            glassContainer = makeFallbackVisualEffectView(wrapping: contentClipView, appearance: appearance)
            radius = 18
        }
        #else
        glassContainer = makeFallbackVisualEffectView(wrapping: contentClipView, appearance: appearance)
        radius = 18
        #endif

        let rootContainer = GlassPanelRootView(
            glassView: glassContainer,
            cornerRadius: radius,
            initialHeight: cardHeight
        )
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

    private var showcaseWindow: NSWindow?

    /// Renders a live WindowServer-composited desktop showcase pane (abstract macOS wallpaper +
    /// menu bar with highlighted dynamic Yeelight Native icon + real `NSGlassEffectView` Liquid Glass panel)
    /// and captures it cleanly via `screencapture -l`.
    private func renderShowcase(to path: String, isLight: Bool, deskOn: Bool, expandColor: Bool) {
        let previewVM = LightBarViewModel(autoConnect: false)
        previewVM.connection = .connected(
            YeelightDevice(id: "0x0000000001234567", ip: "192.168.1.42", model: "lamp15", firmware: "38")
        )
        previewVM.frontOn = deskOn
        previewVM.frontBrightness = 80
        previewVM.frontTemperature = 4000
        previewVM.backOn = true
        previewVM.backBrightness = 72
        previewVM.isColorExpanded = expandColor
        applyPreviewBackColor(deskOn ? "#bd93f9" : "#a2d399", to: previewVM)

        let appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
        let content = PopoverContentView(vm: previewVM, onToggleColorExpanded: { _ in })
            .environment(\.colorScheme, isLight ? .light : .dark)

        let host = NSHostingView(rootView: content)
        host.translatesAutoresizingMaskIntoConstraints = false
        host.appearance = appearance
        let fullSize = host.fittingSize
        let cardWidth = ceil(fullSize.width)
        let expandedHeight = ceil(fullSize.height)
        let cardHeight = expandColor
            ? expandedHeight
            : max(200, expandedHeight - PopoverContentView.colorDrawerDelta)

        let paneSize = NSSize(width: 444, height: 652)
        let menuBarHeight: CGFloat = 28
        let cardGapBelowBar: CGFloat = 8
        let cardRightMargin: CGFloat = 22
        let cardX = paneSize.width - cardRightMargin - cardWidth
        let cardTopY = paneSize.height - menuBarHeight - cardGapBelowBar

        var renderedIcon: NSImage?
        appearance?.performAsCurrentDrawingAppearance {
            renderedIcon = MenuBarIconRenderer.render(
                connected: true,
                frontOn: deskOn,
                backOn: true,
                backRGB: previewVM.backRGB
            )
        }
        let menuBarIcon = renderedIcon ?? MenuBarIconRenderer.render(
            connected: true,
            frontOn: deskOn,
            backOn: true,
            backRGB: previewVM.backRGB
        )

        let desktopBackdrop = NSHostingView(
            rootView: ShowcaseDesktopBackdrop(
                isLight: isLight,
                menuBarHeight: menuBarHeight,
                statusIcon: menuBarIcon
            )
            .environment(\.colorScheme, isLight ? .light : .dark)
        )
        desktopBackdrop.frame = NSRect(origin: .zero, size: paneSize)
        desktopBackdrop.appearance = appearance

        let contentClipView = NSView()
        contentClipView.wantsLayer = true
        contentClipView.layer?.masksToBounds = true
        contentClipView.layer?.backgroundColor = NSColor.clear.cgColor
        contentClipView.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: contentClipView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: contentClipView.trailingAnchor),
            host.topAnchor.constraint(equalTo: contentClipView.topAnchor)
        ])

        let glassContainer: NSView
        let radius: CGFloat
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.appearance = appearance
            glass.cornerRadius = 22
            glass.style = .regular
            glass.tintColor = nil
            glass.contentView = contentClipView
            glassContainer = glass
            radius = 22
        } else {
            glassContainer = makeFallbackVisualEffectView(wrapping: contentClipView, appearance: appearance)
            radius = 18
        }
        #else
        glassContainer = makeFallbackVisualEffectView(wrapping: contentClipView, appearance: appearance)
        radius = 18
        #endif

        let rootContainer = GlassPanelRootView(
            glassView: glassContainer,
            cornerRadius: radius,
            initialHeight: cardHeight
        )
        let overlayWidth = cardWidth + GlassPanelRootView.padLeft + GlassPanelRootView.padRight
        let overlayHeight = cardHeight + GlassPanelRootView.padTop + GlassPanelRootView.padBottom
        rootContainer.frame = NSRect(
            x: cardX - GlassPanelRootView.padLeft,
            y: cardTopY + GlassPanelRootView.padTop - overlayHeight,
            width: overlayWidth,
            height: overlayHeight
        )
        rootContainer.appearance = appearance
        rootContainer.updateShadowAppearance(isDark: !isLight)

        let container = NSView(frame: NSRect(origin: .zero, size: paneSize))
        container.appearance = appearance
        container.wantsLayer = true
        container.addSubview(desktopBackdrop)
        container.addSubview(rootContainer)

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 120, y: 120), size: paneSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.isOpaque = true
        window.backgroundColor = isLight ? .white : .black
        window.hasShadow = false
        window.contentView = container
        window.orderBack(nil)
        window.displayIfNeeded()
        container.layoutSubtreeIfNeeded()
        self.showcaseWindow = window

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", path]
            try? proc.run()
            proc.waitUntilExit()
            window.orderOut(nil)
            NSApplication.shared.terminate(nil)
        }
    }
}

private struct ShowcaseDesktopBackdrop: View {
    let isLight: Bool
    let menuBarHeight: CGFloat
    let statusIcon: NSImage

    var body: some View {
        ZStack(alignment: .top) {
            wallpaperLayer

            // Realistic macOS menu bar strip across the top
            HStack(spacing: 11) {
                Spacer()

                Image(systemName: "wifi")
                    .font(.system(size: 12.5, weight: .medium))

                Image(systemName: "battery.100percent")
                    .font(.system(size: 13.5, weight: .regular))

                // Highlighted active Yeelight Native status item pill
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isLight ? Color.black.opacity(0.11) : Color.white.opacity(0.22))
                        .frame(width: 34, height: 22)

                    Image(nsImage: statusIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 22, height: 16)
                }

                Image(systemName: "switch.2")
                    .font(.system(size: 12.5, weight: .medium))

                Text("Sun 9:41 PM")
                    .font(.system(size: 12.5, weight: .medium))
                    .monospacedDigit()
            }
            .foregroundStyle(isLight ? Color.black.opacity(0.86) : Color.white.opacity(0.92))
            .padding(.horizontal, 14)
            .frame(height: menuBarHeight)
            .frame(maxWidth: .infinity)
            .background(
                ZStack(alignment: .bottom) {
                    Rectangle()
                        .fill(isLight ? Color.white.opacity(0.46) : Color.black.opacity(0.30))
                    Rectangle()
                        .fill(isLight ? Color.black.opacity(0.08) : Color.white.opacity(0.10))
                        .frame(height: 0.5)
                }
            )
        }
        .clipped()
    }

    @ViewBuilder
    private var wallpaperLayer: some View {
        ZStack {
            // Base rich twilight / alpine silk backdrop
            LinearGradient(
                colors: isLight
                    ? [
                        Color(red: 0.72, green: 0.83, blue: 0.96),
                        Color(red: 0.84, green: 0.88, blue: 0.95),
                        Color(red: 0.96, green: 0.89, blue: 0.84)
                    ]
                    : [
                        Color(red: 0.08, green: 0.11, blue: 0.22),
                        Color(red: 0.14, green: 0.13, blue: 0.27),
                        Color(red: 0.07, green: 0.16, blue: 0.24)
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Sweeping organic light ribbons behind the panel so NSGlassEffectView's Liquid Glass
            // lensing, blur, and specular rim refraction are unmistakably visible.
            Canvas { ctx, size in
                let w = size.width
                let h = size.height

                // Ribbon 1: sweeping diagonal luminous band
                var ribbon1 = Path()
                ribbon1.move(to: CGPoint(x: -40, y: h * 0.28))
                ribbon1.addCurve(
                    to: CGPoint(x: w + 40, y: h * 0.62),
                    control1: CGPoint(x: w * 0.30, y: h * 0.10),
                    control2: CGPoint(x: w * 0.66, y: h * 0.78)
                )
                ribbon1.addLine(to: CGPoint(x: w + 40, y: h * 0.88))
                ribbon1.addCurve(
                    to: CGPoint(x: -40, y: h * 0.56),
                    control1: CGPoint(x: w * 0.62, y: h * 1.02),
                    control2: CGPoint(x: w * 0.28, y: h * 0.36)
                )
                ribbon1.closeSubpath()

                ctx.fill(
                    ribbon1,
                    with: .linearGradient(
                        Gradient(colors: isLight
                            ? [
                                Color(red: 0.45, green: 0.66, blue: 0.98).opacity(0.62),
                                Color(red: 0.74, green: 0.56, blue: 0.96).opacity(0.55),
                                Color(red: 0.99, green: 0.72, blue: 0.52).opacity(0.62)
                            ]
                            : [
                                Color(red: 0.20, green: 0.48, blue: 0.78).opacity(0.70),
                                Color(red: 0.55, green: 0.34, blue: 0.82).opacity(0.68),
                                Color(red: 0.90, green: 0.52, blue: 0.28).opacity(0.62)
                            ]
                        ),
                        startPoint: CGPoint(x: 0, y: h * 0.2),
                        endPoint: CGPoint(x: w, y: h * 0.85)
                    )
                )

                // Ribbon 2: crisper counter-curve crossing upper-left to lower-right
                var ribbon2 = Path()
                ribbon2.move(to: CGPoint(x: -30, y: h * 0.72))
                ribbon2.addCurve(
                    to: CGPoint(x: w + 30, y: h * 0.16),
                    control1: CGPoint(x: w * 0.36, y: h * 0.82),
                    control2: CGPoint(x: w * 0.60, y: h * 0.22)
                )
                ribbon2.addLine(to: CGPoint(x: w + 30, y: h * 0.34))
                ribbon2.addCurve(
                    to: CGPoint(x: -30, y: h * 0.90),
                    control1: CGPoint(x: w * 0.64, y: h * 0.42),
                    control2: CGPoint(x: w * 0.38, y: h * 0.96)
                )
                ribbon2.closeSubpath()

                ctx.fill(
                    ribbon2,
                    with: .linearGradient(
                        Gradient(colors: isLight
                            ? [
                                Color(red: 0.36, green: 0.78, blue: 0.74).opacity(0.45),
                                Color(red: 0.52, green: 0.68, blue: 0.98).opacity(0.48),
                                Color(red: 0.98, green: 0.78, blue: 0.58).opacity(0.42)
                            ]
                            : [
                                Color(red: 0.14, green: 0.62, blue: 0.68).opacity(0.55),
                                Color(red: 0.32, green: 0.42, blue: 0.86).opacity(0.50),
                                Color(red: 0.86, green: 0.44, blue: 0.56).opacity(0.46)
                            ]
                        ),
                        startPoint: CGPoint(x: 0, y: h * 0.8),
                        endPoint: CGPoint(x: w, y: h * 0.2)
                    )
                )

                // Soft luminous bloom near bottom-left for glass edge contrast
                let bloomRect = CGRect(x: -60, y: h * 0.55, width: w * 0.75, height: h * 0.55)
                ctx.fill(
                    Path(ellipseIn: bloomRect),
                    with: .radialGradient(
                        Gradient(colors: [
                            (isLight
                                ? Color(red: 1.0, green: 0.84, blue: 0.62).opacity(0.55)
                                : Color(red: 0.96, green: 0.62, blue: 0.32).opacity(0.36)),
                            Color.clear
                        ]),
                        center: CGPoint(x: bloomRect.midX, y: bloomRect.midY),
                        startRadius: 0,
                        endRadius: w * 0.42
                    )
                )
            }
            .blur(radius: 18)
        }
    }
}

// MARK: - Minimal, Single-Source-of-Truth Liquid Glass Panel Content

private struct PopoverContentView: View {
    static let colorDrawerContentHeight: CGFloat = 120 // 88pt field + 8pt spacing + 24pt swatches/hex row
    static let colorDrawerTopGap: CGFloat = 8
    static let colorDrawerDelta: CGFloat = colorDrawerContentHeight + colorDrawerTopGap

    @Environment(\.colorScheme) private var colorScheme
    @Bindable var vm: LightBarViewModel
    let onToggleColorExpanded: (Bool) -> Void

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
        colorScheme == .dark ? Color.white.opacity(0.68) : Color.black.opacity(0.55)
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
        .onChange(of: vm.isColorExpanded) { _, expanded in
            if !expanded {
                isHexFocused = false
            }
            onToggleColorExpanded(expanded)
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
                    Button("Quit Yeelight Native") {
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
                    withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.28)) {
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
                        Text(vm.backHex)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(secondaryInk)
                            .opacity(vm.isColorExpanded ? 0 : 1)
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
                    .frame(height: 24)
                }
                .frame(height: Self.colorDrawerContentHeight, alignment: .top)
                .opacity(vm.isColorExpanded ? 1 : 0)
                .offset(y: vm.isColorExpanded ? 0 : -6)
                .allowsHitTesting(vm.isColorExpanded)
                .accessibilityHidden(!vm.isColorExpanded)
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
