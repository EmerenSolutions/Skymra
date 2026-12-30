// Compiled instead of Sources/DisplayPlatform.swift.
import Foundation

typealias DisplayPlatform = Fixture

/// Replaces the live display adapter for one simulated fault per process.
/// All display clients are local doubles and recovery files stay beside the test executable.
enum Fixture {
    static let home = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        .appendingPathComponent("state", isDirectory: true)
    static let build = ProcessInfo.processInfo.environment["TEST_OS_BUILD"]

    static var delays: [UInt32] = []
    static let fault = CommandLine.arguments[1]
    static let version = OperatingSystemVersion(
        majorVersion: fault == "old" ? 26 : (fault == "new" ? 28 : 27), minorVersion: 3, patchVersion: 0
    )
    static func load() -> Bool { fault != "framework" }
    static func night(_ enabled: Bool, mode: Int = 0, available: Bool = true) -> [String: Any] {
        [
            "BlueReductionEnabled": enabled, "BlueReductionMode": mode, "BlueReductionAvailable": available,
            "BlueLightReductionAlgoOverride": enabled ? 2 : 0,
        ]
    }

    static func factor(_ enabled: Bool, fade: Float = -1) -> [String: Float] {
        ["BlueLightReductionFactorValue": enabled ? 1 : 0, "BlueLightReductionFactorFadePeriod": fade]
    }

    /// Night Shift normally changes the factor as a side effect of its setter.
    /// Keep external changes and every captured crash state consistent too.
    static func setNightStatus(_ status: [String: Any]) {
        values["CBBlueReductionStatus"] = status
        values[Brightness.factor] = factor(nightOn)
    }

    // Only the three local NSObject subclasses can ever reach dynamic dispatch.
    static let clients: [String: NSObject.Type] = [
        "CBBlueLightClient": MockNight.self, "CBTrueToneClient": MockTone.self,
        "BrightnessSystemClient": MockProperties.self,
    ]
    static func resolve(_ name: String) -> AnyClass? {
        fault == "missing-" + name ? nil : clients[name]
    }
    static func method(_ cls: NSObject.Type, _ name: String) -> Method? {
        guard let client = clients.first(where: { $0.value == cls }) else { fatalError("Unknown client") }
        let operation = client.key + "." + name
        if CommandLine.arguments.contains("missing-" + operation) { return nil }
        let selector = CommandLine.arguments.contains("changed-" + operation) ? "description" : name
        return class_getInstanceMethod(cls, NSSelectorFromString(selector))
    }

    static let daylight: [String: Any] = [
        "BlueLightReductionCCTTargetValue": Float(6500),
        "BlueLightReductionCCTTargetPeriod": Float(0.1),
        "BlueLightReductionCCTTargetCommit": false,
    ]

