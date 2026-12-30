import Foundation
import CoreGraphics

enum Warmth {
    // Measured on this M5 Pro, with controlled blending near the native limit.
    // These knots are initial guesses. The live white point depends on the room.
    static let knots: [(Double, Double)] = [
        (2600, 0), (2500, 0.068), (2400, 0.158),
        (2300, 0.27), (2200, 0.39), (2100, 0.57),
        (2000, 0.75), (1900, 0.94),
    ]
    static func strength(_ k: Double) -> Double {
        for (high, low) in zip(knots, knots.dropFirst()) where k >= low.0 {
            return high.1 + (low.1 - high.1) * max(0, (high.0 - k) / (high.0 - low.0))
        }
        return knots.last!.1
    }
    static func u(_ x: Double, _ y: Double) -> Double { 4 * x / (3 - 2 * x + 12 * y) }
    /// Returns the reference white point’s u coordinate for a target in kelvin.
    /// The feedback loop compares it with the display’s reported chromaticity.
    static func reference(_ k: Double) -> Double {
        // Kang et al. (2002), Planckian locus segment for 1900...2600 K.
        let z = 1000 / min(2600, max(1900, k))
        let x = ((-0.2661239 * z - 0.2343589) * z + 0.8776956) * z + 0.179910
        let y =
            k <= 2222
            ? ((-1.1063814 * x - 1.34811020) * x + 2.18555832) * x - 0.20219683
            : ((-0.9549476 * x - 1.37418593) * x + 2.09137015) * x - 0.16748867
        return u(x, y)
    }

    static func initialStrength(_ amount: Double) -> Float { Float(min(0.45, amount)) }

    /// Limits increases in True Tone strength as the white point approaches the
    /// warmth limit. Pass a negative `previous` for the first adjustment.
    static func bounded(_ requested: Double, previous: Float, x: Double, y: Double) -> Float {
        let wanted = min(1, max(0, requested))
        if previous < 0 { return initialStrength(wanted) }
        let room = max(0, min((reference(1930) - u(x, y)) * 8, (0.537 - x) * 8))
        return Float(min(wanted, Double(previous) + min(0.18, room)))
    }
}

/// Owns the display lock for the lifetime of the helper process. Initialization
/// restores settings from any pending journal before accepting a new target.
final class Engine {
    static let home = DisplayPlatform.home
    static let journal = home.appendingPathComponent("Display.json")
    static let conflict = home.appendingPathComponent("Display.conflict")
    static var disputed: Bool { FileManager.default.fileExists(atPath: conflict.path) }
    static let span: [Float] = [1900, 4100, 6500]
    let cb: Brightness
    private var health: UpdateHealth
    private var record: DisplayJournal?
    private var original: Baseline? { record?.saved }
    private var claim = DisplayClaim()
    private(set) var recoveryMessage = "No pending display recovery."
    private var last: Double?
    private var deep = false
    private var awaitingWhite = false
    private var trim = 0.0
    private var mode = 2
    private var lastStrength: Float = -1
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var settledAt: TimeInterval = 0
    private var nextCheck: TimeInterval = 0
    private var expectedLab: [String: Float]?
    private var limited = false

    // This path is also used by --check. Never acquire the controller lock,
    // edit the journal, restore a setting or issue a test write here.
    private static func recoverySettings() throws -> DisplayJournal? {
        let data: Data
        do {
            data = try Data(contentsOf: journal)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw DisplayIssue("Cannot read the display recovery file. Check access to Display.json.")
        }
        do {
            return try JSONDecoder().decode(DisplayJournal.self, from: data)
        } catch {
            throw DisplayIssue(
                "Invalid display recovery settings. Display.json was kept. Check Displays before retrying.")
        }
    }

