import Foundation
import Combine

// Use a real child and pipes for EOF, line parsing, exit and restart behavior.
// The fake engine can only read and write fixtures beside this temporary binary.
private enum Fixture {
    static let home = Bundle.main.executableURL!.deletingLastPathComponent()
    static let log = home.appendingPathComponent("commands")
    static let next = home.appendingPathComponent("reply")
    static let release = home.appendingPathComponent("release-reply")
    static let recoveryHold = home.appendingPathComponent("hold-recovery")
    static let recoveryFailure = home.appendingPathComponent("fail-recovery")
    static let startupHold = home.appendingPathComponent("hold-startup-exit")
    static let startup = home.appendingPathComponent("startup-failure")
    static let readyHold = home.appendingPathComponent("hold-ready")
    static func record(_ command: String) {
        let file = try! FileHandle(forWritingTo: log)
        try! file.seekToEnd()
        try! file.write(contentsOf: Data((command + "\n").utf8))
        try! file.close()
    }
    /// An expired handshake is a test failure. Never silently release the
    /// child when the parent has not yet exercised the intended race.
    static func awaitFlag(_ file: URL, present: Bool) {
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        while FileManager.default.fileExists(atPath: file.path) != present {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                print("ERROR Timed out waiting for fixture " + file.lastPathComponent)
                exit(2)
            }
            usleep(10000)
        }
    }
    static func child(_ option: String) {
        setbuf(stdout, nil)
        if option == "--recover-if-owned" {
            record("RESTORE")
            awaitFlag(recoveryHold, present: false)
            if FileManager.default.fileExists(atPath: recoveryFailure.path) {
                try! FileManager.default.removeItem(at: recoveryFailure)
                print("ERROR Recovery could not verify the display")
                exit(1)
            }
            return
        }
        precondition(option == "--engine")
        if let message = try? String(contentsOf: startup, encoding: .utf8) {
            try! FileManager.default.removeItem(at: startup)
            print("ERROR " + message)
            awaitFlag(startupHold, present: false)
            exit(1)
        }
        awaitFlag(readyHold, present: false)
        print("READY")
        while let command = readLine() {
            let parts = command.split(separator: " ", maxSplits: 2)
            let request = parts.count == 2 && ["off", "sleep"].contains(parts[0]) ? UInt64(parts[1]) : nil
            let target = parts.count == 3 && parts[0] == "set" ? UInt64(parts[1]) : nil
            let acknowledgement =
                request.map { "RESTORED " + String($0) } ?? target.map { "APPLIED " + String($0) } ?? "OK"
            // Capture the reply before recording the command. The parent
            // can arm the next fault as soon as it sees that log entry.
            let reply = try? String(contentsOf: next, encoding: .utf8)
            if reply != nil { try! FileManager.default.removeItem(at: next) }
            record(command)
            if let reply {
                if reply == "EXIT" { exit(17) }
                if reply == "CONFLICT" {
                    print("ERROR Display restore conflict")
                    // Keep the pipe open until cleanup is requested, so a
                    // failed write cannot masquerade as handling child exit.
                    awaitFlag(release, present: true)
                    try! FileManager.default.removeItem(at: release)
                    exit(1)
                }
                if reply == "ASLEEP" {
                    guard let request, command.hasPrefix("sleep ") else { fatalError("Expected sleep request") }
                    print("DEFERRED \(request - 1)")
                    print("DEFERRED \(request)")
                } else if reply == "HOLD_TARGET" {
                    guard let target else { fatalError("Expected an identified target") }
                    print("OK\nAPPLIED \(target - 1)\nRESTORED \(target)")
                    awaitFlag(release, present: true)
                    try! FileManager.default.removeItem(at: release)
                    print(acknowledgement)
                    print(acknowledgement + " Duplicate")
                } else if reply == "WARN_LATER" {
                    print(acknowledgement)
                    awaitFlag(release, present: true)
                    try? FileManager.default.removeItem(at: release)
                    print("WARN Limit\nWARN Limit")
                } else if reply.hasPrefix("WARN "), target != nil {
                    print(acknowledgement + " " + reply.dropFirst(5))
                } else if reply == "DELAY" || reply == "MISSING" {
                    guard let request else { fatalError("Expected an identified off request") }
                    print("OK")
                    print("WARN Old command")
                    print("APPLIED " + String(request))
                    print("RESTORED " + String(request - 1))
                    if reply == "DELAY" {
                        awaitFlag(release, present: true)
                        print(acknowledgement)
                        try! FileManager.default.removeItem(at: release)
                    }
                } else if reply == "FAIL_OFF" {
                    Self.reply("ERROR Failed restore")
                    print("ERROR Test error")
                } else {
                    print(reply)
                }
            } else if command != "retry" {
                print(acknowledgement)
            }
        }
        record("EOF")
    }
    static func reply(_ line: String) { try! line.write(to: next, atomically: true, encoding: .utf8) }
    static var commands: [String] {
        rawCommands.map { command in
            if command.hasPrefix("off ") || command.hasPrefix("sleep ") { return "off" }
            if command.hasPrefix("set ") { return String(command.split(separator: " ", maxSplits: 2)[2]) }
            return command
        }
    }
    static var rawCommands: [String] {
        (try! String(contentsOf: log, encoding: .utf8)).split(separator: "\n").map(String.init)
    }
}

