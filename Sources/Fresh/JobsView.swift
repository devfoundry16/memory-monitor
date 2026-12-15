import AppKit
import MemoryCore
import SwiftUI

// MARK: - Scheduled jobs

/// The Alerts tab's "Scheduled jobs" section, laid out like `RemindersView`.
struct JobsView: View {
    @Environment(NotificationStore.self) private var alerts
    /// Plain `State` rather than `@State`, whose macro needs Xcode.
    private let editingState = State<ScheduledJob?>(initialValue: nil)
    private let deletingState = State<ScheduledJob?>(initialValue: nil)
    private var editing: ScheduledJob? {
        get { editingState.wrappedValue }
        nonmutating set { editingState.wrappedValue = newValue }
    }
    private var deleting: ScheduledJob? {
        get { deletingState.wrappedValue }
        nonmutating set { deletingState.wrappedValue = newValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.lg) {
            HStack {
                Text("Scheduled jobs").font(Theme.Typeface.headingMd).foregroundStyle(Theme.Palette.ink)
                Spacer()
                Button("Add Job") {
                    editing = ScheduledJob(name: "", scriptPath: "", schedule: .daily(hour: 9, minute: 0))
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            Text("Scripts Fresh runs for you on a schedule. Exit 0 is success, 2 means it needs you; a line starting with notify: becomes the notification.")
                .font(Theme.Typeface.captionSm).foregroundStyle(Theme.Palette.mute)
                .fixedSize(horizontal: false, vertical: true)

            if alerts.jobs.isEmpty {
                Text("No scheduled jobs yet.")
                    .font(Theme.Typeface.body).foregroundStyle(Theme.Palette.mute)
                    .padding(.vertical, Theme.Space.lg)
            }
            ForEach(alerts.jobs) { job in
                JobRow(job: job, edit: { editing = job }, delete: { deleting = job })
                Theme.Palette.hairline.frame(height: 1)
            }
        }
        .sheet(item: editingState.projectedValue) { job in
            JobEditor(job: job)
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: .init(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { deleting.map(alerts.deleteJob) }
        }
    }
}

private struct JobRow: View {
    @Environment(NotificationStore.self) private var alerts
    let job: ScheduledJob
    let edit: () -> Void
    let delete: () -> Void
    private let showingOutput = State<Bool>(initialValue: false)

    private var running: Bool { alerts.runningJobs.contains(job.id) }

    var body: some View {
        HStack(spacing: Theme.Space.md) {
            Button { alerts.setJobEnabled(job.id, !job.enabled) } label: {
                CheckBox(isOn: job.enabled)
            }
            .buttonStyle(.plain)
            .help(job.enabled ? "Turn off" : "Turn on")

            VStack(alignment: .leading, spacing: 2) {
                Text(job.name.isEmpty ? "Untitled" : job.name)
                    .font(Theme.Typeface.bodyStrong).foregroundStyle(Theme.Palette.ink)
                Button { showingOutput.wrappedValue = true } label: {
                    Text(job.schedule.summary + " · " + status)
                        .font(Theme.Typeface.captionSm).foregroundStyle(Theme.Palette.mute)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                }
                .buttonStyle(.plain)
                .popover(isPresented: showingOutput.projectedValue) { output }
            }
            Spacer()
            if let page = alerts.jobRuns[job.id].flatMap({ JobReport.statusPage(in: $0.tail) }) {
                Button("Status") { NSWorkspace.shared.open(page) }
                    .buttonStyle(OutlineButtonStyle())
                    .help(page.isFileURL ? page.path : page.absoluteString)
            }
            Button("Run now") { alerts.runJobNow(job.id) }
                .buttonStyle(OutlineButtonStyle())
                .disabled(running)
            Button("Edit", action: edit).buttonStyle(OutlineButtonStyle())
            Button(action: delete) {
                Image(systemName: "trash").foregroundStyle(Theme.Palette.mute).frame(width: 24, height: 28).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Delete")
        }
        .frame(minHeight: 44)
    }

    private var status: String {
        if running { return "running…" }
        if let run = alerts.jobRuns[job.id] {
            let symbol = switch run.outcome {
            case .success: "✓ success"
            case .needsYou: "⚠ needs you"
            case .failed: "✗ failed"
            }
            return "last: \(Self.time(run.finished)) \(symbol) – \(run.message)"
        }
        if let due = alerts.jobNextDue[job.id] { return "next " + Self.time(due) }
        return job.enabled ? "won't run" : "off"
    }

    private static func time(_ date: Date) -> String {
        date.formatted(Calendar.current.isDateInToday(date) ? .dateTime.hour().minute() : .dateTime.weekday().month().day().hour().minute())
    }

    private var output: some View {
        ScrollView {
            Text(alerts.jobRuns[job.id]?.tail.nilIfEmpty ?? "No output yet.")
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.Space.md)
        }
        .frame(width: 420)
        .frame(maxHeight: 300)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Editor

private struct JobEditor: View {
    @Environment(NotificationStore.self) private var alerts
    @Environment(\.dismiss) private var dismiss

    /// Plain `State` rather than `@State`, whose macro needs Xcode.
    private let state: State<ScheduledJob>
    private var draft: Binding<ScheduledJob> { state.projectedValue }
    private var job: ScheduledJob { state.wrappedValue }

    init(job: ScheduledJob) {
        state = State(initialValue: job)
    }

    private var canSave: Bool {
        !job.name.trimmingCharacters(in: .whitespaces).isEmpty && !job.scriptPath.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.lg) {
            HStack(spacing: Theme.Space.sm) {
                CornerSquare()
                Eyebrow("Scheduled job")
            }
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.md, verticalSpacing: Theme.Space.md) {
                GridRow {
                    Eyebrow("Name")
                    ThemedField(text: draft.name, prompt: "Nightly backup")
                }
                GridRow {
                    Eyebrow("Script")
                    HStack(spacing: Theme.Space.sm) {
                        Text(job.scriptPath.isEmpty ? "No script chosen" : job.scriptPath)
                            .font(Theme.Typeface.body)
                            .foregroundStyle(job.scriptPath.isEmpty ? Theme.Palette.mute : Theme.Palette.ink)
                            .lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Choose…") { chooseScript() }.buttonStyle(OutlineButtonStyle())
                    }
                }
                ScheduleFields(schedule: draft.schedule)
                GridRow {
                    Eyebrow("Notify")
                    Picker("", selection: draft.notify) {
                        ForEach(JobNotifyRule.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GridRow {
                    Eyebrow("Timeout")
                    Stepper(value: draft.timeoutMinutes, in: 1...120) {
                        Text("\(job.timeoutMinutes) min").font(Theme.Typeface.body).foregroundStyle(Theme.Palette.ink)
                    }
                    .fixedSize()
                }
                GridRow {
                    Eyebrow("When it succeeds")
                    SoundPicker(sound: draft.successSound)
                }
                GridRow {
                    Eyebrow("When there's a problem")
                    SoundPicker(sound: draft.problemSound)
                }
            }

            if !job.scriptPath.isEmpty, !FileManager.default.isExecutableFile(atPath: job.scriptPath) {
                Text(FileManager.default.fileExists(atPath: job.scriptPath)
                     ? "This file isn't executable. Run chmod +x on it." : "This file doesn't exist.")
                    .font(Theme.Typeface.captionSm).foregroundStyle(Theme.Palette.warning)
            }

            HStack(spacing: Theme.Space.md) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(OutlineButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    var saved = job
                    saved.name = saved.name.trimmingCharacters(in: .whitespaces)
                    alerts.updateJob(saved)
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: 560)
        .background(Theme.Palette.canvas)
        .environment(\.colorScheme, Theme.bodyScheme)
    }

    private func chooseScript() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the script to run"
        if !job.scriptPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: job.scriptPath).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.wrappedValue.scriptPath = url.path
    }
}
