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
    private(set) var confirmedTarget: Double?
    private var child: Process?
    private var recovery: Process?
    private var input: FileHandle?
    private var ready = false
    private var startupFailed = false
    private var stopped = false
    private var updateReply: ((Bool) -> Void)?
    private var paused = false
    private var cleanupRequested = false
    private var verifyOnWake = false
    private enum Request { case startup, restore, sleep, target(Double) }
    private var pending: Request?
    private var sequence: UInt64 = 0
    private var queued: (value: Double, revalidate: Bool, wake: Bool)?
    private let deadline = DispatchSource.makeTimerSource(queue: .main)
    private var expires = DispatchTime.distantFuture
    private let timeout: TimeInterval

    init(timeout: TimeInterval = 5) {
        self.timeout = timeout
        deadline.setEventHandler { [weak self] in self?.checkDeadline() }
        deadline.activate()
    }

    func start() {
        guard child == nil, !stopped, !paused else { return }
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
        awaitConfirmation(.startup)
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
                let draining = self.input == nil
                self.child = nil
                self.input = nil
                self.ready = false
                if self.updateReply != nil && draining && self.restoration == .confirmed
                    && worker.terminationReason == .exit && worker.terminationStatus == 0
                    && DispatchTime.now() < self.expires
                {
                    self.cancelDeadline()
                    self.paused = true
                    self.finishPause(true)
                    return
                }
                // Retry during a failed startup or while draining a timed-out
                // worker must wait for that process to release Control.lock.
                if (self.startupFailed || draining) && self.checkPendingRetry() {
                    self.start()
                } else {
                    self.fail(self.issue.isEmpty ? "Display controller stopped. Check your settings." : self.issue)
                    // Exit 1 is the engine's deliberate refusal after checking
                    // recovery. A weaker crash classifier must not override it.
                    let cleanEOF = draining && worker.terminationReason == .exit && worker.terminationStatus == 0
                    if wasReady && !cleanEOF
                        && (worker.terminationReason == .uncaughtSignal || worker.terminationStatus != 1)
                    {
                        self.recoverAfterExit()
                    }
                }
                self.finishPause(false)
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
                if self.checkPendingRetry() {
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

    /// Keep one target in the pipe and only the latest replacement in memory.
    /// Off takes priority and invalidates both. After restoration the caller
    /// recomputes the current schedule instead of replaying an old request.
    func send(_ value: Double?, revalidate: Bool = false, wake: Bool = false, sleeping: Bool = false) {
        guard ready, issue.isEmpty, !stopped, updateReply == nil else { return }
        if verifyOnWake {
            if !sleeping && pending == nil { requestRestore() }
            return
        }
        if case .target(let current) = pending {
            guard let value else { requestRestore(sleeping: sleeping); return }
            let immediate = wake || queued?.wake == true
            let sync = revalidate || queued?.revalidate == true
            queued = immediate || sync || current != value ? (value, sync, immediate) : nil
            return
        }
        guard pending == nil else { return }
        guard let value else {
            if confirmedTarget != nil { requestRestore(sleeping: sleeping) }
            return
        }
        guard wake || revalidate || value != confirmedTarget else { return }
        let target = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
        awaitConfirmation(.target(value))
        let prefix = wake ? "wake " : (revalidate ? "sync " : "")
        _ = write("set \(sequence) " + prefix + target)
    }

    /// Only a user action can release an error latch. A timed-out helper
    /// cannot be reused, even if a delayed success arrives during Retry.
    func retry() {
        guard !issue.isEmpty, !stopped, updateReply == nil else { return }
        issue = ""
        warning = ""
        cleanupRequested = false
        guard recovery == nil else { awaitConfirmation(.startup); return }
        guard child != nil else { start(); return }
        guard ready, input != nil else { awaitConfirmation(.startup); return }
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

    private func requestRestore(sleeping: Bool = false) {
        warning = ""
        confirmedTarget = nil
        queued = nil
        awaitConfirmation(sleeping ? .sleep : .restore)
        _ = write((sleeping ? "sleep " : "off ") + String(sequence))
    }

    /// One disarmed timer between requests. DispatchTime uses uptime, so
    /// a sleeping Mac does not use up a suspended helper's response budget.
    private func awaitConfirmation(_ request: Request) {
        sequence &+= 1
        pending = request
        expires = .now() + timeout
        deadline.schedule(deadline: expires)
        if case .target = request { return }
        restoration = .restoring
    }

    private func checkDeadline() {
        guard let pending else { return }
        // A previously scheduled event may already be on the main queue.
        guard DispatchTime.now() >= expires else {
            deadline.schedule(deadline: expires)
            return
        }
        // Stop sending immediately. EOF lets the worker restore if a delayed
        // system call returns. Never kill it midway through a display write.
        try? input?.close()
        input = nil
        let operation: String
        switch pending {
        case .target: operation = "adjustment"
        case .startup: operation = "controller startup"
        case .restore, .sleep: operation = "restoration"
        }
        fail("Display \(operation) timed out. Check Displays and retry.")
        onChange()
    }

    /// The main queue may receive process exit before an already due timer.
    private func checkPendingRetry() -> Bool {
        guard case .startup = pending else { return false }
        if DispatchTime.now() >= expires { checkDeadline(); return false }
        return true
    }

    private func cancelDeadline() {
        expires = .distantFuture
        deadline.schedule(deadline: expires)
        pending = nil
        queued = nil
    }

    private func fail(_ message: String) {
        cancelDeadline()
        confirmedTarget = nil
        warning = ""
        issue = message
        restoration = .failed
        finishPause(false)
    }

    private func handle(_ line: String) {
        guard input != nil else { return }
        if DispatchTime.now() >= expires { checkDeadline(); return }
        if line == "READY" && !ready {
            guard case .startup = pending else { return }
            ready = true
            cancelDeadline()
            verifyOnWake = false
            restoration = .idle
        } else if line.hasPrefix("DEFERRED ") {
            guard case .sleep = pending, line == "DEFERRED \(sequence)" else { return }
            // No deadline while the panel is dark. The next awake update
            // verifies Off before recomputing the current solar target.
            cancelDeadline()
            verifyOnWake = true
        } else if line.hasPrefix("RESTORED ") {
            switch pending {
            case .restore, .sleep: break
            default: return
            }
            guard line == "RESTORED \(sequence)" else { return }
            cancelDeadline()
            verifyOnWake = false
            restoration = .confirmed
            if updateReply != nil {
                // Keep the restore deadline armed through process exit. No
                // wake or solar callback may reapply warmth in this interval.
                awaitConfirmation(.restore)
                restoration = .confirmed
                try? input?.close()
                input = nil
            }
        } else if line.hasPrefix("APPLIED ") {
            guard case .target(let value) = pending else { return }
            let parts = line.split(separator: " ", maxSplits: 2)
            guard parts.count >= 2, UInt64(parts[1]) == sequence else { return }
            let next = queued
            cancelDeadline()
            confirmedTarget = value
            restoration = .active
            warning = parts.count == 3 ? String(parts[2]) : ""
            if let next { send(next.value, revalidate: next.revalidate, wake: next.wake) }
            // Recomputing a moving solar target for every reply would
            // generate another command immediately. Only refresh the reading.
            if issue.isEmpty { onFeedback() } else { onChange() }
            return
        } else if line.hasPrefix("ERROR ") {
            startupFailed = !ready
            fail(String(line.dropFirst(6)))
            // Restore once after a failed command. Never loop on a failed cleanup.
            if ready && !cleanupRequested {
                cleanupRequested = true
                requestRestore()
            }
        } else if !issue.isEmpty || confirmedTarget == nil {
            return
        } else {
            // Asynchronous white-point warnings never acknowledge a command.
            guard line.hasPrefix("WARN ") else { return }
            let message = String(line.dropFirst(5))
            guard message != warning else { return }
            warning = message
            onFeedback()
            return
        }
        onChange()
    }

    /// Require a fresh matching acknowledgement and a clean exit after EOF.
    /// An ordinary quit cancels the request without authorizing installation.
    func pauseForUpdate(_ reply: @escaping (Bool) -> Void) {
        guard ready, !stopped, issue.isEmpty, !verifyOnWake, input != nil,
            pending == nil, recovery == nil, updateReply == nil
        else { reply(false); return }
        updateReply = reply
        requestRestore()
        onChange()
    }

    private func finishPause(_ success: Bool) {
        let reply = updateReply
        updateReply = nil
        reply?(success)
    }

    func resumeAfterUpdate() {
        guard paused, !stopped else { return }
        paused = false
        start()
    }

    func stop() {
        stopped = true
        finishPause(false)
        cancelDeadline()
        try? input?.close()
        // The helper restores independently on EOF even if macOS is slow.
        let end = ProcessInfo.processInfo.systemUptime + 3
        while child?.isRunning == true && ProcessInfo.processInfo.systemUptime < end { usleep(25000) }
    }
}
