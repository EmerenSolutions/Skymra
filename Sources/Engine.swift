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

    /// Limits increases in True Tone strength as the white point approaches the
    /// warmth limit. Pass a negative `previous` for the first adjustment.
    static func bounded(_ requested: Double, previous: Float, x: Double, y: Double) -> Float {
        let wanted = min(1, max(0, requested))
        if previous < 0 { return Float(min(0.45, wanted)) }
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
    private var original: Baseline?
    private var claim = DisplayClaim()
    private(set) var recoveryMessage = "No pending display recovery."
    private var last: Double?
    private var deep = false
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
    private static func recoverySettings() throws -> Baseline? {
        let data: Data
        do {
            data = try Data(contentsOf: journal)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw DisplayIssue("Cannot read the display recovery file. Check access to Display.json.")
        }
        do {
            let saved = try JSONDecoder().decode(Baseline.self, from: data)
            try saved.validate()
            return saved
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
            guard builtIn else { return (2, "Waiting for an active, unmirrored built-in display.") }
            guard state.night.available else { return (2, "Night Shift is unavailable in the current display preset.") }
            guard state.night.mode == 0 else { return (2, "Turn off the Night Shift schedule in Displays.") }
            if let saved {
                let plan = RecoveryPlan.plan(saved: saved, live: state)
                guard !disputed || plan == .verified else { return (2, RecoveryPlan.conflict.explanation) }
                guard state.night.enabled, plan == .restore else { return (2, plan.explanation) }
                return (0, "Skymra override detected. Saved recovery settings are valid.")
            }
            guard !state.night.enabled, state.factor == 0 else {
                return (2, "Night Shift is already active. Turn it off before starting Skymra.")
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
    private func recover(_ saved: Baseline, live: Baseline.Snapshot, explicit: Bool) throws {
        let plan = RecoveryPlan.plan(saved: saved, live: live)
        switch plan {
        case .verified:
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
            original = saved
            claim.begin(live.settings, active: live.night.enabled || live.factor != 0)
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
    func restore(recovering live: Baseline.Snapshot? = nil) throws {
        guard let saved = original else { return }
        // A missing white-point reading may itself have triggered cleanup.
        // Validate every writable field before rollback, then verify the
        // complete snapshot, including the white point, after restoration.
        let current = try live ?? Baseline.read(cb, requireWhite: false)
        if !current.night.enabled && current.factor == 0 && current.settings == saved {
            guard cb.white != nil else { throw DisplayIssue("Cannot read the display white point.") }
        } else {
            try claim.check(current, saved: saved)
            try saved.reinstate(cb, recovering: current, claim: &claim)
        }
        try health.verifyRestore(cb, saved: saved)
        try finishRecovery()
        health.didRestore()
        claim = DisplayClaim()
        original = nil; last = nil; deep = false; limited = false
        lastStrength = -1; trim = 0; expectedLab = nil
    }

    private func acquire() throws {
        let baseline = try Baseline.capture(cb)
        if Self.disputed { try FileManager.default.removeItem(at: Self.conflict) }
        try JSONEncoder().encode(baseline).write(to: Self.journal, options: .atomic)
        if health.needsApply, try Self.recoverySettings() != baseline {
            throw DisplayIssue("macOS update check failed. Could not verify display recovery settings.")
        }
        original = baseline
        claim.begin(baseline)
        claim.record { $0.range = Self.span }
        try cb.put(Brightness.range, Self.span as NSArray)
        let ranged = try claim.settle(100000, cb, saved: baseline)
        guard ranged.settings.range == Self.span else {
            throw DisplayIssue("This display does not support Skymra's temperature range.")
        }
        claim.confirm()
        if baseline.toneEnabled {
            claim.record { $0.toneEnabled = false }
            try cb.enabled(cb.tone, false)
        }
        claim.record {
            $0.temperature = 6500; $0.period = 0.1; $0.commit = false
        }
        try cb.setCCT(6500, over: 0.1)
        let neutral = try claim.settle(120000, cb, saved: baseline)
        guard !neutral.settings.toneEnabled, neutral.settings.temperature == 6500,
            neutral.settings.period == 0.1, !neutral.settings.commit
        else {
            throw DisplayIssue("macOS did not prepare a neutral display. Skymra stopped.")
        }
        claim.initiatedNightShift = true
        try cb.enabled(cb.blue, true)
        let active = try claim.settle(150000, cb, saved: baseline)
        guard claim.matchesRequest(active) else {
            throw DisplayIssue("Night Shift unavailable in the current display preset.")
        }
        claim.confirm()
    }

    private func extended(_ k: Double, _ seconds: Float, _ saved: Baseline, force: Bool) throws {
        if !deep {
            var map = saved.mapping
            mode = 2; map[mode] = 0
            claim.record { $0.mapping = map }
            try cb.put(Brightness.mapping, map as NSDictionary)
            claim.record { $0.mode = mode }
            try cb.setMode(mode, 0.12)
            try claim.settle(140000, cb, saved: saved)
            claim.record { $0.toneEnabled = true }
            try cb.enabled(cb.tone, true)
            let active = try claim.settle(180000, cb, saved: saved)
            guard active.settings.toneEnabled else { throw DisplayIssue("True Tone is unavailable for deep warmth.") }
            deep = true
        }
        let amount = Warmth.strength(k)
        guard let (x, y) = cb.white else { throw DisplayIssue("Cannot verify the display white point.") }
        let strength = Warmth.bounded(amount + trim, previous: lastStrength, x: x, y: y)
        trim = Double(strength) - amount
        if strength != lastStrength {
            // CoreBrightness picks up a new mapping when switching modes.
            let next = mode == 2 ? 3 : 2
            var mapping = saved.mapping
            mapping[next] = strength
            mapping[mode] = max(lastStrength, 0)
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

    /// Requests a target in kelvin. A neutral target restores the original settings.
    /// The engine verifies the stored target when it writes a new setting.
    /// The visible fade can continue after this call returns.
    func apply(_ kelvin: Double, force: Bool = false, revalidate: Bool = false) throws {
        guard kelvin.isFinite, (1900...6500).contains(kelvin) else { throw DisplayIssue("Invalid temperature.") }
        if kelvin >= 6499.9 { try restore(); return }
        if let saved = original {
            let state = try Baseline.read(cb, requireWhite: false)
            let idle = !state.night.enabled && state.factor == 0 && state.settings == saved
            if !idle { try claim.check(state, saved: saved) }
            if idle || (revalidate && !claim.matchesRequest(state)) {
                health.cancelCycle()
                try restore()
            }
        }
        if original == nil { try acquire() }
        guard let saved = original, cb.controlled else {
            throw DisplayIssue("Another app or macOS changed Night Shift. Check Displays and retry.")
        }
        // Track the effective target. A continuing fade below the protective
        // floor still gets WARN replies without restarting the same transition.
        let target = limited ? max(2700, kelvin) : kelvin
        if !force, let previous = last, abs(previous - target) < 0.05 { return }
        let seconds: Float = force ? 0.65 : (abs((last ?? 6500) - target) > 60 ? 2 : 4.8)
        let wasDeep = deep
        if target < 2600 {
            try extended(target, seconds, saved, force: force)
        } else if deep {
            claim.record { $0.toneEnabled = false }
            try cb.enabled(cb.tone, false)
            claim.record { $0.lab = saved.lab }
            try cb.put("LabShift", saved.lab as NSDictionary)
            try saved.restoreMapping(cb, claim: &claim)
            deep = false; trim = 0; lastStrength = -1; expectedLab = nil
        }
        let request = Float(target)
        claim.record {
            $0.temperature = request; $0.period = seconds; $0.commit = false
        }
        try cb.setCCT(request, over: seconds)
        last = target; settledAt = uptime + Double(seconds)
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
            try apply(k, force: true)
            DisplayPlatform.settle(850000)
            if let (a, b) = cb.white, Warmth.u(a, b) <= Warmth.reference(1900), a <= 0.54 { return false }
            limited = true
            try apply(k, force: true)
            return true
        }
        if abs(error) > 0.0015 && uptime >= settledAt {
            let correction = max(-0.06, min(0.08, error * 8))
            let amount = Warmth.strength(k)
            let next = max(-amount, min(1 - amount, trim + correction))
            let bounded = Warmth.bounded(amount + next, previous: lastStrength, x: x, y: y)
            if abs(bounded - lastStrength) > 0.001 { trim = next; try apply(k, force: true) }
        }
        return false
    }

    private static let limitWarning = "Limited to 2700 K to protect the warmth limit."

    /// The menu sends "set <id> <target>" or "set <id> sync <target>".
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
        let sync = command.hasPrefix("sync ")
        if sync { command = command.dropFirst(5) }
        guard let kelvin = Double(command) else { throw DisplayIssue("Invalid command.") }
        try apply(kelvin, revalidate: sync)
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
