import Foundation

/// Transition periods in seconds. Recovery and the display writer must
/// agree on which targets Skymra can produce. Zero requires separate proof.
enum DisplayTransition {
    static let wake: Float = 0
    static let prepare: Float = 0.1
    /// After a neutral restore the next session can start at 6500/0.1.
    /// Keep its preparation distinct from that idle target so a crash
    /// before the first fade step still has an identifiable request.
    static func preparation(from saved: Baseline) -> Float {
        saved.temperature == 6500 && saved.period == prepare && !saved.commit ? 0.12 : prepare
    }

    static let jump: Float = 2
    static let step: Float = 4.8
    static let correction: Float = 0.65
    static let prepareDeep: Float = 0.12
    static let mappingSwitch: Float = 0.1
    static let mappingRestore: Float = 0.2

    static func scheduled(from: Double, to: Double) -> Float {
        abs(from - to) > 60 ? jump : step
    }
}

/// Keep the flat baseline readable by older versions. A new session records
/// its exact wake target in the same atomic write as the original settings.
/// Metadata never participates in comparing a live display to its baseline.
struct DisplayJournal: Codable, Equatable {
    /// A second wake can arrive while a deep adjustment is still active.
    /// Its strength depends on earlier sensor feedback, so keep the two
    /// requested entries instead of guessing them from kelvin on relaunch.
    struct Adaptation: Codable, Equatable {
        let mode: Int
        let strength: Float
        let other: Float

        var valid: Bool { (mode == 2 || mode == 3) && (0...1).contains(strength) && (0...1).contains(other) }
    }

    /// The first adjustment after waking can change True Tone before
    /// replacing the zero-period CCT. Identify that brief window explicitly.
    enum ToneChange: Codable, Equatable {
        case enter
        case adjust(Adaptation)
        case leave
    }

    struct Session: Codable, Equatable {
        var whiteX: Double?
        let wakeTarget: Float?
        let previousWakeTarget: Float?
        let adaptation: Adaptation?
        let pendingTone: ToneChange?

        func validate() throws {
            if let whiteX, !(whiteX > 0 && whiteX < 1) { throw DisplayIssue("Invalid baseline white point.") }
            for target in [wakeTarget, previousWakeTarget].compactMap({ $0 }) {
                guard (1900..<6500).contains(target) else { throw DisplayIssue("Invalid wake target.") }
            }
            if let adaptation, !adaptation.valid || (wakeTarget ?? 6500) >= 2600 {
                throw DisplayIssue("Invalid wake adaptation.")
            }
            if let pendingTone {
                guard let wakeTarget, previousWakeTarget == nil else { throw DisplayIssue("Invalid pending tone.") }
                switch pendingTone {
                case .enter where wakeTarget >= 2600, .leave where wakeTarget < 2600: break
                case .adjust(let change) where change.valid: break
                default: throw DisplayIssue("Invalid tone change.")
                }
            }
            if previousWakeTarget != nil && (wakeTarget == nil || previousWakeTarget == wakeTarget) {
                throw DisplayIssue("Invalid wake transition.")
            }
        }
    }

    let saved: Baseline
    var session: Session?

    /// On macOS 27.3.1 an idle Night Shift slider value can be warm while
    /// the screen is neutral. Replaying it as a CCT request applies the tint
    /// even at zero strength. Leave the slider uncommitted and return the
    /// live ramp to daylight. Keep the actual baseline for ownership checks.
    var idleSettings: Baseline {
        guard !saved.toneEnabled, let x = session?.whiteX, x <= 0.36,
            !saved.commit, saved.period == -1, saved.temperature < 6500
        else { return saved }
        var idle = saved
        idle.requestTarget(6500, over: DisplayTransition.prepare)
        return idle
    }

    /// The OS can restore the original settings on its own. Both shapes
    /// still require a matching white point before discarding the journal.
    func matchesIdle(_ live: Baseline.Snapshot) -> Bool {
        guard !live.night.enabled, live.factor == 0 else { return false }
        if saved.matchesRestored(live.settings) || idleSettings.matchesRestored(live.settings) { return true }
        // After screen sleep, macOS 27.3.1 can report zero instead of -1
        // for the unused strength fade. Only accept a neutral idle target.
        // This never authorizes a write or relaxes an active display claim.
        guard saved.fade == -1, live.settings.fade == 0,
            live.night.available, live.night.mode == 0, live.night.override == 0, !live.night.hasTimestamp,
            !saved.toneEnabled, let x = session?.whiteX, x <= 0.36,
            live.settings.temperature == 6500, live.settings.period == DisplayTransition.prepare, !live.settings.commit
        else { return false }
        var idle = idleSettings
        idle.fade = 0
        return idle == live.settings && !Engine.disputed
    }

