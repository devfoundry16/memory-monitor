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

        let (path, root) = try makeScript("echo hi", executable: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let r = await JobRunner.run(scriptPath: path, timeout: 5)
        #expect(r.record.outcome == .failed)
        #expect(r.record.message.contains("not executable"))
    }

    @Test func timeoutKillsHangingScript() async throws {
        let start = Date()
        let r = try await run("trap '' TERM; sleep 30", timeout: 1)
        #expect(r.record.outcome == .failed)
        #expect(r.record.message == "Timed out after 0 min")
        #expect(Date().timeIntervalSince(start) < 6)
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
}
