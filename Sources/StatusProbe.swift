import Foundation

/// Only the stdio child samples hardware. A slow CoreBrightness call
/// cannot block the menu, its display watchdog or the next Off request.
final class StatusProbe {
    private static let slot = DispatchSemaphore(value: 1)
    private var brightness: Int?
    private var nightShift: Bool?
    private var trueTone: Bool?

    static func append(to result: inout MCP.Object) {
        let reading = sample()
        result["brightnessPercent"] = reading?.brightness as Any? ?? NSNull()
        result["nightShift"] = reading?.nightShift as Any? ?? NSNull()
        result["trueTone"] = reading?.trueTone as Any? ?? NSNull()
    }

    /// Allow at most one outstanding read per client. After a timeout,
    /// discard that sample and return null until a fresh read succeeds.
    private static func sample() -> StatusProbe? {
        guard slot.wait(timeout: .now()) == .success else { return nil }
        let reading = StatusProbe()
        let work = DispatchWorkItem {
            defer { slot.signal() }
            guard let cb = try? Brightness() else { return }
            reading.brightness = MCP.brightnessPercent(cb.get("Brightness"))
            reading.nightShift = cb.nightOn
            reading.trueTone = cb.toneOn
        }
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
        return work.wait(timeout: .now() + .milliseconds(500)) == .success ? reading : nil
    }
}
