import Foundation

/// Synthetic session tokens and app identities exercise the policy without
/// inspecting a real launcher, opening a panel or writing user preferences.
@MainActor
func checkAccessPolicy() {
    let app = ClientIdentity(team: "TEST", identifier: "example.Client", name: "Example")
    let update = ClientIdentity(team: app.team, identifier: app.identifier, name: "Example 2")
    let other = ClientIdentity(team: "OTHER", identifier: app.identifier, name: "Example")
    let separate = ClientIdentity(team: app.team, identifier: "example.Other", name: "Example")
    precondition(ClientIdentity.standaloneName(team: "2DC432GLL2", id: "codex") == "Codex CLI (OpenAI)")
    precondition(ClientIdentity.standaloneName(team: "OTHER", id: "codex") == nil)
    precondition(ClientIdentity.standaloneName(team: "2DC432GLL2", id: "other") == nil)
    let main = URL(fileURLWithPath: "/Applications/Example.app/Contents/MacOS/Example")
    let nested = URL(fileURLWithPath: "/Applications/Other.app/Contents/Frameworks/Example.app/Contents/MacOS/Example")
    let plist = ["CFBundlePackageType": "APPL", "CFBundleIdentifier": app.identifier, "CFBundleExecutable": "Example"]
    precondition(ClientIdentity.primaryApp(main, id: app.identifier, plist: plist))
    precondition(!ClientIdentity.primaryApp(nested, id: app.identifier, plist: plist))
    precondition(!ClientIdentity.primaryApp(main, id: separate.identifier, plist: plist))
    precondition(!ClientIdentity.primaryApp(URL(fileURLWithPath: "/usr/bin/Example"), id: app.identifier, plist: plist))
    func peer(_ n: UInt8) -> MenuPeer { MenuPeer(pid: getpid(), token: Data([n])) }
    var archive = Data()
    let access = MCPAccess()
    access.configure(saved: []) { archive = try! PropertyListEncoder().encode($0) }
    var prompts = 0
    access.present = { if $0 != nil { prompts += 1 } }
    precondition(access.refusal(for: peer(1), identity: nil) == .pending)
    precondition(access.clients.isEmpty)
    let first = access.pending!
    precondition(access.refusal(for: peer(1), identity: nil) == .pending && prompts == 1)
    precondition(access.refusal(for: peer(2), identity: app) == .busy)
    access.decide(.always, request: first)
    precondition(access.refusal(for: peer(1), identity: nil) == .denied && archive.isEmpty)
    precondition(access.refusal(for: peer(2), identity: app) == .pending)
    access.decide(.deny, request: access.pending!)
    precondition(access.refusal(for: peer(2), identity: app) == .denied)
    precondition(access.refusal(for: peer(3), identity: nil) == .pending)
    access.decide(.once, request: access.pending!)
    precondition(access.refusal(for: peer(3), identity: nil) == nil && access.clients.count == 1)
    precondition(access.clients[0].connected)
    access.revoke(access.clients[0].id)
    precondition(access.clients.isEmpty)
    precondition(access.refusal(for: peer(3), identity: nil) == .denied && archive.isEmpty)
    precondition(access.refusal(for: peer(4), identity: app) == .pending)
    let stale = access.pending!
    access.disconnect(peer(4).token)
    precondition(access.refusal(for: peer(5), identity: app) == .pending)
    access.decide(.always, request: stale)
    precondition(access.pending != nil && archive.isEmpty)
    access.decide(.once, request: access.pending!)
    precondition(access.refusal(for: peer(5), identity: app) == nil)
    access.disconnect(peer(5).token)
    precondition(access.clients.isEmpty && archive.isEmpty)
    precondition(access.refusal(for: peer(6), identity: app) == .pending)
    access.decide(.always, request: access.pending!, verified: other)
    precondition(access.refusal(for: peer(6), identity: app) == .denied && archive.isEmpty)
    access.disconnect(peer(6).token)
    precondition(access.refusal(for: peer(6), identity: app) == .pending)
    access.decide(.always, request: access.pending!, verified: app)
    precondition(access.refusal(for: peer(6), identity: app) == nil && !archive.isEmpty)
    let restarted = MCPAccess()
    let saved = try! PropertyListDecoder().decode([ClientIdentity].self, from: archive)
    var persisted = saved
    restarted.configure(saved: saved) { persisted = $0 }
    precondition(restarted.clients.map(\.connected) == [false])
    precondition(restarted.refusal(for: peer(7), identity: update) == nil && restarted.pending == nil)
    precondition(restarted.clients.map(\.connected) == [true])
    precondition(restarted.refusal(for: peer(11), identity: app) == nil)
    restarted.disconnect(peer(7).token)
    precondition(restarted.clients.map(\.connected) == [true])
    restarted.disconnect(peer(11).token)
    precondition(restarted.clients.map(\.connected) == [false] && persisted == saved)
    precondition(restarted.refusal(for: peer(7), identity: update) == nil)
    precondition(restarted.refusal(for: peer(7), identity: nil) == .denied)
    precondition(restarted.refusal(for: peer(8), identity: other) == .pending)
    restarted.decide(.deny, request: restarted.pending!)
    precondition(restarted.refusal(for: peer(9), identity: separate) == .pending)
    restarted.decide(.always, request: restarted.pending!, verified: separate)
    precondition(restarted.clients.count == 2)
    restarted.revoke(app.key)
    precondition(persisted == [separate] && restarted.clients.count == 1)
    precondition(restarted.refusal(for: peer(7), identity: app) == .denied)
    precondition(restarted.refusal(for: peer(9), identity: separate) == nil)
    precondition(restarted.refusal(for: peer(10), identity: app) == .pending)
    for n in UInt8(1)...10 {
        access.disconnect(peer(n).token)
        restarted.disconnect(peer(n).token)
    }
}
