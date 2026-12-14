import Foundation
import Testing
@testable import MemoryCore

@Suite struct JobRunnerTests {
    /// Writes a script into a fresh temp folder; the caller removes `folder` when done.
    private func makeScript(_ body: String, folderName: String = "jobs", executable: Bool = true) throws -> (path: String, folder: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("JobRunnerTests-\(UUID().uuidString)")
        let folder = root.appendingPathComponent(folderName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("job.sh")
        try ("#!/bin/sh\n" + body + "\n").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: file.path)
        return (file.path, root)
    }

    private func run(_ body: String, folderName: String = "jobs", timeout: TimeInterval = 30) async throws
        -> (record: JobRunRecord, hasNotifyLine: Bool) {
        let (path, root) = try makeScript(body, folderName: folderName)
        defer { try? FileManager.default.removeItem(at: root) }
        return await JobRunner.run(scriptPath: path, timeout: timeout)
    }

    @Test func successWithNotifyLine() async throws {
        let r = try await run(#"echo hi; echo "notify: done ok"; exit 0"#)
        #expect(r.record.outcome == .success)
        #expect(r.record.message == "done ok")
        #expect(r.hasNotifyLine)
    }

    @Test func exitTwoNeedsYou() async throws {
        let r = try await run(#"echo "notify: captcha"; exit 2"#)
        #expect(r.record.outcome == .needsYou)
    }

    @Test func runsInScriptFolder() async throws {
        let (path, root) = try makeScript("pwd")
        defer { try? FileManager.default.removeItem(at: root) }
        let r = await JobRunner.run(scriptPath: path, timeout: 30)
        // realpath, not resolvingSymlinksInPath: the latter maps /private/var back to /var, but pwd prints the real path.
        let folder = String(cString: realpath(URL(fileURLWithPath: path).deletingLastPathComponent().path, nil))
        #expect(r.record.message == folder)
    }

    @Test func missingOrNotExecutableFails() async throws {
        let missing = await JobRunner.run(scriptPath: "/nonexistent/job.sh", timeout: 5)
        #expect(missing.record.outcome == .failed)
        #expect(missing.record.message.hasPrefix("Can't run"))
        #expect(missing.record.exitCode == nil)
        #expect(!missing.hasNotifyLine)

        let (path, root) = try makeScript("echo hi", executable: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let r = await JobRunner.run(scriptPath: path, timeout: 5)
        #expect(r.record.outcome == .failed)
        #expect(r.record.message.contains("not executable"))
        #expect(r.record.exitCode == nil)
        #expect(!r.hasNotifyLine)
    }

    @Test func timeoutKillsHangingScript() async throws {
        // The script writes `ready` once its trap is set, so the kill provably lands while it hangs.
        let (path, root) = try makeScript("trap '' TERM; echo > ready; sleep 30")
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date()
        let r = await JobRunner.run(scriptPath: path, timeout: 3)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("jobs/ready").path))
        #expect(r.record.outcome == .failed)
        #expect(r.record.message == "Timed out after 0 min")
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func scriptDoesNotInheritOpenFileDescriptors() async throws {
        let leak = Pipe()
        let leaked = [leak.fileHandleForReading.fileDescriptor, leak.fileHandleForWriting.fileDescriptor]
        let r = try await run(#"for f in /dev/fd/*; do echo "fd ${f##*/}"; done"#)
        let seen = r.record.tail.split(separator: "\n").compactMap { Int32($0.dropFirst(3)) }
        #expect(seen.contains(1))
        for fd in leaked where fd >= 4 { #expect(!seen.contains(fd)) }
        // 0, 1, 2, the directory fd the glob uses (3) and the shell's own script fd (255).
        #expect(seen.allSatisfy { $0 < 4 || $0 == 255 })
    }

    @Test func largeOutputIsCappedAndDoesNotDeadlock() async throws {
        let start = Date()
        let r = try await run(#"yes | head -c 2000000; echo; echo "notify: end""#)
        #expect(r.record.outcome == .success)
        #expect(r.record.message == "end")
        #expect(!r.record.tail.isEmpty)
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func pathIncludesHomebrew() async throws {
        let r = try await run(#"echo "$PATH""#)
        #expect(r.record.message.contains("/opt/homebrew/bin"))
    }

    @Test func pathWithSpacesRuns() async throws {
        let r = try await run("echo ok", folderName: "my jobs")
        #expect(r.record.outcome == .success)
    }

    private func isGone(_ pid: pid_t) async -> Bool {
        for _ in 0..<20 {
            if kill(pid, 0) != 0 { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func childPID(in root: URL) throws -> pid_t {
        let text = try String(contentsOf: root.appendingPathComponent("jobs/child.pid"), encoding: .utf8)
        return try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    @Test func outputIsCappedAtSixtyFourKilobytes() async throws {
        let r = try await run(#"head -c 200000 /dev/zero | tr '\0' x; echo; echo "notify: end""#)
        #expect(r.record.message == "end")
        #expect(r.record.tail.utf8.count <= 64 * 1024)
        #expect(r.record.tail.utf8.count > 30_000) // the cap kept a large tail, not nothing
        #expect(r.record.tail.hasSuffix("\nnotify: end"))
    }

    @Test func lastLinesBeforeExitAreKept() async throws {
        let r = try await run(#"for i in $(seq 1 2000); do echo line$i; done; echo "notify: last""#)
        #expect(r.record.message == "last")
        #expect(r.record.tail.hasSuffix("notify: last"))
        #expect(r.record.tail.contains("line2000"))
    }

    @Test func timeoutKillsGrandchildren() async throws {
        let (path, root) = try makeScript("trap '' TERM; sleep 30 & echo $! > child.pid; echo > ready; wait")
        defer { try? FileManager.default.removeItem(at: root) }
        let r = await JobRunner.run(scriptPath: path, timeout: 3)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("jobs/ready").path))
        #expect(r.record.outcome == .failed)
        #expect(await isGone(try childPID(in: root)))
    }

    @Test func cancellationStopsTheScript() async throws {
        let (path, root) = try makeScript("sleep 30 & echo $! > child.pid; wait")
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task { await JobRunner.run(scriptPath: path, timeout: 30) }
        // Cancel only once the script is really running (it writes child.pid first).
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: root.appendingPathComponent("jobs/child.pid").path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(200))
        let start = Date()
        task.cancel()
        let r = await task.value
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(r.record.outcome == .failed)
        #expect(await isGone(try childPID(in: root)))
    }

    @Test func scriptKilledBySignalFails() async throws {
        let r = try await run("kill -9 $$")
        #expect(r.record.outcome == .failed)
        #expect(r.record.exitCode == nil)
        #expect(r.record.message == "Stopped by signal 9")
    }
}
