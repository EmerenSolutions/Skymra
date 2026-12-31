import SwiftUI

/// An independent panel keeps the menu, display deadlines and Off switch
/// responsive while the user considers an authorization request.
@MainActor
final class MCPConsent {
    private var panel: NSPanel?

    func show(_ request: MCPAccess.Request?, access: MCPAccess) {
        panel?.close()
        panel = nil
        guard let request else { return }
        let host = NSHostingController(
            rootView: AccessQuestion(request: request) { [weak access] choice in
                guard choice == .always else { access?.decide(choice, request: request); return }
                // Recheck the same launching app after the user has read the prompt.
                Task {
                    let verified = await Task.detached { request.peer.directLauncher() }.value
                    access?.decide(.always, request: request, verified: verified)
                }
            })
        let window = NSPanel(
            contentRect: NSRect(origin: .zero, size: host.view.fittingSize),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Skymra MCP Access"
        window.contentViewController = host
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.center()
        panel = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

struct AccessQuestion: View {
    let request: MCPAccess.Request
    let answer: (MCPAccess.Choice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Allow this connection to control Skymra?", systemImage: "lock.shield")
                .font(.headline)
            if let identity = request.identity {
                VStack(alignment: .leading, spacing: 3) {
                    Text(identity.name).bold()
                    Text(identity.identifier + " · Team " + identity.team).foregroundStyle(.secondary)
                }
            } else {
                Text("Skymra couldn’t verify the launching app. Only allow this connection if you just requested it.")
                Text("Skymra helper PID " + String(request.peer.pid)).foregroundStyle(.secondary)
            }
            Text(
                "The client can read display status, brightness, location availability and solar times. Solar times can suggest your region."
            )
            Text(
                "It can change warmth and login settings, open settings, retry display control and quit Skymra."
            )
            if request.identity != nil {
                Text(
                    "Always Allow covers all sessions of this signed launcher, including its extensions. Revoke access in Skymra Settings."
                )
                .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Deny") { answer(.deny) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Allow Once") { answer(.once) }
                if request.identity != nil {
                    Button("Always Allow") { answer(.always) }
                }
            }.padding(.top, 4)
        }.frame(width: 364, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(20)
    }
}

struct MCPSavedAccessMenu: View {
    @ObservedObject var access: MCPAccess

    var body: some View {
        let offline = access.clients.filter { !$0.connected }
        if !offline.isEmpty {
            Menu {
                Section("Saved MCP Access") {
                    ForEach(offline) { client in
                        Button("Revoke \(client.title) (\(client.detail))") { access.revoke(client.id) }
                    }
                }
            } label: {
                Label("Saved MCP access", systemImage: "key")
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Manage saved MCP access")
        }
    }
}

struct MCPAccessList: View {
    @ObservedObject var access: MCPAccess

    var body: some View {
        let connected = access.clients.filter(\.connected)
        if !connected.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("MCP Access").fontWeight(.medium).accessibilityAddTraits(.isHeader)
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(connected) { client in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(client.title).lineLimit(1).help(client.title)
                                    Text(client.detail).font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle).help(client.detail)
                                }
                                Spacer()
                                Button("Revoke") { access.revoke(client.id) }
                                    .accessibilityLabel("Revoke access for " + client.title)
                            }.frame(height: 38)
                        }
                    }.padding(.horizontal, 2)
                }.frame(height: CGFloat(min(3, connected.count) * 46))
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
            Divider()
        }
    }
}
