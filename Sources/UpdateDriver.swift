#if SKYMRA_UPDATES
    import Sparkle
    import SwiftUI

    /// Consume the resume action once even when an error and the end of
    /// the update cycle both report the same interruption.
    @MainActor
    struct UpdateHandoff {
        var resume: (() -> Void)?
        var authorized: Bool { resume != nil }

        mutating func interrupt() {
            let action = resume
            resume = nil
            action?()
        }

        /// Dismissing an installation in progress would install on quit.
        static func refusal(for stage: SPUUserUpdateStage) -> SPUUserUpdateChoice {
            stage == .notDownloaded ? .dismiss : .skip
        }
    }

    struct UpdateSettings: View {
        @ObservedObject var driver: UpdateDriver

        static func versionLabel(_ info: [String: Any]) -> String {
            guard let version = info["CFBundleShortVersionString"] as? String,
                let build = info["CFBundleVersion"] as? String
            else { return "Development build" }
            return "Version \(version) (\(build))"
        }

        var body: some View {
            SettingsSwitch(title: "Check for updates automatically", isOn: $driver.checks)
            SettingsSwitch(title: "Install updates automatically", isOn: $driver.automatic)
                .disabled(!driver.checks)
            VStack(alignment: .leading, spacing: 8) {
                Button("Check for Updates…") { driver.check() }
                    .disabled(driver.busy)
                Text(Self.versionLabel(Bundle.main.infoDictionary ?? [:]))
                    .font(.caption).foregroundStyle(.secondary)
                if let status = driver.status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
        }
    }

    /// Never let Sparkle schedule an install on quit. Hold the initial
    /// decision until both consent and display restoration are confirmed.
    @MainActor
    final class UpdateDriver: SPUStandardUserDriver, SPUUpdaterDelegate, ObservableObject {
        private let policy = UpdatePolicy(defaults: .standard, domain: Bundle.main.bundleIdentifier ?? "")
        private lazy var updater = SPUUpdater(
            hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        private var prepare: ((@escaping (Bool) -> Void) -> Void)?
        private var resume: (() -> Void)?
        private var download: Task<Void, Never>?
        private var handoff = UpdateHandoff()
        private var manual = false
        @Published private(set) var status: String?
        @Published var busy = false
        @Published var automatic = false {
            didSet { if automatic != policy.automatic { policy.automatic = automatic } }
        }
        @Published var checks = true {
            didSet {
                if checks != updater.automaticallyChecksForUpdates { updater.automaticallyChecksForUpdates = checks }
                if !checks && !manual { download?.cancel() }
            }
        }

        func start(prepare: @escaping (@escaping (Bool) -> Void) -> Void, resume: @escaping () -> Void) {
            self.prepare = prepare
            self.resume = resume
            _ = updater.clearFeedURLFromUserDefaults()
            if updater.sendsSystemProfile { updater.sendsSystemProfile = false }
            automatic = policy.automatic
            checks = updater.automaticallyChecksForUpdates
            do {
                try updater.start()
            } catch {
                busy = true
                status = "Updates unavailable."
            }
        }

        func check() {
            guard updater.canCheckForUpdates, !busy else { return }
            status = nil
            busy = true
            updater.checkForUpdates()
        }

        func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool {
            false
        }

        override func showUpdateFound(
            with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void
        ) {
            super.dismissUpdateInstallation()
            manual = state.userInitiated
            busy = true
            guard state.stage == .notDownloaded else {
                status = "Interrupted update canceled. Check again to retry."
                reply(UpdateHandoff.refusal(for: state.stage))
                return
            }
            let info = Bundle.main.infoDictionary ?? [:]
            let version = item.displayVersionString
            let path =
                "https://github.com/EmerenSolutions/Skymra/releases/download/v\(version)/Skymra-\(version)-arm64.zip"
            guard manual || checks, item.signingValidationStatus == .succeeded,
                !item.isInformationOnlyUpdate, !item.isDeltaUpdate, item.channel == nil,
                let url = item.fileURL, url.absoluteString == path,
                let build = Int(item.versionString), let local = info["CFBundleVersion"] as? String,
                let current = Int(local), let installed = info["CFBundleShortVersionString"] as? String,
                UpdatePolicy.eligible(version, build: build, current: current, installed: installed),
                let key = info["SUPublicEDKey"] as? String,
                let enclosure = item.propertiesDictionary["enclosure"] as? [String: String],
                let signature = enclosure["sparkle:edSignature"], let notes = item.itemDescription, !notes.isEmpty,
                item.contentLength > 0, item.contentLength <= 16 * 1024 * 1024
            else { deferUpdate(reply); return }
            status = "Verifying Skymra \(version)…"
            download = Task {
                let valid = await Self.verify(url, length: item.contentLength, key: key, signature: signature)
                guard valid, !Task.isCancelled, manual || checks else { deferUpdate(reply); return }
                decide(version, notes: notes, build: build, reply: reply)
            }
        }

        /// Sparkle owns the final download and independently verifies it
        /// before extraction. Never stage an unconfirmed update in its installer.
        private nonisolated static func verify(_ url: URL, length: UInt64, key: String, signature: String) async -> Bool
        {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = 120
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            guard let (file, response) = try? await session.download(from: url),
                (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
                let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == length,
                let bytes = try? Data(contentsOf: file, options: .mappedIfSafe)
            else { return false }
            return UpdatePolicy.verified(bytes, length: length, key: key, signature: signature)
        }

        private func decide(
            _ version: String, notes: String, build: Int, reply: @escaping (SPUUserUpdateChoice) -> Void
        ) {
            let silent = policy.installWithoutPrompt(build: build, manual: manual, checks: checks)
            if !silent {
                let alert = NSAlert()
                alert.messageText = "Skymra \(version) is ready"
                alert.informativeText = notes
                alert.addButton(withTitle: "Later").keyEquivalent = "\u{1b}"
                alert.addButton(withTitle: "Install and Restart").keyEquivalent = "\r"
                alert.showsSuppressionButton = policy.beginPrompt()
                alert.suppressionButton?.title = "Automatically install future updates"
                alert.suppressionButton?.state = .off
                NSApp.activate()
                let install = alert.runModal() == .alertSecondButtonReturn
                policy.confirm(
                    build: build, install: install,
                    optedIn: alert.showsSuppressionButton && alert.suppressionButton?.state == .on)
                automatic = policy.automatic
                guard install else { status = "Update deferred."; reply(.dismiss); return }
            }
            status = "Restoring display settings…"
            prepare? { [self] restored in
                guard restored, manual || checks, !silent || automatic, download?.isCancelled == false else {
                    if restored { resume?() }
                    deferUpdate(reply)
                    return
                }
                handoff.resume = resume
                status = "Installing Skymra \(version)…"
                reply(.install)
            }
        }

        private func deferUpdate(_ reply: (SPUUserUpdateChoice) -> Void) {
            status = "Update unavailable. Try again later."
            reply(.dismiss)
        }

        override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
            reply(handoff.authorized ? .install : .skip)
        }

        override func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
            guard handoff.authorized else {
                super.showUpdaterError(error, acknowledgement: acknowledgement)
                return
            }
            // Do not leave warmth suspended behind an unattended modal alert.
            status = "Installation interrupted. Try again later."
            handoff.interrupt()
            acknowledgement()
        }

        func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
            download?.cancel()
            download = nil
            if handoff.authorized {
                status = "Installation interrupted."
                handoff.interrupt()
            }
            busy = false
            manual = false
        }
    }
#endif
