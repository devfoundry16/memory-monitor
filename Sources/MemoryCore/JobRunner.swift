import Foundation

public enum JobRunner {
    static let outputCap = 64 * 1024

    /// Runs the script once and reports how it went. Never throws: a script that cannot start
    /// comes back as a `.failed` record.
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

        let process = Process()
        process.executableURL = url
        process.currentDirectoryURL = url.deletingLastPathComponent()
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let reader = pipe.fileHandleForReading
        let state = RunState()
        reader.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } // EOF
            else { state.append(data) }
        }

        // Set before run() so an instant exit cannot be missed.
        let exited = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in exited.continuation.finish() }
        do {
            try process.run()
        } catch {
            reader.readabilityHandler = nil
            return cannotRun(error.localizedDescription)
        }

        let watchdog = Task {
            try await Task.sleep(for: .seconds(timeout))
            state.markTimedOut()
            process.terminate()
            try await Task.sleep(for: .seconds(2))
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        for await _ in exited.stream {}
        watchdog.cancel()

        reader.readabilityHandler = nil
        // A grandchild that outlived the script can hold the pipe open, so drain without waiting for EOF.
        state.append(drainWithoutBlocking(reader.fileDescriptor))

        let output = String(decoding: state.output, as: UTF8.self)
        let timedOut = state.timedOut
        let code = process.terminationStatus
        let outcome = JobOutcome(exitCode: code, timedOut: timedOut)
        let message = JobReport.message(output: output, outcome: outcome, exitCode: code,
                                        timedOutAfter: timedOut ? Int(timeout / 60) : nil)
        let record = JobRunRecord(started: started, finished: Date(), outcome: outcome, exitCode: code,
                                  message: message, tail: JobReport.tail(output))
        return (record, JobReport.notifyLine(in: output) != nil)
    }

    private static func drainWithoutBlocking(_ fd: Int32) -> Data {
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var result = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            result.append(chunk, count: n)
        }
        return result
    }

    /// Shared between the pipe's reader thread and the waiting task.
    private final class RunState: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var didTimeOut = false

        func append(_ data: Data) {
            lock.lock(); defer { lock.unlock() }
            buffer.append(data)
            if buffer.count > JobRunner.outputCap { buffer = Data(buffer.suffix(JobRunner.outputCap)) }
        }
        func markTimedOut() { lock.lock(); didTimeOut = true; lock.unlock() }
        var output: Data { lock.lock(); defer { lock.unlock() }; return buffer }
        var timedOut: Bool { lock.lock(); defer { lock.unlock() }; return didTimeOut }
    }
}