@main @MainActor
struct Scenarios {
    static var failures = 0
    static var checks = 0
    static func expect(_ success: @autoclosure () -> Bool, _ why: String, line: Int = #line) {
        checks += 1
        if !success() {
            failures += 1
            print("FAIL line \(line) - \(why), last events \(Fixture.commands.suffix(4))")
        }
    }
    static func wait(_ duration: Double = 0.06) {
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
    }
    static func until(line: Int = #line, _ condition: () -> Bool) {
        let end = ProcessInfo.processInfo.systemUptime + 5
        while !condition() {
            if ProcessInfo.processInfo.systemUptime >= end {
                expect(false, "timed out waiting for fixture state", line: line)
                return
            }
            wait(0.01)
        }
    }
    static func workspace(_ event: Notification.Name) {
        NSWorkspace.shared.notificationCenter.post(name: event, object: nil)
        wait()
    }
    static func system(_ event: Notification.Name) {
        NotificationCenter.default.post(name: event, object: nil)
        wait()
    }

    /// Hold a real pipe open so the parent sees stale responses before the
    /// actual reply. Count the commands after release to expose queued writes.
    static func targetAcknowledgements() {
        let client = DisplayEngineClient(timeout: 1.5)
        var readings: [Double] = []
        client.onFeedback = { [weak client] in
            if let value = client?.confirmedTarget { readings.append(value) }
        }
        client.start()
        until { client.restoration == .idle }
        let start = Fixture.commands.count
        Fixture.reply("HOLD_TARGET")
        client.send(3500)
        until { Fixture.commands.last == "3500.000" }
        client.send(3200, revalidate: true)
        for value in 3000...3100 { client.send(Double(value)) }
        expect(client.restoration == .idle && readings.isEmpty, "no target is confirmed by writing to the pipe")
        try! Data().write(to: Fixture.release)
        until { client.confirmedTarget == 3100 }
        expect(
            Fixture.commands.dropFirst(start) == ["3500.000", "sync 3100.000"]
                && readings == [3500, 3100] && client.warning.isEmpty,
            "only the latest queued target survives, preserving revalidation and ignoring duplicate replies")

        Fixture.reply("HOLD_TARGET")
        client.send(3000)
        until { Fixture.commands.last == "3000.000" }
        client.send(2900)
        client.send(nil)
        client.send(2800)
        Fixture.reply("DELAY")
        try! Data().write(to: Fixture.release)
        until { Fixture.commands.last == "off" }
        expect(
            client.restoration == .restoring && client.confirmedTarget == nil && readings == [3500, 3100],
            "Off drops queued warmth and supersedes the earlier target reply")
        try! Data().write(to: Fixture.release)
        until { client.restoration == .confirmed }
        expect(Fixture.commands.suffix(2) == ["3000.000", "off"], "Off cannot leave a target in the pipe")

        Fixture.reply("HOLD_TARGET")
        client.send(2700, revalidate: true)
        until { Fixture.commands.last == "sync 2700.000" }
        client.send(2600)
        until { client.restoration == .failed }
        expect(
            client.issue.contains("timed out") && client.confirmedTarget == nil && client.warning.isEmpty,
            "generic OK, stale target and matching restore IDs cannot acknowledge a stalled target")
        client.send(2500)
        client.retry()
        client.send(2400)
        expect(client.restoration == .restoring, "retry waits for the stalled worker to relinquish control")
        until { client.restoration == .failed }
        expect(
            client.issue.contains("timed out") && Fixture.commands.last == "sync 2700.000",
            "retry cannot keep waiting indefinitely or send work through the blocked pipe")
        client.retry()
        try! Data().write(to: Fixture.release)
        until { client.restoration == .idle && Fixture.commands.last == "EOF" }
        expect(
            Fixture.commands.suffix(2) == ["sync 2700.000", "EOF"] && readings == [3500, 3100],
            "a late reply cannot confirm a target or replay a queued change during restart")
        client.send(2300)
        until { client.confirmedTarget == 2300 }
        expect(client.issue.isEmpty && client.restoration == .active, "a fresh helper can confirm a new request")
        Fixture.reply("HOLD_TARGET")
        client.send(3000)
        until { Fixture.commands.last == "3000.000" }
        client.send(3400, wake: true)
        client.send(3500, revalidate: true)
        client.send(3600)
        try! Data().write(to: Fixture.release)
        until { client.confirmedTarget == 3600 }
        expect(
            Fixture.commands.suffix(2) == ["3000.000", "wake 3600.000"],
            "a queued wake uses the latest target and takes precedence over revalidation")
        client.stop()
        until { Fixture.commands.last == "EOF" }
    }

