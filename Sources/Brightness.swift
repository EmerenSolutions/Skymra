import Foundation
import CoreGraphics

struct DisplayIssue: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

/// Keep private ABI details here. Fail closed if a selector or its signature changes.
final class Brightness {
    let blue: NSObject, tone: NSObject, service: NSObject
    static let target = "BlueLightReductionCCTTargetKey"
    static let factor = "BlueLightReductionFactor"
    static let range = "BlueLightReductionCCTRange"
    static let mapping = "ColorAdaptationModeMapping"

    private static func matches(_ cls: NSObject.Type, _ method: String, _ signature: String) -> Bool {
        guard let m = DisplayPlatform.method(cls, method),
            let t = method_getTypeEncoding(m)
        else { return false }
        return String(cString: t) == signature
    }

    init() throws {
        let v = DisplayPlatform.version
        guard v.majorVersion == 27,
            DisplayPlatform.load()
        else { throw DisplayIssue("Skymra requires a compatible macOS 27 CoreBrightness framework.") }
        func client(_ name: String, _ methods: [String: String]) throws -> NSObject {
            guard let cls = DisplayPlatform.resolve(name) as? NSObject.Type else {
                throw DisplayIssue("Missing " + name)
            }
            for (method, signature) in methods where !Self.matches(cls, method, signature) {
                throw DisplayIssue("Unsupported CoreBrightness interface \(name).\(method) Display control suspended.")
            }
            return cls.init()
        }
        blue = try client("CBBlueLightClient", ["setEnabled:": "B20@0:8B16"])
        tone = try client("CBTrueToneClient", ["setEnabled:": "B20@0:8B16", "setMode:withPeriod:": "B28@0:8Q16f24"])
        service = try client(
            "BrightnessSystemClient", ["copyPropertyForKey:": "@24@0:8@16", "setProperty:forKey:": "B32@0:8@16@24"])
    }

    func get(_ key: String) -> AnyObject? {
        let s = NSSelectorFromString("copyPropertyForKey:")
        typealias Fn = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
        return unsafeBitCast(service.method(for: s), to: Fn.self)(service, s, key as NSString)?.takeRetainedValue()
    }

    func put(_ key: String, _ value: AnyObject) throws {
        let s = NSSelectorFromString("setProperty:forKey:")
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject, NSString) -> Bool
        guard unsafeBitCast(service.method(for: s), to: Fn.self)(service, s, value, key as NSString) else {
            throw DisplayIssue("macOS rejected " + key)
        }
    }

    func enabled(_ client: NSObject, _ desired: Bool) throws {
        let s = NSSelectorFromString("setEnabled:")
        typealias Fn = @convention(c) (AnyObject, Selector, Bool) -> Bool
        guard unsafeBitCast(client.method(for: s), to: Fn.self)(client, s, desired) else {
            throw DisplayIssue("macOS could not switch the display mode.")
        }
    }

    // Keep recovery and the ordinary off switch usable if this selector changes.
    private static let sessionMethod = "setEnabled:withOption:"
    func checkSessionSupport() throws {
        guard Self.matches(type(of: blue), Self.sessionMethod, "B24@0:8B16i20") else {
            throw DisplayIssue(
                "Unsupported CoreBrightness interface CBBlueLightClient.\(Self.sessionMethod) Display control suspended."
            )
        }
    }

    func enableSession() throws {
        try checkSessionSupport()
        let s = NSSelectorFromString(Self.sessionMethod)
        typealias Fn = @convention(c) (AnyObject, Selector, Bool, Int32) -> Bool
        // On macOS 27.3 the default manual override fades out at 07:00 even
        // with scheduling off. Option 1 requests a session without that timer.
        guard unsafeBitCast(blue.method(for: s), to: Fn.self)(blue, s, true, 1) else {
            throw DisplayIssue("macOS could not start Skymra's Night Shift session.")
        }
    }

    func setMode(_ mode: Int, _ seconds: Float) throws {
        let s = NSSelectorFromString("setMode:withPeriod:")
        typealias Fn = @convention(c) (AnyObject, Selector, UInt, Float) -> Bool
        guard mode >= 0, unsafeBitCast(tone.method(for: s), to: Fn.self)(tone, s, UInt(mode), seconds)
        else { throw DisplayIssue("True Tone mode unavailable.") }
    }

    func setCCT(_ temp: Float, over seconds: Float) throws {
        try put(
            Self.target,
            [
                "BlueLightReductionCCTTargetValue": temp,
                "BlueLightReductionCCTTargetPeriod": seconds,
                "BlueLightReductionCCTTargetCommit": false,
            ] as NSDictionary)
    }

    struct NightStatus {
        let enabled: Bool
        let mode: Int
        let available: Bool
        let override: Int?
        let hasTimestamp: Bool

        var controlled: Bool { available && enabled && mode == 0 && override == 2 }
    }

    // Sample all values in a single trip to CoreBrightness. A changed
    // enum or malformed flag must not be interpreted as a valid toggle.
    static func flag(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, n == 0 || n == 1 else { return nil }
        return n.boolValue
    }
    var nightStatus: NightStatus? {
        guard let status = get("CBBlueReductionStatus") as? [String: Any],
            let on = Self.flag(status["BlueReductionEnabled"]),
            let mode = status["BlueReductionMode"] as? Int, mode >= 0,
            let available = Self.flag(status["BlueReductionAvailable"])
        else { return nil }
        // The option passed to the setter and the returned state are distinct.
        // Older versions used the timed override. Recovery can still inspect it.
        let session = status["BlueLightReductionAlgoOverride"] as? Int
        return NightStatus(
            enabled: on, mode: mode, available: available, override: session,
            hasTimestamp: status["BlueLightReductionAlgoOverrideTimestamp"] != nil)
    }
    var nightOn: Bool? { nightStatus?.enabled }
    var controlled: Bool { nightStatus?.controlled == true }
    var toneOn: Bool? { Self.flag(get("ColorAdaptationEnabled")) }
    var white: (Double, Double)? {
        guard let ramp = get("ColorRamp") as? [String: Any],
            let xy = ramp["ColorRampWhitePointTarget"] as? [Double], xy.count == 2,
            xy[0] > 0, xy[1] > 0, xy[0] + xy[1] < 1
        else { return nil }
        return (xy[0], xy[1])
    }
}