    /// True Tone can legitimately move white with ambient light. For a fixed
    /// baseline, flag a large shift toward amber while allowing small drift.
    func checkWhite(_ cb: Brightness) throws {
        guard let current = cb.white else { throw DisplayIssue("Cannot read the display white point.") }
        guard !saved.toneEnabled, let x = session?.whiteX else { return }
        guard current.0 <= x + 0.02 else {
            throw DisplayIssue("Display still appears warm. Check Displays and retry recovery.")
        }
    }

    private enum CodingKeys: String, CodingKey { case skymraSession }

    init(
        _ baseline: Baseline, wakeTarget: Float?, previous: Float? = nil, adaptation: Adaptation? = nil,
        pendingTone: ToneChange? = nil
    ) {
        saved = baseline
        session = Session(
            wakeTarget: wakeTarget, previousWakeTarget: previous, adaptation: adaptation, pendingTone: pendingTone)
    }

    init(from decoder: Decoder) throws {
        saved = try Baseline(from: decoder)
        try saved.validate()
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        session = fields.contains(.skymraSession) ? try fields.decode(Session.self, forKey: .skymraSession) : nil
        try session?.validate()
    }

    func encode(to encoder: Encoder) throws {
        try saved.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(session, forKey: .skymraSession)
    }
}

/// A stale journal proves which settings Skymra saved, but not who last
/// changed the display. Evaluate it against a complete, validated snapshot.
enum RecoveryPlan {
    case verified
    case restore
    case confirm
    case superseded
    case conflict

    var explanation: String {
        switch self {
        case .verified: return "Recovery settings already match the display."
        case .restore: return "Skymra settings remain on the display. Quit Skymra and run --restore."
        case .confirm: return "Recovery needs confirmation. Quit Skymra and run --restore to finish restoring."
        case .superseded:
            return "Display settings changed. Quit Skymra and run --restore to keep them and archive Display.json."
        case .conflict:
            return "Display settings conflict with recovery. Display.json was kept. Check Night Shift and True Tone."
        }
    }

    /// Skymra writes its range first and restores it shortly before the
    /// target and fade. A range alone can therefore be an interrupted acquire.
    /// A manual Night Shift override alone can never establish ownership.
    static func plan(journal: DisplayJournal, live: Baseline.Snapshot) -> RecoveryPlan {
        let saved = journal.saved
        let current = live.settings
        let idle = !live.night.enabled && live.factor == 0
        if journal.matchesIdle(live) { return .verified }
        guard live.night.available, live.night.mode == 0 else { return .conflict }

        let hasRange = current.range == Engine.span && current.range != saved.range
        let sameTarget = current.matchesTarget(saved)
        // Old journals predate the session selector. For a new session
        // reject a timed or unknown override, even for an ordinary fade.
        if journal.session != nil && live.night.enabled && !live.night.controlled { return .conflict }

        // A manual zero-period adjustment on an idle, native display can
        // supersede an old journal. It never grants permission to write.
        let waking =
            (!sameTarget || hasRange) && current.period == DisplayTransition.wake && !current.commit
            && (current.temperature == journal.session?.wakeTarget
                || current.temperature == journal.session?.previousWakeTarget)
        if waking {
            guard !live.night.hasTimestamp else { return .conflict }
            // Preload occurs before activation. A crash there or during
            // teardown leaves Night Shift off. Never infer control from
            // period zero alone, even for an explicit --restore.
            if live.night.enabled {
                guard live.night.controlled, live.factor == 1, hasRange else { return .conflict }
            } else {
                guard idle, live.night.override == 0 else { return .conflict }
            }
        }
        let hasTarget = !sameTarget && (waking || current.skymraTarget(from: saved))
        let sameTone = current.matchesTone(saved)
        let sameRange = current.range == saved.range
        let knownFade = current.fade == saved.fade || current.fade == -1

        if !hasRange && !hasTarget {
            guard idle else { return .conflict }
            // Only the factor write is missing. A default fade alone is too
            // weak a signal to reset it without a deliberate recovery request.
            if sameRange && sameTone && sameTarget && knownFade { return .confirm }
            guard current.lab == saved.lab && current.mapping == saved.mapping else { return .conflict }
            return .superseded
        }

        guard knownFade, live.factor == 0 || live.factor == 1, sameTarget || hasTarget else {
            return .conflict
        }
        if !hasRange {
            // Interrupted restore after reinstating the native range. Without
            // a distinctive range, never disable an active Night Shift override.
            guard idle && sameRange && sameTone && hasTarget else { return .conflict }
            return .confirm
        }
        if sameTarget && !waking {
            // Before setting its initial target Skymra only writes the
            // range and possibly turns off the user's existing True Tone.
            guard idle && current.mode == saved.mode && current.mapping == saved.mapping && current.lab == saved.lab,
                !current.toneEnabled || saved.toneEnabled
            else { return .conflict }
            return .restore
        }
        if waking, let session = journal.session {
            return current.wakeRecovery(saved, enabled: live.night.enabled, session: session)
        }
        return current.sessionRecovery(saved, enabled: live.night.enabled)
    }
}