    static func updateSafety() {
        for scenario in ["day", "warm", "FAIL_OFF", "MISSING", "quit"] {
            let client = DisplayEngineClient(timeout: 1)
            client.start()
            until { client.restoration == .idle }
            if scenario != "day" {
                client.send(3100)
                until { client.restoration == .active }
            }
            if ["FAIL_OFF", "MISSING"].contains(scenario) { Fixture.reply(scenario) }
            var results = [Bool]()
            client.pauseForUpdate { results.append($0) }
            client.send(2600, wake: true)
            if scenario == "quit" { client.stop() }
            until { !results.isEmpty }
            let success = ["warm", "day"].contains(scenario)
            expect(results == [success], "update safety: \(scenario)")
            if success {
                expect(Fixture.commands.suffix(2) == ["off", "EOF"], "restore and exit before update")
                client.resumeAfterUpdate()
                until { client.restoration == .idle }
                client.send(3300)
                until { client.confirmedTarget == 3300 }
            }
            client.stop()
            wait()
            expect(results.count == 1, "no late authorization")
        }
    }

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        if CommandLine.arguments.count > 1 {
            Fixture.child(CommandLine.arguments[1])
            return
        }
        try! Data().write(to: Fixture.log)
        // Space independent scripted actions without slowing the fixture.
        var toolTime = 0.0
        let app = SkymraController(restoreTimeout: 1.5) {
            toolTime += 1; return toolTime
        }
        let model = app.model
        let travel = Travel.current!
        let prefs = UserDefaults.standard
        let midnight = TestClock.now
        let notice = Notification(name: .init("test.launch"))
        let login = SMAppService.mainApp
        login.rejectChanges = true
        app.applicationDidFinishLaunching(notice)
        expect(
            login.writes == 1 && !model.login && model.actionTitle == "Open Login Items",
            "failed first registration reflects the actual login setting")
        expect(
            app.menuTool(MCP.action, ["action": "openLoginItems"])?["requested"] as? String == "openLoginItems"
                && SMAppService.opens == 1, "MCP follows the current login action")
        login.rejectChanges = false
        login.status = .enabled
        app.applicationDidBecomeActive(notice)
        wait(0.55)
        expect(model.enabled && travel.running && travel.authorizations == 1, "first activation requests consent")
        expect(
            login.writes == 1 && model.login && model.message.isEmpty,
            "opening panel notices external approval without writing to Login Items")
        expect(Fixture.commands.isEmpty && model.kelvin == nil, "no initial fix means no warmth")
        login.status = .requiresApproval
        expect(
            app.menuTool(MCP.diagnostics, [:])?["availableAction"] as? String == "openLoginItems",
            "reports pending approval action")
        login.status = .enabled
        expect(
            app.menuTool(MCP.diagnostics, [:])?["availableAction"] is NSNull, "clears action after external approval")
        login.rejectChanges = true
        model.login = false
        wait()
        expect(
            model.login && login.writes == 2 && model.actionTitle == "Open Login Items",
            "rejected unregister rolls back once")
        login.rejectChanges = false
        _ = app.menuTool(MCP.settings, ["login": false])
        wait()
        expect(login.status == .notRegistered && login.writes == 3 && model.message.isEmpty, "login toggle unregisters")
        model.login = true
        wait()
        expect(login.status == .enabled && login.writes == 4, "login toggle registers")
        login.status = .notFound
        NSPopover.current?.performClose(nil)
        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        wait()
        expect(
            !model.login && login.writes == 4 && login.status == .notFound,
            "reading external Login Items changes never triggers unregister")

        login.status = .enabled
        _ = app.menuTool(MCP.settings, ["login": false])
        wait()
        expect(login.status == .notRegistered && login.writes == 5 && !model.login, "MCP checks external login changes")

        _ = app.menuTool(MCP.action, ["action": "showSettings"])
        expect(model.settingsVisible && NSPopover.current?.isShown == true, "MCP opens settings")
        _ = app.menuTool(MCP.action, ["action": "closeMenu"])
        expect(NSPopover.current?.isShown == false, "MCP closes the panel")
        _ = app.menuTool(MCP.action, ["action": "showMenu"])
        expect(!model.settingsVisible && NSPopover.current?.isShown == true, "MCP opens overview")
        let firstSky = model.sky
        travel.fix(0)
        until { Fixture.commands.last == "1900.000" && model.kelvin == 1900 }
        expect(Fixture.commands == ["1900.000"] && model.kelvin == 1900, "night at equator")
        expect(model.sunrise != nil && model.sunset != nil && model.phase == .night, "night scene and local sun times")
        let status = app.menuTool(MCP.status, [:])!
        expect(
            status["locationStatus"] as? String == "available" && status["targetKelvin"] as? Int == 1900
                && status["sunrise"] is String && status["sunset"] is String, "menu tool exposes current schedule")
        expect(
            Set(status.keys) == [
                "enabled", "login", "evening", "night", "display", "locationStatus", "phase",
                "sunrise", "sunset", "targetKelvin",
            ], "menu status contains only documented fields")
        let json = String(decoding: MCP.encode(status)!, as: UTF8.self)
        expect(
            !json.contains("Test location") && !json.contains("latitude") && !json.contains("longitude"),
            "no place data in MCP")
        expect(
            app.menuTool(MCP.settings, ["enabled": false, "night": 1950]) == nil && model.enabled,
            "invalid MCP patch is atomic")
        expect(firstSky != nil, "open captures a fallback even without a fix")
        travel.fix(0)
        expect(model.sky == firstSky, "a late location does not redraw the open sky")
        model.settingsVisible = true
        app.popoverDidClose(notice)
        expect(model.sky == nil, "closing releases the snapshot")
        NSPopover.current?.performClose(nil)
        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        let frozen = model.sky
        expect(frozen?.sun == false && frozen != firstSky, "reopen uses the current location")
        expect(!model.settingsVisible, "closing settings returns to the landscape on next open")
        wait()
        var updates = 0
        let token = model.objectWillChange.sink { updates += 1 }
        defer { token.cancel() }
        let lookups = SMAppService.mainApp.statusReads
        for _ in 0..<100 { travel.onChange() }
        print(
            "100 unchanged fixes, \(updates) panel publications, \(SMAppService.mainApp.statusReads - lookups) login status queries"
        )
        expect(updates == 0 && SMAppService.mainApp.statusReads == lookups, "unchanged fixes skip panel and login work")
        wait()
        expect(Fixture.commands.count == 1, "duplicate fixes do not rewrite the same target")
        let count = travel.refreshes
        workspace(NSWorkspace.willSleepNotification)
        until { model.restoration == .confirmed }
        expect(model.sky == frozen, "sleep leaves the snapshot alone")
        expect(Fixture.commands.last == "off", "sleep restores display")
        let sleepCount = Fixture.commands.count
        travel.onChange()
        system(NSApplication.didChangeScreenParametersNotification)
        system(.NSSystemClockDidChange)
        expect(Fixture.commands.count == sleepCount && travel.refreshes == count, "callbacks cannot warm while asleep")
        workspace(NSWorkspace.screensDidWakeNotification)
        expect(
            Fixture.commands.count == sleepCount && travel.refreshes == count,
            "screen wake must not override machine sleep")
        workspace(NSWorkspace.didWakeNotification)
        until { Fixture.commands.last == "wake 1900.000" }
        expect(
            Fixture.commands.last == "wake 1900.000" && travel.refreshes > count,
            "wake validates display and refreshes location")
        expect(model.sky == frozen, "wake keeps the open snapshot")
        let awakeCount = Fixture.commands.count
        workspace(NSWorkspace.screensDidWakeNotification)
        until { Fixture.commands.count > awakeCount }
        expect(
            Fixture.commands.count == awakeCount + 1 && Fixture.commands.last == "wake 1900.000",
            "screen wake resends unchanged target")
        workspace(NSWorkspace.screensDidSleepNotification)
        until { model.restoration == .confirmed }
        let screenSleepCount = Fixture.commands.count
        expect(
            Fixture.commands.last == "off" && app.pendingTimer == nil, "display-only sleep restores and stops updates")
        system(NSApplication.didChangeScreenParametersNotification)
        travel.onChange()
        workspace(NSWorkspace.willSleepNotification)
        workspace(NSWorkspace.didWakeNotification)
        expect(
            Fixture.commands.count == screenSleepCount && app.pendingTimer == nil,
            "a background wake cannot restart the sleeping screen or duplicate off")
        workspace(NSWorkspace.screensDidWakeNotification)
        until { Fixture.commands.last == "wake 1900.000" }
        expect(app.pendingTimer != nil, "screen wake resumes the solar schedule")