    static let original: [String: Any] = {
        var values: [String: Any] = [
            "CBBlueReductionStatus": night(false),
            Brightness.range: [Float(2700), 4100, 6500],
            Brightness.mapping: [1: Float(0), 2: 0.4, 3: 0.8],
            "ColorAdaptationMode": 1,
            "ColorAdaptationEnabled": true,
            "LabShift": ["a": Float(-4.5), "b": 2.1],
            Brightness.target: [
                "BlueLightReductionCCTTargetValue": Float(2700),
                "BlueLightReductionCCTTargetPeriod": Float(-1),
                "BlueLightReductionCCTTargetCommit": false,
            ] as [String: Any],
            Brightness.factor: factor(false, fade: 0),
            "ColorRamp": ["ColorRampWhitePointTarget": [0.46, 0.41]],
        ]
        if fault.hasPrefix("warm-ramp") || fault.hasSuffix("-daylight") {
            values[Brightness.range] = [Float(2700), 4100, 6000]
            values["ColorAdaptationEnabled"] = false
            values["ColorRamp"] = ["ColorRampWhitePointTarget": [0.322, 0.338]]
            if fault == "warm-ramp-next" || fault.hasSuffix("-daylight") {
                values[Brightness.target] = daylight
            }
        }
        if fault.hasPrefix("sleep-") { values[Brightness.factor] = factor(false) }
        if fault == "live-tone" { values["ColorAdaptationEnabled"] = false }
        if fault.hasSuffix("-zero") {
            values["ColorAdaptationEnabled"] = false
            values[Brightness.mapping] = [1: Float(0), 2: 0, 3: 0.8]
        }
        // After reboot on macOS 27.3.1 the system can report only the
        // temperature, even with a manual Night Shift override in effect.
        if fault.hasSuffix("-value-only") {
            values["ColorRamp"] = ["ColorRampWhitePointTarget": [0.313, 0.329]]
            values[Brightness.range] = [Float(2700), 4100, 6000]
            values[Brightness.target] = ["BlueLightReductionCCTTargetValue": Float(2700)]
            values[Brightness.factor] = factor(false)
            values["ColorAdaptationEnabled"] = false
        }
        if fault.hasPrefix("absent-") { values.removeValue(forKey: String(fault.dropFirst(7))) }
        switch fault {
        case "manual-value-only":
            values["CBBlueReductionStatus"] = night(true)
            values[Brightness.factor] = factor(true)
        case "missing-period", "missing-commit", "invalid-period", "invalid-commit", "unknown-value-only":
            var target = values[Brightness.target] as! [String: Any]
            switch fault {
            case "missing-period": target.removeValue(forKey: "BlueLightReductionCCTTargetPeriod")
            case "missing-commit": target.removeValue(forKey: "BlueLightReductionCCTTargetCommit")
            case "invalid-period": target["BlueLightReductionCCTTargetPeriod"] = "invalid"
            case "invalid-commit": target["BlueLightReductionCCTTargetCommit"] = 2
            default: target["Unexpected"] = true
            }
            values[Brightness.target] = target
        case "race-mapping-before", "race-mapping-after":
            // A first deep step ends in mode 3. Restoring to that same mode
            // requires both a temporary switch to 2 and the switch back.
            values["ColorAdaptationMode"] = 3
        case "scheduled": values["CBBlueReductionStatus"] = night(false, mode: 1)
        case "unavailable": values["CBBlueReductionStatus"] = night(false, available: false)
        case "invalid-flag": values["ColorAdaptationEnabled"] = 2
        case "reversed": values[Brightness.range] = [Float(6500), 4100, 2700]
        case "bad-lab": values["LabShift"] = ["a": Float.nan, "b": 0]
        case "bad-factor":
            values[Brightness.factor] = [
                "BlueLightReductionFactorValue": Float(2),
                "BlueLightReductionFactorFadePeriod": Float(0),
            ]
        case "bad-target":
            var target = values[Brightness.target] as! [String: Any]
            target["BlueLightReductionCCTTargetValue"] = Float.infinity
            values[Brightness.target] = target
        case "active", "foreign", "timed-active":
            var status = night(true)
            if fault == "timed-active" { status["BlueLightReductionAlgoOverride"] = 4 }
            values["CBBlueReductionStatus"] = status
            values[Brightness.range] = Engine.span
            values["ColorAdaptationEnabled"] = false
            values[Brightness.target] =
                [
                    "BlueLightReductionCCTTargetValue": Float(3400),
                    "BlueLightReductionCCTTargetPeriod": Float(2),
                    "BlueLightReductionCCTTargetCommit": false,
                ] as [String: Any]
            values[Brightness.factor] = factor(true)
        case "bad-range": values[Brightness.range] = [Float(2700), 6500]
        case "bad-mapping": values[Brightness.mapping] = [1: Float(0), 2: 0.4]
        case "bad-white": values["ColorRamp"] = ["ColorRampWhitePointTarget": [0.9, 0.9]]
        case "bounded-lab", "wake-bounded": values["ColorRamp"] = ["ColorRampWhitePointTarget": [0.537, 0.429]]
        default: break
        }
        return values
    }()

    static var values = original
    static var writes = 0
    static var injected = false
    static var fallback = false
    static var activeTargets: [Float] = []
    static var modePeriods: [Float] = []
    static var initialTarget: Float?
    static var targetWrites = 0
    static var targetReads = 0
    static var sessionReads = 0
    static var factorReads = 0
    static var whiteReads = 0
    static var labWrites = 0
    static var restoreReads = 0
    static var journalExists: Bool { FileManager.default.fileExists(atPath: Engine.journal.path) }
    static var nightOn: Bool {
        (values["CBBlueReductionStatus"] as? [String: Any])?["BlueReductionEnabled"] as? Bool == true
    }

    static var edit: (settings: [String: Any], writes: Int)?

