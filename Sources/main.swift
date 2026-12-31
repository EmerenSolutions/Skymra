import AppKit
import ServiceManagement

signal(SIGPIPE, SIG_IGN)
if CommandLine.arguments.contains("--mcp") {
    guard CommandLine.arguments.count == 2 else { exit(64) }
    MCP.run { name, args in
        guard var reply = MenuBridge.call(name, args) else { return nil }
        if name == MCP.status {
            StatusProbe.append(to: &reply)
        } else if name == MCP.diagnostics {
            reply["recoveryFilePresent"] = FileManager.default.fileExists(atPath: Engine.journal.path)
            reply["displayCheck"] = UpdateHealth().status
            reply["conflict"] = Engine.disputed
        }
        return reply
    }
    exit(0)
}
if CommandLine.arguments.contains("--check") {
    // Keep diagnostic mode read-only even with mixed command-line flags.
    var count: UInt32 = 0
    var builtIn = false
    if CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 {
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        if CGGetActiveDisplayList(count, &ids, &count) == .success {
            builtIn = ids.prefix(Int(count)).contains {
                CGDisplayIsBuiltin($0) != 0 && CGDisplayIsInMirrorSet($0) == 0
            }
        }
    }
    let result = Engine.checkCompatibility(builtIn: builtIn)
    print("Skymra read-only check on", ProcessInfo.processInfo.operatingSystemVersionString)
    print(result.message)
    print(UpdateHealth().status)
    print("No changes made. Display writes and physical color were not tested.")
    exit(result.code)
}
if CommandLine.arguments.contains("--engine") { exit(Engine.run(recoveryOnly: false)) }
if CommandLine.arguments.contains("--recover-if-owned") { exit(Engine.run(recoveryOnly: true)) }
if CommandLine.arguments.contains("--restore") { exit(Engine.run(recoveryOnly: true, explicitRestore: true)) }
if CommandLine.arguments.contains("--status") {
    let d = UserDefaults.standard
    print(UpdateHealth().status)
    print("Open at login", SMAppService.mainApp.status == .enabled)
    // A CLI started from Terminal has a different location permission context.
    // Report the menu app's last successful fix, without printing its coordinates.
    if let fix = d.dictionary(forKey: "lastSolarLocation")?["timestamp"] as? Date {
        print("Last location fix", ISO8601DateFormatter().string(from: fix))
    } else {
        print("No cached location")
    }
    print(
        "Skymra enabled", d.object(forKey: "enabled") as? Bool ?? true, "Display journal",
        FileManager.default.fileExists(atPath: Engine.journal.path))
    if let cb = try? Brightness() {
        let night = cb.nightOn
        print("Night Shift", night.map(String.init) ?? "unknown", "True Tone", cb.toneOn.map(String.init) ?? "unknown")
        if night == true, let target = cb.get(Brightness.target) as? [String: Any],
            let k = target["BlueLightReductionCCTTargetValue"] as? Float,
            let rounded = Int(exactly: k.rounded())
        {
            print("Requested", rounded, "K")
        }
        if night == true, let (x, y) = cb.white { print(String(format: "Software white point x %.5f y %.5f", x, y)) }
    } else {
        print("CoreBrightness unavailable")
    }
    exit(0)
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = SkymraController()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
