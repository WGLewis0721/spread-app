#if os(iOS)
import SwiftUI
import UIKit

/// The native planner shell. SwiftUI owns every visible pixel; the WebKit planner stays headless and is the
/// only writer (every change is an awaited intent through `LivePlanner.send`).
///
/// Life is the app. This root hosts it, presents the sheets every Life screen shares, keeps the widgets and
/// the Focus session in step with the open profile, and shows What's New once per update.
public struct SpreadLiveRoot: View {
    @ObservedObject var planner: LivePlanner
    @StateObject private var focusTimer = SpreadFocusTimer()
    let recovery: () -> Void
    // Capture eligibility before the launch task increments the count.
    private let canOfferFirstWeek: Bool

    @State private var appearance: SpreadAppearance = SpreadAppearancePreference.read()
    @State private var sheet: LiveSheet?
    @State private var firstWeekActive: Bool
    @State private var dailyRitual: SpreadDailyRitual?
    @State private var ritualWeekDay: String?
    @Environment(\.colorScheme) private var colorScheme
    @State private var firstWeekReplay = 0
    @State private var countedLaunch = false
    /// The launch What's New splash. It carries its own notes, so the sheet is built from exactly the notes that
    /// caused it to open, rather than from a separate value that may not have been set yet.
    @State private var whatsNew: WhatsNewPresentation?
    private struct WhatsNewPresentation: Identifiable {
        let id = UUID()
        let notes: [SpreadReleaseNote]
    }
    @AppStorage(SpreadReleaseNotes.lastSeenKey) private var lastSeenReleaseID = ""
    /// The "Show Life area name outside Spread" switch in the focus sheet. Block labels are written with it.
    @AppStorage("native.focus.showNameOutsideApp") private var showNamesOutsideApp = false

    @Environment(\.scenePhase) private var scenePhase

    public init(planner: LivePlanner, recovery: @escaping () -> Void) {
        self.planner = planner
        self.recovery = recovery
        #if DEBUG && targetEnvironment(simulator)
        // Reset only the guide and release-note preferences for an isolated UI test install.
        if ProcessInfo.processInfo.environment["SPREAD_RITUAL_AUDIT_FIXTURE"] != nil,
           ProcessInfo.processInfo.arguments.contains("-SpreadResetFirstWeekGuide") {
            UserDefaults.standard.removeObject(forKey: LifeFirstWeekStep.handledKey)
            UserDefaults.standard.removeObject(forKey: LifeFirstWeekStep.pendingProfileKey)
            UserDefaults.standard.removeObject(forKey: LifeFirstWeekStep.pendingWeekKey)
            UserDefaults.standard.removeObject(forKey: LifeFirstWeekStep.pendingRoleKey)
            UserDefaults.standard.removeObject(forKey: LifeFirstWeekStep.launchCountKey)
            UserDefaults.standard.removeObject(forKey: LifeFirstWeekStep.remindersSkippedKey)
            UserDefaults.standard.removeObject(forKey: SpreadReleaseNotes.lastSeenKey)
        }
        #endif
        let offerFirstWeek = LifeFirstWeekStep.shouldOfferOnLaunch(defaults: .standard)
        canOfferFirstWeek = offerFirstWeek
        _firstWeekActive = State(initialValue: offerFirstWeek)
    }

