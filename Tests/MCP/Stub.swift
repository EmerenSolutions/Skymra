import AppKit

/// A slow read never returns during the fixture's lifetime. A second
/// simultaneous read would fail, even if the first one already timed out.
final class Brightness {
    static let blocked = DispatchSemaphore(value: 0)
    static let available = DispatchSemaphore(value: 1)
    init() throws {
        precondition(!Thread.isMainThread)
        if CommandLine.arguments.contains("--blocked") {
            precondition(Self.available.wait(timeout: .now()) == .success)
            Self.blocked.wait()
        }
    }
    func get(_ key: String) -> Any? { key == "Brightness" ? 0.42 : nil }
    var nightOn: Bool? { false }
    var toneOn: Bool? { true }
}

/// The diagnostic paths resolve only inside this temporary fixture.
enum Engine {
    static let journal = Bundle.main.bundleURL.appendingPathComponent("missing-fixture.json")
    static let disputed = true
}

struct UpdateHealth {
    let verification = "pending"
}

/// No display, location or preference adapters are linked into this fixture.
@main @MainActor
final class SkymraController: NSObject {
    let access = MCPAccess()
    var enabled = false
    nonisolated static func launcher(for peer: MenuPeer) -> ClientIdentity? { nil }
    func quitFromMCP() { exit(0) }
    func menuTool(_ name: String, _ args: MCP.Object) -> MCP.Object? {
        guard MCP.valid(name, args) else { return nil }
        if name == MCP.action { return ["requested": args["action"]!] }
        if name == MCP.diagnostics { return ["display": "idle"] }
        if name == MCP.settings {
            if let next = args["enabled"] as? Bool { enabled = next }
            return ["requested": args]
        }
        return ["enabled": enabled]
    }

    static func main() {
        if CommandLine.arguments.contains("--mcp") {
            MenuBridge.serve()
            return
        }
        checkAccessPolicy()
        var limit = MCP.RateLimit()
        for _ in 0..<12 { precondition(limit.accept(write: false, now: 1)) }
        precondition(!limit.accept(write: false, now: 1.99))
        for _ in 0..<6 { precondition(limit.accept(write: true, now: 1.99)) }
        precondition(!limit.accept(write: true, now: 2))
        precondition(limit.accept(write: false, now: 2) && limit.accept(write: true, now: 3))
        precondition(MenuBridge.notice(for: getpid()) != MenuBridge.notice(for: getpid() + 1))
        precondition(MCP.brightnessPercent(0.42) == 42 && MCP.brightnessPercent(0) == 0)
        precondition(
            MCP.brightnessPercent(false) == nil && MCP.brightnessPercent(1.2) == nil
                && MCP.brightnessPercent(nil) == nil)
        let app = NSApplication.shared
        let stub = SkymraController()
        app.setActivationPolicy(.accessory)
        stub.access.present = { [weak stub] request in
            guard let request, let stub else { return }
            if CommandLine.arguments.contains("--pending") { return }
            let allow = !CommandLine.arguments.contains("--deny")
            stub.access.decide(allow ? .once : .deny, request: request)
        }
        MenuBridge.start(stub)
        DispatchQueue.main.async {
            print("ready"); fflush(stdout)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 35) { exit(1) }
        withExtendedLifetime(stub) { app.run() }
    }
}
