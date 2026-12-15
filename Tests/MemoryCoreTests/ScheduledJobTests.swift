import Foundation
import Testing
@testable import MemoryCore

@Suite struct ScheduledJobTests {
    @Test func exitCodesMapToOutcomes() {
        #expect(JobOutcome(exitCode: 0, timedOut: false) == .success)
        #expect(JobOutcome(exitCode: 2, timedOut: false) == .needsYou)
        #expect(JobOutcome(exitCode: 1, timedOut: false) == .failed)
        #expect(JobOutcome(exitCode: 0, timedOut: true) == .failed)
    }

    @Test func notifyLineWinsOverLastLine() {
        let out = "a\nnotify: Posted to NextJob\nnothing else\n"
        #expect(JobReport.notifyLine(in: out) == "Posted to NextJob")
        #expect(JobReport.message(output: out, outcome: .success, exitCode: 0, timedOutAfter: nil) == "Posted to NextJob")
    }

    @Test func statusPageFromLastStatusLine() {
        #expect(JobReport.statusPage(in: "status: /tmp/a.html\nx\nstatus: /tmp/b.html\n") == URL(fileURLWithPath: "/tmp/b.html"))
        #expect(JobReport.statusPage(in: "status: ~/s.html")?.path == NSHomeDirectory() + "/s.html")
        #expect(JobReport.statusPage(in: "status: https://example.com/s") == URL(string: "https://example.com/s"))
        #expect(JobReport.statusPage(in: "status: javascript:alert(1)") == nil)
        #expect(JobReport.statusPage(in: "status: posted") == nil)
        #expect(JobReport.statusPage(in: "nothing due\n") == nil)
    }

    @Test func lastLineWhenNoNotifyLine() {
        #expect(JobReport.message(output: "x\n\nnothing due\n\n", outcome: .success, exitCode: 0, timedOutAfter: nil) == "nothing due")
    }

    @Test func fallbackMessages() {
        #expect(JobReport.message(output: "", outcome: .success, exitCode: 0, timedOutAfter: nil) == "Finished")
        #expect(JobReport.message(output: "", outcome: .needsYou, exitCode: 2, timedOutAfter: nil) == "Needs you")
        #expect(JobReport.message(output: "", outcome: .failed, exitCode: 3, timedOutAfter: nil) == "Failed with exit code 3")
        #expect(JobReport.message(output: "", outcome: .failed, exitCode: nil, timedOutAfter: 10) == "Timed out after 10 min")
        #expect(JobReport.message(output: "working\n", outcome: .failed, exitCode: nil, timedOutAfter: 10) == "Timed out after 10 min")
    }

    @Test func notifyRules() {
        #expect(!JobReport.shouldNotify(rule: .problemsOnly, outcome: .success, hasNotifyLine: false))
        #expect(JobReport.shouldNotify(rule: .problemsOnly, outcome: .failed, hasNotifyLine: false))
        #expect(!JobReport.shouldNotify(rule: .scriptAsks, outcome: .failed, hasNotifyLine: false))
        #expect(JobReport.shouldNotify(rule: .scriptAsks, outcome: .success, hasNotifyLine: true))
        #expect(!JobReport.shouldNotify(rule: .everyRun, outcome: .success, hasNotifyLine: false))
        #expect(JobReport.shouldNotify(rule: .everyRun, outcome: .success, hasNotifyLine: true))
        #expect(JobReport.shouldNotify(rule: .everyRun, outcome: .needsYou, hasNotifyLine: false))
    }

    @Test func tailKeepsLastFiftyLines() {
        let out = (1...120).map(String.init).joined(separator: "\n")
        let tail = JobReport.tail(out)
        #expect(tail.hasPrefix("71"))
        #expect(tail.split(separator: "\n").count == 50)
    }

    @Test func tailHandlesTrailingNewlineAndCRLF() {
        let lf = (1...120).map(String.init).joined(separator: "\n") + "\n"
        #expect(JobReport.tail(lf).hasPrefix("71"))
        #expect(JobReport.tail(lf).split(separator: "\n").count == 50)
        let crlf = (1...120).map(String.init).joined(separator: "\r\n") + "\r\n"
        let tail = JobReport.tail(crlf)
        #expect(tail.hasPrefix("71"))
        #expect(tail.hasSuffix("120"))
        #expect(tail.split(separator: "\n").count == 50)
    }

    @Test func bareNotifyLineIsIgnoredAndLongMessagesAreCapped() {
        #expect(JobReport.notifyLine(in: "x\nnotify:   \n") == nil)
        let long = String(repeating: "a", count: 500)
        let msg = JobReport.message(output: "notify: " + long, outcome: .success, exitCode: 0, timedOutAfter: nil)
        #expect(msg == String(repeating: "a", count: 200) + "…")
    }

    @Test func jobRoundTripsThroughCodable() throws {
        let job = ScheduledJob(name: "Sync", scriptPath: "/tmp/sync.sh", schedule: .daily(hour: 9, minute: 0))
        let back = try JSONDecoder().decode(ScheduledJob.self, from: JSONEncoder().encode(job))
        #expect(back == job)
    }
}