    /// Mock writes settle immediately. Inject once at the same boundaries
    /// where another client could take control during the real wait.
    static func settle(_ microseconds: UInt32) {
        delays.append(microseconds)
        if fault == "sleep-race-daylight", edit != nil, microseconds == 80_000 {
            values["ColorAdaptationEnabled"] = true
            edit = (values, writes)
        }
        guard fault.hasPrefix("race-"), edit == nil, !nightOn else { return }
        switch (fault, microseconds) {
        case ("race-acquire", 100_000), ("race-acquire-target", 100_000),
            ("race-restore", 160_000), ("race-restore-target", 160_000):
            simulateEdit()
        case ("race-mapping-before", 120_000) where !activeTargets.isEmpty,
            ("race-mapping-after", 250_000) where !activeTargets.isEmpty:
            let expectedMode = fault == "race-mapping-before" ? 2 : 3
            precondition(values["ColorAdaptationMode"] as? Int == expectedMode)
            precondition(values[Brightness.range] as? [Float] == Engine.span)
            simulateEdit()
        default: break
        }
    }

    private static func editTarget() {
        var target = values[Brightness.target] as! [String: Any]
        if fault == "race-acquire-target" {
            precondition(activeTargets.isEmpty)
            target["BlueLightReductionCCTTargetPeriod"] = Float(2)
        } else {
            // Even the same fade period and commit flag must not confer ownership.
            precondition(!activeTargets.isEmpty && target["BlueLightReductionCCTTargetPeriod"] as? Float == 2)
        }
        target["BlueLightReductionCCTTargetValue"] = Float(3311.25)
        values[Brightness.target] = target
    }

    private static func simulateEdit() {
        let journal = try! Data(contentsOf: Engine.journal)
        try! journal.write(to: home.appendingPathComponent("before-edit"))
        let before = values
        switch fault {
        case "race-acquire", "race-rejected":
            precondition(activeTargets.isEmpty && !nightOn)
            setNightStatus(night(true))
        case "race-acquire-target", "race-restore-target": editTarget()
        case "race-restore":
            precondition(!activeTargets.isEmpty)
            values["LabShift"] = ["a": Float(9.125), "b": Float(-1)]
        case "race-mapping-before", "race-mapping-after":
            var mapping = values[Brightness.mapping] as! [Int: Float]
            mapping[1] = 0.125
            values[Brightness.mapping] = mapping
        default: preconditionFailure("Unknown settle edit")
        }
        precondition(!NSDictionary(dictionary: before).isEqual(to: values))
        edit = (values, writes)
    }

    /// The test driver creates this marker only after receiving the first OK.
    /// Inject before either kind of access to count even a blind first write.
    private static func editIfRequested() {
        guard fault.hasPrefix("live-"), edit == nil,
            FileManager.default.fileExists(atPath: home.appendingPathComponent("edit").path)
        else { return }
        precondition(journalExists && nightOn && !activeTargets.isEmpty)
        let before = values
        switch fault {
        case "live-target": editTarget()
        case "live-schedule": setNightStatus(night(true, mode: 1))
        case "live-tone": values["ColorAdaptationEnabled"] = true
        case "live-lab": values["LabShift"] = ["a": Float(9.125), "b": Float(-1)]
        case "live-mapping":
            let active = values["ColorAdaptationMode"] as! Int
            precondition(active == 2 || active == 3)
            var mapping = values[Brightness.mapping] as! [Int: Float]
            mapping[active == 2 ? 3 : 2] = 0.125
            values[Brightness.mapping] = mapping
        default: preconditionFailure("Unknown live edit")
        }
        precondition(!NSDictionary(dictionary: before).isEqual(to: values))
        edit = (values, writes)
        if fault == "live-target" || fault == "live-mapping" { record("replay.plist") }
    }

