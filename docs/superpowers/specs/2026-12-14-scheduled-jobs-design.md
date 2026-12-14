# Scheduled jobs in Fresh — short design

## Intent
Hand Fresh a script (first one: the Discord job poster) and have Fresh run it on a schedule
and notify the user when something happens. One app instead of launchd files plus checking logs.

## Approaches
- **A. Fresh runs the jobs (picked).** Add a job in the Alerts tab: script, schedule,
  notification rule. Everything in one place. Jobs only run while Fresh is open, like reminders.
- B. launchd runs jobs, Fresh only watches their result files. Runs when Fresh is closed,
  but adding a job means editing launchd files. Rejected: doesn't match "give it to Fresh".

## Design
- **Where:** a "Scheduled jobs" section in the Alerts tab, next to Reminders, same row style.
- **A job:** name, script file (chosen with a file picker; Fresh stores the path, doesn't copy),
  schedule (reuses `ReminderSchedule`: once / daily / weekdays / every N minutes), notify rule,
  sounds for success and problem, enabled toggle, **Run now** button. *(my call)*
- **Running:** `/bin/sh -c` is not used; the file is executed directly (must be executable) with
  its own folder as working directory and the user's environment. One run at a time per job; a
  run still going when the next is due is skipped. Killed after a timeout (default 10 min).
  *(my call)*
- **Result → notification** *(my call)*:
  - exit 0 = success, exit 2 = needs you (e.g. captcha), anything else / timeout = failed.
    (Matches what `scheduled_poster.py` already returns.)
  - A line of output starting with `notify:` becomes the notification text; otherwise the last
    line of output is used.
  - Notify rule per job: **Problems only** (default), **Every run**, or **Only when the script
    prints `notify:`**. "Nothing due" runs with no `notify:` line never notify.
- **Status in the row:** last run time, outcome, and the notification text; click to see the
  last ~50 lines of output.
- **Saved** in UserDefaults like reminders. Runs that fall due while Fresh is quit are skipped.

## Non-goals
Running jobs while Fresh is quit; copying/managing scripts; editing scripts in Fresh; history
beyond the last run.

## Changes for the poster
Make `scheduled_poster.py` print `notify: Posted to NextJob #hiring` / `notify: Captcha — solve it in Chrome`,
add it as a job running `run_poster.sh` every 15 minutes, then remove the launchd agent.

## Left to the builder
Exact layout of the job editor sheet, output view styling, the README section.
