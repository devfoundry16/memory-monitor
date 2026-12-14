import Foundation
import Testing
@testable import MemoryCore

@Suite struct JobSchedulerTests {
    private func job(enabled: Bool = true) -> ScheduledJob {
        ScheduledJob(enabled: enabled, name: "j", scriptPath: "/bin/true", schedule: .once(Date()))
    }

    @Test func dueSkipsDisabledFutureAndBusy() {
        let now = Date()
        let due = job(), disabled = job(enabled: false), future = job(), busy = job()
        let nextDue: [UUID: Date] = [
            due.id: now.addingTimeInterval(-1), disabled.id: now.addingTimeInterval(-1),
            future.id: now.addingTimeInterval(60), busy.id: now.addingTimeInterval(-1),
        ]
        let result = JobScheduler.due([due, disabled, future, busy], nextDue: nextDue, running: [busy.id], now: now)
        #expect(result.map(\.id) == [due.id])
    }

    @Test func busyJobIsNotStartedTwice() {
        let now = Date()
        let j = job()
        #expect(JobScheduler.due([j], nextDue: [j.id: now], running: [j.id], now: now).isEmpty)
    }
}