    static func read(_ key: String) -> AnyObject? {
        editIfRequested()
        if fault.hasPrefix("sleep-"), !activeTargets.isEmpty, !nightOn {
            if FileManager.default.fileExists(atPath: home.appendingPathComponent("awake").path) {
                if edit == nil {
                    values[Brightness.factor] = factor(false, fade: 0)
                    if fault == "sleep-edited-daylight" {
                        values[Brightness.range] = Engine.span
                        values[Brightness.factor] = factor(false)
                    }
                    edit = (values, writes)
                }
                if key == "ColorRamp" {
                    if fault == "sleep-stuck-daylight" { return nil }
                    if fault == "sleep-amber-daylight" {
                        return ["ColorRampWhitePointTarget": [0.461, 0.413]] as NSDictionary
                    }
                    if fault == "sleep-race-daylight", restoreReads == 0 {
                        restoreReads += 1
                        return nil
                    }
                    if fault == "sleep-slow-daylight" {
                        restoreReads += 1
                        if restoreReads == 1 { return nil }
                        if restoreReads == 2 { return ["ColorRampWhitePointTarget": [0.461, 0.413]] as NSDictionary }
                    }
                }
            } else if key == "ColorRamp" {
                if fault == "sleep-warm-daylight" {
                    return ["ColorRampWhitePointTarget": [0.461, 0.413]] as NSDictionary
                }
                return nil
            }
        }
        if key == Brightness.factor, nightOn {
            switch fault {
            case "stuck-factor", "wake-stuck-factor":
                injected = true
                return factor(false) as NSDictionary
            case "delayed-factor", "wake-delayed-factor", "wake-slow":
                factorReads += 1
                if factorReads <= (fault == "wake-slow" ? 3 : 2) { return factor(false) as NSDictionary }
            case "update-factor" where !activeTargets.isEmpty:
                // The first read verifies the requested target. The second
                // belongs to the extra check after a macOS update.
                factorReads += 1
                if factorReads == 2 { injected = true; return factor(false) as NSDictionary }
            default: break
            }
        }
        if fault == "wake-slow", key == "CBBlueReductionStatus", nightOn, sessionReads < 3 {
            sessionReads += 1
            return night(false) as NSDictionary
        }
        if fault == "wake-slow", key == "ColorRamp", whiteReads < 2 {
            whiteReads += 1
            if whiteReads == 2 { return nil }  // First wake read, after the startup compatibility check.
        }
        // The range preflight also reads the target before its first write.
        if fault == "wake-delayed", key == Brightness.target, targetWrites > 0, targetReads == 0 {
            targetReads += 1
            return original[key] as AnyObject?
        }
        // At an evening target only post-update verification reads active
        // white. Ownership checks also read strength, so it cannot distinguish
        // the additional apply check from an ordinary restore preflight.
        if fault == "update-apply", key == "ColorRamp", nightOn, !injected {
            injected = true
            return nil
        }
        // The extra post-update check follows the regular white-point
        // verification. Earlier ownership preflights also read the factor.
        if fault == "update-restore", key == "ColorRamp", !nightOn, writes > 0 {
            restoreReads += 1
            if restoreReads == 2 { injected = true; return nil }
        }
        // The baseline and subsequent recovery reads stay valid. Inject only
        // while deep mode is active, after the target has been set.
        if key == "ColorRamp", nightOn,
            let target = values[Brightness.target] as? [String: Any],
            target["BlueLightReductionCCTTargetValue"] as? Float == 2100
        {
            if fault == "lost-white" { injected = true; return nil }
            if fault == "excess-white" {
                injected = true
                return ["ColorRampWhitePointTarget": [0.56, 0.39]] as NSDictionary
            }
        }
        return values[key] as AnyObject?
    }

    /// Replay every interruption boundary in a new worker without using live
    /// CoreBrightness or a shared state directory. Plists require string keys.
    static func record(_ name: String, includeJournal: Bool = false) {
        var record = values
        let map = record[Brightness.mapping] as! [Int: Float]
        record[Brightness.mapping] = Dictionary(uniqueKeysWithValues: map.map { (String($0.key), $0.value) })
        if includeJournal { record["journal"] = try! Data(contentsOf: Engine.journal) }
        let data = try! PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
        try! data.write(to: home.appendingPathComponent(name))
    }

    static func replay() {
        let data = try! Data(contentsOf: home.appendingPathComponent("replay.plist"))
        values = try! PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        let map = values[Brightness.mapping] as! [String: NSNumber]
        values[Brightness.mapping] = Dictionary(uniqueKeysWithValues: map.map { (Int($0.key)!, $0.value.floatValue) })
    }