extension Baseline {
    typealias Snapshot = (settings: Baseline, night: Brightness.NightStatus, factor: Float)

    func matchesTarget(_ other: Baseline) -> Bool {
        targetForm == other.targetForm && temperature == other.temperature && period == other.period
            && commit == other.commit
    }

    fileprivate func matchesTone(_ other: Baseline) -> Bool {
        mode == other.mode && mapping == other.mapping && toneEnabled == other.toneEnabled && lab == other.lab
    }

    /// Periods used by acquisition, the normal ramp and protective adjustments.
    fileprivate func skymraTarget(from saved: Baseline) -> Bool {
        guard targetForm == nil, !commit && (1900...6500).contains(temperature) else { return false }
        return (temperature == 6500 && period == DisplayTransition.preparation(from: saved))
            || period == DisplayTransition.jump || period == DisplayTransition.step
            || period == DisplayTransition.correction
    }

    /// Match only the stages of a zero-period write. The ordinary fade
    /// classifier also recognizes intermediate blends that a fresh wake
    /// cannot produce, including unrelated changes to an inactive entry.
    fileprivate func wakeRecovery(_ saved: Baseline, enabled: Bool, session: DisplayJournal.Session) -> RecoveryPlan {
        guard let target = session.wakeTarget else { return .conflict }
        let originalMap = mapping == saved.mapping
        let originalLab = lab == saved.lab
        var prepared: Bool {
            var preparing = saved.mapping
            preparing[2] = 0
            return originalLab && mapping == preparing
        }
        if originalMap && originalLab && mode == saved.mode {
            // The target is preloaded with True Tone off. Its original
            // value may already have returned during a partial restore.
            if !toneEnabled || (!enabled && (saved.toneEnabled || target < 2600)) { return .restore }
        }
        if let change = session.pendingTone {
            switch change {
            case .enter:
                if prepared && (mode == 2 || (mode == saved.mode && !toneEnabled)) { return .restore }
            case .adjust(let next):
                // The first adjustment replaces the entry journal before
                // its setter runs. Mode 2 can still hold the prepared map.
                if target >= 2600 {
                    guard next.mode == 3, next.other == 0, next.strength <= Warmth.initialStrength(1) else {
                        return .conflict
                    }
                    if toneEnabled && mode == 2 && prepared { return .restore }
                }
                // The new mapping is written first, then its mode, then Lab.
                // Lab can still reflect the prior strength, never an arbitrary shift.
                var nextMap = saved.mapping
                nextMap[next.mode] = next.strength
                nextMap[next.mode == 2 ? 3 : 2] = next.other
                let priorLab = target < 2600 ? saved.labShift(strength: next.other) : saved.lab
                let finalLab = saved.labShift(strength: next.strength)
                if toneEnabled && mapping == nextMap && (mode == 2 || mode == 3)
                    && (lab == priorLab || (mode == next.mode && lab == finalLab))
                {
                    return .restore
                }
            case .leave: break
            }
        }
        guard target < 2600 else { return .conflict }
        let expected =
            session.adaptation
            ?? DisplayJournal.Adaptation(
                mode: 3, strength: Warmth.initialStrength(Warmth.strength(Double(target))), other: 0)
        let alternate = expected.mode == 2 ? 3 : 2
        if session.adaptation == nil && prepared && (mode == 2 || (mode == saved.mode && !toneEnabled)) {
            return .restore
        }
        let releasing = session.pendingTone == .leave && !toneEnabled
        guard toneEnabled || releasing else { return .conflict }
        if releasing && originalMap && originalLab && (mode == expected.mode || mode == alternate) { return .restore }
        if !enabled && originalMap && originalLab && (mode == expected.mode || mode == alternate) {
            // During teardown the mapping may already be back but the
            // selected mode remains. Require deliberate confirmation.
            return .confirm
        }
        var finalMap = saved.mapping
        finalMap[expected.mode] = expected.strength
        finalMap[alternate] = expected.other
        guard mapping.keys == finalMap.keys,
            finalMap.allSatisfy({ abs((mapping[$0.key] ?? .infinity) - $0.value) < 0.0001 })
        else { return .conflict }
        if originalLab && (mode == expected.mode || mode == alternate) { return .restore }
        let shift = saved.labShift(strength: expected.strength)
        guard mode == expected.mode && lab.count == shift.count,
            shift.allSatisfy({ abs((lab[$0.key] ?? .infinity) - $0.value) < 0.001 })
        else { return .conflict }
        return .restore
    }

