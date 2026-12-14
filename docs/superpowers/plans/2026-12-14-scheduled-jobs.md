# Scheduled Jobs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let Fresh run a user-chosen script on a schedule and notify the user about the result.

**Architecture:** Pure job logic (model, outcome, notify decision, output trimming) and the process runner live in `MemoryCore` with Swift Testing tests. `NotificationStore` (which already owns the 10 s timer, persistence and `post(...)`) gains a `jobs` list and runs due jobs. A new `JobsView` section sits under Reminders in the Alerts tab and reuses the reminder schedule picker.

**Tech Stack:** Swift 6, SwiftUI/AppKit, Foundation `Process`, Swift Testing, SwiftPM (no Xcode).

**Spec:** `docs/superpowers/specs/2026-12-14-scheduled-jobs-design.md`

## Global Constraints

- macOS 14+, Swift 6 language mode, no new dependencies.
- Run tests with `scripts/test.sh` (it adds the Swift Testing plugin path for Command Line Tools).
- Exit code mapping: `0` = success, `2` = needs you, anything else or timeout = failed.
- A line starting with `notify:` (trimmed) is the notification text; otherwise the last non-empty output line.
- Default notify rule: **Problems only**. Default timeout: **10 minutes**.
- A successful run with no `notify:` line never notifies, under any rule.
- One run at a time per job; a run due while the previous one is still going is skipped.
- Runs that fall due while Fresh is quit are skipped (same as reminders).
- Saved in UserDefaults like reminders. No commits unless the user asks; no Claude/Anthropic attribution anywhere.
- UI copy in sentence case, plain words, matching the Reminders section.

## Review Focus

1. **Script path missing, moved, or not executable** → the run ends as *failed* with message "Can't run <name>: <reason>", Fresh doesn't crash. (Task 2 test `missingOrNotExecutableFails`.)
2. **Script that hangs or prints endlessly** → killed at the timeout (SIGTERM, then SIGKILL after 2 s), outcome *failed* "Timed out after N min"; output buffer capped at the last 64 KB, pipe read continuously so the child never blocks. (Task 2 tests `timeoutKillsHangingScript`, `largeOutputIsCappedAndDoesNotDeadlock`.)
3. **Scripts that call `python3`, `node`, `brew` tools** → GUI apps get a bare PATH; the runner prepends `/opt/homebrew/bin:/usr/local/bin` to PATH. (Task 2 test `pathIncludesHomebrew`.)
4. **Run now pressed while a run is going / next slot due mid-run** → second run is skipped, button disabled while running. (Task 3 test `busyJobIsNotStartedTwice`.)
5. **Paths with spaces and non-UTF-8 output** → path passed as an argument, never through a shell; output decoded lossily. (Task 2 test `pathWithSpacesRuns`.)

---

### Task 1: Job model and result logic (MemoryCore)

**Files:**
- Create: `Sources/MemoryCore/ScheduledJob.swift`
- Test: `Tests/MemoryCoreTests/ScheduledJobTests.swift`

**Interfaces:**
- Produces:
  - `public enum JobNotifyRule: String, Codable, Sendable, CaseIterable { case problemsOnly, everyRun, scriptAsks }` with `var label: String` ("Problems only", "Every run", "Only when the script says notify:").
  - `public enum JobOutcome: String, Codable, Sendable { case success, needsYou, failed }` with `init(exitCode: Int32, timedOut: Bool)`.
  - `public struct ScheduledJob: Codable, Sendable, Hashable, Identifiable` — `id: UUID`, `enabled: Bool = true`, `name: String`, `scriptPath: String`, `schedule: ReminderSchedule`, `notify: JobNotifyRule = .problemsOnly`, `timeoutMinutes: Int = 10`, `successSound: AlertSound = AlertSound(name: "Glass")`, `problemSound: AlertSound = AlertSound(name: "Sosumi", repeats: 2)`.
  - `public struct JobRunRecord: Codable, Sendable, Hashable` — `started: Date`, `finished: Date`, `outcome: JobOutcome`, `exitCode: Int32?`, `message: String`, `tail: String` (last 50 lines).
  - `public enum JobReport` with static funcs:
    - `notifyLine(in output: String) -> String?` — last line whose trimmed text starts with `notify:`, returned without the prefix, trimmed.
    - `message(output: String, outcome: JobOutcome, exitCode: Int32?, timedOutAfter minutes: Int?) -> String` — notify line, else last non-empty line, else "Finished" / "Needs you" / "Failed with exit code N" / "Timed out after N min".
    - `shouldNotify(rule: JobNotifyRule, outcome: JobOutcome, hasNotifyLine: Bool) -> Bool` — problemsOnly: `outcome != .success`; scriptAsks: `hasNotifyLine`; everyRun: `outcome != .success || hasNotifyLine`.
    - `tail(_ output: String, lines: Int = 50) -> String`.