    static func write(_ key: String, _ value: Any) -> Bool {
        editIfRequested()
        precondition(journalExists, "Attempted a write before creating the test journal")
        writes += 1
        // A temperature-only target is readable after a restart but
        // macOS silently ignores it when written back without a duration.
        if key == Brightness.target, let target = value as? [String: Any],
            target.count == 1
                || (fault == "replay-failed-value-only" && target["BlueLightReductionCCTTargetValue"] as? Float == 6500)
        {
            injected = true
            return true
        }
        if fault == "race-rejected", key == Brightness.range, edit == nil {
            // The very first write failed. The worker has never enabled Night Shift.
            simulateEdit()
            return false
        }
        if fault == "ignore-period", key == Brightness.target, nightOn,
            let requested = value as? [String: Any],
            requested["BlueLightReductionCCTTargetValue"] as? Float == 3400,
            requested["BlueLightReductionCCTTargetPeriod"] as? Float == 0.65
        {
            injected = true
            return true
        }
        if !injected, fault == "exit-" + key, nightOn,
            let target = values[Brightness.target] as? [String: Any],
            target["BlueLightReductionCCTTargetValue"] as? Float == 2100
        {
            injected = true
            return true
        }
        if !injected && fault == "reject-" + key {
            injected = true
            return false
        }
        if fault == "ignore-" + key {
            injected = true
            return true
        }
        // The initial neutral target may work even when a later target is ignored.
        if ["ignore-evening", "queued"].contains(fault), key == Brightness.target,
            let settings = value as? [String: Any],
            settings["BlueLightReductionCCTTargetValue"] as? Float == 3400
        {
            injected = true
            return true
        }
        if fault == "queued", key == Brightness.target,
            let settings = value as? [String: Any],
            let k = settings["BlueLightReductionCCTTargetValue"] as? Float
        {
            precondition(k != 3100 && k != 3150, "Applied a queued command after ERROR")
        }
        if ["cannot-restore", "replay-failed"].contains(fault), key == Brightness.range,
            value as? [Float] == original[key] as? [Float]
        {
            injected = true
            return false
        }
        if key == "CBBlueReductionStatus" {
            setNightStatus(value as! [String: Any])
        } else {
            values[key] = value
        }
        // A direct CCT request drives the ramp even with Night Shift off.
        // Toggling the switch or writing zero strength does not clear it.
        if fault.hasPrefix("warm-ramp"), key == Brightness.target,
            let target = value as? [String: Any], let k = target["BlueLightReductionCCTTargetValue"] as? Float
        {
            if !nightOn && !activeTargets.isEmpty {
                precondition(k == 6500 && Brightness.flag(target["BlueLightReductionCCTTargetCommit"]) == false)
                if fault == "warm-ramp-stuck" { injected = true }
            }
            values["ColorRamp"] =
                k == 6500 && !injected
                ? original["ColorRamp"] : ["ColorRampWhitePointTarget": [0.461, 0.413]]
        }
        if key == Brightness.target { targetWrites += 1 }
        if fault.hasPrefix("trace") {
            record("step-\(writes).plist", includeJournal: true)
        }
        if nightOn, key == "LabShift" { labWrites += 1 }
        // Distinguish a live 2700 K fallback from the original 2700 K target
        // written later during recovery, after Night Shift has been disabled.
        if nightOn, key == Brightness.target,
            let target = value as? [String: Any],
            let k = target["BlueLightReductionCCTTargetValue"] as? Float
        {
            activeTargets.append(k)
            guard fault == "excess-white", injected, k == 2700 else { return true }
            fallback =
                values["ColorAdaptationEnabled"] as? Bool == false
                && values["ColorAdaptationMode"] as? Int == original["ColorAdaptationMode"] as? Int
                && values[Brightness.mapping] as? [Int: Float] == original[Brightness.mapping] as? [Int: Float]
                && values["LabShift"] as? [String: Float] == original["LabShift"] as? [String: Float]
        }
        return true
    }
}

final class MockProperties: NSObject {
    @objc(copyPropertyForKey:) func copyProperty(forKey key: NSString) -> AnyObject? {
        Fixture.read(key as String)
    }
    @objc(setProperty:forKey:) func put(_ value: AnyObject, forKey key: NSString) -> Bool {
        Fixture.write(key as String, value)
    }
}

final class MockNight: NSObject {
    @objc(setEnabled:) func enable(_ on: Bool) -> Bool {
        precondition(!on, "Default manual warmth would expire at 07:00")
        return Fixture.write("CBBlueReductionStatus", Fixture.night(false))
    }

    @objc(setEnabled:withOption:) func enable(_ on: Bool, option: Int32) -> Bool {
        precondition(on && option == 1, "Use the session option only when acquiring warmth")
        if Fixture.fault.hasPrefix("wake-") {
            let target = Fixture.values[Brightness.target] as! [String: Any]
            precondition(target["BlueLightReductionCCTTargetPeriod"] as? Float == 0)
            Fixture.initialTarget = target["BlueLightReductionCCTTargetValue"] as? Float
            precondition(Fixture.initialTarget != 6500, "Wake enabled Night Shift at neutral")
        }
        var status = Fixture.night(true)
        switch Fixture.fault {
        case "timed-override": status["BlueLightReductionAlgoOverride"] = 4
        case "unsupported-override": status["BlueLightReductionAlgoOverride"] = 99
        case "unknown-override": status.removeValue(forKey: "BlueLightReductionAlgoOverride")
        case "timestamped-override": status["BlueLightReductionAlgoOverrideTimestamp"] = Date()
        default: return Fixture.write("CBBlueReductionStatus", status)
        }
        Fixture.injected = true
        return Fixture.write("CBBlueReductionStatus", status)
    }
}