    /// Deep warmth can change only mapping entries 2 and 3. During a mode
    /// switch Lab can still reflect the previous entry. Reject other edits,
    /// even if the range or temperature resembles a Skymra session.
    fileprivate func sessionRecovery(_ saved: Baseline, enabled: Bool) -> RecoveryPlan {
        guard mode == saved.mode || mode == 2 || mode == 3,
            mapping.keys == saved.mapping.keys,
            mapping.allSatisfy({ $0.key == 2 || $0.key == 3 || saved.mapping[$0.key] == $0.value })
        else { return .conflict }
        let deepMode = mode == 2 || mode == 3
        if lab != saved.lab {
            guard deepMode else { return .conflict }
            let recognized = [2, 3].contains { key in
                guard let strength = mapping[key] else { return false }
                let expected = saved.labShift(strength: strength)
                return lab.count == expected.count
                    && expected.allSatisfy { abs((lab[$0.key] ?? .infinity) - $0.value) < 0.0001 }
            }
            return recognized ? .restore : .conflict
        }
        // Mode 2 is zeroed before enabling True Tone. Some baselines
        // already contain a zero, so the mode can change by itself. If
        // both were already present, neither can explain a True Tone edit.
        if mapping[2] == 0 && mapping[3] == saved.mapping[3]
            && ((mode == 2 && mode != saved.mode) || mapping != saved.mapping)
        {
            return .restore
        }
        if mapping != saved.mapping {
            if mapping[2] == 0 && deepMode && (mapping[3] ?? 1) <= 0.45 { return .restore }
            // After restoring Lab but before restoring the mapping, the
            // previous strength can no longer be proved from the shift.
            return (!enabled || !toneEnabled) && temperature < 2600 && deepMode ? .confirm : .conflict
        }
        if mode != saved.mode {
            return (!enabled || !toneEnabled) && temperature < 2600 ? .confirm : .conflict
        }
        if !toneEnabled { return .restore }
        return !enabled && (saved.toneEnabled || temperature < 2600) ? .restore : .conflict
    }

    /// Share the exact interpolation with the recovery classifier.
    func labShift(strength: Float) -> [String: Float] {
        let a = (lab["a"] ?? -4.5) * (1 - strength) + 10.2 * strength
        let b = (lab["b"] ?? 2.1) * (1 - strength) + 9 * strength
        return ["a": a, "b": b]
    }
}

/// A running worker knows exactly what it requested, including the inactive
/// mapping entry. Keep intermediate values only until the batch succeeds.
/// An ignored or rejected setter can leave a mixture of those values, but
/// a later manual change must never gain permission from an earlier batch.
struct DisplayClaim {
    private var stages: [Baseline] = []

