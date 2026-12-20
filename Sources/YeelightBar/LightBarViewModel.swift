import AppKit
import Foundation
import Observation
import ServiceManagement
import SwiftUI
import YeelightCore

@MainActor
@Observable
final class LightBarViewModel {
    // Connection state
    var connection: ConnectionStatus = .searching
    var lastError: String?

    // Front (Desk) state
    var frontOn: Bool = false
    var frontBrightness: Int = 80
    var frontTemperature: Int = 4000

    // Back (Ambient) state
    var backOn: Bool = false
    var backBrightness: Int = 60
    var backHue: Double = 265       // 0..359
    var backSaturation: Double = 41 // 0..100
    var backHex: String = "#bd93f9"

    // Interaction state
    var isDraggingFront: Bool = false
    var isDraggingBack: Bool = false
    var isColorExpanded: Bool = true
    var launchAtLogin: Bool = false

    private let client = YeelightLiveClient()
    private var pendingQueue = PendingCommandQueue()
    private var drainTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private let clock = ContinuousClock()
    private var lastCommandSentAt: ContinuousClock.Instant?
    private let minDragInterval: Duration = .milliseconds(150)

    var isConnected: Bool { connection.isConnected }
    var isSearching: Bool {
        if case .searching = connection { return true }
        return false
    }

    var isDragging: Bool { isDraggingFront || isDraggingBack }

    var deviceSubtitle: String {
        switch connection {
        case .searching:
            return "Searching…"
        case .connected(let dev):
            return dev.ip
        case .offline(let reason):
            if let reason, reason.localizedCaseInsensitiveContains("Local Network") {
                return "Allow Local Network"
            }
            return "Offline"
        }
    }

    var frontSummary: String {
        guard isConnected else { return "—" }
        return frontOn ? "\(frontBrightness)% · \(String(frontTemperature)) K" : "Off"
    }

    var backSummary: String {
        guard isConnected else { return "—" }
        return backOn ? "\(backBrightness)% · \(backHex)" : "Off"
    }

    var frontColor: Color {
        ColorMath.kelvinColor(frontTemperature)
    }

    var backRGB: YeelightCore.RGBColor {
        YeelightCore.RGBColor(hexOrName: backHex) ?? HSVColor(hue: Int(backHue.rounded()), saturation: Int(backSaturation.rounded())).rgb
    }

    var backColor: Color {
        ColorMath.swiftUIColor(from: backRGB)
    }

