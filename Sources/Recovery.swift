import Foundation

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
    static func plan(saved: Baseline, live: Baseline.Snapshot) -> RecoveryPlan {
        let current = live.settings
        let idle = !live.night.enabled && live.factor == 0
        if idle && current == saved { return .verified }
        guard live.night.available, live.night.mode == 0 else { return .conflict }

        let hasRange = current.range == Engine.span && current.range != saved.range
        let sameTarget = current.matchesTarget(saved)
        let hasTarget = !sameTarget && current.skymraTarget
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
        if sameTarget {
            // Before setting its initial target Skymra only writes the
            // range and possibly turns off the user's existing True Tone.
            guard idle && current.mode == saved.mode && current.mapping == saved.mapping && current.lab == saved.lab,
                !current.toneEnabled || saved.toneEnabled
            else { return .conflict }
            return .restore
        }
        return current.sessionRecovery(saved, enabled: live.night.enabled)
    }
}

extension Baseline {
    typealias Snapshot = (settings: Baseline, night: Brightness.NightStatus, factor: Float)

    func matchesTarget(_ other: Baseline) -> Bool {
        temperature == other.temperature && period == other.period && commit == other.commit
    }

    fileprivate func matchesTone(_ other: Baseline) -> Bool {
        mode == other.mode && mapping == other.mapping && toneEnabled == other.toneEnabled && lab == other.lab
    }

    /// Periods used by acquisition, the normal ramp and protective adjustments.
    fileprivate var skymraTarget: Bool {
        guard !commit && (1900...6500).contains(temperature) else { return false }
        return (temperature == 6500 && period == 0.1) || period == 2 || period == 4.8 || period == 0.65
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
        return live.night.available && live.night.enabled && live.night.mode == 0
            && current.range == expected.range && current.mode == expected.mode
            && current.toneEnabled == expected.toneEnabled && current.matchesRequestTarget(expected)
            && current.matchesRequestMapping(expected) && current.matchesRequestLab(expected)
    }

    /// Keep the original journal unmodified. An empty marker prevents
    /// relaunch from silently treating an observed conflict as a crash.
    func check(_ live: Baseline.Snapshot, saved: Baseline) throws {
        guard permits(live, saved: saved) else {
            if !Engine.disputed { try Data().write(to: Engine.conflict, options: .atomic) }
            throw DisplayIssue(RecoveryPlan.conflict.explanation)
        }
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
        abs(temperature - other.temperature) < 0.02 && period == other.period && commit == other.commit
    }

    fileprivate func matchesRequestMapping(_ other: Baseline) -> Bool {
        mapping.count == other.mapping.count
            && mapping.allSatisfy { abs((other.mapping[$0.key] ?? .infinity) - $0.value) < 0.0001 }
    }

    fileprivate func matchesRequestLab(_ other: Baseline) -> Bool {
        lab.count == other.lab.count && lab.allSatisfy { abs((other.lab[$0.key] ?? .infinity) - $0.value) < 0.001 }
    }
}
