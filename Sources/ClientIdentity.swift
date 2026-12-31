import Foundation
import Security
import LightweightCodeRequirements

/// Only a verified, directly launching app can hold a durable approval.
/// The MCP client's self-reported name is never an identity.
struct ClientIdentity: Codable, Equatable {
    let team: String
    let identifier: String
    let name: String
    var key: String { team + ":" + identifier }

    /// Standalone tools have no app bundle. Recognize only the exact
    /// signing pair of OpenAI's dedicated Codex executable. The process
    /// signature and distribution category are verified before use.
    static func standaloneName(team: String, id: String) -> String? {
        team == "2DC432GLL2" && id == "codex" ? "Codex CLI (OpenAI)" : nil
    }

    /// Only a top-level application's own executable can represent the app.
    /// Never infer identity from an enclosing bundle or a script's arguments.
    static func primaryApp(_ url: URL, id: String, plist: [String: Any]) -> Bool {
        let file = url.standardizedFileURL
        let bundle = file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return bundle.pathExtension == "app"
            && !bundle.deletingLastPathComponent().pathComponents.contains { $0.hasSuffix(".app") }
            && file.path.hasSuffix(".app/Contents/MacOS/" + file.lastPathComponent)
            && plist["CFBundleIdentifier"] as? String == id
            && plist["CFBundlePackageType"] as? String == "APPL"
            && plist["CFBundleExecutable"] as? String == file.lastPathComponent
            && plist["LSBackgroundOnly"] as? Bool != true
    }
}

/// Kernel credentials for one connection to the exact running Skymra build.
struct MenuPeer {
    let pid: pid_t
    let token: Data

    private static func signingInfo(_ code: SecCode) -> NSDictionary? {
        var info: CFDictionary?
        var disk: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &disk) == errSecSuccess, let disk,
            SecCodeCopySigningInformation(disk, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return info as NSDictionary?
    }

    private static let ownHash: Data? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCheckValidity(code, [], nil) == errSecSuccess
        else { return nil }
        return signingInfo(code)?[kSecCodeInfoUnique] as? Data
    }()

    private static func verifiedCode(_ token: Data) -> SecCode? {
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit as String: token] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
            let code, SecCodeCheckValidity(code, [], nil) == errSecSuccess
        else { return nil }
        return code
    }

    static func matchingBuild(_ fd: Int32, pid: pid_t) -> MenuPeer? {
        var audit = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: audit))
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &audit, &size) == 0,
            size == MemoryLayout.size(ofValue: audit)
        else { return nil }
        let token = withUnsafeBytes(of: audit) { Data($0) }
        guard let hash = ownHash, let code = verifiedCode(token),
            signingInfo(code)?[kSecCodeInfoUnique] as? Data == hash
        else { return nil }
        return MenuPeer(pid: pid, token: token)
    }

    private func parent() -> pid_t? {
        var info = proc_bsdinfo()
        let bytes = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, bytes) == bytes, info.pbi_ppid > 1 else { return nil }
        return pid_t(exactly: info.pbi_ppid)
    }

    private static func auditToken(_ pid: pid_t) -> Data? {
        var task = mach_port_name_t()
        guard task_name_for_pid(mach_task_self_, pid, &task) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, task) }
        var audit = audit_token_t()
        let words = MemoryLayout.size(ofValue: audit) / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(words)
        let result = withUnsafeMutablePointer(to: &audit) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: words) {
                task_info(task, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        guard result == KERN_SUCCESS, count == words else { return nil }
        return withUnsafeBytes(of: audit) { Data($0) }
    }

    /// A terminal, script engine or helper cannot inherit the identity of
    /// a more distant ancestor. Validate the actual app executable and signer.
    func directLauncher() -> ClientIdentity? {
        guard #available(macOS 15, *), let parent = parent(), let audit = Self.auditToken(parent),
            let code = Self.verifiedCode(audit), let info = Self.signingInfo(code),
            let team = info[kSecCodeInfoTeamIdentifier] as? String, !team.isEmpty,
            let id = info[kSecCodeInfoIdentifier] as? String, !id.isEmpty,
            let requirement = try? ProcessCodeRequirement.allOf(requirement: {
                TeamIdentifier(team)
                SigningIdentifier(id)
                ValidationCategory.in(.developerID, .appStore)
            })
        else { return nil }
        let check = SecCodeCheckValidityWithProcessRequirement(code: code, flags: [], requirement: requirement)
        guard check.signatureIsValid, check.requirementMatched, self.parent() == parent,
            Self.auditToken(parent) == audit, Self.verifiedCode(token) != nil
        else { return nil }
        if let name = ClientIdentity.standaloneName(team: team, id: id) {
            return ClientIdentity(team: team, identifier: id, name: name)
        }
        guard let plist = info[kSecCodeInfoPList] as? [String: Any],
            let url = info[kSecCodeInfoMainExecutable] as? URL,
            ClientIdentity.primaryApp(url, id: id, plist: plist)
        else { return nil }
        return ClientIdentity(team: team, identifier: id, name: url.lastPathComponent)
    }
}