final class MockTone: NSObject {
    @objc(setEnabled:) func enable(_ on: Bool) -> Bool { Fixture.write("ColorAdaptationEnabled", on) }
    @objc(setMode:withPeriod:) func change(_ mode: UInt, _ seconds: Float) -> Bool {
        Fixture.modePeriods.append(seconds)
        return Fixture.write("ColorAdaptationMode", Int(mode))
    }
}

@main
struct Compatibility {
    static func wakeSteps() throws {
        let engine = try Engine()
        defer { try? engine.restore() }
        let bounded = Fixture.fault == "wake-bounded"
        let deep = bounded || Fixture.fault == "wake-deep"
        let kelvin = bounded ? 2100.0 : (deep ? 1900.0 : 3375.25)
        try engine.apply(kelvin, reason: .wake)
        precondition(Fixture.initialTarget == Float(kelvin) && engine.cb.controlled)
        precondition(Fixture.targetWrites == 1, "Wake repeated a preloaded target")
        let expectedDelays: [String: [UInt32]] = [
            "wake-delayed": [120000],
            "wake-slow": [80000, 150000, 80000, 160000],
        ]
        precondition(Fixture.delays == (expectedDelays[Fixture.fault] ?? []))
        precondition(Fixture.modePeriods == (deep ? [0, 0] : []))
        let state = try Baseline.read(engine.cb)
        precondition(state.factor == 1 && state.settings.temperature == Float(kelvin) && state.settings.period == 0)
        if deep {
            precondition(state.settings.toneEnabled && state.settings.mapping[state.settings.mode] == 0.45)
        }
        let writes = Fixture.writes
        try engine.apply(kelvin, reason: .wake)
        precondition(Fixture.writes == writes, "Duplicate wake restarted the display")
        // At the safety limit request a slightly warmer target. A cooler
        // target could legitimately reduce strength and trigger a Lab write.
        let following = bounded ? 2099 : kelvin + 1
        try engine.apply(following)
        let next = try Baseline.read(engine.cb)
        precondition(next.settings.temperature == Float(following))
        precondition(next.settings.period == 4.8, "Wake disabled the following scheduled fade")
        if bounded {
            precondition(
                next.settings.mapping[next.settings.mode] == 0.45 && Fixture.labWrites == 1,
                "The first scheduled step increased warmth beyond the white-point limit")
        }
        try engine.restore()
        precondition(!Fixture.journalExists && NSDictionary(dictionary: Fixture.values).isEqual(to: Fixture.original))
    }

    /// The enabled flag can arrive before full strength. Both application
    /// paths must wait for the third sample without replaying the setter.
    static func delayedFactor() throws {
        let engine = try Engine()
        defer { try? engine.restore() }
        let waking = Fixture.fault == "wake-delayed-factor"
        try engine.apply(3400, reason: waking ? .wake : .schedule)
        let expected: [UInt32] = waking ? [150_000, 80_000] : [100_000, 120_000, 150_000, 80_000, 160_000]
        guard Fixture.factorReads >= 3, Fixture.delays == expected,
            Fixture.targetWrites == (waking ? 1 : 2)
        else { throw DisplayIssue("Premature strength acknowledgement or unexpected waits: \(Fixture.delays)") }
        let state = try Baseline.read(engine.cb)
        precondition(state.factor == 1 && state.settings.temperature == 3400)
        precondition(state.settings.period == (waking ? 0 : 2))
        try engine.restore()
        precondition(!Fixture.journalExists && NSDictionary(dictionary: Fixture.values).isEqual(to: Fixture.original))
    }

    static func sessionSteps() throws {
        let engine = try Engine()
        defer { try? engine.restore() }
        try engine.apply(3000)
        let writes = Fixture.writes
        try engine.apply(3000, reason: .wake)
        precondition(Fixture.writes == writes, "An intact wake should leave the display alone")
        var sleeping = Fixture.night(true)
        sleeping["BlueLightReductionAlgoOverrideTimestamp"] = Date()
        Fixture.setNightStatus(sleeping)
        try engine.apply(3005)  // A fade step in flight when the screen goes to sleep.
        precondition(engine.cb.controlled, "Sleep timestamp mistaken for a timed override")
        Fixture.setNightStatus(Fixture.night(false))
        try engine.apply(3010, reason: .wake)
        precondition(engine.cb.controlled && Fixture.journalExists, "Wake lost the session")
        let resumed = try Baseline.read(engine.cb)
        precondition(resumed.settings.temperature == 3010 && resumed.settings.period == 0)
        try engine.restore()
        precondition(!Fixture.journalExists && NSDictionary(dictionary: Fixture.values).isEqual(to: Fixture.original))
    }