        // The panel went dark before final white-point verification. A
        // background wake cannot acknowledge Off or restart the deep target.
        until { model.kelvin == 1900 }
        Fixture.reply("ASLEEP")
        workspace(NSWorkspace.screensDidSleepNotification)
        until { Fixture.rawCommands.last?.hasPrefix("sleep ") == true }
        let deferredCount = Fixture.commands.count
        workspace(NSWorkspace.willSleepNotification)
        workspace(NSWorkspace.didWakeNotification)
        wait()
        expect(
            Fixture.commands.count == deferredCount && model.restoration == .restoring
                && model.kelvin == nil && model.message.isEmpty, "keep sleep verification pending until screen wake")
        Fixture.reply("DELAY")
        workspace(NSWorkspace.screensDidWakeNotification)
        until { Fixture.rawCommands.last?.hasPrefix("off ") == true }
        expect(
            Fixture.commands.count == deferredCount + 1 && model.restoration == .restoring,
            "wake requests a fresh verification before warming")
        try! Data().write(to: Fixture.release)
        until { model.kelvin == 1900 }
        expect(Fixture.commands.suffix(2) == ["off", "wake 1900.000"], "verified wake resumes current warmth once")

        // A quick lid close and reopen can beat the helper's restore reply.
        // Ignore the fixture's stale acknowledgement and recompute once.
        Fixture.reply("DELAY")
        workspace(NSWorkspace.screensDidSleepNotification)
        until { Fixture.commands.last == "off" }
        let pendingCount = Fixture.commands.count
        workspace(NSWorkspace.screensDidWakeNotification)
        workspace(NSWorkspace.didWakeNotification)
        expect(
            Fixture.commands.count == pendingCount && model.restoration == .restoring && model.kelvin == nil,
            "wake waits for the matching sleep restore acknowledgement")
        try! Data().write(to: Fixture.release)
        until { Fixture.commands.last == "wake 1900.000" }
        travel.onChange()
        wait()
        expect(
            Fixture.commands.count == pendingCount + 1 && Fixture.commands.suffix(2) == ["off", "wake 1900.000"],
            "duplicate wakes while restoring produce one immediate target")

        workspace(NSWorkspace.screensDidSleepNotification)
        until { model.restoration == .confirmed }
        travel.fix(nil)
        workspace(NSWorkspace.screensDidWakeNotification)
        expect(Fixture.commands.last == "off" && model.kelvin == nil, "wake waits for a location")
        travel.fix(0)
        until { Fixture.commands.last == "wake 1900.000" }
        expect(Fixture.commands.suffix(2) == ["off", "wake 1900.000"], "a late location still uses immediate warmth")

        Fixture.reply("ASLEEP")
        workspace(NSWorkspace.willSleepNotification)
        until { Fixture.rawCommands.last?.hasPrefix("sleep ") == true }
        TestClock.now = midnight.addingTimeInterval(12 * 3600)
        workspace(NSWorkspace.didWakeNotification)
        until { model.restoration == .confirmed }
        expect(Fixture.rawCommands.last?.hasPrefix("off ") == true, "deferred daylight wake verifies without warming")
        expect(
            model.kelvin == nil && model.phase == .daylight && Fixture.commands.last == "off",
            "wake after sunrise stays neutral")

