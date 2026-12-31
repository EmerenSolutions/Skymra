import AppKit

/// No display, location or preference adapters are linked into this fixture.
@main @MainActor
final class SkymraController: NSObject {
    var enabled = false
    func menuTool(_ name: String, _ args: MCP.Object) -> MCP.Object? {
        guard MCP.valid(name, args) else { return nil }
        if let next = args["enabled"] as? Bool { enabled = next }
        return ["enabled": enabled]
    }

    static func main() {
        if CommandLine.arguments.contains("--mcp") { MCP.run(MenuBridge.call); return }
        precondition(MCP.brightnessPercent(0.42) == 42 && MCP.brightnessPercent(0) == 0)
        precondition(
            MCP.brightnessPercent(false) == nil && MCP.brightnessPercent(1.2) == nil
                && MCP.brightnessPercent(nil) == nil)
        let app = NSApplication.shared
        let stub = SkymraController()
        app.setActivationPolicy(.accessory)
        MenuBridge.start(stub)
        DispatchQueue.main.async {
            print("ready"); fflush(stdout)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { exit(1) }
        withExtendedLifetime(stub) { app.run() }
    }
}
