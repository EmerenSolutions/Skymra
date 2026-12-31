import CryptoKit
import Foundation

/// Consent from a prompt applies only to later builds, even if the
/// current installation fails. Settings can override it explicitly.
struct UpdatePolicy {
    let defaults: UserDefaults
    let domain: String
    private let threshold = "automaticInstallAfterBuild"
    private let seen = "updateChoiceShown"

    /// Ignore launch arguments, registered defaults and malformed values.
    /// Only an explicit preference in this app's persistent domain counts.
    private var afterBuild: Int? {
        guard let number = defaults.persistentDomain(forName: domain)?[threshold] as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID(), let build = Int(number.stringValue), build >= 0
        else { return nil }
        return build
    }

    var automatic: Bool {
        get { afterBuild != nil }
        nonmutating set {
            if newValue { defaults.set(0, forKey: threshold) } else { defaults.removeObject(forKey: threshold) }
        }
    }

    func installWithoutPrompt(build: Int, manual: Bool, checks: Bool) -> Bool {
        guard checks, !manual, let afterBuild else { return false }
        return build > afterBuild
    }

    func beginPrompt() -> Bool {
        guard !automatic, !defaults.bool(forKey: seen) else { return false }
        defaults.set(true, forKey: seen)
        return true
    }

    func confirm(build: Int, install: Bool, optedIn: Bool) {
        if install && optedIn { defaults.set(build, forKey: threshold) }
    }

    static func eligible(_ version: String, build: Int, current: Int, installed: String) -> Bool {
        build > current && version.wholeMatch(of: #/[1-9][0-9]*\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)/#) != nil
            && version.compare(installed, options: .numeric) == .orderedDescending
    }

    static func verified(_ bytes: Data, length: UInt64, key: String, signature: String) -> Bool {
        guard bytes.count == length, let raw = Data(base64Encoded: key),
            let verifier = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
            let signature = Data(base64Encoded: signature)
        else { return false }
        return verifier.isValidSignature(signature, for: bytes)
    }
}