        // The helper logs the request before acknowledging it. Force the
        // two events apart so a fast local reply cannot hide a UI race.
        Fixture.reply("HOLD_TARGET")
        travel.fix(180)
        until { Fixture.commands.last == "1900.000" }
        expect(model.sky == frozen, "travel and time changes leave the illustration unchanged")
        expect(model.kelvin == nil, "travel waits for a verified adjustment after daylight")
        try! Data().write(to: Fixture.release)
        until { model.kelvin == 1900 }
        expect(model.kelvin == 1900 && Fixture.commands.last == "1900.000", "daylight wake clears before travel")
        NSScreen.mirrored = true
        system(NSApplication.didChangeScreenParametersNotification)
        until { model.restoration == .confirmed }
        expect(model.kelvin == nil && Fixture.commands.last == "off", "mirroring stops adjustments")
        NSScreen.mirrored = false
        NSScreen.builtIn = false
        system(NSApplication.didChangeScreenParametersNotification)
        expect(model.kelvin == nil && Fixture.commands.last == "off", "external-only display stays neutral")
        NSScreen.builtIn = true
        system(NSApplication.didChangeScreenParametersNotification)
        until { model.restoration == .active }
        expect(Fixture.commands.last == "sync 1900.000", "built-in display returns")
        workspace(NSWorkspace.sessionDidResignActiveNotification)
        expect(Fixture.commands.last == "off", "inactive session restores")
        workspace(NSWorkspace.screensDidWakeNotification)
        expect(Fixture.commands.last == "off", "screen wake must not override inactive session")
        workspace(NSWorkspace.sessionDidBecomeActiveNotification)
        until { Fixture.commands.last == "wake 1900.000" }
        expect(Fixture.commands.last == "wake 1900.000", "deferred screen wake survives session activation")
        workspace(NSWorkspace.sessionDidResignActiveNotification)
        until { model.restoration == .confirmed }
        workspace(NSWorkspace.sessionDidBecomeActiveNotification)
        until { Fixture.commands.last == "sync 1900.000" }
        expect(Fixture.commands.last == "sync 1900.000", "session activation alone uses ordinary revalidation")
        workspace(NSWorkspace.sessionDidResignActiveNotification)
        workspace(NSWorkspace.willSleepNotification)
        workspace(NSWorkspace.didWakeNotification)
        expect(Fixture.commands.last == "off", "machine wake cannot override inactive session")
        workspace(NSWorkspace.willSleepNotification)
        workspace(NSWorkspace.sessionDidBecomeActiveNotification)
        expect(Fixture.commands.last == "off", "session activation cannot override machine sleep")
        workspace(NSWorkspace.didWakeNotification)
        until { Fixture.commands.last == "wake 1900.000" }
        expect(Fixture.commands.last == "wake 1900.000", "resume only after both blockers clear")

        workspace(NSWorkspace.willSleepNotification)
        until { model.restoration == .confirmed }
        NSScreen.builtIn = false
        TestClock.now = midnight.addingTimeInterval(6 * 3600 + 5)
        workspace(NSWorkspace.didWakeNotification)
        expect(Fixture.commands.last == "off", "wake waits for the built-in display")
        TestClock.now.addTimeInterval(5)
        NSScreen.builtIn = true
        system(NSApplication.didChangeScreenParametersNotification)
        until { Fixture.commands.last == "wake 5317.724" && model.kelvin != nil }
        expect(
            Fixture.commands.suffix(2) == ["off", "wake 5317.724"],
            "late display recomputes the moving target when it becomes available")

        let changes = travel.refreshes
        system(.NSCalendarDayChanged)
        system(.NSSystemTimeZoneDidChange)
        TestClock.now = midnight.addingTimeInterval(6 * 3600)
        system(.NSSystemClockDidChange)
        expect(travel.refreshes >= changes + 3, "refresh location on calendar, time zone and clock changes")
        let start = model.kelvin ?? 0
        expect(start > 3400 && start < 6500, "clock change in the middle of a solar ramp")
        expect(app.pendingTimer?.tolerance == 0, "no timer tolerance during an active ramp")
        let rampCount = Fixture.commands.count
        let rampLookups = SMAppService.mainApp.statusReads
        updates = 0
        TestClock.now.addTimeInterval(5)
        wait(0.25)
        expect(Fixture.commands.count == rampCount, "ramp timer does not immediately refire")
        wait(5.5)
        let warm = model.kelvin ?? 0
        expect(
            Fixture.commands.count == rampCount + 1 && warm < start && warm > 3400,
            "five-second timer advances sunset fade")
        print(
            "One changing target with acknowledgement, \(updates) panel publications, \(SMAppService.mainApp.statusReads - rampLookups) login status queries"
        )
        expect(
            updates == 1 && SMAppService.mainApp.statusReads == rampLookups, "fade publishes only the new temperature")
        // These two steps share a 10 K readout but differ at 1 K and at
        // the fractional precision used by the display controller.
        expect(warm == 5320 && app.tooltip == "Skymra · 5325 K", "round panel and tooltip independently")
        updates = 0
        TestClock.now.addTimeInterval(5)
        travel.onChange()
        until { Fixture.commands.last == "5317.724" && app.tooltip == "Skymra · 5318 K" }
        expect(Fixture.commands.suffix(2) == ["5324.938", "5317.724"], "send both fractional steps")
        expect(
            model.kelvin == warm && updates == 0 && app.tooltip == "Skymra · 5318 K",
            "unchanged readout skips panel publication, including after confirmation")

        // Change the clock between command and warning. Recomputing on WARN
        // would send another target and turn a moving fade into a reply loop.
        Fixture.reply("WARN_LATER")
        system(NSApplication.didChangeScreenParametersNotification)
        until { Fixture.commands.last == "sync 5317.724" }
        let warnedCount = Fixture.commands.count
        let warnedTimer = app.pendingTimer
        TestClock.now.addTimeInterval(1)
        try! Data().write(to: Fixture.release)
        until { model.message == "Limit" }
        wait()
        expect(
            model.message == "Limit" && Fixture.commands.count == warnedCount && app.pendingTimer === warnedTimer,
            "a warning updates presentation without rescheduling a moving fade")
        TestClock.now.addTimeInterval(-1)

