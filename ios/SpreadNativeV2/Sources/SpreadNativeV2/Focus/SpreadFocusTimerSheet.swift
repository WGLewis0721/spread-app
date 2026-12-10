#if os(iOS)
import SwiftUI
import UIKit

/// One optional focus session at a time, independently of hour budgets and task status. The person starts each
/// focus round, and each break, by tapping. Spread never starts one for them.
struct SpreadFocusTimerSheet: View {
    // The large clock digits scale with Dynamic Type (board: Dynamic Type supported), at the same 56 and 52 pt default.
    @ScaledMetric(relativeTo: .largeTitle) private var countdownSize: CGFloat = 56
    @ScaledMetric(relativeTo: .largeTitle) private var planSize: CGFloat = 52
    @ObservedObject var timer: SpreadFocusTimer
    let profileId: String
    let roles: [Responsibility]
    @Environment(\.dismiss) private var dismiss
    @AppStorage("native.focus.notifyWhenDone") private var notifyWhenDone = false
    @AppStorage("native.focus.liveActivityEnabled") private var showLiveTimer = false
    @AppStorage("native.focus.showNameOutsideApp") private var showNameOutsideApp = false
    @State private var roleId: String
    @State private var focusMinutes = SpreadFocusPlan.standard.focusMinutes
    @State private var breakMinutes = SpreadFocusPlan.standard.breakMinutes
    @State private var rounds = SpreadFocusPlan.standard.rounds
    @State private var message: String?
    @State private var customFocusExpanded = false
    @State private var outsideSettingsExpanded = false
    @State private var alertOutcome: SpreadAlertOutcome?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    init(timer: SpreadFocusTimer, profileId: String, roles: [Responsibility],
         preferredRoleId: String?) {
        self.timer = timer
        self.profileId = profileId
        self.roles = roles
        _roleId = State(initialValue: preferredRoleId ?? roles.first?.id ?? "")
    }

    private var current: SpreadFocusSession? { timer.visibleSession(for: profileId) }
    private var roleName: String {
        roles.first(where: { $0.id == roleId })?.name ?? "Life area"
    }
    private var plan: SpreadFocusPlan {
        SpreadFocusPlan(focusMinutes: focusMinutes, breakMinutes: breakMinutes, rounds: rounds)
    }