    /// Reads display state without taking control or testing writes. Exit codes
    /// are 0 for ready or active, 1 for a failed check and 2 for a blocking condition.
    static func checkCompatibility(builtIn: Bool) -> (code: Int32, message: String) {
        do {
            let cb = try Brightness()
            let saved = try recoverySettings()
            let state = try Baseline.read(cb)
            try cb.checkSessionSupport()
            guard builtIn else { return (2, "Waiting for an active, unmirrored built-in display.") }
            guard state.night.available else { return (2, "Night Shift is unavailable in the current display preset.") }
            guard state.night.mode == 0 else { return (2, "Turn off the Night Shift schedule in Displays.") }
            if let saved {
                let plan = RecoveryPlan.plan(journal: saved, live: state)
                if plan == .verified { try saved.checkWhite(cb) }
                guard !disputed || plan == .verified else { return (2, RecoveryPlan.conflict.explanation) }
                guard state.night.enabled, plan == .restore else { return (2, plan.explanation) }
                guard state.night.controlled, state.factor == 1 else {
                    return (2, "Recovery settings found without the expected session.")
                }
                return (0, "Skymra override detected. Saved recovery settings are valid.")
            }
            guard !state.night.enabled, state.factor == 0 else {
                return (2, "Night Shift is already active. Turn it off before starting Skymra.")
            }
            if !state.settings.toneEnabled, let white = cb.white, white.0 > 0.40 {
                return (
                    2, "Warm white point with Night Shift and True Tone off. Check Displays before starting Skymra."
                )
            }
            return (0, "Display settings are readable and ready for Skymra.")
        } catch {
            return (1, "Compatibility check failed. \(error)")
        }
    }