        func slowTimer() -> Bool {
            guard let timer = app.pendingTimer else { return false }
            return (895...901).contains(timer.fireDate.timeIntervalSinceNow) && timer.tolerance == 1
        }
        NSScreen.mirrored = true
        system(NSApplication.didChangeScreenParametersNotification)
        expect(slowTimer() && Fixture.commands.last == "off", "mirroring pauses ramp polling")
        NSScreen.mirrored = false
        NSScreen.builtIn = false
        system(NSApplication.didChangeScreenParametersNotification)
        expect(slowTimer(), "external-only display pauses ramp polling")
        let rampTime = TestClock.now
        let boundary = Solar.state(at: rampTime, latitude: 0, longitude: 180, evening: 3400, night: 1900).nextEvent!
        TestClock.now = boundary.addingTimeInterval(-60)
        travel.onChange()
        expect(
            (55...61).contains(app.pendingTimer?.fireDate.timeIntervalSinceNow ?? 0),
            "blocked display still schedules the next solar event")
        TestClock.now = rampTime
        NSScreen.builtIn = true
        system(NSApplication.didChangeScreenParametersNotification)
        until { Fixture.commands.last == "sync 5317.724" }
        expect(
            Fixture.commands.last == "sync 5317.724" && app.pendingTimer?.tolerance == 0,
            "returning display immediately resumes the current fade")
        Fixture.reply("ERROR Test ramp fault")
        system(NSApplication.didChangeScreenParametersNotification)
        until { Fixture.commands.last == "off" }
        expect(
            slowTimer() && model.kelvin == nil && model.actionTitle == "Retry",
            "controller error cancels the outstanding ramp timer")
        model.action()
        until { Fixture.commands.last == "5317.724" && model.kelvin == warm }
        expect(
            Fixture.commands.suffix(2) == ["retry", "5317.724"] && app.pendingTimer?.tolerance == 0,
            "Retry resumes the current ramp immediately")

        Fixture.reply("HOLD_TARGET")
        system(NSApplication.didChangeScreenParametersNotification)
        until { model.restoration == .failed }
        expect(
            slowTimer() && model.kelvin == nil && model.actionTitle == "Retry" && model.message.contains("timed out")
                && app.tooltip == "Skymra · Check display",
            "a stalled adjustment clears the previous reading and pauses fade updates")
        try! Data().write(to: Fixture.release)
        until { Fixture.commands.last == "EOF" }
        travel.onChange()
        expect(model.restoration == .failed && model.kelvin == nil, "late success cannot clear the error latch")
        model.action()
        until { model.restoration == .active && model.kelvin == warm }
        expect(
            Fixture.commands.suffix(3) == ["sync 5317.724", "EOF", "5317.724"] && app.pendingTimer?.tolerance == 0,
            "a fresh helper resumes the fade only after Retry")

        Fixture.reply("DELAY")
        expect(app.menuTool(MCP.settings, ["enabled": false]) != nil, "MCP disable requests restoration")
        until { Fixture.commands.last == "off" }
        wait()
        expect(
            model.restoration == .restoring && model.displayLabel == "Restoring…" && model.kelvin == nil,
            "generic OK, stale warning and wrong request cannot confirm Off")
        expect(
            app.pendingTimer == nil && app.tooltip == "Skymra · Restoring…"
                && model.detail != "Display settings restored",
            "off stops the solar timer while the helper restores")
        try! Data().write(to: Fixture.release)
        until { model.restoration == .confirmed }
        expect(model.displayLabel == "Off" && app.tooltip == "Skymra · Off", "only matching restore confirms Off")
        expect(
            !travel.running && !prefs.bool(forKey: "enabled") && Fixture.commands.last == "off",
            "off persists and restores")
        let offStatus = app.menuTool(MCP.status, [:])!
        expect(
            ["phase", "sunrise", "sunset", "targetKelvin"].allSatisfy { offStatus[$0] is NSNull },
            "no stale solar status when off")
        let savedNight = model.night
        let offCount = Fixture.commands.count
        _ = app.menuTool(MCP.settings, ["night": savedNight == 2500 ? 2600 : 2500])
        wait()
        expect(
            model.night != savedNight && !model.enabled && Fixture.commands.count == offCount
                && app.menuTool(MCP.status, [:])?["locationStatus"] as? String == "off", "MCP adjustment stays off")
        _ = app.menuTool(MCP.settings, ["night": savedNight])
        workspace(NSWorkspace.screensDidSleepNotification)
        workspace(NSWorkspace.screensDidWakeNotification)
        workspace(NSWorkspace.didWakeNotification)
        expect(Fixture.commands.last == "off" && !travel.running, "wake cannot override off")
        model.enabled = true
        until { Fixture.commands.last == "5317.724" && model.kelvin == warm }
        expect(
            travel.running && model.kelvin == warm && Fixture.commands.last == "5317.724",
            "wake while disabled does not change the next manual enable")

        // A re-enable while restoration is pending must recompute after the matching response.
        Fixture.reply("DELAY")
        model.enabled = false
        until { Fixture.commands.last == "off" }
        workspace(NSWorkspace.screensDidWakeNotification)
        model.enabled = true
        wait()
        expect(
            Fixture.commands.last == "off" && model.restoration == .restoring,
            "warmth waits behind the pending restoration")
        try! Data().write(to: Fixture.release)
        until { model.kelvin == warm && Fixture.commands.last == "5317.724" }
        expect(model.restoration == .active && model.kelvin == warm, "re-enable resumes after restoration")
        expect(Fixture.commands.suffix(2) == ["off", "5317.724"], "wake while disabling cannot bypass smoothing")