    public var body: some View {
        LifeRoot(
            planner: planner,
            focusTimer: focusTimer,
            onMore: { sheet = .more },
            onOpenTask: { sheet = .task($0, $1) },
            onNewRole: { sheet = .newRole },
            canOfferFirstWeek: canOfferFirstWeek,
            firstWeekReplay: firstWeekReplay,
            ritualWeekDay: $ritualWeekDay,
            firstWeekActive: $firstWeekActive
        )
        .onChange(of: appearance) { _, value in SpreadAppearancePreference.write(value) }
        .sheet(item: $sheet, onDismiss: openDailyRitualIfPossible) { current in sheetContent(current) }
        .onChange(of: firstWeekActive) { _, active in
            if !active { openDailyRitualIfPossible() }
        }
        .sheet(item: $dailyRitual, onDismiss: openDailyRitualIfPossible) { ritual in
            LifeDailyRitualSheet(planner: planner, ritual: ritual) { day in
                ritualWeekDay = day
                dailyRitual = nil
            }
            .preferredColorScheme(colorScheme)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("SpreadOpenDailyRitual"))) { _ in
            openDailyRitualIfPossible()
        }
        .alert("Spread", isPresented: errorShown) {
            errorActions
        } message: { Text(planner.error ?? "") }
        .task(id: planner.state?.revision) {
            if let snapshot = planner.snapshot {
                SpreadWidgetPublisher.publish(snapshot: snapshot)
                SpreadLifeCardsPublisher.publish(snapshot: snapshot)
                if let profile = planner.state?.envelope.profileId {
                    SpreadDayPlanPublisher.publish(snapshot: snapshot, profileId: profile)
                }
            }
        }
        .task(id: CaptureRefresh(revision: planner.state?.revision, active: scenePhase == .active, showNames: showNamesOutsideApp)) {
            guard scenePhase == .active, planner.state != nil else { return }
            await planner.reconcileCaptures(showNames: showNamesOutsideApp)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            guard scenePhase == .active else { return }
            Task { await planner.reconcileCaptures(showNames: showNamesOutsideApp) }
        }
        .onReceive(NotificationCenter.default.publisher(for: SpreadQuickTime.changed)) { _ in
            guard scenePhase == .active else { return }
            Task { await planner.reconcileCaptures(showNames: showNamesOutsideApp) }
        }
        .onChange(of: showNamesOutsideApp) { _, _ in
            SpreadFocusPreferences.publishFromApp()
            // Block labels and the focus title are written with the names setting, so write them again now.
            guard let snapshot = planner.snapshot, let profile = planner.state?.envelope.profileId else { return }
            SpreadDayPlanPublisher.publish(snapshot: snapshot, profileId: profile)
            SpreadFocusWidgetPublisher.republishFromStore()
        }
        // The widgets and the island validate a Focus session against the profile recorded here.
        .task(id: planner.state?.envelope.profileId) {
            if let profile = planner.state?.envelope.profileId { focusTimer.noteActiveProfile(profile) }
        }
        .task {
            if UserDefaults.standard.bool(forKey: SpreadDailyRitual.enabledKey) {
                SpreadLocalAlerts.scheduleDailyRituals()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { focusTimer.finishWidgetRefreshOnBackground() }
            if phase == .active {
                openDailyRitualIfPossible()
                if UserDefaults.standard.bool(forKey: SpreadDailyRitual.enabledKey) {
                    SpreadLocalAlerts.scheduleDailyRituals()
                }
            }
        }
        .onChange(of: planner.state?.envelope.profileId) { old, new in
            if let new { focusTimer.noteActiveProfile(new) }
            if old != nil && old != new {
                // Never show a previous profile's counts or Life cards after switching profiles.
                SpreadWidgetPublisher.revoke()
                SpreadLifeCardsPublisher.revoke()
                SpreadDayPlanPublisher.clear()
                if let snapshot = planner.snapshot {
                    SpreadWidgetPublisher.publish(snapshot: snapshot)
                    SpreadLifeCardsPublisher.publish(snapshot: snapshot)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: SpreadFocusControls.didChange)) { _ in
            focusTimer.reloadFromStore()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { break }
                // The island and the widgets may have changed the session while the app was not running.
                focusTimer.reloadFromStore()
            }
        }
        .task(id: planner.snapshot != nil) {
            guard let state = planner.state else { return }
            let defaults = UserDefaults.standard
            let shouldStartGuide = canOfferFirstWeek && planner.recoveryNotice == nil && planner.saveFailure == nil
                && LifeFirstWeekStep.canStart(in: state.envelope.snapshot, profileID: state.envelope.profileId,
                                              defaults: defaults)
            if !countedLaunch {
                // Save eligibility before counting the launch so quitting during startup cannot bypass the guide.
                if shouldStartGuide {
                    defaults.set(state.envelope.profileId, forKey: LifeFirstWeekStep.pendingProfileKey)
                }
                defaults.set(defaults.integer(forKey: LifeFirstWeekStep.launchCountKey) + 1,
                             forKey: LifeFirstWeekStep.launchCountKey)
                countedLaunch = true
            }
            guard !shouldStartGuide, firstWeekReplay == 0 else { return }
            presentPendingDailyRitual()
            guard sheet == nil, whatsNew == nil, dailyRitual == nil else { return }
            let unseen = SpreadReleaseNotes.unseen(
                for: SpreadReleaseNotes.appVersion, lastSeenID: lastSeenReleaseID)
            // One assignment: the item carries the notes, so the sheet cannot open with an empty list.
            if !unseen.isEmpty { whatsNew = WhatsNewPresentation(notes: unseen) }
        }
        .sheet(item: $whatsNew, onDismiss: {
            if let latest = SpreadReleaseNotes.newest(for: SpreadReleaseNotes.appVersion) {
                lastSeenReleaseID = latest.id
            }
            openDailyRitualIfPossible()
        }) { presentation in
            WhatsNewSheet(current: presentation.notes)
        }
    }

