import Foundation

public enum JobRunner {
    static let outputCap = 64 * 1024

    /// Runs the script once and reports how it went. Never throws: a script that cannot start
    /// comes back as a `.failed` record. The script runs in its own process group, so a timeout
    /// or a cancelled caller stops everything it started, not just the script itself.
    public static func run(scriptPath: String, timeout: TimeInterval) async -> (record: JobRunRecord, hasNotifyLine: Bool) {
        let started = Date()
        let url = URL(fileURLWithPath: scriptPath)
        let name = url.lastPathComponent

        func cannotRun(_ reason: String) -> (record: JobRunRecord, hasNotifyLine: Bool) {
            (JobRunRecord(started: started, finished: Date(), outcome: .failed, exitCode: nil,
                          message: "Can't run \(name): \(reason)", tail: ""), false)
        }

        guard FileManager.default.fileExists(atPath: scriptPath) else { return cannotRun("not found") }
        guard FileManager.default.isExecutableFile(atPath: scriptPath) else { return cannotRun("not executable") }

        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return cannotRun(String(cString: strerror(errno))) }
        let (readFD, writeFD) = (fds[0], fds[1])
        _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeFD, F_SETFD, FD_CLOEXEC) // the child gets its copy through dup2, which clears this

        let spawned = spawn(path: scriptPath, directory: url.deletingLastPathComponent().path, outputFD: writeFD)
        close(writeFD)
        guard case .success(let pid) = spawned else {
            close(readFD)
            if case .failure(let reason) = spawned { return cannotRun(reason) }
            return cannotRun("could not start")
        }

        let state = RunState(group: pid)
        let readerDone = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            state.readAll(from: readFD)
            close(readFD)
            readerDone.signal()
        }

        let deadline = DispatchWorkItem { state.requestStop(timedOut: true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)

        let status: Int32 = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    var status: Int32 = 0
                    while waitpid(pid, &status, 0) < 0, errno == EINTR {}
                    continuation.resume(returning: status)
                }
            }
        } onCancel: {
            state.requestStop(timedOut: false)
        }
        deadline.cancel()

        // The script is gone. If we stopped it, make sure nothing it started survives, then let the
        // reader finish; a process that escaped the group cannot hold us up past the short deadline.
        if state.stopRequested { killpg(pid, SIGKILL) }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                if readerDone.wait(timeout: .now() + 2) == .timedOut {
                    state.stopReading()
                    _ = readerDone.wait(timeout: .now() + 1)
                }
                continuation.resume()
            }
        }
        state.finish()

        let output = String(decoding: state.output, as: UTF8.self)
        let timedOut = state.timedOut
        let signal = status & 0x7f
        let wasSignalled = signal != 0 && signal != 0x7f
        let code: Int32? = wasSignalled ? nil : (status >> 8) & 0xff
        let outcome = code.map { JobOutcome(exitCode: $0, timedOut: timedOut) } ?? .failed
        let message = wasSignalled && !timedOut
            ? "Stopped by signal \(signal)"
            : JobReport.message(output: output, outcome: outcome, exitCode: code,
                                timedOutAfter: timedOut ? Int(timeout / 60) : nil)
        let record = JobRunRecord(started: started, finished: Date(), outcome: outcome, exitCode: code,
                                  message: message, tail: JobReport.tail(output))
        return (record, JobReport.notifyLine(in: output) != nil)
    }

    private enum SpawnResult {
        case success(pid_t)
        case failure(String)
    }

    /// posix_spawn into a new process group, stdin from /dev/null, stdout and stderr into `outputFD`.
    private static func spawn(path: String, directory: String, outputFD: Int32) -> SpawnResult {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outputFD, 1)
        posix_spawn_file_actions_adddup2(&actions, outputFD, 2)
        posix_spawn_file_actions_addchdir_np(&actions, directory)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var allSignals = sigset_t(), noSignals = sigset_t()
        sigfillset(&allSignals)
        sigemptyset(&noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals) // an app that ignores SIGPIPE must not pass that on
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        let argv = [strdup(path), nil]
        defer { (envp + argv).forEach { free($0) } }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
        return result == 0 ? .success(pid) : .failure(String(cString: strerror(result)))
    }

    /// Shared between the reader thread, the timer, the cancellation handler and the waiting task.
    private final class RunState: @unchecked Sendable {
        private let lock = NSLock()
        private let group: pid_t
        private var buffer = Data()
        private var didTimeOut = false
        private var stopped = false
        private var readingStopped = false
        private var finished = false

        init(group: pid_t) { self.group = group }

        /// SIGTERM to the whole group, SIGKILL after 2 s (like ProcessKiller), unless the run already ended.
        func requestStop(timedOut: Bool) {
            lock.lock()
            if timedOut { didTimeOut = true }
            let first = !stopped
            stopped = true
            lock.unlock()
            guard first else { return }
            killpg(group, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                lock.lock(); let done = finished; lock.unlock()
                if !done { killpg(group, SIGKILL) }
            }
        }

        /// Reads until EOF, keeping only the last `outputCap` bytes.
        func readAll(from fd: Int32) {
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            while !isReadingStopped {
                var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&poller, 1, 100)
                if ready == 0 { continue }
                if ready < 0 { if errno == EINTR { continue } else { return } }
                let count = read(fd, &chunk, chunk.count)
                if count == 0 { return }
                if count < 0 { if errno == EINTR || errno == EAGAIN { continue } else { return } }
                lock.lock()
                buffer.append(chunk, count: count)
                if buffer.count > JobRunner.outputCap { buffer = Data(buffer.suffix(JobRunner.outputCap)) }
                lock.unlock()
            }
        }

        func stopReading() { lock.lock(); readingStopped = true; lock.unlock() }
        func finish() { lock.lock(); finished = true; lock.unlock() }
        private var isReadingStopped: Bool { lock.lock(); defer { lock.unlock() }; return readingStopped }
        var stopRequested: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
        var output: Data { lock.lock(); defer { lock.unlock() }; return buffer }
        var timedOut: Bool { lock.lock(); defer { lock.unlock() }; return didTimeOut }
    }
}