        // Two clients can submit changes before the next main run-loop turn.
        Fixture.reply("DELAY")
        let rapidStart = Fixture.commands.count
        _ = app.menuTool(MCP.settings, ["enabled": false])
        expect(!travel.running && app.pendingTimer == nil, "Off stops location and scheduling before returning")
        _ = app.menuTool(MCP.settings, ["enabled": true])
        until { Fixture.commands.count > rapidStart }
        expect(
            Fixture.commands.dropFirst(rapidStart) == ["off"] && model.restoration == .restoring,
            "same-turn enable cannot skip restoration")
        try! Data().write(to: Fixture.release)
        until { model.kelvin == warm && Fixture.commands.last == "5317.724" }
        expect(Fixture.commands.dropFirst(rapidStart) == ["off", "5317.724"], "resume only after verified Off")

        // The safety timer still runs in continuous daylight or darkness.
        // Its internal deadline must never become a moving label in the menu.
        travel.latitude = 69.6
        travel.longitude = 18.9
        for (day, label, phase) in [
            ("2026-06-21", "Polar day", SolarPhase.daylight),
            ("2026-12-21", "Polar night", SolarPhase.night),
        ] {
            TestClock.now = ISO8601DateFormatter().date(from: day + "T00:00:00Z")!
            travel.onChange()
            wait()
            expect(model.next == label && model.phase == phase && slowTimer(), "stable " + label)
            updates = 0
            for _ in 1..<96 {
                TestClock.now.addTimeInterval(900)
                travel.onChange()
            }
            expect(updates == 0 && model.next == label && slowTimer(), "no repeated publications for " + label)
        }
        TestClock.now = rampTime
        travel.fix(180)
        wait()
        expect(model.next.contains(" at ") && model.kelvin == warm, "travel restores the timed event")

        travel.needsPermission = true
        travel.message = "Allow test location."
        travel.fix(nil)
        wait()
        expect(
            model.kelvin == nil && model.sunrise == nil && model.sunset == nil && Fixture.commands.last == "off",
            "lost location restores")
        expect(app.menuTool(MCP.action, ["action": "retry"])?["refusal"] != nil, "unavailable action has no effect")
        _ = app.menuTool(MCP.action, ["action": "openLocationServices"])
        expect(travel.openedSettings == 1, "location settings action")
        travel.needsPermission = false
        travel.message = ""
        TestClock.now = midnight
        travel.fix(0)
        model.night = 2200
        model.night = 2000
        model.evening = 3700
        until { Fixture.commands.last == "2000.000" && model.kelvin == 2000 }
        expect(
            prefs.integer(forKey: "night") == 2000 && prefs.integer(forKey: "evening") == 3700,
            "debounced temperatures saved")
        expect(
            Fixture.commands.last == "2000.000" && !Fixture.commands.contains("2200.000"),
            "only final slider setting applied")

        Fixture.reply("WARN Test limit")
        system(NSApplication.didChangeScreenParametersNotification)
        until { model.message == "Test limit" }
        expect(model.message == "Test limit" && model.kelvin == 2700, "fallback warning")
        expect(
            app.menuTool(MCP.status, [:])?["targetKelvin"] as? Int == 2700
                && app.menuTool(MCP.diagnostics, [:])?["warning"] as? Bool == true, "MCP reflects fallback limit")
        system(NSApplication.didChangeScreenParametersNotification)
        until { model.message.isEmpty }
        expect(model.message.isEmpty && model.kelvin == 2000, "confirmation clears the warning and fallback reading")
        expect(app.menuTool(MCP.status, [:])?["targetKelvin"] as? Int == 2000, "confirmed reading")
        Fixture.reply("ERROR /Users/Fixture/Private\nWARN Delayed warning\nOK")
        system(NSApplication.didChangeScreenParametersNotification)
        until { Fixture.commands.last == "off" }
        let diagnostics = app.menuTool(MCP.diagnostics, [:])!
        expect(
            Set(diagnostics.keys) == [
                "display", "controllerError", "warning", "loginNeedsApproval", "loginRequestFailed", "availableAction",
            ],
            "diagnostics omit preferences, location and error text")
        expect(
            diagnostics["controllerError"] as? Bool == true
                && !String(decoding: MCP.encode(diagnostics)!, as: UTF8.self).contains("Fixture"),
            "diagnostics omit file paths")
        expect(
            model.message == "/Users/Fixture/Private" && model.kelvin == nil && model.actionTitle == "Retry",
            "display failure")
        expect(Fixture.commands.last == "off", "failure orders a restore despite stale outputs")
        let stoppedCount = Fixture.commands.count
        travel.onChange()
        system(NSApplication.didChangeScreenParametersNotification)
        expect(Fixture.commands.count == stoppedCount, "automatic refresh cannot resume after failure")
        _ = app.menuTool(MCP.action, ["action": "retry"])
        until { Fixture.commands.last == "2000.000" && model.kelvin == 2000 }
        expect(
            Fixture.commands.suffix(2) == ["retry", "2000.000"] && model.kelvin == 2000 && model.message.isEmpty,
            "explicit retry restores target")
        Fixture.reply("MISSING")
        model.enabled = false
        until { model.restoration == .failed }
        expect(
            !model.enabled && model.message.contains("timed out") && model.actionTitle == "Retry",
            "missing acknowledgement reaches a bounded failure")
        expect(
            app.tooltip == "Skymra · Check display" && model.detail != "Display settings restored",
            "no success presentation on timeout")
        model.action()
        until { model.restoration == .idle && Fixture.commands.last == "EOF" }
        expect(
            model.message.isEmpty && !model.enabled && model.displayLabel == "Off",
            "retry while disabled restores without warming")
        expect(
            Fixture.commands.suffix(2) == ["off", "EOF"],
            "retry requires a fresh helper after an unresponsive worker")
        model.enabled = true
        until { Fixture.commands.last == "2000.000" }

