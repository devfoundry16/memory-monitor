import Foundation

public enum JobScheduler {
    /// Enabled jobs whose next time has come and that aren't already running.
    public static func due(_ jobs: [ScheduledJob], nextDue: [UUID: Date], running: Set<UUID>, now: Date) -> [ScheduledJob] {
        jobs.filter { job in
            job.enabled && !running.contains(job.id) && (nextDue[job.id].map { $0 <= now } ?? false)
        }
    }
}