    init(explicitRestore: Bool = false) throws {
        cb = try Brightness()
        try FileManager.default.createDirectory(at: Self.home, withIntermediateDirectories: true)
        let fd = open(Self.home.appendingPathComponent("Control.lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw DisplayIssue("Another Skymra controller is running.")
        }
        health = UpdateHealth()
        // The lock belongs to this process until the kernel closes it at exit.
        // Check the current OS property layout before the first write, even
        // when starting up with a recovery file from a previous macOS build.
        let saved = try Self.recoverySettings()
        let live = try Baseline.read(cb)
        if let saved { try recover(saved, live: live, explicit: explicitRestore) }
    }

    /// A relaunch or helper restart must never authorize writes just because a
    /// file exists. Keep ambiguous journals until a deliberate --restore.
    private func recover(_ journal: DisplayJournal, live: Baseline.Snapshot, explicit: Bool) throws {
        let plan = RecoveryPlan.plan(journal: journal, live: live)
        switch plan {
        case .verified:
            try journal.checkWhite(cb)
            try finishRecovery()
            recoveryMessage = "Display settings already restored. No display changes made."
        case .superseded where explicit:
            let archive = Self.home.appendingPathComponent("Display-\(UUID().uuidString).superseded")
            try FileManager.default.moveItem(at: Self.journal, to: archive)
            try? FileManager.default.removeItem(at: Self.conflict)
            recoveryMessage = "Kept current display settings. Archived Display.json as \(archive.lastPathComponent)."
        case .conflict, .superseded:
            throw DisplayIssue(plan.explanation)
        case .confirm, .restore:
            // A previous worker observed an actual edit. Never downgrade
            // that evidence to a probable match after losing its memory.
            if Self.disputed {
                guard !live.night.enabled, live.factor == 0 else {
                    throw DisplayIssue(RecoveryPlan.conflict.explanation)
                }
                guard explicit else { throw DisplayIssue(RecoveryPlan.confirm.explanation) }
            }
            guard plan == .restore || explicit else { throw DisplayIssue(plan.explanation) }
            record = journal
            claim.begin(live.settings, active: live.night.enabled || live.factor != 0)
            claim.sessionConfirmed = live.night.controlled
            try restore(recovering: live)
            recoveryMessage = "Restored and verified the saved display settings."
        }
    }

    private func finishRecovery() throws {
        try FileManager.default.removeItem(at: Self.journal)
        try? FileManager.default.removeItem(at: Self.conflict)
    }

    /// Restores the saved settings and removes the journal only after verification.
    /// If restoration fails, the journal remains available for a later recovery attempt.
    func restore(recovering live: Baseline.Snapshot? = nil, sleeping: Bool = false) throws {
        guard let journal = record else { return }
        // A missing white-point reading may itself have triggered cleanup.
        // Validate every writable field before rollback, then verify the
        // complete snapshot, including the white point, after restoration.
        let current = try live ?? Baseline.read(cb, requireWhite: false)
        if !journal.matchesIdle(current) {
            guard !awaitingWhite else { try DisplayClaim.refuseChange() }
            try claim.check(current, saved: journal.saved)
            // An interruption before the first CCT write needs no new target.
            let untouched =
                journal.saved.matchesTarget(current.settings) && !current.night.enabled && current.factor == 0
            let destination = untouched ? journal.saved : journal.idleSettings
            try destination.reinstate(cb, recovering: current, journal: journal, claim: &claim)
        }
        do {
            try verifyWhite(journal)
        } catch {
            // Only an explicit sleep request with every writable field
            // already restored may leave white verification pending.
            guard sleeping, !Self.disputed else { throw error }
            awaitingWhite = true
            deep = false
            return
        }
        try health.verifyRestore(cb, journal: journal)
        try finishRecovery()
        awaitingWhite = false
        health.didRestore()
        claim = DisplayClaim()
        record = nil; last = nil; deep = false; limited = false
        lastStrength = -1; trim = 0; expectedLab = nil
    }

    /// The sensor can lag behind screen wake. Re-read the full snapshot
    /// after each wait and refuse edits without writing to the display.
    private func verifyWhite(_ journal: DisplayJournal) throws {
        if awaitingWhite {
            for delay: UInt32 in [80_000, 160_000, 320_000] {
                if (try? journal.checkWhite(cb)) != nil { return }
                DisplayPlatform.settle(delay)
                guard journal.matchesIdle(try Baseline.read(cb, requireWhite: false)) else {
                    try DisplayClaim.refuseChange()
                }
            }
        }
        try journal.checkWhite(cb)
    }

    /// Update the baseline and wake intent together before a zero-period
    /// request. A normal fade never needs a journal rewrite per step.
    private func save(_ entry: DisplayJournal) throws {
        var entry = entry
        if let record {
            entry.session?.whiteX = record.session?.whiteX
        } else if !entry.saved.toneEnabled {
            guard let white = cb.white else { throw DisplayIssue("Cannot read the display white point.") }
            entry.session?.whiteX = white.0
        }
        try JSONEncoder().encode(entry).write(to: Self.journal, options: .atomic)
        if health.needsApply, try Self.recoverySettings() != entry {
            throw DisplayIssue("macOS update check failed. Could not verify display recovery settings.")
        }
        record = entry
    }

    /// Check synchronously on wake. Preserve the usual settling window
    /// for slow displays and validate ownership after every wait.
    private func prepared(
        _ delay: UInt32, immediate: Bool, saved: Baseline,
        ready: (Baseline.Snapshot) -> Bool
    ) throws -> Bool {
        if immediate, let state = try? Baseline.read(cb, requireWhite: false) {
            try claim.check(state, saved: saved)
            if ready(state) { return true }
        }
        return try ready(claim.settle(delay, cb, saved: saved))
    }

    /// Preload the solar target while Night Shift is off. Only an untimed
    /// session is accepted at startup. macOS can timestamp it later on sleep.
    private func acquire(wakeTarget: Float?) throws {
        try cb.checkSessionSupport()
        let immediate = wakeTarget != nil
        let baseline = try Baseline.capture(cb, waking: immediate)
        if Self.disputed { try FileManager.default.removeItem(at: Self.conflict) }
        try save(DisplayJournal(baseline, wakeTarget: wakeTarget))
        claim.begin(baseline)
        claim.record { $0.range = Self.span }
        try cb.put(Brightness.range, Self.span as NSArray)
        guard try prepared(100_000, immediate: immediate, saved: baseline, ready: { $0.settings.range == Self.span })
        else { throw DisplayIssue("This display does not support Skymra's temperature range.") }
        claim.confirm()
        if baseline.toneEnabled {
            claim.record { $0.toneEnabled = false }
            try cb.enabled(cb.tone, false)
        }
        let initial = wakeTarget ?? 6500
        let duration = immediate ? DisplayTransition.wake : DisplayTransition.preparation(from: baseline)
        claim.record { $0.requestTarget(initial, over: duration) }
        try cb.setCCT(initial, over: duration)
        guard
            try prepared(
                120_000, immediate: immediate, saved: baseline,
                ready: {
                    !$0.settings.toneEnabled && $0.settings.temperature == initial
                        && $0.settings.period == duration && !$0.settings.commit
                })
        else { throw DisplayIssue("macOS did not prepare the requested display temperature. Skymra stopped.") }
        claim.confirm()
        claim.initiatedNightShift = true
        try cb.enableSession()
        for delay: UInt32 in [150_000, 80_000, 160_000] {
            if try prepared(
                delay, immediate: immediate && delay == 150_000, saved: baseline,
                ready: {
                    claim.matchesRequest($0) && !$0.night.hasTimestamp
                })
            {
                claim.sessionConfirmed = true
                return
            }
        }
        throw DisplayIssue("macOS did not confirm Skymra's Night Shift session. Skymra stopped.")
    }

    /// Until the first post-wake CCT write, only the previous wake
    /// target and the explicitly requested tone transition are recoverable.
    private func noteTransition(_ change: DisplayJournal.ToneChange) throws {
        guard last != nil, let saved = original, let session = record?.session, let target = session.wakeTarget else {
            return
        }
        try save(DisplayJournal(saved, wakeTarget: target, adaptation: session.adaptation, pendingTone: change))
    }

    private func extended(_ k: Double, _ seconds: Float, _ saved: Baseline, force: Bool) throws {
        let waking = seconds == DisplayTransition.wake
        if !deep {
            try noteTransition(.enter)
            var map = saved.mapping
            mode = 2; map[mode] = 0
            claim.record { $0.mapping = map }
            try cb.put(Brightness.mapping, map as NSDictionary)
            claim.record { $0.mode = mode }
            try cb.setMode(mode, waking ? DisplayTransition.wake : DisplayTransition.prepareDeep)
            guard
                try prepared(
                    140_000, immediate: waking, saved: saved,
                    ready: {
                        $0.night.controlled && $0.settings.mode == mode && $0.settings.mapping == map
                    })
            else { throw DisplayIssue("macOS did not prepare True Tone for deep warmth.") }
            claim.record { $0.toneEnabled = true }
            try cb.enabled(cb.tone, true)
            guard
                try prepared(
                    180_000, immediate: waking, saved: saved,
                    ready: {
                        $0.night.controlled && $0.settings.toneEnabled
                    })
            else { throw DisplayIssue("True Tone is unavailable for deep warmth.") }
            deep = true
        }
        let amount = Warmth.strength(k)
        var white = cb.white
        if waking && white == nil {
            let state = try claim.settle(80_000, cb, saved: saved)
            if claim.matchesRequest(state) { white = cb.white }
        }
        guard let (x, y) = white else { throw DisplayIssue("Cannot verify the display white point.") }
        let strength = Warmth.bounded(amount + trim, previous: lastStrength, x: x, y: y)
        trim = Double(strength) - amount
        if strength != lastStrength {
            // CoreBrightness picks up a new mapping when switching modes.
            let next = mode == 2 ? 3 : 2
            var mapping = saved.mapping
            mapping[next] = strength
            mapping[mode] = max(lastStrength, 0)
            try noteTransition(.adjust(.init(mode: next, strength: strength, other: max(lastStrength, 0))))
            claim.record { $0.mapping = mapping }
            try cb.put(Brightness.mapping, mapping as NSDictionary)
            claim.record { $0.mode = next }
            try cb.setMode(next, seconds)
            mode = next; lastStrength = strength
        } else if !force, let expectedLab, cb.get("LabShift") as? [String: Float] == expectedLab {
            // The safety bound can hold strength steady as CCT changes.
            // Skip the write only if macOS still has the expected shift.
            return
        }
        let lab = saved.labShift(strength: strength)
        claim.record { $0.lab = lab }
        try cb.put("LabShift", lab as NSDictionary)
        expectedLab = lab
    }

    private func intact() -> Bool {
        guard let state = try? Baseline.read(cb, requireWhite: false) else { return false }
        return claim.matchesRequest(state)
    }

    enum Reason { case schedule, sync, wake, correction }

    /// Requests a target in kelvin. A neutral target restores the original settings.
    /// The engine verifies the stored target when it writes a new setting.
    /// The visible fade can continue after this call returns.
    func apply(_ kelvin: Double, reason: Reason = .schedule) throws {
        guard kelvin.isFinite, (1900...6500).contains(kelvin) else { throw DisplayIssue("Invalid temperature.") }
        if Solar.restoresDisplay(kelvin) { try restore(); return }
        let waking = reason == .wake
        let revalidate = waking || reason == .sync
        let force = reason == .correction
        if awaitingWhite { try restore() }
        if let journal = record {
            let saved = journal.saved
            let state = try Baseline.read(cb, requireWhite: false)
            let idle = journal.matchesIdle(state)
            if !idle { try claim.check(state, saved: saved) }
            if idle || (revalidate && !claim.matchesRequest(state)) {
                health.cancelCycle()
                try restore()
            }
        }
        let preloaded = waking && original == nil
        if original == nil { try acquire(wakeTarget: waking ? Float(kelvin) : nil) }
        guard let saved = original, cb.controlled else {
            throw DisplayIssue("Another app or macOS changed Night Shift. Check Displays and retry.")
        }
        // Track the effective target. A continuing fade below the protective
        // floor still gets WARN replies without restarting the same transition.
        let target = limited ? max(2700, kelvin) : kelvin
        if !force, let previous = last, abs(previous - target) < 0.05 { return }
        let seconds: Float
        switch reason {
        case .wake: seconds = DisplayTransition.wake
        case .correction: seconds = DisplayTransition.correction
        case .schedule, .sync: seconds = DisplayTransition.scheduled(from: last ?? 6500, to: target)
        }
        let wasDeep = deep
        if target < 2600 {
            try extended(target, seconds, saved, force: force)
        } else if deep {
            try noteTransition(.leave)
            claim.record { $0.toneEnabled = false }
            try cb.enabled(cb.tone, false)
            claim.record { $0.lab = saved.lab }
            try cb.put("LabShift", saved.lab as NSDictionary)
            try saved.restoreMapping(cb, claim: &claim)
            deep = false; trim = 0; lastStrength = -1; expectedLab = nil
        }
        let request = Float(target)
        if !preloaded {
            if waking {
                // Screen and system notifications can arrive with a changed
                // target while a previous wake still owns the display.
                try save(
                    DisplayJournal(
                        saved, wakeTarget: request, previous: record?.session?.wakeTarget,
                        adaptation: claim.adaptation))
            }
            claim.record { $0.requestTarget(request, over: seconds) }
            try cb.setCCT(request, over: seconds)
        }
        last = target; settledAt = uptime + (waking ? 0.25 : Double(seconds))
        // A successful setter only acknowledges the request. Check the stored
        // targets rather than the in-progress white point. Allow propagation
        // through CoreBrightness before declaring a failed write.
        var confirmed = intact()
        for delay: UInt32 in [40_000, 80_000, 160_000] where !confirmed {
            DisplayPlatform.settle(delay)
            confirmed = intact()
        }
        guard confirmed else {
            throw DisplayIssue("macOS did not apply the requested display settings. Skymra stopped.")
        }
        claim.confirm()
        // Once the next target is verified, an older zero-duration
        // override can no longer be evidence of an interrupted write.
        if let session = record?.session, session.previousWakeTarget != nil || (!waking && session.wakeTarget != nil) {
            try save(
                DisplayJournal(
                    saved, wakeTarget: waking ? request : nil,
                    adaptation: waking ? session.adaptation : nil))
        }
        if limited {
            health.cancelCycle()
        } else if health.needsApply {
            try health.verifyApply(cb, target: request, deep: deep)
        }
        if deep {
            if !wasDeep { nextCheck = uptime + 1 }
            nextCheck = min(nextCheck, settledAt)
        }
    }

    /// Checks deep warmth against the reported white point. Returns true only
    /// when a correction fails to bring the reading within bounds and the engine
    /// switches to a 2700 K minimum for the rest of the session.
    func check() throws -> Bool {
        guard deep, let k = last, uptime >= nextCheck else { return false }
        nextCheck = uptime + 2
        if settledAt > uptime { nextCheck = min(nextCheck, settledAt) }
        guard cb.controlled, cb.toneOn == true else {
            throw DisplayIssue("Display settings changed. Check Night Shift and True Tone, then retry.")
        }
        guard let (x, y) = cb.white else { throw DisplayIssue("Cannot verify the display white point.") }
        let u = Warmth.u(x, y)
        let error = Warmth.reference(max(1930, k)) - u
        if u > Warmth.reference(1900) || x > 0.54 {
            trim = max(-0.9, trim - max(0.06, abs(error) * 16))
            try apply(k, reason: .correction)
            DisplayPlatform.settle(850000)
            if let (a, b) = cb.white, Warmth.u(a, b) <= Warmth.reference(1900), a <= 0.54 { return false }
            limited = true
            try apply(k, reason: .correction)
            return true
        }
        if abs(error) > 0.0015 && uptime >= settledAt {
            let correction = max(-0.06, min(0.08, error * 8))
            let amount = Warmth.strength(k)
            let next = max(-amount, min(1 - amount, trim + correction))
            let bounded = Warmth.bounded(amount + next, previous: lastStrength, x: x, y: y)
            if abs(bounded - lastStrength) > 0.001 { trim = next; try apply(k, reason: .correction) }
        }
        return false
    }

    private static let limitWarning = "Limited to 2700 K to protect the warmth limit."

    /// The menu sends "set <id> [sync|wake] <target>".
    /// Echo the ID only after verification, including any protective limit.
    /// Plain temperatures and sync remain available to command-line clients.
    private func applyCommand(_ line: String) throws {
        var command = line[...]
        var request: UInt64?
        if command.hasPrefix("set ") {
            let parts = command.dropFirst(4).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let id = UInt64(parts[0]) else { throw DisplayIssue("Invalid command.") }
            request = id
            command = parts[1]
        }
        let reason: Reason
        if command.hasPrefix("wake ") {
            reason = .wake
            command = command.dropFirst(5)
        } else if command.hasPrefix("sync ") {
            reason = .sync
            command = command.dropFirst(5)
        } else {
            reason = .schedule
        }
        guard let kelvin = Double(command) else { throw DisplayIssue("Invalid command.") }
        try apply(kelvin, reason: reason)
        if let request {
            print("APPLIED \(request)" + (limited ? " " + Self.limitWarning : ""))
        } else {
            print(limited ? "WARN " + Self.limitWarning : "OK")
        }
    }

    /// Runs the line-based helper protocol. Closing the command pipe triggers
    /// restoration even if the menu app exits unexpectedly. Recovery-only mode
    /// restores pending settings during initialization and skips the command loop.
    static func run(recoveryOnly: Bool, explicitRestore: Bool = false) -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        setbuf(stdout, nil)
        do {
            let engine = try Engine(explicitRestore: explicitRestore)
            if recoveryOnly {
                print(engine.recoveryMessage)
                return 0
            }
            do {
                print("READY")
                // EOF from the parent (including a force-quit) restores the journal.
                var buffered = ""
                var bytes = [UInt8](repeating: 0, count: 1024)
                var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                var failed = false
                // This worker can run for months without an AppKit event loop.
                var running = true
                while running {
                    running = try autoreleasepool { () throws -> Bool in
                        if try engine.check() { print("WARN " + limitWarning) }
                        let timeout: Int32 =
                            engine.deep ? Int32(ceil(max(0, engine.nextCheck - engine.uptime) * 1000)) : -1
                        let result = poll(&input, 1, timeout)
                        if result < 0 && errno == EINTR { return true }
                        if result < 0 { return false }
                        if result == 0 { return true }
                        let n = Darwin.read(STDIN_FILENO, &bytes, bytes.count)
                        if n <= 0 { return false }
                        buffered += String(decoding: bytes.prefix(n), as: UTF8.self)
                        while let i = buffered.firstIndex(of: "\n") {
                            let line = String(buffered[..<i]); buffered.removeSubrange(...i)
                            do {
                                // Do not let a queued temperature reapply warmth
                                // after a failed command. Only a user retry resets it.
                                if line == "retry" { failed = false; continue }
                                // Only this reply, after verified restoration, can acknowledge
                                // the corresponding off request. Keep plain off for CLI clients.
                                if line.hasPrefix("sleep "), let request = UInt64(line.dropFirst(6)) {
                                    try engine.restore(sleeping: true)
                                    print((engine.awaitingWhite ? "DEFERRED " : "RESTORED ") + String(request))
                                    continue
                                }
                                if line.hasPrefix("off "), let request = UInt64(line.dropFirst(4)) {
                                    try engine.restore()
                                    print("RESTORED \(request)")
                                    continue
                                }
                                if failed && line != "off" { continue }
                                if line == "off" {
                                    try engine.restore()
                                    print("OK")
                                } else {
                                    try engine.applyCommand(line)
                                }
                            } catch {
                                failed = true
                                engine.health.cancelCycle()
                                try engine.restore()
                                print("ERROR \(error)")
                            }
                        }
                        return buffered.count <= 128
                    }
                }
            } catch {
                engine.health.cancelCycle()
                try engine.restore()
                throw error
            }
            try engine.restore()
            return 0
        } catch { print("ERROR \(error)"); return 1 }
    }
}