        Fixture.reply("DELAY")
        model.enabled = false
        until { model.restoration == .failed }
        try! Data().write(to: Fixture.release)
        until { Fixture.commands.last == "EOF" }
        expect(
            model.restoration == .failed && model.message.contains("timed out"),
            "matching success after the deadline cannot silently clear the failure")
        model.enabled = true
        until { Fixture.commands.last == "2000.000" && model.restoration == .active }
        expect(model.restoration == .active, "explicit re-enable verifies recovery then warms")

        Fixture.reply("FAIL_OFF")
        model.enabled = false
        until { model.message == "Failed restore" }
        wait()
        expect(
            Fixture.commands.suffix(3) == ["2000.000", "off", "off"] && model.message == "Failed restore",
            "failure of off gets exactly one retry")
        model.enabled = true
        until { Fixture.commands.last == "2000.000" }
        expect(
            Fixture.commands.suffix(3) == ["retry", "off", "2000.000"] && model.message.isEmpty,
            "explicit re-enable releases the fault latch")
        try! Data().write(to: Fixture.recoveryHold)
        Fixture.reply("EXIT")
        system(NSApplication.didChangeScreenParametersNotification)
        until { Fixture.commands.last == "RESTORE" }
        expect(Fixture.commands.last == "RESTORE" && model.actionTitle == "Retry", "child exit runs restore helper")
        let incompatible = "Incompatible display interface"
        try! incompatible.write(to: Fixture.startup, atomically: true, encoding: .utf8)
        try! Data().write(to: Fixture.startupHold)
        model.action()
        until { model.restoration == .restoring }
        expect(
            model.restoration == .restoring && FileManager.default.fileExists(atPath: Fixture.startup.path),
            "Retry waits for the running recovery process to release its lock")
        try! FileManager.default.removeItem(at: Fixture.recoveryHold)
        until { model.message == incompatible && model.actionTitle == "Retry" }
        expect(
            model.message == incompatible && model.restoration == .failed && model.kelvin == nil,
            "retain the specific startup error before helper exit")
        // The helper has reported its error but still owns the display lock.
        // Retry must wait for that exact process to exit before replacing it.
        model.action()
        until { model.restoration == .restoring }
        expect(Fixture.commands.last == "RESTORE", "no replacement target before the failed helper exits")
        try! FileManager.default.removeItem(at: Fixture.startupHold)
        until { Fixture.commands.last == "2000.000" && model.restoration == .active }
        expect(Fixture.commands.filter { $0 == "RESTORE" }.count == 1, "failed startup avoids redundant recovery")
        expect(
            Fixture.commands.suffix(2) == ["RESTORE", "2000.000"] && model.message.isEmpty,
            "retry starts one replacement child")

        // A crash cannot count as confirmation even if the child already read off.
        try! Data().write(to: Fixture.recoveryFailure)
        Fixture.reply("EXIT")
        model.enabled = false
        until { model.message.contains("Automatic display recovery failed") }
        expect(
            Fixture.commands.filter { $0 == "RESTORE" }.count == 2
                && model.message.contains("Automatic display recovery failed"),
            "the crash recovery helper's failure reaches the user")
        expect(
            Fixture.commands.suffix(2) == ["off", "RESTORE"] && model.restoration == .failed
                && model.displayLabel == "Check display" && model.actionTitle == "Retry",
            "unacknowledged off and worker exit leave an actionable failure")
        let exitCount = Fixture.commands.count
        model.action()
        until { model.restoration == .idle }
        expect(
            !model.enabled && model.displayLabel == "Off" && model.message.isEmpty
                && Fixture.commands.count == exitCount, "retry after a crash while off starts idle")
        model.enabled = true
        until { Fixture.commands.last == "2000.000" }

        // An intentional exit after a final error must not trigger another
        // automatic attempt to modify a display with a conflicting owner.
        Fixture.reply("CONFLICT")
        system(NSApplication.didChangeScreenParametersNotification)
        until { model.message == "Display restore conflict" && model.restoration == .restoring }
        try! Data().write(to: Fixture.release)
        until { model.message == "Display restore conflict" && model.restoration == .failed }
        expect(model.actionTitle == "Retry" && model.kelvin == nil, "final helper conflict stays actionable")
        try! Data().write(to: Fixture.readyHold)
        model.action()
        workspace(NSWorkspace.screensDidWakeNotification)
        expect(
            Fixture.commands.last == "sync 2000.000" && model.restoration == .restoring && model.kelvin == nil,
            "wake waits for the new helper's startup recovery")
        try! FileManager.default.removeItem(at: Fixture.readyHold)
        until { Fixture.commands.last == "wake 2000.000" && model.restoration == .active }
        expect(
            Fixture.commands.suffix(2) == ["sync 2000.000", "wake 2000.000"]
                && Fixture.commands.filter { $0 == "RESTORE" }.count == 2,
            "deliberate exit skips automatic recovery and deferred wake runs after READY")

        // Quit before the preferences debounce or next run-loop turn.
        expect(
            app.menuTool(MCP.settings, ["evening": 4100, "night": 2200, "enabled": false]) != nil,
            "MCP settings use the live controller")
        app.applicationWillTerminate(notice)
        expect(app.menuTool(MCP.settings, ["enabled": true]) == nil, "no requests during shutdown")
        expect(
            prefs.integer(forKey: "evening") == 4100 && prefs.integer(forKey: "night") == 2200,
            "quit preserves the final temperatures")
        expect(!prefs.bool(forKey: "enabled"), "quit preserves an immediate disable")
        until { Fixture.commands.last == "EOF" }
        expect(Fixture.commands.last == "EOF" && !travel.running, "quit closes input and stops travel")
        targetAcknowledgements()
        updateSafety()
        print("\(checks) offline controller checks, \(failures) failures")
        if failures > 0 { exit(1) }
    }
}
