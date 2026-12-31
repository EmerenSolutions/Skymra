import Foundation
import Darwin

/// Tracks one verified warmth and restore cycle per macOS build. Only the
/// helper holding the display lock advances the check. Diagnostics read its last success.
struct UpdateHealth {
    static let currentBuild: String? = DisplayPlatform.build
    private static let marker = Engine.home.appendingPathComponent("VerifiedOSBuild")
    private enum Stage { case pending, applied, verified }
    private var stage: Stage = .pending

    init() {
        if let build = Self.currentBuild,
            (try? String(contentsOf: Self.marker, encoding: .utf8)) == build
        {
            stage = .verified
        }
    }

    /// Keep the OS build number in local diagnostics only.
    var verification: String {
        guard Self.currentBuild != nil else { return "unknown" }
        return stage == .verified ? "verified" : "pending"
    }

    var status: String {
        guard let build = Self.currentBuild else { return "macOS build unknown. Verification cannot be saved." }
        let result = stage == .verified ? "verified" : "pending a successful warmth and restore cycle"
        return "Display check for macOS build \(build) is \(result)."
    }

    var needsApply: Bool { stage == .pending }

    mutating func verifyApply(_ cb: Brightness, target: Float, deep: Bool) throws {
        // Read the complete live configuration, including fields that the
        // fast per-step checks don't use. The white point may still be fading.
        guard let state = try? Baseline.read(cb),
            state.night.controlled, state.factor == 1, state.settings.targetForm == nil,
            state.settings.range == Engine.span, state.settings.toneEnabled == deep,
            abs(state.settings.temperature - target) < 0.02
        else {
            throw DisplayIssue("macOS update check failed. Could not verify display warmth.")
        }
        stage = .applied
    }

    mutating func cancelCycle() {
        if stage == .applied { stage = .pending }
    }

    func verifyRestore(_ cb: Brightness, journal: DisplayJournal) throws {
        guard stage == .applied else { return }
        // Recheck after the regular restore has succeeded to catch late changes.
        DisplayPlatform.settle(150_000)
        guard let live = try? Baseline.read(cb, requireWhite: false), journal.matchesIdle(live),
            (try? journal.checkWhite(cb)) != nil
        else {
            throw DisplayIssue("macOS update check failed. Could not verify display restoration.")
        }
    }

    mutating func didRestore() {
        guard stage == .applied else { return }
        stage = .verified
        // Failure to cache a success only repeats the check at next launch.
        guard let build = Self.currentBuild else { return }
        try? Data(build.utf8).write(to: Self.marker, options: .atomic)
    }
}