/// Display settings saved atomically before Skymra takes control. This is also
/// the on-disk recovery format, so changes must preserve existing journals.
struct Baseline: Codable, Equatable {
    var range: [Float]
    var mode: Int
    var mapping: [Int: Float]
    var lab: [String: Float]
    var toneEnabled: Bool
    var temperature: Float
    var period: Float
    var commit: Bool
    var fade: Float

    /// macOS can return only the temperature after a restart. Missing
    /// targetForm means a complete target, including in older journals.
    enum TargetForm: String, Codable { case valueOnly }
    var targetForm: TargetForm?

    /// Skymra always specifies a transition, even for an instant wake.
    mutating func requestTarget(_ value: Float, over duration: Float) {
        temperature = value
        period = duration
        commit = false
        targetForm = nil
    }

    /// Only for an idle display. CoreBrightness reports just the value on
    /// startup, but ignores a write without the transition fields. Accept
    /// its explicit idle representation in this direction only, and keep
    /// every other field exact. Active ownership checks remain strict.
    func matchesRestored(_ live: Baseline) -> Bool {
        if self == live { return true }
        guard targetForm == .valueOnly, live.targetForm == nil else { return false }
        var expanded = self
        expanded.targetForm = nil
        return expanded == live
    }

    /// Checks that settings are safe to write back, whether read from macOS
    /// or decoded from a recovery journal.
    func validate() throws {
        guard range.count == 3, range.allSatisfy({ (1000...25000).contains($0) }),
            range[0] < range[1], range[1] < range[2]
        else {
            throw DisplayIssue("Unexpected Night Shift temperature range.")
        }
        guard mode >= 0, mapping[2] != nil, mapping[3] != nil, mapping[mode] != nil,
            mapping.allSatisfy({ $0.key >= 0 && (0...1).contains($0.value) }),
            lab["a"] != nil, lab["b"] != nil, lab.values.allSatisfy(\.isFinite)
        else {
            throw DisplayIssue("Unexpected True Tone mapping or Lab shift.")
        }
        guard (1000...25000).contains(temperature), period.isFinite, period >= -1,
            targetForm == nil || (period == -1 && !commit),
            fade.isFinite, fade >= -1
        else {
            throw DisplayIssue("Unexpected Night Shift target or fade duration.")
        }
    }

    /// Reads and validates the display schema even during an active override.
    /// Use `capture` to require an idle display before starting a session.
    static func read(_ cb: Brightness, requireWhite: Bool = true, waking: Bool = false) throws -> Snapshot {
        guard let night = cb.nightStatus else { throw DisplayIssue("Cannot read Night Shift status.") }
        guard let range = cb.get(Brightness.range) as? [Float],
            let target = cb.get(Brightness.target) as? [String: Any],
            let temperature = target["BlueLightReductionCCTTargetValue"] as? Float,
            let factors = cb.get(Brightness.factor) as? [String: Float],
            let factor = factors["BlueLightReductionFactorValue"], (0...1).contains(factor),
            let fade = factors["BlueLightReductionFactorFadePeriod"]
        else {
            throw DisplayIssue("Cannot read Night Shift temperature and strength.")
        }
        let period: Float
        let commit: Bool
        let targetForm: TargetForm?
        if target.count == 1 {
            period = -1
            commit = false
            targetForm = .valueOnly
        } else {
            guard let duration = target["BlueLightReductionCCTTargetPeriod"] as? Float,
                let shouldCommit = Brightness.flag(target["BlueLightReductionCCTTargetCommit"])
            else { throw DisplayIssue("Cannot read Night Shift temperature and strength.") }
            period = duration
            commit = shouldCommit
            targetForm = nil
        }
        guard let mapping = cb.get(Brightness.mapping) as? [Int: Float],
            let mode = cb.get("ColorAdaptationMode") as? Int,
            let lab = cb.get("LabShift") as? [String: Float],
            let toneEnabled = cb.toneOn
        else { throw DisplayIssue("Cannot read True Tone settings.") }
        if requireWhite && cb.white == nil {
            guard waking else { throw DisplayIssue("Cannot read the display white point.") }
            // Re-read the whole baseline after the wait. Other settings
            // could have changed while the sensor was coming online.
            DisplayPlatform.settle(80_000)
            return try read(cb)
        }
        let snapshot = Baseline(
            range: range, mode: mode, mapping: mapping, lab: lab,
            toneEnabled: toneEnabled, temperature: temperature,
            period: period, commit: commit, fade: fade, targetForm: targetForm)
        try snapshot.validate()
        return (snapshot, night, factor)
    }

