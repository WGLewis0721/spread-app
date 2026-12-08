#if os(iOS)
import Combine
import Foundation

/// The one local focus session the person sees in the app. Every change goes through the shared rules and the
/// shared store, so the Dynamic Island, the widgets and the app always agree. A break or the next round starts
/// only when the person taps for it. Timer state never changes budgets, allocations, tasks, or completion flags
/// in the authoritative planner.
@MainActor
final class SpreadFocusTimer: ObservableObject {
    @Published private(set) var session: SpreadFocusSession?
    // Local reload bookkeeping only; not a second timer model.
    private var publishedProfileId: String?
    private var widgetChangePendingBackground = false

    init() {
        // App-only settings must be mirrored before any extension timer update.
        SpreadFocusPreferences.publishFromApp()
        SpreadFocusStore.migrate()
        session = SpreadFocusStore.load()
        // Reconcile on the first known profile instead of publishing a
        // completed/idle session while the planner's profile is still unknown.
        SpreadFocusLiveActivityController.refresh(session)
        // Do not publish an idle widget timeline before the planner has loaded
        // the active profile. That empty entry may remain cached by WidgetKit.
    }

    /// Publish only after the saved active profile is available to the extension.
    func noteActiveProfile(_ profileId: String) {
        guard !profileId.isEmpty else { return }
        let changed = SpreadFocusStore.activeProfile() != profileId
        if changed {
            SpreadFocusStore.setActiveProfile(profileId)
            SpreadLocalAlerts.cancelFocus()
            if let stored = SpreadFocusStore.load(), stored.profileId == profileId,
               stored.phase == .running, SpreadFocusPreferences.notifyWhenDone() {
                SpreadLocalAlerts.scheduleFocus(stored)
            }
        }
        // Preserve the previous launch-time completion behavior, but run it only
        // after the widget can validate the active profile.
        reconcile()
        // Coming back to the profile that owns a paused or waiting stretch returns it to the island.
        if changed { SpreadFocusLiveActivityController.refresh(session) }
        guard changed || publishedProfileId != profileId else { return }
        publishedProfileId = profileId
        widgetChangePendingBackground = true
        SpreadFocusWidgetPublisher.republishFromStore()
    }

    /// WidgetKit may coalesce foreground reloads. Apple's WWDC26 guidance
    /// recommends one final request on background when widget data changed.
    func finishWidgetRefreshOnBackground() {
        guard widgetChangePendingBackground else { return }
        widgetChangePendingBackground = false
        SpreadFocusWidgetPublisher.republishFromStore()
    }

    func visibleSession(for profileId: String) -> SpreadFocusSession? {
        guard session?.profileId == profileId else { return nil }
        return session
    }

    /// The island and the widgets change the same record while the app is not running. Pick up their changes.
    func reloadFromStore() {
        let stored = SpreadFocusStore.load()
        if stored != session { session = stored }
        reconcile()
    }

    /// A single focus session with no break.
    @discardableResult
    func start(profileId: String, roleId: String, roleName: String, minutes: Int, notify: Bool) -> Bool {
        startPlan(profileId: profileId, roleId: roleId, roleName: roleName,
                  plan: SpreadFocusPlan(focusMinutes: minutes,
                                        breakMinutes: SpreadFocusPlan.standard.breakMinutes, rounds: 1),
                  notify: notify)
    }

    /// Focus round 1 of a plan. Refused while another session is running or paused. A session waiting for a
    /// tap may be replaced.
    @discardableResult
    func startPlan(profileId: String, roleId: String, roleName: String, plan: SpreadFocusPlan, notify: Bool) -> Bool {
        if let session, SpreadFocusMachine.reconciled(session, now: Date()).phase != .finished { return false }
        guard let next = SpreadFocusMachine.stretch(
            id: UUID().uuidString, profileId: profileId, roleId: roleId, roleName: roleName,
            plan: plan, kind: .focus, round: 1, now: Date()) else { return false }
        // This app-initiated Start comes from the current profile's timer sheet.
        // Make that profile visible to the widget *before* publishing the session.
        SpreadFocusStore.setActiveProfile(profileId)
        publishedProfileId = profileId
        SpreadFocusStore.saveChoice(SpreadFocusChoice(profileId: profileId, roleId: roleId,
                                                      roleName: roleName, plan: plan))
        commit(next, notify: notify)
        return true
    }

    /// Starts a planned block from the sheet. Same rules as the island's Start: nothing else running or waiting.
    @discardableResult
    func startBlock(_ offered: SpreadOfferedBlock, notify: Bool) -> Bool {
        if let session, SpreadFocusMachine.reconciled(session, now: Date()).phase != .finished { return false }
        // Never start a stale day block belonging to a different profile.
        guard SpreadFocusStore.activeProfile() == offered.record.profileId else { return false }
        guard let next = SpreadFocusMachine.stretch(
            id: UUID().uuidString, profileId: offered.record.profileId, roleId: offered.entry.roleId,
            roleName: offered.entry.label, plan: offered.entry.plan, kind: .focus, round: 1, now: Date(),
            blockDay: offered.record.day) else { return false }
        SpreadFocusStore.saveChoice(SpreadFocusChoice(
            profileId: offered.record.profileId, roleId: offered.entry.roleId,
            roleName: offered.entry.label, plan: offered.entry.plan))
        commit(next, notify: notify)
        return true
    }

    /// Moves on to the break or the next focus round, now. A running stretch ends first.
    func forward(profileId: String, notify: Bool) {
        guard let current = visibleSession(for: profileId),
              let next = SpreadFocusMachine.forward(current, id: UUID().uuidString, now: Date()) else { return }
        commit(next, notify: notify)
    }

    /// Stops the running or paused stretch now. The next step waits for a tap.
    func stop(profileId: String) {
        guard let current = visibleSession(for: profileId),
              let next = SpreadFocusMachine.stopped(current, now: Date()) else { return }
        commit(next, notify: false)
    }

    func pause(profileId: String) {
        guard let current = visibleSession(for: profileId),
              let next = SpreadFocusMachine.pause(current, now: Date()) else { return }
        commit(next, notify: false)
    }

    func resume(profileId: String, notify: Bool) {
        guard let current = visibleSession(for: profileId),
              let next = SpreadFocusMachine.resume(current, now: Date()) else { return }
        commit(next, notify: notify)
    }

    /// Cancels the whole session: the current stretch, and anything that would have followed it. The island and
    /// the widgets release it at once. Nothing is recorded as done.
    func cancel(profileId: String) {
        guard visibleSession(for: profileId) != nil else { return }
        commit(nil, notify: false)
    }

    func pauseForProfileSwitch(to newProfileId: String) {
        guard let current = session, current.profileId != newProfileId else { return }
        if current.phase == .running { pause(profileId: current.profileId) }
        // A paused stretch, or one waiting for a tap, leaves the island too: its title is the other
        // profile's Life area, and its buttons no longer act.
        SpreadFocusLiveActivityController.end()
    }

    /// A running stretch whose deadline has passed becomes finished. A break or round that follows waits for a tap.
    func reconcile() {
        guard let current = session else { return }
        let next = SpreadFocusMachine.reconciled(current, now: Date())
        if next != current { commit(next, notify: false) }
    }

    private func commit(_ next: SpreadFocusSession?, notify: Bool) {
        session = next
        SpreadFocusControls.apply(next, notify: notify)
        widgetChangePendingBackground = true
    }
}
#endif
