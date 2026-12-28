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
    var isColorExpanded: Bool = false
    var launchAtLogin: Bool = false

    private let client = YeelightLiveClient()
    private var pendingQueue = PendingCommandQueue()

    // Serialized power intents + generation guards prevent toggle flicker and out-of-order races
    private var pendingFrontPower: PowerState?
    private var pendingBackPower: PowerState?
    private var frontPowerGeneration: Int = 0
    private var backPowerGeneration: Int = 0
    private var inFlightFrontPowerGen: Int = 0
    private var inFlightBackPowerGen: Int = 0

    private var dispatchTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private let clock = ContinuousClock()
    private var lastSliderSentAt: ContinuousClock.Instant?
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
        dispatchTask?.cancel()
        dispatchTask = nil
        pendingQueue.clear()
        pendingFrontPower = nil
        pendingBackPower = nil
        inFlightFrontPowerGen = 0
        inFlightBackPowerGen = 0
        connection = .searching
        lastError = nil

        monitorTask = Task { [weak self] in
            guard let self else { return }
            await self.connectAndListenLoop(forceDiscoverFirst: forceDiscover)
        }
    }

    // MARK: - User Actions (Strictly Serialized, Zero Race)

    func toggleFront() {
        setFrontPower(!frontOn)
    }

    func setFrontPower(_ on: Bool) {
        guard isConnected else { return }
        if on == frontOn && pendingFrontPower == nil && inFlightFrontPowerGen == 0 { return }
        frontOn = on
        frontPowerGeneration += 1
        pendingFrontPower = on ? .on : .off
        ensureDispatcherRunning(urgent: true)
    }

    func toggleBack() {
        setBackPower(!backOn)
    }

    func setBackPower(_ on: Bool) {
        guard isConnected else { return }
        if on == backOn && pendingBackPower == nil && inFlightBackPowerGen == 0 { return }
        backOn = on
        backPowerGeneration += 1
        pendingBackPower = on ? .on : .off
        ensureDispatcherRunning(urgent: true)
    }

    func editFrontBrightness(_ value: Int) {
        guard isConnected else { return }
        let clamped = max(1, min(100, value))
        guard clamped != frontBrightness else { return }
        frontBrightness = clamped
        pendingQueue.frontBrightness = clamped
        ensureDispatcherRunning(urgent: false)
    }

    func editFrontTemperature(_ kelvin: Int, immediate: Bool = false) {
        guard isConnected else { return }
        let clamped = max(FrontLightState.minKelvin, min(FrontLightState.maxKelvin, kelvin))
        guard clamped != frontTemperature || immediate else { return }
        frontTemperature = clamped
        pendingQueue.frontTemperature = clamped
        ensureDispatcherRunning(urgent: immediate)
    }

    func editBackBrightness(_ value: Int) {
        guard isConnected else { return }
        let clamped = max(1, min(100, value))
        guard clamped != backBrightness else { return }
        backBrightness = clamped
        pendingQueue.backBrightness = clamped
        ensureDispatcherRunning(urgent: false)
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
        ensureDispatcherRunning(urgent: false)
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
        ensureDispatcherRunning(urgent: immediate)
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
            lastError = "Launch at Login requires running from YeelightNative.app."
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

                for await event in stream {
                    if Task.isCancelled { return }
                    switch event {
                    case .stateUpdated(let updated):
                        apply(state: updated)
                    case .disconnected(let reason):
                        connection = .offline(reason)
                        lastError = reason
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

    // MARK: - Single Serialized Command Dispatcher (Power Priority + Throttled Sliders)

    private func ensureDispatcherRunning(urgent: Bool) {
        if dispatchTask != nil {
            // Dispatcher is already looping and will pick up pendingFrontPower/pendingBackPower
            // on the very next turn.
            return
        }
        dispatchTask = Task { [weak self] in
            await self?.runDispatchLoop(initialUrgent: urgent)
        }
    }

    private func runDispatchLoop(initialUrgent: Bool) async {
        defer { dispatchTask = nil }
        var urgent = initialUrgent

        while !Task.isCancelled {
            guard isConnected else {
                pendingQueue.clear()
                pendingFrontPower = nil
                pendingBackPower = nil
                return
            }

            // 1. Power toggles always run FIRST, strictly in order, zero debounce!
            if let power = pendingFrontPower {
                let gen = frontPowerGeneration
                pendingFrontPower = nil
                inFlightFrontPowerGen = gen
                let cmd = YeelightProtocol.setPower(zone: .front, power: power, transition: Transition(durationMs: 220))[0]
                let ok = await executeWireCommand(cmd)
                if inFlightFrontPowerGen == gen {
                    inFlightFrontPowerGen = 0
                }
                if !ok { return }
                urgent = false
                continue
            }

            if let power = pendingBackPower {
                let gen = backPowerGeneration
                pendingBackPower = nil
                inFlightBackPowerGen = gen
                let cmd = YeelightProtocol.setPower(zone: .back, power: power, transition: Transition(durationMs: 220))[0]
                let ok = await executeWireCommand(cmd)
                if inFlightBackPowerGen == gen {
                    inFlightBackPowerGen = 0
                }
                if !ok { return }
                urgent = false
                continue
            }

            // 2. Slider / color updates use leading-edge + trailing-edge 150ms throttle
            guard !pendingQueue.isEmpty else { return }

            if !urgent, let lastSent = lastSliderSentAt {
                let elapsed = lastSent.duration(to: clock.now)
                if elapsed < minDragInterval {
                    let remaining = minDragInterval - elapsed
                    try? await Task.sleep(for: remaining)
                    // If a power toggle arrived during sleep, loop around so power runs first!
                    if pendingFrontPower != nil || pendingBackPower != nil { continue }
                }
            }

            guard let nextCmd = pendingQueue.popNext(transition: Transition(durationMs: 120)) else {
                return
            }
            let ok = await executeWireCommand(nextCmd)
            lastSliderSentAt = clock.now
            urgent = false
            if !ok { return }
        }
    }

    private func executeWireCommand(_ command: YeelightCommand) async -> Bool {
        do {
            try await client.send(command, timeout: 2.5)
            lastError = nil
            return true
        } catch let err as YeelightError {
            if case .deviceError = err {
                // Firmware rejects bright/ct/rgb edits on an off zone; keep local preview without disconnecting
                return true
            }
            lastError = err.localizedDescription
            reconnect(forceDiscover: false)
            return false
        } catch {
            reconnect(forceDiscover: false)
            return false
        }
    }

    private func apply(state: LightBarState) {
        let frontPowerBusy = (pendingFrontPower != nil) || (inFlightFrontPowerGen != 0)
        if !frontPowerBusy {
            frontOn = state.front.power.isOn
        }
        if !isDraggingFront && pendingQueue.frontBrightness == nil && pendingQueue.frontTemperature == nil {
            frontBrightness = state.front.brightness
            frontTemperature = state.front.temperature
        }

        let backPowerBusy = (pendingBackPower != nil) || (inFlightBackPowerGen != 0)
        if !backPowerBusy {
            backOn = state.back.power.isOn
        }
        if !isDraggingBack && pendingQueue.backBrightness == nil && pendingQueue.backRGB == nil {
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