    var initiatedNightShift = false
    var sessionConfirmed = false

    var adaptation: DisplayJournal.Adaptation? {
        guard let state = stages.last, state.toneEnabled, state.mode == 2 || state.mode == 3,
            let strength = state.mapping[state.mode], let other = state.mapping[state.mode == 2 ? 3 : 2]
        else { return nil }
        return DisplayJournal.Adaptation(mode: state.mode, strength: strength, other: other)
    }

    mutating func begin(_ baseline: Baseline, active: Bool = false) {
        stages = [baseline]
        initiatedNightShift = active
    }

    mutating func record(_ change: (inout Baseline) -> Void) {
        guard var next = stages.last else { return }
        change(&next)
        stages.append(next)
    }

    mutating func confirm() {
        if let latest = stages.last { stages = [latest] }
    }

    /// Check every requested field, even when a forced correction keeps
    /// the same temperature but changes the period or the inactive mapping.
    func matchesRequest(_ live: Baseline.Snapshot) -> Bool {
        guard let expected = stages.last else { return false }
        let current = live.settings
        return live.night.controlled && live.factor == 1 && current.targetForm == nil
            && current.range == expected.range && current.mode == expected.mode
            && current.toneEnabled == expected.toneEnabled && current.matchesRequestTarget(expected)
            && current.matchesRequestMapping(expected) && current.matchesRequestLab(expected)
    }

    /// Keep the original journal unmodified. An empty marker prevents
    /// relaunch from silently treating an observed conflict as a crash.
    func check(_ live: Baseline.Snapshot, saved: Baseline) throws {
        guard permits(live, saved: saved) else { try Self.refuseChange() }
    }

    static func refuseChange() throws -> Never {
        if !Engine.disputed { try Data().write(to: Engine.conflict, options: .atomic) }
        throw DisplayIssue(RecoveryPlan.conflict.explanation)
    }

    /// CoreBrightness has no atomic compare-and-set. Recheck after each
    /// explicit settling delay before proceeding with the next batch.
    @discardableResult
    func settle(_ delay: UInt32, _ cb: Brightness, saved: Baseline) throws -> Baseline.Snapshot {
        DisplayPlatform.settle(delay)
        let current = try Baseline.read(cb, requireWhite: false)
        try check(current, saved: saved)
        return current
    }

    private func permits(_ live: Baseline.Snapshot, saved: Baseline) -> Bool {
        let current = live.settings
        guard live.night.available, live.night.mode == 0,
            initiatedNightShift || (!live.night.enabled && live.factor == 0),
            !sessionConfirmed || !live.night.enabled || live.night.controlled,
            live.factor == 0 || live.factor == 1, current.fade == saved.fade || current.fade == -1
        else { return false }
        // On wake macOS can drop Lab back to the baseline. Only this
        // specific reset is safe to repair during the next deep step.
        return stages.contains { $0.range == current.range }
            && stages.contains { $0.matchesRequestTarget(current) }
            && stages.contains { $0.mode == current.mode }
            && stages.contains { $0.matchesRequestMapping(current) }
            && stages.contains { $0.toneEnabled == current.toneEnabled }
            && (current.lab == saved.lab || stages.contains { $0.matchesRequestLab(current) })
    }
}

/// Apply the same floating-point tolerances at acknowledgement and cleanup.
/// Verification of the final saved baseline still requires exact equality.
extension Baseline {
    func matchesRequestTarget(_ other: Baseline) -> Bool {
        guard targetForm == other.targetForm, period == other.period && commit == other.commit else { return false }
        if targetForm != nil || period == DisplayTransition.wake { return temperature == other.temperature }
        return abs(temperature - other.temperature) < 0.02
    }

    fileprivate func matchesRequestMapping(_ other: Baseline) -> Bool {
        mapping.count == other.mapping.count
            && mapping.allSatisfy { abs((other.mapping[$0.key] ?? .infinity) - $0.value) < 0.0001 }
    }

    fileprivate func matchesRequestLab(_ other: Baseline) -> Bool {
        lab.count == other.lab.count && lab.allSatisfy { abs((other.lab[$0.key] ?? .infinity) - $0.value) < 0.001 }
    }
}
