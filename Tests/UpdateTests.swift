import CryptoKit
import Foundation

@main
struct UpdateTests {
    static func main() {
        let name = "test.skymra." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let policy = UpdatePolicy(defaults: defaults, domain: name)
        defaults.register(defaults: ["automaticInstallAfterBuild": 0])
        precondition(!policy.automatic)
        for invalid in [true, -1, "0"] as [Any] {
            defaults.set(invalid, forKey: "automaticInstallAfterBuild")
            precondition(!policy.automatic)
        }
        precondition(!policy.automatic && policy.beginPrompt())
        policy.confirm(build: 47, install: false, optedIn: true)
        precondition(!policy.automatic && !policy.beginPrompt())
        defaults.removePersistentDomain(forName: name)
        precondition(policy.beginPrompt())
        policy.confirm(build: 47, install: true, optedIn: true)
        let next = UpdatePolicy(defaults: UserDefaults(suiteName: name)!, domain: name)
        precondition(next.automatic && !next.beginPrompt())
        precondition(!next.installWithoutPrompt(build: 47, manual: false, checks: true))
        precondition(!next.installWithoutPrompt(build: 48, manual: true, checks: true))
        precondition(!next.installWithoutPrompt(build: 48, manual: false, checks: false))
        precondition(next.installWithoutPrompt(build: 48, manual: false, checks: true))
        next.automatic = false
        precondition(!next.automatic && !next.beginPrompt())
        next.automatic = true
        precondition(next.installWithoutPrompt(build: 47, manual: false, checks: true))
        for version in ["1.2.0", "1.1.9", "1.3.0-beta", "0.9.0", "2.0", "2.01.0"] {
            precondition(!UpdatePolicy.eligible(version, build: 48, current: 47, installed: "1.2.0"))
        }
        precondition(!UpdatePolicy.eligible("1.3.0", build: 47, current: 47, installed: "1.2.0"))
        precondition(UpdatePolicy.eligible("1.10.0", build: 48, current: 47, installed: "1.2.0"))
        let signer = Curve25519.Signing.PrivateKey()
        let key = signer.publicKey.rawRepresentation.base64EncodedString()
        let bytes = Data("ZIP".utf8)
        let signature = try! signer.signature(for: bytes).base64EncodedString()
        precondition(UpdatePolicy.verified(bytes, length: 3, key: key, signature: signature))
        precondition(!UpdatePolicy.verified(bytes, length: 4, key: key, signature: signature))
        precondition(!UpdatePolicy.verified(Data("BAD".utf8), length: 3, key: key, signature: signature))
        print("Update consent, version and archive checks passed")
    }
}
