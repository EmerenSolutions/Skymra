import Foundation

/// Owns the pipe and the worker's lifetime. Only a verified restore for the
/// current request, or a fresh worker's completed startup recovery, means Off.
@MainActor
final class DisplayEngineClient {
    var onChange: () -> Void = {}
    var onFeedback: () -> Void = {}
    private(set) var restoration: RestorationState = .restoring
    private(set) var issue = ""
    private(set) var warning = ""
    private(set) var lastSent: Double?
    private var child: Process?
    private var recovery: Process?
    private var input: FileHandle?
    private var ready = false
    private var startupFailed = false
    private var stopped = false
    private var cleanupRequested = false
    private var sequence: UInt64 = 0
    private var pending: UInt64?
    private var deadline: DispatchWorkItem?
    private let timeout: TimeInterval

    init(timeout: TimeInterval = 5) { self.timeout = timeout }

    func start() {
        guard child == nil, !stopped else { return }
        let worker = Process(), commands = Pipe(), events = Pipe()
        worker.executableURL = Bundle.main.executableURL
        worker.arguments = ["--engine"]
        worker.standardInput = commands
        worker.standardOutput = events
        do {
            try worker.run()
        } catch {
            fail("Unable to start the display controller.")
            return
        }
        startupFailed = false
        child = worker
        input = commands.fileHandleForWriting
        ready = false
        awaitConfirmation()
        let reader = events.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var partial = ""
            while true {
                let bytes = autoreleasepool { reader.availableData }
                if bytes.isEmpty { break }
                partial += String(decoding: bytes, as: UTF8.self)
                while let i = partial.firstIndex(of: "\n") {
                    let line = String(partial[..<i])
                    partial.removeSubrange(...i)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.child === worker, !self.stopped else { return }
                        self.handle(line)
                    }
                }
            }
            // Serialize exit behind all replies, including a final startup error.
            worker.waitUntilExit()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.child === worker, !self.stopped else { return }
                let wasReady = self.ready
                self.child = nil
                self.input = nil
                self.ready = false
                // Retry can arrive after a startup ERROR but before the
                // process has released Control.lock. Honor it once on exit.
                if self.startupFailed && self.pending != nil {
                    self.start()
                } else {
                    self.fail(self.issue.isEmpty ? "Display controller stopped. Check your settings." : self.issue)
                    // Exit 1 is the engine's deliberate refusal after checking
                    // recovery. A weaker crash classifier must not override it.
                    if wasReady && (worker.terminationReason == .uncaughtSignal || worker.terminationStatus != 1) {
                        self.recoverAfterExit()
                    }
                }
                self.onChange()
            }
        }
    }

    /// A failed startup has already checked recovery. After a later crash,
    /// serialize automatic recovery with Retry so they never race for Control.lock.
    private func recoverAfterExit() {
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--recover-if-owned"]
        process.standardOutput = FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, self.recovery === finished, !self.stopped else { return }
                self.recovery = nil
                // A manual retry queued during recovery has its own deadline.
                if self.pending != nil {
                    self.start()
                } else if finished.terminationReason != .exit || finished.terminationStatus != 0 {
                    self.fail("Automatic display recovery failed. Check Displays and retry.")
                }
                self.onChange()
            }
        }
        recovery = process
        do {
            try process.run()
        } catch {
            recovery = nil
            fail("Automatic display recovery could not start. Check Displays and retry.")
        }
    }

    /// The caller recomputes the latest solar target on acknowledgement.
    /// Never queue new warmth behind an unconfirmed restore.
    func send(_ value: Double?, revalidate: Bool = false) {
        guard ready, pending == nil, issue.isEmpty, !stopped else { return }
        guard let value else {
            if lastSent != nil { requestRestore() }
            return
        }
        guard revalidate || value != lastSent else { return }
        let target = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
        if write((revalidate ? "sync " : "") + target) {
            lastSent = value
            restoration = .active
        }
    }

    /// Only a user action can release an error latch. A lost acknowledgement
    /// requires another identified restore even if the switch is already off.
    func retry() {
        guard !issue.isEmpty, !stopped else { return }
        issue = ""
        warning = ""
        cleanupRequested = false
        guard recovery == nil else { awaitConfirmation(); return }
        guard child != nil else { start(); return }
        guard ready else { awaitConfirmation(); return }
        guard write("retry") else { return }
        if restoration == .failed { requestRestore() }
    }

    private func write(_ command: String) -> Bool {
        do {
            guard let input else { throw CocoaError(.fileWriteUnknown) }
            try input.write(contentsOf: Data((command + "\n").utf8))
            return true
        } catch {
            fail(issue.isEmpty ? "The display controller is unavailable. Check Displays and retry." : issue)
            return false
        }
    }

    private func requestRestore() {
        warning = ""
        lastSent = nil
        awaitConfirmation()
        if let pending { _ = write("off \(pending)") }
    }

    private func awaitConfirmation() {
        deadline?.cancel()
        sequence &+= 1
        let request = sequence
        pending = request
        restoration = .restoring
        // DispatchTime uses uptime. A Mac going to sleep while restoring
        // does not consume its response budget while the worker is suspended.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pending == request else { return }
            self.fail("Display restoration timed out. Check Displays and retry.")
            self.onChange()
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    private func cancelDeadline() {
        deadline?.cancel()
        deadline = nil
        pending = nil
    }

    private func fail(_ message: String) {
        cancelDeadline()
        lastSent = nil
        warning = ""
        issue = message
        restoration = .failed
    }

    private func handle(_ line: String) {
        if line == "READY" && !ready {
            ready = true
            guard pending != nil else { return }
            cancelDeadline()
            restoration = .idle
        } else if line.hasPrefix("RESTORED ") {
            guard ready, let pending, line == "RESTORED \(pending)" else { return }
            cancelDeadline()
            restoration = .confirmed
        } else if line.hasPrefix("ERROR ") {
            startupFailed = !ready
            fail(String(line.dropFirst(6)))
            // Restore once after a failed command. Never loop on a failed cleanup.
            if ready && !cleanupRequested {
                cleanupRequested = true
                requestRestore()
            }
        } else if !issue.isEmpty || lastSent == nil {
            return
        } else {
            // A warning is presentation only. Recomputing a moving solar
            // target for every reply would generate another command immediately.
            guard line.hasPrefix("WARN ") || line == "OK" else { return }
            let message = line == "OK" ? "" : String(line.dropFirst(5))
            guard message != warning else { return }
            warning = message
            onFeedback()
            return
        }
        onChange()
    }

    func stop() {
        stopped = true
        cancelDeadline()
        try? input?.close()
        // The helper restores independently on EOF even if macOS is slow.
        let end = ProcessInfo.processInfo.systemUptime + 3
        while child?.isRunning == true && ProcessInfo.processInfo.systemUptime < end { usleep(25000) }
    }
}