    init(autoConnect: Bool = true) {
        refreshLaunchAtLoginStatus()
        guard autoConnect else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reconnect(forceDiscover: false)
            }
        }
        start()
    }

    func start() {
        reconnect(forceDiscover: false)
    }

    func reconnect(forceDiscover: Bool) {
        monitorTask?.cancel()
        pendingQueue.clear()
        connection = .searching
        lastError = nil

        monitorTask = Task { [weak self] in
            guard let self else { return }
            await self.connectAndListenLoop(forceDiscoverFirst: forceDiscover)
        }
    }

    // MARK: - User Actions

    func toggleFront() {
        guard isConnected else { return }
        let target: PowerState = frontOn ? .off : .on
        frontOn = target.isOn
        sendImmediate(YeelightProtocol.setPower(zone: .front, power: target, transition: Transition(durationMs: 250)))
    }

    func setFrontPower(_ on: Bool) {
        guard isConnected, on != frontOn else { return }
        toggleFront()
    }

    func toggleBack() {
        guard isConnected else { return }
        let target: PowerState = backOn ? .off : .on
        backOn = target.isOn
        sendImmediate(YeelightProtocol.setPower(zone: .back, power: target, transition: Transition(durationMs: 250)))
    }

    func setBackPower(_ on: Bool) {
        guard isConnected, on != backOn else { return }
        toggleBack()
    }

    func editFrontBrightness(_ value: Int) {
        guard isConnected else { return }
        let clamped = max(1, min(100, value))
        guard clamped != frontBrightness else { return }
        frontBrightness = clamped
        pendingQueue.frontBrightness = clamped
        scheduleDrain(immediate: false)
    }

    func editFrontTemperature(_ kelvin: Int, immediate: Bool = false) {
        guard isConnected else { return }
        let clamped = max(FrontLightState.minKelvin, min(FrontLightState.maxKelvin, kelvin))
        guard clamped != frontTemperature || immediate else { return }
        frontTemperature = clamped
        pendingQueue.frontTemperature = clamped
        scheduleDrain(immediate: immediate)
    }

    func editBackBrightness(_ value: Int) {
        guard isConnected else { return }
        let clamped = max(1, min(100, value))
        guard clamped != backBrightness else { return }
        backBrightness = clamped
        pendingQueue.backBrightness = clamped
        scheduleDrain(immediate: false)
    }

    func editBackHueSaturation(hue: Double, saturation: Double) {
        guard isConnected else { return }
        let h = max(0, min(359, hue))
        let s = max(0, min(100, saturation))
        backHue = h
        backSaturation = s
        let rgb = HSVColor(hue: Int(h.rounded()), saturation: Int(s.rounded())).rgb
        backHex = rgb.hexString
        pendingQueue.backRGB = rgb
        scheduleDrain(immediate: false)
    }

    func selectBackHex(_ rawHex: String, immediate: Bool = true) {
        guard isConnected, let rgb = YeelightCore.RGBColor(hexOrName: rawHex) else { return }
        backHex = rgb.hexString
        let hsv = rgb.hsv
        if hsv.saturation > 0 {
            backHue = Double(hsv.hue)
        }
        backSaturation = Double(hsv.saturation)
        pendingQueue.backRGB = rgb
        scheduleDrain(immediate: immediate)
    }

    func toggleLaunchAtLogin() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        do {
            if launchAtLogin {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            refreshLaunchAtLoginStatus()
        } catch {
            lastError = "Launch at Login requires running from YeelightBar.app."
        }
    }

    func refreshLaunchAtLoginStatus() {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            launchAtLogin = false
            return
        }
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    // MARK: - Event-Driven Connection Loop (0.0% idle CPU)

    private func connectAndListenLoop(forceDiscoverFirst: Bool) async {
        var forceNext = forceDiscoverFirst
        var backoffSeconds: Double = 2.0

        while !Task.isCancelled {
            do {
                let stream = await client.events()
                let state = try await client.connectAndFetch(forceDiscover: forceNext, timeout: 2.5)
                forceNext = false
                backoffSeconds = 2.0
                apply(state: state)
                connection = .connected(state.device)
                lastError = nil

                // Suspend completely (0% CPU) until kernel delivers a `props` push or socket close
                for await event in stream {
                    if Task.isCancelled { return }
                    switch event {
                    case .stateUpdated(let updated):
                        apply(state: updated)
                    case .disconnected(let reason):
                        connection = .offline(reason)
                        lastError = reason
                        break
                    }
                    if case .disconnected = event {
                        break
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                connection = .offline(error.localizedDescription)
                lastError = error.localizedDescription
            }

            await client.disconnect()
            try? await Task.sleep(for: .seconds(backoffSeconds))
            backoffSeconds = min(15.0, backoffSeconds * 1.6)
        }
    }

    private func sendImmediate(_ commands: [YeelightCommand]) {
        Task { [weak self] in
            guard let self else { return }
            do {
                for cmd in commands {
                    try await self.client.send(cmd, timeout: 2.5)
                }
                self.lastCommandSentAt = self.clock.now
                self.lastError = nil
            } catch let err as YeelightError {
                if case .deviceError = err {
                    self.lastError = err.localizedDescription
                } else {
                    self.reconnect(forceDiscover: false)
                }
            } catch {
                self.reconnect(forceDiscover: false)
            }
        }
    }

    /// Leading-edge + trailing-edge throttle:
    /// - First slider movement dispatches immediately (0 ms debounce!) when idle >= 150 ms.
    /// - Continuous scrubbing coalesces updates and sends at most 1 command per 150 ms,
    ///   staying well within Yeelight's 60 commands/min hardware quota.
    private func scheduleDrain(immediate: Bool) {
        if immediate {
            drainTask?.cancel()
            drainTask = Task { [weak self] in
                await self?.drainPendingLoop(skipLeadingWait: true)
            }
            return
        }
        guard drainTask == nil else { return }
        drainTask = Task { [weak self] in
            await self?.drainPendingLoop(skipLeadingWait: false)
        }
    }

    private func drainPendingLoop(skipLeadingWait: Bool) async {
        defer { drainTask = nil }

        if !skipLeadingWait, let lastSent = lastCommandSentAt {
            let elapsed = lastSent.duration(to: clock.now)
            if elapsed < minDragInterval {
                let wait = minDragInterval - elapsed
                try? await Task.sleep(for: wait)
            }
        }

        while !Task.isCancelled {
            guard isConnected else {
                pendingQueue.clear()
                return
            }
            guard let nextCmd = pendingQueue.popNext(transition: Transition(durationMs: 120)) else {
                return
            }
            do {
                try await client.send(nextCmd, timeout: 2.5)
                lastCommandSentAt = clock.now
                lastError = nil
            } catch let err as YeelightError {
                if case .deviceError = err {
                    // Firmware rejects bright/ct/rgb edits on an off zone; keep local UI preview.
                    lastCommandSentAt = clock.now
                } else {
                    lastError = err.localizedDescription
                    reconnect(forceDiscover: false)
                    return
                }
            } catch {
                reconnect(forceDiscover: false)
                return
            }

            if !pendingQueue.isEmpty {
                try? await Task.sleep(for: minDragInterval)
            }
        }
    }

    private func apply(state: LightBarState) {
        if !isDraggingFront && pendingQueue.frontBrightness == nil && pendingQueue.frontTemperature == nil {
            frontOn = state.front.power.isOn
            frontBrightness = state.front.brightness
            frontTemperature = state.front.temperature
        }
        if !isDraggingBack && pendingQueue.backBrightness == nil && pendingQueue.backRGB == nil {
            backOn = state.back.power.isOn
            backBrightness = state.back.brightness
            backHex = state.back.color
            let hsv = state.back.rgbColor.hsv
            if hsv.saturation > 0 {
                backHue = Double(hsv.hue)
            }
            backSaturation = Double(hsv.saturation)
        }
    }
}
