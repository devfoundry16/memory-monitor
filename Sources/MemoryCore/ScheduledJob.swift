import Foundation

/// When a finished job run should raise a notification.
public enum JobNotifyRule: String, Codable, Sendable, CaseIterable {
    case problemsOnly, everyRun, scriptAsks

    public var label: String {
        switch self {
        case .problemsOnly: "Problems only"
        case .everyRun: "Every run"
        case .scriptAsks: "Only when the script says notify:"
        }
    }
}

public enum JobOutcome: String, Codable, Sendable {
    case success, needsYou, failed

    /// 0 = success, 2 = needs you, anything else (or a timeout) = failed.
    public init(exitCode: Int32, timedOut: Bool) {
        if timedOut { self = .failed }
        else if exitCode == 0 { self = .success }
        else if exitCode == 2 { self = .needsYou }
        else { self = .failed }
    }
}

/// A user script Fresh runs on a schedule.
public struct ScheduledJob: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var enabled: Bool
    public var name: String
    public var scriptPath: String
    public var schedule: ReminderSchedule
    public var notify: JobNotifyRule
    public var timeoutMinutes: Int
    public var successSound: AlertSound
    public var problemSound: AlertSound

    public init(id: UUID = UUID(), enabled: Bool = true, name: String, scriptPath: String,
                schedule: ReminderSchedule, notify: JobNotifyRule = .problemsOnly, timeoutMinutes: Int = 10,
                successSound: AlertSound = AlertSound(name: "Glass"),
                problemSound: AlertSound = AlertSound(name: "Sosumi", repeats: 2)) {
        self.id = id
        self.enabled = enabled
        self.name = name
        self.scriptPath = scriptPath
        self.schedule = schedule
        self.notify = notify
        self.timeoutMinutes = timeoutMinutes
        self.successSound = successSound
        self.problemSound = problemSound
    }
}

/// The result of one run of a job.
public struct JobRunRecord: Codable, Sendable, Hashable {
    public var started: Date
    public var finished: Date
    public var outcome: JobOutcome
    public var exitCode: Int32?
    public var message: String
    /// The last 50 lines of output.
    public var tail: String

    public init(started: Date, finished: Date, outcome: JobOutcome, exitCode: Int32?, message: String, tail: String) {
        self.started = started
        self.finished = finished
        self.outcome = outcome
        self.exitCode = exitCode
        self.message = message
        self.tail = tail
    }
}

public enum JobReport {
    /// The text after the last `notify:` line, trimmed.
    public static func notifyLine(in output: String) -> String? { lastValue("notify:", in: output) }

    /// The page named by the last `status: <path or http(s) URL>` line: Fresh shows a Status button that opens it.
    public static func statusPage(in output: String) -> URL? {
        guard let value = lastValue("status:", in: output) else { return nil }
        if value.hasPrefix("/") || value.hasPrefix("~") {
            return URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
        }
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    /// The text after the last line starting with `key`, trimmed; a bare key counts as no line.
    static func lastValue(_ key: String, in output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(key) {
                let text = String(trimmed.dropFirst(key.count)).trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : text
            }
        }
        return nil
    }

    /// A timeout wins over the output; otherwise the notify line, the last non-empty line, then a fallback.
    public static func message(output: String, outcome: JobOutcome, exitCode: Int32?, timedOutAfter minutes: Int?) -> String {
        if let minutes { return "Timed out after \(minutes) min" }
        if let line = notifyLine(in: output) { return capped(line) }
        if let last = output.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) }).last(where: { !$0.isEmpty }) { return capped(last) }
        switch outcome {
        case .success: return "Finished"
        case .needsYou: return "Needs you"
        case .failed: return "Failed with exit code \(exitCode ?? -1)"
        }
    }

    static func capped(_ text: String, at limit: Int = 200) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    public static func shouldNotify(rule: JobNotifyRule, outcome: JobOutcome, hasNotifyLine: Bool) -> Bool {
        switch rule {
        case .problemsOnly: outcome != .success
        case .scriptAsks: hasNotifyLine
        case .everyRun: outcome != .success || hasNotifyLine
        }
    }

    public static func tail(_ output: String, lines: Int = 50) -> String {
        var all = output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if all.last?.isEmpty == true { all.removeLast() } // output normally ends with a newline
        return all.suffix(lines).joined(separator: "\n")
    }
}