    /// Once the first session is confirmed, a different override belongs
    /// to another client. Even cleanup must leave the edited state intact.
    static func sessionConflict() throws {
        let engine = try Engine()
        try engine.apply(3000)
        precondition(engine.cb.controlled)
        let journal = try Data(contentsOf: Engine.journal)
        let writes = Fixture.writes
        var edited = Fixture.night(true)
        switch Fixture.fault {
        case "external-timed": edited["BlueLightReductionAlgoOverride"] = 4
        case "external-unknown": edited["BlueLightReductionAlgoOverride"] = 99
        case "external-missing": edited.removeValue(forKey: "BlueLightReductionAlgoOverride")
        default: preconditionFailure("Unknown override fault")
        }
        Fixture.setNightStatus(edited)
        let live = Fixture.values
        func expectConflict(_ operation: () throws -> Void) throws {
            do {
                try operation()
                throw DisplayIssue("Accepted a foreign override.")
            } catch let error as DisplayIssue where error.description.lowercased().contains("conflict") {}
            let retained = try Data(contentsOf: Engine.journal)
            guard retained == journal, Fixture.writes == writes,
                NSDictionary(dictionary: Fixture.values).isEqual(to: live)
            else { throw DisplayIssue("Changed a foreign override or its recovery journal.") }
        }
        try expectConflict { try engine.apply(3020) }
        try expectConflict { try engine.apply(3020, reason: .wake) }
        try expectConflict { try engine.restore() }
    }

    /// Drive the real dawn curve across the local manual-override cutoff.
    /// No system clock changes, sleeps or live display calls are involved.
    static func morningSteps() throws {
        let engine = try Engine()
        defer { try? engine.restore() }
        let cutoff = ISO8601DateFormatter().date(from: "2026-12-21T07:00:00+01:00")!
        func solar(_ offset: TimeInterval) -> SolarState {
            Solar.state(
                at: cutoff.addingTimeInterval(offset), latitude: 59.33, longitude: 18.07,
                evening: 3400, night: 1900)
        }
        for offset in stride(from: -10, through: 10, by: 5) {
            let state = solar(TimeInterval(offset))
            guard state.phase == .dawn, let kelvin = state.kelvin else {
                throw DisplayIssue("Expected a dawn fade at the simulated cutoff.")
            }
            if offset == 0 {
                let status = Fixture.values["CBBlueReductionStatus"] as! [String: Any]
                precondition(status["BlueLightReductionAlgoOverride"] as? Int == 2)
                precondition(status["BlueLightReductionAlgoOverrideTimestamp"] == nil)
            }
            try engine.apply(kelvin, reason: offset == -10 ? .wake : .schedule)
            let live = try Baseline.read(engine.cb)
            precondition(engine.cb.controlled && Fixture.journalExists)
            precondition(abs(live.settings.temperature - Float(kelvin)) < 0.02)
            precondition(live.settings.period == (offset == -10 ? 0 : 4.8))
        }
        precondition(Fixture.targetWrites == 5, "A session restart interrupted the dawn fade")
        let daylight = solar(5 * 3600)
        precondition(daylight.phase == .daylight && daylight.kelvin == nil)
        try engine.restore()
        precondition(!Fixture.journalExists && NSDictionary(dictionary: Fixture.values).isEqual(to: Fixture.original))
    }

