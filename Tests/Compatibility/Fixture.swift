// Compiled instead of Sources/DisplayPlatform.swift.
import Foundation

typealias DisplayPlatform = Fixture

/// Replaces the live display adapter for one simulated fault per process.
/// All display clients are local doubles and recovery files stay beside the test executable.
enum Fixture {
    static let home = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        .appendingPathComponent("state", isDirectory: true)
    static let build = ProcessInfo.processInfo.environment["TEST_OS_BUILD"]

    static let fault = CommandLine.arguments[1]
    static let version = OperatingSystemVersion(
        majorVersion: fault == "old" ? 26 : (fault == "new" ? 28 : 27), minorVersion: 3, patchVersion: 0
    )
    static func load() -> Bool { fault != "framework" }
    static func night(_ enabled: Bool, mode: Int = 0, available: Bool = true) -> [String: Any] {
        ["BlueReductionEnabled": enabled, "BlueReductionMode": mode, "BlueReductionAvailable": available]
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
        if fault == "missing-" + operation { return nil }
        let selector = fault == "changed-" + operation ? "description" : name
        return class_getInstanceMethod(cls, NSSelectorFromString(selector))
    }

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
            Brightness.factor: [
                "BlueLightReductionFactorValue": Float(0),
                "BlueLightReductionFactorFadePeriod": Float(0),
            ],
            "ColorRamp": ["ColorRampWhitePointTarget": [0.46, 0.41]],
        ]
        if fault == "live-tone" { values["ColorAdaptationEnabled"] = false }
        if fault.hasSuffix("-zero") {
            values["ColorAdaptationEnabled"] = false
            values[Brightness.mapping] = [1: Float(0), 2: 0, 3: 0.8]
        }
        if fault.hasPrefix("absent-") { values.removeValue(forKey: String(fault.dropFirst(7))) }
        switch fault {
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
        case "active", "foreign":
            values["CBBlueReductionStatus"] = night(true)
            values[Brightness.range] = Engine.span
            values["ColorAdaptationEnabled"] = false
            values[Brightness.target] =
                [
                    "BlueLightReductionCCTTargetValue": Float(3400),
                    "BlueLightReductionCCTTargetPeriod": Float(2),
                    "BlueLightReductionCCTTargetCommit": false,
                ] as [String: Any]
            values[Brightness.factor] = [
                "BlueLightReductionFactorValue": Float(1),
                "BlueLightReductionFactorFadePeriod": Float(-1),
            ]
        case "bad-range": values[Brightness.range] = [Float(2700), 6500]
        case "bad-mapping": values[Brightness.mapping] = [1: Float(0), 2: 0.4]
        case "bad-white": values["ColorRamp"] = ["ColorRampWhitePointTarget": [0.9, 0.9]]
        case "bounded-lab": values["ColorRamp"] = ["ColorRampWhitePointTarget": [0.537, 0.429]]
        default: break
        }
        return values
    }()

    static var values = original
    static var writes = 0
    static var injected = false
    static var fallback = false
    static var activeTargets: [Float] = []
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
            values["CBBlueReductionStatus"] = night(true)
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
        case "live-schedule": values["CBBlueReductionStatus"] = night(true, mode: 1)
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
        values[key] = value
        if fault.hasPrefix("trace") {
            if key == "CBBlueReductionStatus" {
                values[Brightness.factor] = [
                    "BlueLightReductionFactorValue": nightOn ? Float(1) : Float(0),
                    "BlueLightReductionFactorFadePeriod": Float(-1),
                ]
            }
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
        Fixture.write("CBBlueReductionStatus", Fixture.night(on))
    }
}

final class MockTone: NSObject {
    @objc(setEnabled:) func enable(_ on: Bool) -> Bool { Fixture.write("ColorAdaptationEnabled", on) }
    @objc(setMode:withPeriod:) func change(_ mode: UInt, _ seconds: Float) -> Bool {
        Fixture.write("ColorAdaptationMode", Int(mode))
    }
}

@main
struct Compatibility {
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
        try engine.apply(2089.875, force: true)
        guard Fixture.labWrites == 3 else { throw DisplayIssue("Skipped forced Lab correction") }
        Fixture.values["LabShift"] = Fixture.original["LabShift"]
        try engine.apply(2089.875, revalidate: true)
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
            try engine.apply(3400, force: true)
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
        let restored = NSDictionary(dictionary: Fixture.values).isEqual(to: Fixture.original)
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
