import Foundation
import Combine

/// Approval belongs to a local helper process or a verified signed app.
/// A pending decision never retains an operation to execute later.
@MainActor
final class MCPAccess: ObservableObject {
    struct Client: Identifiable {
        let id: String
        let title: String
        let detail: String
        let connected: Bool
    }

    struct Request: Identifiable {
        let id = UUID()
        let peer: MenuPeer
        let identity: ClientIdentity?
    }

    enum Choice { case deny, once, always }
    private enum State { case waiting, denied, temporary, remembered }
    private struct Session {
        let request: Request
        let exit: DispatchSourceProcess
        var state: State
    }

    @Published private(set) var clients = [Client]()
    private(set) var pending: Request?
    var present: (Request?) -> Void = { _ in }
    private var sessions = [Data: Session]()
    private var saved = [ClientIdentity]()
    private var persist: ([ClientIdentity]) -> Void = { _ in }

    func configure(saved: [ClientIdentity], persist: @escaping ([ClientIdentity]) -> Void) {
        self.saved = saved
        self.persist = persist
        publish()
    }

    func load(_ defaults: UserDefaults) {
        let key = "approvedMCPApps"
        let saved = defaults.data(forKey: key).flatMap {
            try? PropertyListDecoder().decode([ClientIdentity].self, from: $0)
        }
        configure(saved: saved ?? []) { clients in
            defaults.set(try? PropertyListEncoder().encode(clients), forKey: key)
        }
    }

    /// Check every call, including those from already connected clients.
    /// A changed launcher loses any remembered access immediately.
    func refusal(for peer: MenuPeer, identity: ClientIdentity?) -> MCP.Refusal? {
        if let session = sessions[peer.token] {
            switch session.state {
            case .waiting: return .pending
            case .denied: return .denied
            case .temporary: return nil
            case .remembered:
                guard let key = identity?.key, session.request.identity?.key == key,
                    saved.contains(where: { $0.key == key })
                else { return .denied }
                return nil
            }
        }
        let known = identity.map { identity in saved.contains { $0.key == identity.key } } ?? false
        guard sessions.count < 32, known || pending == nil else { return .busy }
        let request = Request(peer: peer, identity: identity)
        let exit = DispatchSource.makeProcessSource(identifier: peer.pid, eventMask: .exit, queue: .main)
        exit.setEventHandler { [weak self] in self?.disconnect(peer.token) }
        sessions[peer.token] = Session(request: request, exit: exit, state: known ? .remembered : .waiting)
        exit.activate()
        if known {
            publish()
            return nil
        }
        pending = request
        present(request)
        return .pending
    }

    func decide(_ choice: Choice, request: Request, verified: ClientIdentity? = nil) {
        guard pending?.id == request.id else { return }
        let token = request.peer.token
        switch choice {
        case .deny: sessions[token]?.state = .denied
        case .once: sessions[token]?.state = .temporary
        case .always:
            if let identity = request.identity, verified == identity {
                saved.append(identity)
                persist(saved)
                sessions[token]?.state = .remembered
            } else {
                sessions[token]?.state = .denied
            }
        }
        pending = nil
        present(nil)
        publish()
    }

    func revoke(_ id: String) {
        if saved.contains(where: { $0.key == id }) {
            saved.removeAll { $0.key == id }
            persist(saved)
        }
        for (key, session) in sessions {
            if session.request.identity?.key == id || session.request.id.uuidString == id {
                sessions[key]?.state = .denied
            }
        }
        if let request = pending, request.identity?.key == id { decide(.deny, request: request) }
        publish()
    }

    func disconnect(_ token: Data) {
        sessions.removeValue(forKey: token)?.exit.cancel()
        if pending?.peer.token == token { pending = nil; present(nil) }
        publish()
    }

    /// A saved grant can outlive several simultaneous connections.
    /// Keep it available for revocation after the last helper exits.
    private func publish() {
        let active = Set(
            sessions.values.compactMap {
                $0.state == .remembered ? $0.request.identity?.key : nil
            })
        clients =
            saved.map {
                Client(
                    id: $0.key, title: $0.name, detail: $0.identifier + " · " + $0.team,
                    connected: active.contains($0.key))
            }
            + sessions.values.compactMap {
                guard $0.state == .temporary else { return nil }
                return Client(
                    id: $0.request.id.uuidString, title: $0.request.identity?.name ?? "Unverified launcher",
                    detail: "This connection · PID " + String($0.request.peer.pid), connected: true)
            }
    }
}