    // At the safety bound, only the CCT target needs to change. Simulate
    // drift and explicit correction independently of the feedback timer.
    static func labSteps() throws {
        let engine = try Engine()
        defer { try? engine.restore() }
        let steps = (2090...2100).reversed().map { Double($0) }
        for step in steps { try engine.apply(step) }
        guard Fixture.labWrites == 1, Fixture.activeTargets == steps.map(Float.init) else {
            throw DisplayIssue(
                "Expected 1 Lab shift and 11 CCT targets, got \(Fixture.labWrites) and \(Fixture.activeTargets)")
        }
        let expected = Fixture.values["LabShift"] as! [String: Float]
        Fixture.values["LabShift"] = Fixture.original["LabShift"]
        try engine.apply(2089.875)
        guard Fixture.labWrites == 2, Fixture.values["LabShift"] as? [String: Float] == expected,
            Fixture.activeTargets.last == 2089.875
        else { throw DisplayIssue("Lab repair failed") }
        try engine.apply(2089.875, reason: .correction)
        guard Fixture.labWrites == 3 else { throw DisplayIssue("Skipped forced Lab correction") }
        Fixture.values["LabShift"] = Fixture.original["LabShift"]
        try engine.apply(2089.875, reason: .sync)
        guard Fixture.values["LabShift"] as? [String: Float] == expected else { throw DisplayIssue("Lab sync failed") }
        try engine.apply(2500)
        guard Fixture.values["LabShift"] as? [String: Float] != expected else {
            throw DisplayIssue("Skipped changed strength")
        }
        try engine.restore()
        guard !Fixture.journalExists, NSDictionary(dictionary: Fixture.values).isEqual(to: Fixture.original)
        else { throw DisplayIssue("Lab restoration failed") }
    }

    static func ignoredPeriod() throws {
        let engine = try Engine()
        try engine.apply(3400)
        do {
            try engine.apply(3400, reason: .correction)
            throw DisplayIssue("Accepted a silently ignored period change.")
        } catch  where Fixture.injected && String(describing: error).contains("did not apply") {
            try engine.restore()
        }
        guard !Fixture.journalExists, NSDictionary(dictionary: Fixture.values).isEqual(to: Fixture.original)
        else { throw DisplayIssue("Failed to roll back the ignored period change.") }
    }

    static func main() {
        // This fixture cannot compile against the unmodified production sources.
        precondition(Engine.home.path == FileManager.default.currentDirectoryPath + "/state")
        if Fixture.fault.hasPrefix("external-") {
            do { try sessionConflict(); print("CONFLICT OK") } catch { print(error); exit(1) }
            return
        }
        if Fixture.fault == "wake-morning" {
            do { try morningSteps(); print("MORNING OK") } catch { print(error); exit(1) }
            return
        }
        if ["wake-evening", "wake-deep", "wake-bounded", "wake-delayed", "wake-slow"].contains(Fixture.fault) {
            do { try wakeSteps(); print("WAKE OK") } catch { print(error); exit(1) }
            return
        }
        if ["delayed-factor", "wake-delayed-factor"].contains(Fixture.fault) {
            do { try delayedFactor(); print("FACTOR OK") } catch { print(error); exit(1) }
            return
        }
        if Fixture.fault == "session-steps" {
            do { try sessionSteps(); print("SESSION OK") } catch { print(error); exit(1) }
            return
        }
        if Fixture.fault == "ignore-period" {
            do { try ignoredPeriod(); print("PERIOD OK") } catch { print(error); exit(1) }
            return
        }
        if Fixture.fault == "bounded-lab" {
            do { try labSteps(); print("LAB OK") } catch { print(error); exit(1) }
            return
        }
        if Fixture.fault.hasPrefix("replay") { Fixture.replay() }
        if CommandLine.arguments.contains("--check") {
            let result = Engine.checkCompatibility(builtIn: Fixture.fault != "mirrored")
            print("CHECK", Fixture.writes, result.message)
            exit(result.code)
        }
        let before = Fixture.values
        let explicit = CommandLine.arguments.contains("--restore")
        let recover = explicit || CommandLine.arguments.contains("--recover-if-owned")
        let result = Engine.run(recoveryOnly: recover, explicitRestore: explicit)
        var expected = Fixture.original
        if Fixture.fault.hasSuffix("-value-only") || Fixture.fault.hasPrefix("warm-ramp") {
            expected[Brightness.target] = Fixture.daylight
        }
        let restored =
            NSDictionary(dictionary: Fixture.values).isEqual(to: expected)
            || NSDictionary(dictionary: Fixture.values).isEqual(to: Fixture.original)
        if let edit = Fixture.edit {
            let unchanged = NSDictionary(dictionary: Fixture.values).isEqual(to: edit.settings)
            print("LIVE", Fixture.writes - edit.writes, Fixture.journalExists, unchanged)
            exit(result)
        }
        if Fixture.fault.hasPrefix("replay") {
            let unchanged = NSDictionary(dictionary: Fixture.values).isEqual(to: before)
            print("REPLAY", Fixture.writes, Fixture.journalExists, unchanged, restored)
            exit(result)
        }
        if Fixture.fault == "excess-white" { print("FALLBACK", Fixture.fallback, Fixture.activeTargets) }
        print("TEST", Fixture.writes, Fixture.injected, Fixture.journalExists, restored)
        exit(result)
    }
}