- [ ] **Step 1: Write the failing tests** in `ScheduledJobTests.swift` (`@Suite struct ScheduledJobTests`):
  - `exitCodesMapToOutcomes`: `JobOutcome(exitCode: 0, timedOut: false) == .success`; `2 → .needsYou`; `1 → .failed`; `0, timedOut: true → .failed`.
  - `notifyLineWinsOverLastLine`: output `"a\nnotify: Posted to NextJob\nnothing else\n"` → `notifyLine` = `"Posted to NextJob"`, `message(...)` = `"Posted to NextJob"`.
  - `lastLineWhenNoNotifyLine`: `"x\n\nnothing due\n\n"` → `"nothing due"`.
  - `fallbackMessages`: empty output → success `"Finished"`, needsYou `"Needs you"`, failed exit 3 `"Failed with exit code 3"`, timeout 10 → `"Timed out after 10 min"`.
  - `notifyRules`: problemsOnly(success,false)=false, problemsOnly(failed,false)=true; scriptAsks(failed,false)=false, scriptAsks(success,true)=true; everyRun(success,false)=false, everyRun(success,true)=true, everyRun(needsYou,false)=true.
  - `tailKeepsLastFiftyLines`: 120 numbered lines → tail starts with `"71"` and has 50 lines.
  - `jobDecodesWithDefaults`: encode a `ScheduledJob(name:scriptPath:schedule:)`, decode it, equal.
- [ ] **Step 2:** Run `scripts/test.sh --filter ScheduledJobTests` — expect compile failure (types missing).
- [ ] **Step 3:** Implement the types above in `ScheduledJob.swift`. Give `ScheduledJob` a public memberwise-style `init(id: UUID = UUID(), enabled: Bool = true, name: String, scriptPath: String, schedule: ReminderSchedule, notify: JobNotifyRule = .problemsOnly, timeoutMinutes: Int = 10, successSound:…, problemSound:…)`.
- [ ] **Step 4:** Run `scripts/test.sh --filter ScheduledJobTests` — all pass.

### Task 2: Process runner (MemoryCore)

**Files:**
- Create: `Sources/MemoryCore/JobRunner.swift`
- Test: `Tests/MemoryCoreTests/JobRunnerTests.swift`

**Interfaces:**
- Consumes: `JobOutcome`, `JobRunRecord`, `JobReport` (Task 1).
- Produces: `public enum JobRunner { public static func run(scriptPath: String, timeout: TimeInterval) async -> (record: JobRunRecord, hasNotifyLine: Bool) }`

Behavior: `Process` with `executableURL` = the script file, no arguments, `currentDirectoryURL` = its folder, environment = `ProcessInfo.processInfo.environment` with PATH prefixed by `/opt/homebrew/bin:/usr/local/bin:`; stdout and stderr into one `Pipe`, drained continuously via `readabilityHandler` into a buffer that keeps only the last 64 KB; on timeout `terminate()`, then `kill(pid, SIGKILL)` after 2 s. If the file is missing or not executable (`FileManager.isExecutableFile`), return a `.failed` record with message `"Can't run <file name>: not found"` / `": not executable"` without launching. `timedOutAfter` minutes = `Int(timeout / 60)`.

