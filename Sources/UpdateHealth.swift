import Foundation
import Darwin

// Verify one ordinary display cycle per macOS build. Only the helper holding
// Control.lock advances the check. Diagnostics just read the last success.
struct UpdateHealth {
    static let currentBuild: String? = systemBuild()
    private static let marker = Engine.home.appendingPathComponent("VerifiedOSBuild")
    private enum Stage { case pending, applied, verified }
    private var stage: Stage = .pending

    private static func systemBuild() -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        var size = buffer.count
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0,
              size > 1, size <= buffer.count, buffer[size - 1] == 0 else { return nil }
        return String(validatingUTF8: buffer)
    }

    init() {
        if let build = Self.currentBuild,
           (try? String(contentsOf: Self.marker, encoding: .utf8)) == build {
            stage = .verified
        }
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
              state.night.available, state.night.enabled, state.night.mode == 0,
              state.settings.range == Engine.span, state.settings.toneEnabled == deep,
              abs(state.settings.temperature - target) < 0.02 else {
            throw DisplayIssue("macOS update check failed. Could not verify display warmth.")
        }
        stage = .applied
    }

    mutating func cancelCycle() {
        if stage == .applied { stage = .pending }
    }

    func verifyRestore(_ cb: Brightness, saved: Baseline) throws {
        guard stage == .applied else { return }
        // Recheck after the regular restore has succeeded to catch late changes.
        usleep(150_000)
        guard (try? Baseline.capture(cb, verifying: true)) == saved else {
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
