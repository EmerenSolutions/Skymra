import AppKit

/// The menu never binds a socket. A client creates a private, one-request
/// rendezvous and sends only its random name through the notification center.
/// Neither settings nor results go through the notification center.
enum MenuBridge {
    /// Other installed copies and offline fixtures must never race to
    /// answer this request. Peer checks still authenticate the connection.
    static func notice(for pid: pid_t) -> Notification.Name {
        Notification.Name("io.emeren.skymra.menuRequest.v2.\(pid)")
    }

    /// Only the stdio child collects optional hardware and file diagnostics.
    /// Wait for a matching menu before doing any local reads.
    static func serve() {
        MCP.run { name, args in
            guard var reply = MenuBridge.call(name, args) else { return nil }
            if reply["refusal"] != nil { return reply }
            if name == MCP.status {
                StatusProbe.append(to: &reply)
            } else if name == MCP.diagnostics {
                reply["recoveryFilePresent"] = FileManager.default.fileExists(atPath: Engine.journal.path)
                reply["displayCheck"] = UpdateHealth().verification
                reply["conflict"] = Engine.disputed
            }
            return reply
        }
    }

    static func start(_ controller: SkymraController) {
        DistributedNotificationCenter.default().addObserver(
            controller, selector: #selector(SkymraController.request(_:)),
            name: notice(for: getpid()), object: nil, suspensionBehavior: .deliverImmediately)
    }

    private static func address(_ token: String) -> sockaddr_un? {
        var buffer = [CChar](repeating: 0, count: 1024)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { return nil }
        let path = Array((String(cString: buffer) + "skymra-" + token).utf8) + [UInt8(0)]
        var addr = sockaddr_un()
        guard path.count <= MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path) }
        return addr
    }

    private static func openSocket() -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        guard configure(fd) else { close(fd); return -1 }
        return fd
    }

    private static func configure(_ fd: Int32) -> Bool {
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { return false }
        var limit = timeval(tv_sec: 2, tv_usec: 0)
        var yes: Int32 = 1
        for opt in [SO_RCVTIMEO, SO_SNDTIMEO] {
            guard setsockopt(fd, SOL_SOCKET, opt, &limit, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
                return false
            }
        }
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    /// A notification alone is never authority to change settings. Verify
    /// the kernel-reported peer identity on both ends before exchanging data.
    private static func peer(_ fd: Int32, expected: pid_t? = nil) -> MenuPeer? {
        var uid: uid_t = 0, gid: gid_t = 0
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        var path = [CChar](repeating: 0, count: 4096)
        var own = [CChar](repeating: 0, count: 4096)
        guard
            getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
                && getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 && pid > 0
                && (expected == nil || pid == expected)
                && proc_pidpath(pid, &path, UInt32(path.count)) > 0
                && proc_pidpath(getpid(), &own, UInt32(own.count)) > 0 && path == own
        else { return nil }
        return MenuPeer.matchingBuild(fd, pid: pid)
    }

    private static func send(_ object: MCP.Object, _ fd: Int32) -> Bool {
        guard let data = MCP.encode(object), data.count <= 65536 else { return false }
        return data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, data.count) == data.count }
            && shutdown(fd, SHUT_WR) == 0
    }

    private static func receive(_ fd: Int32) -> MCP.Object? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count <= 65536 {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n == 0 { return try? JSONSerialization.jsonObject(with: data) as? MCP.Object }
            guard n > 0 else { return nil }
            data.append(buffer, count: n)
        }
        return nil
    }

    private static func call(_ name: String, _ args: MCP.Object) -> MCP.Object? {
        let token = String(UUID().uuidString.prefix(18))
        guard let bundle = Bundle.main.bundleIdentifier,
            let target = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first(where: {
                $0.processIdentifier != getpid() && $0.executableURL == Bundle.main.executableURL
                    && $0.activationPolicy == .accessory
            }), var addr = address(token)
        else { return nil }
        let fd = openSocket()
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let length = socklen_t(addr.sun_len)
        guard
            withUnsafePointer(
                to: &addr, { bind(fd, UnsafeRawPointer($0).assumingMemoryBound(to: sockaddr.self), length) }) == 0
        else { return nil }
        defer {
            _ = withUnsafeBytes(of: &addr.sun_path) { unlink($0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
        }
        guard listen(fd, 1) == 0 else { return nil }
        DistributedNotificationCenter.default().postNotificationName(
            notice(for: target.processIdentifier), object: token, userInfo: nil, deliverImmediately: true)
        var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&event, 1, 2500) == 1 else { return nil }
        let client = accept(fd, nil, nil)
        guard client >= 0 else { return nil }
        defer { close(client) }
        guard configure(client), peer(client, expected: target.processIdentifier) != nil,
            send(["name": name, "args": args], client)
        else {
            return nil
        }
        return receive(client)
    }

    /// Bound concurrent rendezvous before scheduling a worker. No queue
    /// survives a request and no timer is needed when MCP is idle.
    static let slots = DispatchSemaphore(value: 4)

    static func respond(_ token: String, controller: SkymraController) {
        guard token.utf8.count == 18, token.allSatisfy({ $0.isHexDigit || $0 == "-" }), var addr = address(token) else {
            return
        }
        let fd = openSocket()
        guard fd >= 0 else { return }
        let length = socklen_t(addr.sun_len)
        guard
            withUnsafePointer(
                to: &addr, { connect(fd, UnsafeRawPointer($0).assumingMemoryBound(to: sockaddr.self), length) }) == 0,
            let caller = peer(fd), let request = receive(fd), let name = request["name"] as? String,
            let args = request["args"] as? MCP.Object,
            (name == MCP.connect && args.isEmpty) || MCP.valid(name, args)
        else { close(fd); return }
        defer { close(fd) }
        // Leave socket I/O on this worker. A request stranded in the
        // menu queue past the client read timeout must not change settings.
        let deadline = DispatchTime.now() + 2
        let launcher = SkymraController.launcher(for: caller)
        let answer = DispatchQueue.main.sync { () -> MCP.Object? in
            guard DispatchTime.now() < deadline else { return nil }
            if let refusal = controller.access.refusal(for: caller, identity: launcher) { return refusal.reply }
            if name == MCP.connect { return [:] }
            return controller.menuTool(name, args)
        }
        guard let answer, send(answer, fd) else { return }
        if name == MCP.action, answer["requested"] as? String == MCP.Action.quit.rawValue {
            DispatchQueue.main.async { controller.quitFromMCP() }
        }
    }
}

extension SkymraController {
    @objc func request(_ notification: Notification) {
        guard let token = notification.object as? String, MenuBridge.slots.wait(timeout: .now()) == .success else {
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { MenuBridge.slots.signal() }
            if let self { MenuBridge.respond(token, controller: self) }
        }
    }
}