- [ ] **Step 1: Write the failing tests** (`@Suite struct JobRunnerTests`, each writes a temp `#!/bin/sh` script with `chmod 755`):
  - `successWithNotifyLine`: script `echo hi; echo "notify: done ok"; exit 0` → outcome `.success`, message `"done ok"`, `hasNotifyLine == true`.
  - `exitTwoNeedsYou`: `echo "notify: captcha"; exit 2` → `.needsYou`.
  - `runsInScriptFolder`: `pwd` → message equals the temp folder's resolved path (`URL.resolvingSymlinksInPath`).
  - `missingOrNotExecutableFails`: nonexistent path → `.failed`, message hasPrefix `"Can't run"`; a file without the x bit → `.failed`, contains `"not executable"`.
  - `timeoutKillsHangingScript`: `trap '' TERM; sleep 30` with timeout 1 s → `.failed`, message `"Timed out after 0 min"`, finishes in < 6 s.
  - `largeOutputIsCappedAndDoesNotDeadlock`: `yes | head -c 2000000; echo; echo "notify: end"` → `.success`, message `"end"`, `tail` is non-empty, completes in < 10 s.
  - `pathIncludesHomebrew`: `echo "$PATH"` → message contains `"/opt/homebrew/bin"`.
  - `pathWithSpacesRuns`: script inside a folder named `"my jobs"` → `.success`.
- [ ] **Step 2:** Run `scripts/test.sh --filter JobRunnerTests` — fails to compile.
- [ ] **Step 3:** Implement `JobRunner.run` as described.
- [ ] **Step 4:** Run `scripts/test.sh` (whole suite) — all pass.

### Task 3: Run jobs from NotificationStore

**Files:**
- Modify: `Sources/Fresh/NotificationStore.swift` (properties near `reminders`, `init`, `tick()`, `recomputeDue`, the Reminders CRUD section)
- Create: `Sources/MemoryCore/JobScheduler.swift` (pure due/busy decision, so it is testable)
- Test: `Tests/MemoryCoreTests/JobSchedulerTests.swift`

**Interfaces:**
- Consumes: Task 1 types, `JobRunner.run` (Task 2), existing `post(title:body:sound:)`, `save(_:_:)`, `load(_:)`.
- Produces:
  - `public enum JobScheduler { public static func due(_ jobs: [ScheduledJob], nextDue: [UUID: Date], running: Set<UUID>, now: Date) -> [ScheduledJob] }` — enabled jobs whose `nextDue <= now` and not in `running`.
  - On `NotificationStore`: `var jobs: [ScheduledJob]` (key `"scheduledJobs"`, `didSet` saves and recomputes), `private(set) var jobRuns: [UUID: JobRunRecord]` (key `"scheduledJobRuns"`), `private(set) var jobNextDue: [UUID: Date]`, `private(set) var runningJobs: Set<UUID>`, `func addJob(_:)`, `func updateJob(_:)`, `func deleteJob(_:)`, `func setJobEnabled(_:_:)`, `func runJobNow(_ id: UUID)`.

- [ ] **Step 1: Write the failing tests** (`@Suite struct JobSchedulerTests`): `dueSkipsDisabledFutureAndBusy` — three jobs (one due, one disabled+due, one future) plus a fourth due but in `running` → returns only the first; `busyJobIsNotStartedTwice` — same job due, in `running` → empty.
- [ ] **Step 2:** `scripts/test.sh --filter JobSchedulerTests` — fails to compile.
- [ ] **Step 3:** Implement `JobScheduler.due`. In `NotificationStore`: load/save `jobs` and `jobRuns`; compute `jobNextDue` with `schedule.nextFire(after:)` alongside reminders; in `tick()` start each `JobScheduler.due(...)` job in a `Task` (insert into `runningJobs`, `await JobRunner.run(scriptPath:timeout: TimeInterval(timeoutMinutes * 60))`, store record, remove from `runningJobs`, and if `JobReport.shouldNotify` → `post(title: job.name, body: record.message, sound: outcome == .success ? job.successSound : job.problemSound)`); a `.once` job turns itself off after its run. `runJobNow` uses the same path but ignores the schedule and still refuses when busy.
- [ ] **Step 4:** `scripts/test.sh` — all pass; `swift build` succeeds.

### Task 4: Scheduled jobs section in the Alerts tab

