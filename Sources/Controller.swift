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
        var pendingTimer: Timer? { schedule.timer?.isValid == true ? schedule.timer : nil }
        var tooltip: String? { item.button?.toolTip }
    #endif

    let model = PanelModel()
    #if !LIFECYCLE_TEST
        private let consent = MCPConsent()
        var access: MCPAccess { model.access }
        nonisolated static func launcher(for peer: MenuPeer) -> ClientIdentity? { peer.directLauncher() }
        func quitFromMCP() { NSApp.terminate(nil) }
    #endif
    private let defaults = UserDefaults.standard
    private let travel = Travel()
    private let popover = NSPopover()
    private var item: NSStatusItem!
    private var subscriptions = Set<AnyCancellable>()
    private let schedule = ScheduleCoordinator()
    private let display: DisplayEngineClient
    private var shutdown = false
    private var feedbackAction: MCP.Action?
    private var toolLimit = MCP.RateLimit()
    private let toolTime: () -> TimeInterval

    init(
        restoreTimeout: TimeInterval = 5,
        toolTime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.toolTime = toolTime
        display = DisplayEngineClient(timeout: restoreTimeout)
        super.init()
    }

    private var failedLoginRequest: Bool?
    private var loginNeedsApproval = false
    private var reflectingLoginStatus = false
    private var sleeping = false
    private var screensAsleep = false
    private var sessionInactive = false
    private var suspended: Bool { sleeping || screensAsleep || sessionInactive }
    private var statusSymbol = ""
    private var revalidateDisplay = false
    /// Keep the wake intent, never a temperature. The display, location
    /// and helper acknowledgement may become available in any order.
    private var wakePending = false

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
        model.onEnabledChange = { [weak self] value in
            guard let self, !self.shutdown else { return }
            self.defaults.set(value, forKey: "enabled")
            if value {
                self.display.retry()
                self.travel.start()
            } else {
                self.travel.stop()
            }
            self.update()
        }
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
        for name in [
            NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            center.addObserver(self, selector: #selector(sleepNow), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(displayChanged), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        for name in [NSNotification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange, .NSCalendarDayChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
        schedule.onChange = { [weak self] in self?.update() }
        display.onChange = { [weak self] in self?.update() }
        display.onFeedback = { [weak self] in self?.feedback() }
        #if !LIFECYCLE_TEST
            access.load(defaults)
            access.present = { [weak self] request in
                guard let self, !self.shutdown else { return }
                self.consent.show(request, access: self.access)
            }
            MenuBridge.start(self)
        #endif
        display.start()
        #if SKYMRA_UPDATES
            model.updates.start(prepare: prepareUpdate, resume: resumeUpdate)
        #endif
        if model.enabled {
            if first { NSApp.activate(ignoringOtherApps: true) }
            travel.start()
        }
        update()
        if first { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.show() } }
    }

    func prepareUpdate(_ reply: @escaping (Bool) -> Void) {
        guard !shutdown, !suspended else { reply(false); return }
        display.pauseForUpdate { [weak self] restored in
            guard let self, !self.shutdown, !self.suspended, restored else {
                self?.resumeUpdate()
                reply(false)
                return
            }
            reply(true)
        }
    }

    func resumeUpdate() {
        guard !shutdown else { return }
        display.resumeAfterUpdate()
        update()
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
        if notification.name == NSWorkspace.screensDidSleepNotification { screensAsleep = true }
        if notification.name == NSWorkspace.sessionDidResignActiveNotification { sessionInactive = true }
        schedule.stop()
        display.send(nil, sleeping: sleeping || screensAsleep)
        feedback()
    }
    @objc private func wake(_ notification: Notification) {
        // A screen waking up says nothing about system sleep or the active user.
        if notification.name == NSWorkspace.didWakeNotification { sleeping = false }
        if notification.name == NSWorkspace.screensDidWakeNotification { screensAsleep = false }
        if notification.name == NSWorkspace.didWakeNotification
            || notification.name == NSWorkspace.screensDidWakeNotification
        {
            wakePending = model.enabled && display.issue.isEmpty
        }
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
        #if !LIFECYCLE_TEST
            guard access.pending == nil else { return }
        #endif
        travel.requestPermissionIfNeeded()
    }
    @objc private func changed() {
        if !suspended { travel.refresh(); update() }
    }

    // @Published emits even for identical values. Compare only the final
    // presentation, never round the value sent to the display controller.
    private func publish<Value: Equatable>(_ key: ReferenceWritableKeyPath<PanelModel, Value>, _ value: Value) {
        if model[keyPath: key] != value { model[keyPath: key] = value }
    }

    /// Recomputes the target and replaces the one-shot timer. When the display
    /// is unavailable, keep tracking solar events without scheduling each fade step.
    private func update() {
        guard !shutdown else { return }
        let state = schedule.current(
            latitude: travel.latitude, longitude: travel.longitude, evening: model.evening, night: model.night)
        publish(\.sunrise, state?.sunrise)
        publish(\.sunset, state?.sunset)
        publish(\.phase, state?.phase ?? .daylight)
        let place = state == nil && !model.enabled ? "Skymra" : travel.place
        var label = model.enabled ? state.map(schedule.summary) ?? "" : ""
        let usable = NSScreen.screens.contains { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else {
                return false
            }
            return CGDisplayIsBuiltin(id) != 0 && CGDisplayIsInMirrorSet(id) == 0
        }
        if !usable || suspended { label = "Waiting for built-in display" }
        publish(\.place, place)
        publish(\.next, label)
        let enabled = model.enabled && display.issue.isEmpty
        if !enabled || (!suspended && state != nil && state?.displayTarget == nil) { wakePending = false }
        let target = usable && !suspended && enabled ? state?.displayTarget : nil
        display.send(target, revalidate: revalidateDisplay, wake: wakePending, sleeping: sleeping || screensAsleep)
        if !enabled || display.restoration != .restoring {
            revalidateDisplay = false
            if target != nil { wakePending = false }
        }
        feedback()
        if !suspended && model.enabled {
            schedule.schedule(state, fading: usable && display.issue.isEmpty)
        } else {
            schedule.stop()
        }
    }

    private func feedback() {
        let issue = display.issue
        let warning = display.warning
        publish(\.restoration, display.restoration)
        let message: String
        var title = ""
        feedbackAction = nil
        var action: () -> Void = {}
        if !issue.isEmpty {
            message = issue
            feedbackAction = .retry
            title = "Retry"
            action = { [weak self] in
                guard let self else { return }
                self.display.retry()
                self.update()
            }
        } else if model.enabled && travel.needsPermission {
            message = travel.message
            feedbackAction = .openLocationServices
            title = "Open Location Services"
            action = { [weak self] in self?.travel.openSettings() }
        } else if failedLoginRequest != nil || loginNeedsApproval {
            message = failedLoginRequest != nil ? "Check Skymra in Login Items." : "Allow Skymra to open at login."
            feedbackAction = .openLoginItems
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
        let restoring = display.restoration == .restoring
        let name = alert ? "alert" : (restoring ? "restoring" : (model.enabled ? "on" : "off"))
        if statusSymbol != name {
            statusSymbol = name
            let image: NSImage?
            if alert {
                image = NSImage(
                    systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Skymra needs attention")
            } else if restoring {
                image = NSImage(systemSymbolName: "hourglass", accessibilityDescription: "Restoring display settings")
            } else {
                image = StatusIcon.image(enabled: model.enabled)
            }
            image?.isTemplate = true
            item.button?.image = image
        }
        // Round independently from the precise target so the panel updates
        // at 10 K resolution and the menu bar tooltip retains 1 K resolution.
        let reading =
            issue.isEmpty && model.enabled
            ? display.confirmedTarget.map { warning.isEmpty ? $0 : max(2700, $0) } : nil
        publish(\.kelvin, reading.map { Int(($0 / 10).rounded()) * 10 })
        let tip = "Skymra · " + (reading.map { "\(Int($0.rounded())) K" } ?? model.displayLabel)
        if item.button?.toolTip != tip { item.button?.toolTip = tip }
    }

    /// The same published values drive the menu controls. An accepted
    /// request is not a display acknowledgement or login approval.
    func menuTool(_ name: String, _ args: MCP.Object) -> MCP.Object? {
        guard !shutdown, MCP.valid(name, args) else { return nil }
        guard toolLimit.accept(write: MCP.writes(name), now: toolTime()) else { return MCP.Refusal.busy.reply }
        if name == MCP.action {
            guard let raw = args["action"] as? String, let action = MCP.Action(rawValue: raw) else { return nil }
            switch action {
            case .showMenu, .showSettings:
                model.settingsVisible = action == .showSettings
                show()
            case .closeMenu:
                if popover.isShown { popover.performClose(nil) }
            case .retry, .openLocationServices, .openLoginItems:
                refreshLoginStatus()
                feedback()
                guard feedbackAction == action else { return MCP.Refusal.unavailable.reply }
                model.action()
            case .quit:
                // The bridge posts a normal application quit only after sending the acknowledgement.
                break
            }
            return ["requested": raw]
        }
        if name == MCP.settings {
            if let n = args["evening"] as? Int, model.evening != n { model.evening = n }
            if let n = args["night"] as? Int, model.night != n { model.night = n }
            if let login = args["login"] as? Bool {
                refreshLoginStatus()
                if model.login != login { model.login = login }
            }
            if let enabled = args["enabled"] as? Bool, model.enabled != enabled { model.enabled = enabled }
            return ["requested": args]
        }
        refreshLoginStatus()
        var result: MCP.Object = ["display": String(describing: display.restoration)]
        if name == MCP.diagnostics {
            feedback()
            // File errors can include personal paths. Keep details in the local UI.
            result["controllerError"] = !display.issue.isEmpty
            result["warning"] = !display.warning.isEmpty
            result["availableAction"] = feedbackAction?.rawValue as Any? ?? NSNull()
            result["loginNeedsApproval"] = loginNeedsApproval
            result["loginRequestFailed"] = failedLoginRequest != nil
            return result
        }
        result["enabled"] = model.enabled
        result["login"] = model.login
        result["evening"] = model.evening
        result["night"] = model.night
        let clock = ISO8601DateFormatter()
        clock.timeZone = .current
        let location = model.enabled ? travel.status : .off
        result["locationStatus"] = location.rawValue
        let current =
            location.permitsSolarTimes
            ? schedule.current(
                latitude: travel.latitude, longitude: travel.longitude, evening: model.evening, night: model.night)
            : nil
        result["phase"] = current?.phase.rawValue as Any? ?? NSNull()
        result["sunrise"] = (current?.sunrise).map(clock.string) as Any? ?? NSNull()
        result["sunset"] = (current?.sunset).map(clock.string) as Any? ?? NSNull()
        result["targetKelvin"] = model.enabled ? (model.kelvin as Any? ?? NSNull()) : NSNull()
        return result
    }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil) } else { show() }
    }
    private func show() {
        guard let button = item.button, !popover.isShown else { return }
        refreshLoginStatus()
        update()
        NSApp.activate(ignoringOtherApps: true)
        // Only a new opening captures a different scene. Display feedback,
        // travel and settings may continue to update the text independently.
        model.sky = Solar.sky(
            at: schedule.now, latitude: travel.latitude, longitude: travel.longitude, enabled: model.enabled)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
    func popoverDidClose(_ notification: Notification) { model.sky = nil; model.settingsVisible = false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show(); return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        shutdown = true; travel.stop(); schedule.stop()
        // A quit can arrive before Combine delivers the switch or debounced sliders.
        subscriptions.removeAll()
        defaults.set(model.enabled, forKey: "enabled")
        defaults.set(model.evening, forKey: "evening")
        defaults.set(model.night, forKey: "night")
        display.stop()
    }
}
