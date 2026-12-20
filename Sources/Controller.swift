import Combine
import Foundation
#if !LIFECYCLE_TEST
    import AppKit
    import SwiftUI
    import ServiceManagement
    import CoreLocation
#endif

/// Coordinates the menu, location updates and solar schedule on the main actor.
/// The helper process owns display changes and recovery.
@MainActor
final class SkymraController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    #if LIFECYCLE_TEST
        var pendingTimer: Timer? { timer?.isValid == true ? timer : nil }
        var tooltip: String? { item.button?.toolTip }
        private var nowForSchedule: Date { TestClock.now }
    #else
        private var nowForSchedule: Date { Date() }
    #endif

    let model = PanelModel()
    private let defaults = UserDefaults.standard
    private let travel = Travel()
    private let popover = NSPopover()
    private var item: NSStatusItem!
    private var subscriptions = Set<AnyCancellable>()
    private var timer: Timer?
    private var engine: Process?
    private var input: FileHandle?
    private var shutdown = false
    private var lastSent: Double?
    private var stoppedAfterError = false
    private var issue = ""
    private var warning = ""
    private var failedLoginRequest: Bool?
    private var loginNeedsApproval = false
    private var reflectingLoginStatus = false
    private var eventText: (date: Date, label: String, zone: TimeZone, text: String)?
    private var sleeping = false
    private var sessionInactive = false
    private var suspended: Bool { sleeping || sessionInactive }
    private var statusSymbol = ""
    private var revalidateDisplay = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: ["enabled": true, "evening": 3400, "night": 1900, "login": true])
        model.enabled = defaults.bool(forKey: "enabled")
        model.evening = min(5000, max(3000, defaults.integer(forKey: "evening")))
        model.night = min(3000, max(1900, defaults.integer(forKey: "night")))
        let first = !defaults.bool(forKey: "didSetUp")
        if first { registerLogin(true); defaults.set(true, forKey: "didSetUp") }
        refreshLoginStatus()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.action = #selector(toggle)
        item.button?.target = self
        let host = NSHostingController(rootView: SkymraPopover(model: model))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = false
        model.$enabled.dropFirst().removeDuplicates().receive(on: RunLoop.main).sink { [weak self] value in
            guard let self else { return }
            self.defaults.set(value, forKey: "enabled")
            if value {
                self.retryEngineIfNeeded()
                self.travel.start()
            } else {
                self.travel.stop(); self.warning = ""
            }
            self.update()
        }.store(in: &subscriptions)
        model.$login.dropFirst().removeDuplicates().sink { [weak self] on in
            guard let self, !self.reflectingLoginStatus else { return }
            // Submit the user action immediately, even when Quit follows it.
            self.registerLogin(on)
            // @Published sends before the setter completes. Reflect the OS
            // result on the next turn so a rejected toggle can roll back.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.shutdown else { return }
                self.refreshLoginStatus()
                self.feedback()
            }
        }.store(in: &subscriptions)
        model.$evening.combineLatest(model.$night).dropFirst().debounce(
            for: .milliseconds(150), scheduler: RunLoop.main
        )
        .sink { [weak self] e, n in
            self?.defaults.set(e, forKey: "evening")
            self?.defaults.set(n, forKey: "night")
            self?.update()
        }.store(in: &subscriptions)
        travel.onChange = { [weak self] in self?.update() }
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            center.addObserver(self, selector: #selector(wake), name: name, object: nil)
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(sleepNow), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(displayChanged), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        for name in [NSNotification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange, .NSCalendarDayChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
        startEngine()
        if model.enabled {
            if first { NSApp.activate(ignoringOtherApps: true) }
            travel.start()
        }
        update()
        if first { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.show() } }
    }

    // Login status is an external service lookup. Check at launch, on
    // user interaction and when reopening the panel, not on every fade step.
    private func refreshLoginStatus() {
        let status = SMAppService.mainApp.status
        loginNeedsApproval = status == .requiresApproval
        let on = status == .enabled || loginNeedsApproval
        if failedLoginRequest == on { failedLoginRequest = nil }
        guard model.login != on else { return }
        reflectingLoginStatus = true
        model.login = on
        reflectingLoginStatus = false
    }

    private func registerLogin(_ on: Bool) {
        failedLoginRequest = nil
        do {
            let status = SMAppService.mainApp.status
            if on && status != .enabled && status != .requiresApproval { try SMAppService.mainApp.register() }
            if !on && status != .notRegistered { try SMAppService.mainApp.unregister() }
        } catch { failedLoginRequest = on }
    }

    @objc private func sleepNow(_ notification: Notification) {
        if notification.name == NSWorkspace.willSleepNotification { sleeping = true }
        if notification.name == NSWorkspace.sessionDidResignActiveNotification { sessionInactive = true }
        timer?.invalidate()
        send(nil)
    }
    @objc private func wake(_ notification: Notification) {
        // A screen waking up says nothing about system sleep or the active user.
        if notification.name == NSWorkspace.didWakeNotification { sleeping = false }
        if notification.name == NSWorkspace.sessionDidBecomeActiveNotification { sessionInactive = false }
        guard !suspended else { return }
        revalidateDisplay = true
        travel.refresh()
        update()
    }
    @objc private func displayChanged() {
        revalidateDisplay = true
        if !suspended { update() }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        travel.requestPermissionIfNeeded()
    }
    @objc private func changed() {
        if !suspended { travel.refresh(); update() }
    }

    private func summary(_ state: SolarState) -> String {
        guard let event = state.nextEvent else { return state.nextLabel }
        let zone = TimeZone.current
        if let eventText, eventText.date == event, eventText.label == state.nextLabel,
            eventText.zone == zone
        {
            return eventText.text
        }
        let time = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: event)
        let text = state.nextLabel + String(format: " at %02d:%02d", time.hour ?? 0, time.minute ?? 0)
        eventText = (event, state.nextLabel, zone, text)
        return text
    }

    // @Published emits even for identical values. Compare only the final
    // presentation, never round the value sent to the display controller.
    private func publish<Value: Equatable>(_ key: ReferenceWritableKeyPath<PanelModel, Value>, _ value: Value) {
        if model[keyPath: key] != value { model[keyPath: key] = value }
    }

    /// Recomputes the target and replaces the one-shot timer. When the display
    /// is unavailable, keep tracking solar events without scheduling each fade step.
    private func update() {
        timer?.invalidate()
        guard !shutdown else { return }
        let now = nowForSchedule
        var place = travel.place
        var label = ""
        var target: Double?
        var displayStep: Date?
        var next = now.addingTimeInterval(900)
        if let lat = travel.latitude, let lon = travel.longitude {
            let state = Solar.state(at: now, latitude: lat, longitude: lon, evening: model.evening, night: model.night)
            publish(\.sunrise, state.sunrise)
            publish(\.sunset, state.sunset)
            publish(\.phase, state.phase)
            if model.enabled {
                label = summary(state)
                target = state.kelvin
                if let event = state.nextEvent { next = min(next, event) }
                displayStep = state.nextChange
            }
        } else {
            publish(\.sunrise, nil)
            publish(\.sunset, nil)
            publish(\.phase, .daylight)
            if !model.enabled { place = "Skymra" }
        }
        let usable = NSScreen.screens.contains { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else {
                return false
            }
            return CGDisplayIsBuiltin(id) != 0 && CGDisplayIsInMirrorSet(id) == 0
        }
        if !usable || suspended { target = nil; label = "Waiting for built-in display" }
        if !model.enabled || !issue.isEmpty { target = nil }
        publish(\.place, place)
        publish(\.next, label)
        send(target)
        feedback()
        if !suspended && model.enabled {
            // While blocked, keep solar events and the 15-minute safety check.
            // Display notifications and Retry resume a fade immediately.
            if usable, issue.isEmpty, let displayStep { next = min(next, displayStep) }
            let delay = max(0.25, next.timeIntervalSince(nowForSchedule))
            let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.update() }
            }
            // A one-shot timer reports a zero repeat interval. Allow leeway
            // only on long waits, preserving the five-second fade cadence.
            if delay > 5 { t.tolerance = min(1, delay / 10) }
            timer = t; RunLoop.main.add(t, forMode: .common)
        }
    }

    private func feedback() {
        let message: String
        var title = ""
        var action: () -> Void = {}
        if !issue.isEmpty {
            message = issue
            title = "Retry"
            action = { [weak self] in
                guard let self else { return }
                self.retryEngineIfNeeded()
                self.update()
            }
        } else if model.enabled && travel.needsPermission {
            message = travel.message
            title = "Open Location Services"
            action = { [weak self] in self?.travel.openSettings() }
        } else if failedLoginRequest != nil || loginNeedsApproval {
            message = failedLoginRequest != nil ? "Check Skymra in Login Items." : "Allow Skymra to open at login."
            title = "Open Login Items"
            action = { SMAppService.openSystemSettingsLoginItems() }
        } else {
            message = !warning.isEmpty ? warning : (model.enabled ? travel.message : "")
        }
        publish(\.message, message)
        if model.actionTitle != title {
            model.action = action
            model.actionTitle = title
        }
        let alert = !issue.isEmpty || (model.enabled && travel.needsPermission)
        let name = alert ? "alert" : (model.enabled ? "on" : "off")
        if statusSymbol != name {
            statusSymbol = name
            let image =
                alert
                ? NSImage(
                    systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Skymra needs attention")
                : StatusIcon.image(enabled: model.enabled)
            image?.isTemplate = true
            item.button?.image = image
        }
        // Round independently from the precise target so the panel updates
        // at 10 K resolution and the menu bar tooltip retains 1 K resolution.
        let reading =
            issue.isEmpty && model.enabled
            ? lastSent.map { warning.isEmpty ? $0 : max(2700, $0) } : nil
        publish(\.kelvin, reading.map { Int(($0 / 10).rounded()) * 10 })
        let tip = "Skymra · " + (!model.enabled ? "Off" : reading.map { "\(Int($0.rounded())) K" } ?? "Neutral")
        if item.button?.toolTip != tip { item.button?.toolTip = tip }
    }

    // Only an explicit Retry or re-enable may unlatch a failed controller.
    private func retryEngineIfNeeded() {
        guard !issue.isEmpty || engine == nil else { return }
        issue = ""
        warning = ""
        lastSent = nil
        stoppedAfterError = false
        if engine == nil { startEngine() } else { write("retry", target: nil) }
    }

    private func startEngine() {
        guard engine == nil else { return }
        let child = Process(), commands = Pipe(), events = Pipe()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["--engine"]
        child.standardInput = commands
        child.standardOutput = events
        do {
            try child.run(); engine = child; input = commands.fileHandleForWriting
            let reader = events.fileHandleForReading
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var partial = ""
                while true {
                    // This worker runs for the life of the helper. Drain Foundation's
                    // temporary pipe buffers after each read, including during long fades.
                    let bytes = autoreleasepool { reader.availableData }
                    if bytes.isEmpty { break }
                    partial += String(decoding: bytes, as: UTF8.self)
                    while let i = partial.firstIndex(of: "\n") {
                        let line = String(partial[..<i]); partial.removeSubrange(...i)
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.engine === child, !self.shutdown else { return }
                            self.handle(line)
                        }
                    }
                }
                // Deliver stdout, including a final compatibility error, before
                // reporting exit. A termination handler can race the pipe reader.
                child.waitUntilExit()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.engine === child, !self.shutdown else { return }
                    self.engine = nil; self.input = nil; self.lastSent = nil
                    if self.issue.isEmpty { self.issue = "Display controller stopped. Check your settings." }
                    self.update()
                    // Recover a killed controller independently of the next UI interaction.
                    let recovery = Process()
                    recovery.executableURL = Bundle.main.executableURL; recovery.arguments = ["--restore"]
                    try? recovery.run()
                }
            }
        } catch { issue = "Unable to start the display controller." }
    }

    /// Processes one helper reply. An error blocks further warmth requests until
    /// the user retries or re-enables Skymra, even if a queued command succeeds.
    private func handle(_ line: String) {
        if line.hasPrefix("ERROR ") {
            issue = String(line.dropFirst(6))
            warning = ""
            lastSent = nil
            // Even if a prior off was queued, request restoration once after
            // the failure. A failed off must not trigger an endless exchange.
            if !stoppedAfterError {
                stoppedAfterError = true
                write("off", target: nil)
            }
            // Cancel an outstanding fade timer as soon as the error arrives.
            update()
            return
        } else if !issue.isEmpty {
            return
        } else if line.hasPrefix("WARN ") {
            guard lastSent != nil else { return }
            warning = String(line.dropFirst(5))
        } else if line == "OK" {
            guard !warning.isEmpty else { return }
            warning = ""
        } else {
            return
        }
        feedback()
    }

    private func send(_ value: Double?) {
        let sync = revalidateDisplay && value != nil
        revalidateDisplay = false
        guard sync || value != lastSent else { return }
        let command =
            (sync ? "sync " : "")
            + (value.map { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "off")
        write(command, target: value)
    }

    private func write(_ command: String, target: Double?) {
        guard let input else { return }
        do {
            try input.write(contentsOf: Data((command + "\n").utf8))
            lastSent = target
        } catch {
            if issue.isEmpty { issue = "The display controller is unavailable." }
        }
    }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil) } else { show() }
    }
    private func show() {
        guard let button = item.button, !popover.isShown else { return }
        refreshLoginStatus()
        update()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
    func popoverDidClose(_ notification: Notification) { model.settingsVisible = false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show(); return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        shutdown = true; travel.stop(); timer?.invalidate()
        // A quit can arrive before Combine delivers the switch or debounced sliders.
        subscriptions.removeAll()
        defaults.set(model.enabled, forKey: "enabled")
        defaults.set(model.evening, forKey: "evening")
        defaults.set(model.night, forKey: "night")
        try? input?.close()
        // The helper restores independently on EOF, even if macOS is slow to respond.
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while engine?.isRunning == true && ProcessInfo.processInfo.systemUptime < deadline { usleep(25000) }
    }
}