    /// Requires Night Shift to be off with zero strength. During restore verification,
    /// a new user schedule or a change in availability may remain in effect.
    static func capture(_ cb: Brightness, verifying: Bool = false, waking: Bool = false) throws -> Baseline {
        let state = try read(cb, waking: waking)
        guard verifying || state.night.available else {
            throw DisplayIssue("Night Shift unavailable in the current display preset.")
        }
        guard !state.night.enabled, state.factor == 0,
            verifying || state.night.mode == 0
        else {
            throw DisplayIssue("Turn off Night Shift and its schedule in Displays, then retry.")
        }
        return state.settings
    }

    func restoreMapping(_ cb: Brightness, claim: inout DisplayClaim) throws {
        guard let map = cb.get(Brightness.mapping) as? [Int: Float],
            var selected = cb.get("ColorAdaptationMode") as? Int
        else {
            throw DisplayIssue("Cannot read True Tone settings.")
        }
        if map != mapping {
            // A mapping change takes effect when the selected mode changes.
            if selected == mode, mode == 2 || mode == 3 {
                let alternate = mode == 2 ? 3 : 2
                claim.record { $0.mode = alternate }
                try cb.setMode(alternate, DisplayTransition.mappingSwitch)
                selected = try claim.settle(120000, cb, saved: self).settings.mode
            }
            claim.record { $0.mapping = mapping }
            try cb.put(Brightness.mapping, mapping as NSDictionary)
        }
        if selected != mode {
            claim.record { $0.mode = mode }
            try cb.setMode(mode, DisplayTransition.mappingRestore)
            try claim.settle(250000, cb, saved: self)
        }
    }

    /// Check the exact live claim between restore stages. An ignored setter
    /// can be retried once, but no failed ownership check may be swallowed.
    func reinstate(_ cb: Brightness, recovering live: Snapshot, claim: inout DisplayClaim) throws {
        var pending = live
        for _ in 0..<2 {
            if pending.night.enabled {
                try? cb.enabled(cb.blue, false)
                pending = try claim.settle(160000, cb, saved: self)
                if !pending.night.enabled && pending.factor == 0 { claim.initiatedNightShift = false }
            }
            if pending.settings.lab != lab {
                claim.record { $0.lab = lab }
                try? cb.put("LabShift", lab as NSDictionary)
            }
            try restoreMapping(cb, claim: &claim)
            if pending.settings.toneEnabled != toneEnabled {
                claim.record { $0.toneEnabled = toneEnabled }
                try? cb.enabled(cb.tone, toneEnabled)
                pending = try claim.settle(180000, cb, saved: self)
            }
            if pending.settings.range != range {
                claim.record { $0.range = range }
                try? cb.put(Brightness.range, range as NSArray)
            }
            if !pending.settings.matchesTarget(self) {
                claim.record {
                    $0.temperature = temperature; $0.period = period; $0.commit = commit
                    $0.targetForm = nil
                }
                try? cb.put(
                    Brightness.target,
                    [
                        "BlueLightReductionCCTTargetValue": temperature,
                        "BlueLightReductionCCTTargetPeriod": period,
                        "BlueLightReductionCCTTargetCommit": commit,
                    ] as NSDictionary)
            }
            if pending.night.enabled || pending.factor != 0 || pending.settings.fade != fade {
                try? cb.put(
                    Brightness.factor,
                    [
                        "BlueLightReductionFactorFadePeriod": fade,
                        "BlueLightReductionFactorValue": Float(0),
                    ] as NSDictionary)
            }
            DisplayPlatform.settle(250000)
            pending = try Baseline.read(cb)
            if !pending.night.enabled, pending.factor == 0, matchesRestored(pending.settings) { return }
            try claim.check(pending, saved: self)
        }
        throw DisplayIssue("Restoration incomplete. Check Displays and retry recovery.")
    }
}