    private func openDailyRitualIfPossible() {
        guard !firstWeekActive else { return }
        presentPendingDailyRitual()
    }

    private func presentPendingDailyRitual() {
        let key = "native.notification.openRitual"
        guard planner.snapshot != nil, dailyRitual == nil, sheet == nil, whatsNew == nil,
              let identifier = UserDefaults.standard.string(forKey: key),
              let ritual = SpreadDailyRitual(rawValue: identifier) else { return }
        UserDefaults.standard.removeObject(forKey: key)
        dailyRitual = ritual
    }

    private struct CaptureRefresh: Equatable {
        let revision: Int?
        let active: Bool
        let showNames: Bool
    }

    private var errorShown: Binding<Bool> {
        Binding(get: {
            // Guide editors and Add Life keep drafts and present save errors inline.
            if firstWeekActive { return false }
            if case .newRole = sheet { return false }
            return planner.error != nil
        }, set: {
            if !$0 {
                planner.error = nil
                planner.hoursShortage = nil
            }
        })
    }

    @ViewBuilder private var errorActions: some View {
        Button("OK") {
            planner.error = nil
            planner.hoursShortage = nil
        }
        if let shortage = planner.hoursShortage {
            Button("Adjust hours") {
                planner.error = nil
                planner.hoursShortage = nil
                sheet = .role(shortage.roleId)
            }
        }
        if planner.errorOffersRetry {
            Button("Retry saving") { Task { planner.error = nil; await planner.send(["type": "retrySave"]) } }
        }
        if planner.errorOffersBackup {
            Button("Backup and restore") { sheet = .backup }
        }
    }

    // MARK: Sheets

    @ViewBuilder private func sheetContent(_ current: LiveSheet) -> some View {
        switch current {
        case .newRole:
            NewSpreadSheet(planner: planner)
        case .role(let roleId):
            RoleSheet(planner: planner, roleId: roleId, onOpenTask: { sheet = .task(roleId, $0) })
        case .task(let roleId, let taskId):
            TaskSheet(planner: planner, roleId: roleId, taskId: taskId)
        case .more:
            MoreSheet(planner: planner, focusTimer: focusTimer, backup: { sheet = .backup },
                      showProfiles: { sheet = .profiles }, replayFirstWeek: {
                          if planner.snapshot != nil { firstWeekActive = true }
                          sheet = nil
                          firstWeekReplay += 1
                      }, appearance: $appearance)
        case .profiles:
            ProfilesSheet(planner: planner)
        case .backup:
            BackupRestoreSheet(planner: planner)
        }
    }
}
#endif