**Files:**
- Create: `Sources/Fresh/JobsView.swift`
- Modify: `Sources/Fresh/AlertsView.swift` — `AlertsView.body` (put `JobsView()` under `RemindersView()` in the right column, separated by a hairline); extract the schedule controls of `ReminderEditor` into `struct ScheduleFields: View` taking `Binding<ReminderSchedule>` so both editors use it.

**Interfaces:**
- Consumes: Task 3 store API, `ScheduleFields`, existing `SoundPicker`, `CheckBox`, `ThemedField`, `PrimaryButtonStyle`, `OutlineButtonStyle`, `Theme.*`.

UI (mirror `RemindersView`):
- Header "Scheduled jobs" + **Add Job** button; caption "Scripts Fresh runs for you on a schedule. Exit 0 is success, 2 means it needs you; a line starting with notify: becomes the notification."
- Empty state "No scheduled jobs yet."
- Row: checkbox, name, `schedule.summary + " · " + status` where status = "running…" / "last: <time> <✓ success | ⚠ needs you | ✗ failed> – <message>" / "next <time>"; buttons **Run now** (disabled while running), **Edit**, trash (confirmation dialog like reminders). Clicking the status line opens a popover with the record's `tail` in a monospaced, selectable, scrollable text view (max height 300).
- Editor sheet: Name field; Script row showing the path and **Choose…** (NSOpenPanel, files only, starts in the current script's folder); `ScheduleFields`; Notify picker over `JobNotifyRule.allCases` labels; Timeout stepper 1–120 min; two `SoundPicker`s ("When it succeeds", "When there's a problem"); Save disabled until name and script are set; warning text "This file isn't executable. Run chmod +x on it." when `!FileManager.default.isExecutableFile(atPath:)`.

- [ ] **Step 1:** Extract `ScheduleFields` from `ReminderEditor`; `swift build`; launch with `swift run Fresh` and confirm the reminder editor still edits all four schedule kinds.
- [ ] **Step 2:** Build `JobsView` + editor and wire it into `AlertsView`.
- [ ] **Step 3:** `scripts/bundle.sh` (notifications need a bundle), open `Fresh.app`, add a job pointing at a temp script `echo "notify: hello"; exit 0` with "Every run", press **Run now** → a "hello" notification appears and the row shows "last: … ✓ success – hello"; change the script to `exit 3` → with "Problems only" a "Failed with exit code 3" notification appears.
- [ ] **Step 4:** `scripts/test.sh` — all pass.

### Task 5: README and the Discord poster as the first job

**Files:**
- Modify: `README.md` (Features ▸ Alerts bullet: add a "Scheduled jobs" paragraph: what it does, exit codes, `notify:` lines, runs only while Fresh is open, PATH note)
- Modify: `/Volumes/Work/Projects/Internal/agents/discord-article-poster/scheduled_poster.py` (`main()`: after a real run print `notify: Posted to <name>`, `notify: <name>: <error>` on failure/removed, `notify: Captcha on <name> — solve it in Chrome` on needs_user; nothing extra for "nothing due")

- [ ] **Step 1:** Update the README.
- [ ] **Step 2:** Add the `notify:` prints; run `.venv/bin/python -m unittest tests/test_scheduled_poster.py` in the poster folder — passes; `scheduled_poster.py run` before 07:00 prints only "nothing due".
- [ ] **Step 3:** `run_poster.sh` currently appends to `state/poster.log` and prints nothing; change its last line to `… scheduled_poster.py run 2>&1 | tee -a state/poster.log` and `exit` with the Python exit code (`exit ${PIPESTATUS…}` is bash-only; capture with a temp file or switch the shebang to `/bin/bash` and use `set -o pipefail`), so Fresh sees the output and the exit code.
- [ ] **Step 4:** In the installed Fresh, add job "Discord job poster" → `run_poster.sh`, every 15 minutes, rule "Every run"; press **Run now** and confirm the row shows success. Then remove the launchd agent: `launchctl bootout gui/$(id -u)/com.local.discord-job-poster && rm ~/Library/LaunchAgents/com.local.discord-job-poster.plist`.