    /// Today's planned block: what it is, how it splits into rounds, and one start. Only the planner's hours are
    /// used, and the plan is never changed.
    @ViewBuilder private func todaysBlockRows(_ offered: SpreadOfferedBlock) -> some View {
        let name = roles.first(where: { $0.id == offered.entry.roleId })?.name ?? offered.entry.label
        VStack(alignment: .leading, spacing: Spread.space2) {
            Text("\(name) Â· \(SpreadBlockText.hours(offered.entry.hours)) planned")
                .font(.headline)
                .foregroundStyle(LifePalette.ink)
            Text(SpreadBlockText.summary(offered.entry.plan))
                .font(.subheadline)
                .foregroundStyle(LifePalette.secondary)
            Button {
                if timer.startBlock(offered, notify: notifyWhenDone) {
                    message = nil
                } else {
                    message = "Finish your other active focus session before starting a new one."
                }
            } label: {
                Text("Start today's block")
                    .font(.system(.body, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(SpreadRefinedControlStyle(prominent: true))
            .accessibilityIdentifier("focus-start-block")
        }
        .padding(.vertical, Spread.space1)
    }

    /// "Focus Â· round 2 of 4", "Break", or "Focus session" for a single stretch.
    private func stageText(_ session: SpreadFocusSession) -> String {
        let name = session.currentKind == .rest ? "Break" : "Focus"
        return session.roundCount > 1 ? "\(name) Â· round \(session.roundNumber) of \(session.roundCount)" : "\(name) session"
    }

    /// True when a stretch ended and something may follow it once the person taps for it.
    private func isWaiting(_ session: SpreadFocusSession) -> Bool {
        session.phase == .finished && SpreadFocusMachine.nextLabel(after: session) != nil
    }


    /// Group primary transport separately from session-ending controls.
    /// Native ViewThatFits keeps large-text layouts from crowding the targets.
    @ViewBuilder private func transportRow(_ session: SpreadFocusSession) -> some View {
        let next = SpreadFocusMachine.nextLabel(after: session)
        if session.phase == .finished {
            HStack(spacing: Spread.space2) {
                Button {
                    timer.forward(profileId: profileId, notify: notifyWhenDone)
                } label: {
                    Label(next ?? "Start next step", systemImage: "play.fill")
                        .font(.system(.body, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(SpreadRefinedControlStyle(prominent: true))
                .disabled(next == nil)
                .accessibilityIdentifier("focus-play-next")
                Button {
                    timer.cancel(profileId: profileId)
                } label: {
                    Image(systemName: "xmark").frame(minWidth: Spread.minimumTarget, minHeight: Spread.minimumTarget)
                }
                .buttonStyle(SpreadRefinedControlStyle(danger: true, usesLifePalette: true))
                .accessibilityLabel("Cancel session")
                .accessibilityHint("Ends the entire focus session")
                .accessibilityIdentifier("focus-cancel")
            }
            .accessibilityIdentifier("focus-media-controls")
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spread.space2) {
                    mediaActions(session, next: next)
                    Spacer(minLength: 12)
                    endingActions()
                }
                VStack(spacing: Spread.space2) {
                    mediaActions(session, next: next)
                    endingActions()
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("focus-media-controls")
        }
    }

    private func mediaActions(_ session: SpreadFocusSession, next: String?) -> some View {
        HStack(spacing: Spread.space2) {
            Button {
                if session.phase == .running {
                    timer.pause(profileId: profileId)
                } else {
                    timer.resume(profileId: profileId, notify: notifyWhenDone)
                }
            } label: {
                Image(systemName: session.phase == .running ? "pause.fill" : "play.fill")
                    .frame(minWidth: Spread.minimumTarget, minHeight: Spread.minimumTarget)
            }
            .buttonStyle(SpreadRefinedControlStyle(prominent: true))
            .accessibilityLabel(session.phase == .running ? "Pause" : "Resume")
            .accessibilityIdentifier(session.phase == .running ? "focus-pause" : "focus-resume")
            Button {
                timer.forward(profileId: profileId, notify: notifyWhenDone)
            } label: {
                Image(systemName: "forward.fill").frame(minWidth: Spread.minimumTarget, minHeight: Spread.minimumTarget)
            }
            .buttonStyle(SpreadRefinedControlStyle(usesLifePalette: true))
            .disabled(next == nil)
            .accessibilityLabel(next.map { "Forward: " + $0 } ?? "Forward unavailable, no next step")
            .accessibilityIdentifier("focus-forward")
        }
        .font(.title3.weight(.semibold))
    }

    private func endingActions() -> some View {
        HStack(spacing: Spread.space2) {
            Button {
                timer.stop(profileId: profileId)
            } label: {
                Image(systemName: "stop.fill").frame(minWidth: Spread.minimumTarget, minHeight: Spread.minimumTarget)
            }
            .buttonStyle(SpreadRefinedControlStyle(usesLifePalette: true))
            .accessibilityLabel("Stop this stretch")
            .accessibilityHint("Keeps any following round waiting for you")
            .accessibilityIdentifier("focus-stop")
            Button {
                timer.cancel(profileId: profileId)
            } label: {
                Image(systemName: "xmark").frame(minWidth: Spread.minimumTarget, minHeight: Spread.minimumTarget)
            }
            .buttonStyle(SpreadRefinedControlStyle(danger: true, usesLifePalette: true))
            .accessibilityLabel("Cancel session")
            .accessibilityHint("Ends the entire focus session")
            .accessibilityIdentifier("focus-cancel")
        }
        .font(.title3.weight(.semibold))
    }

    /// The custom timer remains a genuine alternative to today's planned block.
    @ViewBuilder private var customFocusFields: some View {
        Picker("Life area", selection: $roleId) {
            ForEach(roles) { role in
                Text(role.name).tag(role.id)
            }
        }
        Stepper(value: $focusMinutes, in: 5...240, step: 5) {
            Text("Focus \(focusMinutes) minutes")
        }
        Stepper(value: $rounds, in: 1...8) {
            Text(rounds == 1 ? "One focus session, no break" : "\(rounds) focus rounds with breaks")
        }
        .accessibilityIdentifier("focus-rounds")
        if rounds > 1 {
            Stepper(value: $breakMinutes, in: 1...60) {
                Text("Break \(breakMinutes) minutes")
            }
            .accessibilityIdentifier("focus-break-minutes")
        }
        Text(SpreadFocusClock.display(focusMinutes * 60))
            .font(.system(size: planSize, weight: .medium, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Spread.space2)
            // The digits sit on their own, so no rule runs under them.
            .listRowSeparator(.hidden)
        Button {
            if !timer.startPlan(profileId: profileId, roleId: roleId, roleName: roleName,
                                plan: plan, notify: notifyWhenDone) {
                message = "Finish your other active focus session before starting a new one."
            } else {
                message = nil
            }
        } label: {
            Text(rounds > 1 ? "Start round 1" : "Start focus session")
                .font(.system(.body, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(SpreadRefinedControlStyle(prominent: true))
        .disabled(roleId.isEmpty || !plan.isValid)
        .listRowSeparator(.hidden)
        .accessibilityIdentifier("focus-start")
        Text("Focus time never changes scheduled hours or completes tasks. Breaks start only when tapped.")
            .font(.footnote)
            .foregroundStyle(LifePalette.secondary)
    }

    var body: some View {
        SpreadSheetStack {
            Form {
                if let current, current.phase != .finished {
                    Section("Focus timer") {
                        HStack(spacing: Spread.space2) {
                            Text("Life area")
                            Spacer(minLength: 8)
                            Text(current.roleName)
                                .foregroundStyle(LifePalette.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                        .listRowBackground(LifePalette.surface)
                        Text(stageText(current))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LifePalette.secondary)
                            .accessibilityIdentifier("focus-stage")
                            .listRowBackground(LifePalette.surface)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(SpreadFocusClock.display(current.remaining(at: context.date)))
                                .font(.system(size: countdownSize, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, Spread.space2)
                                .accessibilityLabel("Time remaining")
                                .accessibilityValue(SpreadFocusClock.display(current.remaining(at: context.date)))
                        }
                        .accessibilityIdentifier("focus-time-remaining")
                        .listRowBackground(LifePalette.surface)
                        transportRow(current).listRowBackground(LifePalette.surface)
                    }
                } else if let current, isWaiting(current) {
                    Section("Next step") {
                        Text(current.stoppedEarly == true
                             ? "Stopped. Start the next step when you're ready."
                             : (current.currentKind == .rest
                                ? "Break is over. Start the next focus round when you're ready."
                                : "Round \(current.roundNumber) is done. Start your break when you're ready."))
                            .font(.subheadline)
                            .foregroundStyle(LifePalette.secondary)
                            .accessibilityIdentifier("focus-waiting")
                            .listRowBackground(LifePalette.surface)
                        transportRow(current).listRowBackground(LifePalette.surface)
                    }
                } else {
                    if let offered = SpreadDayPlanStore.nextBlock(now: Date()) {
                        Section("Today's block") {
                            todaysBlockRows(offered).listRowBackground(LifePalette.surface)
                        }
                        Section {
                            DisclosureGroup("Set your own focus session", isExpanded: $customFocusExpanded) {
                                customFocusFields.listRowBackground(LifePalette.surface)
                            }
                            .listRowBackground(LifePalette.surface)
                        }
                    } else {
                        if SpreadDayPlanStore.allDoneToday(now: Date()) {
                            Section {
                                Text("Today's planned blocks are done. Nothing else is started for you.")
                                    .font(.subheadline)
                                    .foregroundStyle(LifePalette.secondary)
                                    .accessibilityIdentifier("focus-blocks-done")
                                    .listRowBackground(LifePalette.surface)
                            }
                        }
                        Section("Custom focus") {
                            customFocusFields.listRowBackground(LifePalette.surface)
                        }
                    }
                }
                Section("Outside Spread") {
                    DisclosureGroup("Display & reminders", isExpanded: $outsideSettingsExpanded) {
                        Toggle("Notify when a stretch ends", isOn: $notifyWhenDone)
                            .accessibilityIdentifier("focus-notification-toggle")
                            .listRowBackground(LifePalette.surface)
                        if notifyWhenDone, let alertOutcome {
                            if let detail = alertOutcome.statusText { Text(detail).font(.footnote) }
                            if alertOutcome == .denied {
                                Button("Open Settings") { openURL(notificationSettingsURL) }
                            } else if alertOutcome == .failed {
                                Button("Retry") { refreshFocusAlert(prompt: true) }
                            }
                        }
                        Toggle("Show active timer on Lock Screen and Dynamic Island", isOn: $showLiveTimer)
                            .accessibilityIdentifier("focus-live-activity-toggle")
                            .listRowBackground(LifePalette.surface)
                        Toggle("Show Life area name outside Spread", isOn: $showNameOutsideApp)
                            .disabled(current?.phase == .running)
                            .accessibilityIdentifier("focus-live-activity-name")
                            .listRowBackground(LifePalette.surface)
                        Text("Notifications are optional and only requested when you turn them on. Life area names appear on the Lock Screen, the Dynamic Island and the timer widget only while the name switch is on. It can't change during a session.")
                            .font(.footnote)
                            .foregroundStyle(LifePalette.secondary)
                            .listRowBackground(LifePalette.surface)
                    }
                    .accessibilityIdentifier("focus-outside-settings")
                    .listRowBackground(LifePalette.surface)
                }
                if let message {
                    Section {
                        Label(message, systemImage: "info.circle")
                            .foregroundStyle(LifePalette.secondary)
                            .listRowBackground(LifePalette.surface)
                    }
                }
            }
            .lifeSheetListSurface()
            .navigationTitle("Focus Timer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.frame(minHeight: Spread.minimumTarget)
                }
            }
        }
        .onChange(of: showLiveTimer) { _, enabled in
            SpreadFocusPreferences.publishFromApp()
            if enabled {
                if let current, SpreadFocusMachine.isOnScreen(current) {
                    SpreadFocusLiveActivityController.refresh(current)
                }
            } else {
                SpreadFocusLiveActivityController.end()
            }
        }
        .onChange(of: notifyWhenDone) { _, enabled in
            SpreadFocusPreferences.publishFromApp()
            if enabled {
                refreshFocusAlert(prompt: true)
            } else {
                SpreadLocalAlerts.cancelFocus()
                alertOutcome = nil
            }
        }
        .task { if notifyWhenDone { refreshFocusAlert() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, notifyWhenDone { refreshFocusAlert() }
        }
        .onReceive(NotificationCenter.default.publisher(for: SpreadLocalAlerts.focusResultChanged)) { event in
            if notifyWhenDone { alertOutcome = event.object as? SpreadAlertOutcome }
        }
        .onChange(of: showNameOutsideApp) { _, _ in
            SpreadFocusPreferences.publishFromApp()
            SpreadFocusWidgetPublisher.republishFromStore()
        }
    }

    private func refreshFocusAlert(prompt: Bool = false) {
        let running = current.flatMap { $0.phase == .running ? $0 : nil }
        SpreadLocalAlerts.scheduleFocus(running, prompt: prompt)
    }
}

private var notificationSettingsURL: URL {
    URL(string: UIApplication.openSettingsURLString)!
}

private extension SpreadAlertOutcome {
    var statusText: String? {
        switch self {
        case .denied: return "Alerts are inactive. Allow notifications in iOS Settings."
        case .provisional: return "iOS delivers these reminders quietly."
        case .failed: return "Spread couldn’t schedule the reminder. Try again."
        default: return nil
        }
    }
}


/// The two daily rituals are independent of dates or hours assigned to planner tasks.
struct SpreadReminderSettingsSheet: View {
    @AppStorage(SpreadDailyRitual.enabledKey) private var enabled = false
    @State private var outcome: SpreadAlertOutcome?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage("native.reminder.hour") private var morningHour = SpreadDailyRitual.morning.defaultHour
    @AppStorage("native.reminder.minute") private var morningMinute = 0
    @AppStorage("native.reminder.evening.hour") private var eveningHour = SpreadDailyRitual.evening.defaultHour
    @AppStorage("native.reminder.evening.minute") private var eveningMinute = 0

    private func reminderTime(_ hour: Binding<Int>, _ minute: Binding<Int>) -> Binding<Date> {
        Binding(
            get: {
                let components = DateComponents(year: 2020, month: 1, day: 15,
                                                hour: hour.wrappedValue, minute: minute.wrappedValue)
                return Calendar(identifier: .gregorian).date(from: components) ?? Date()
            },
            set: { date in
                let components = Calendar.current.dateComponents([.hour, .minute], from: date)
                if let pickedHour = components.hour, let pickedMinute = components.minute {
                    hour.wrappedValue = pickedHour
                    minute.wrappedValue = pickedMinute
                    if enabled { SpreadLocalAlerts.scheduleDailyRituals() }
                }
            }
        )
    }

    var body: some View {
        SpreadSheetStack {
            Form {
                Section {
                    Toggle("Daily reminders", isOn: $enabled)
                        .accessibilityIdentifier("daily-reminder-toggle")
                        .listRowBackground(LifePalette.surface)
                } footer: {
                    Text("Get two reminders each day: review your plan in the morning, then reflect and prepare for tomorrow in the evening.")
                }
                Section {
                    DatePicker("Morning plan", selection: reminderTime($morningHour, $morningMinute),
                               displayedComponents: .hourAndMinute)
                        .accessibilityIdentifier("daily-reminder-time")
                        .listRowBackground(LifePalette.surface)
                    DatePicker("Evening reflection", selection: reminderTime($eveningHour, $eveningMinute),
                               displayedComponents: .hourAndMinute)
                        .accessibilityIdentifier("evening-reminder-time")
                        .listRowBackground(LifePalette.surface)
                } footer: {
                    Text("Times follow your local clock. Task names and plan details stay inside Spread.")
                }
                if enabled, let outcome, let detail = outcome.statusText {
                    Section {
                        Text(detail).foregroundStyle(LifePalette.secondary)
                        if outcome == .denied {
                            Button("Open Settings") { openURL(notificationSettingsURL) }
                        } else if outcome == .failed {
                            Button("Retry") { SpreadLocalAlerts.scheduleDailyRituals(prompt: true) }
                        }
                    }
                    .listRowBackground(LifePalette.surface)
                }
            }
            .lifeSheetListSurface()
            .navigationTitle("Daily Reminders")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }.frame(minHeight: Spread.minimumTarget)
            } }
        }
        .task { if enabled { SpreadLocalAlerts.scheduleDailyRituals() } }
        .onChange(of: enabled) { _, enabled in
            outcome = nil
            if enabled { SpreadLocalAlerts.scheduleDailyRituals(prompt: true) }
            else { SpreadLocalAlerts.cancelDailyRituals() }
        }
        .onReceive(NotificationCenter.default.publisher(for: SpreadLocalAlerts.dailyResultChanged)) { event in
            if enabled { outcome = event.object as? SpreadAlertOutcome }
        }
    }
}
#endif
