import Foundation

enum SpreadAlertOutcome: String, Equatable {
    case scheduled, authorized, provisional, inactive, denied, stale, failed
}

/// One queue per request identifier. Never let cleanup for an old request run after a newer add.
@MainActor
final class SpreadAlertQueue {
    private var generation = 0
    private var tail: Task<SpreadAlertOutcome, Never>?

    @discardableResult
    func submit(_ operation: @escaping @MainActor (() -> Bool) async -> SpreadAlertOutcome)
        -> Task<SpreadAlertOutcome, Never> {
        generation += 1
        let ticket = generation
        let predecessor = tail
        let task = Task { @MainActor in
            _ = await predecessor?.value
            defer { if generation == ticket { tail = nil } }
            guard generation == ticket else { return SpreadAlertOutcome.stale }
            return await operation { self.generation == ticket }
        }
        tail = task
        return task
    }
}

/// Persistent identifiers preserve the original daily reminder across app updates.
public enum SpreadDailyRitual: String, CaseIterable, Identifiable {
    case morning = "spread.daily.planning"
    case evening = "spread.daily.reflection"

    public var id: String { rawValue }
    static let enabledKey = "native.reminder.enabled"

    var hourKey: String { self == .morning ? "native.reminder.hour" : "native.reminder.evening.hour" }
    var minuteKey: String { self == .morning ? "native.reminder.minute" : "native.reminder.evening.minute" }
    var defaultHour: Int { self == .morning ? 9 : 21 }
    var title: String { self == .morning ? "Today’s Plan" : "Evening Reflection" }
    var message: String {
        switch self {
        case .morning: return "Take a moment to review the time and tasks you planned for today."
        case .evening: return "Look back on today and make room for what matters tomorrow."
        }
    }

    func time(in defaults: UserDefaults) -> DateComponents {
        let hour = defaults.object(forKey: hourKey) as? Int ?? defaultHour
        let minute = defaults.integer(forKey: minuteKey)
        return DateComponents(hour: (0...23).contains(hour) ? hour : defaultHour,
                              minute: (0...59).contains(minute) ? minute : 0)
    }
}

#if os(iOS)
import OSLog
import UserNotifications

/// Shared with Focus intents. Notification state never changes the timer or planner.
@MainActor
enum SpreadLocalAlerts {
    static let focusId = "spread.focus.finished"
    static let dailyResultChanged = Notification.Name("SpreadDailyRitualResultChanged")
    static let focusResultChanged = Notification.Name("SpreadFocusAlertResultChanged")
    private static let focus = SpreadAlertQueue()
    private static let daily = SpreadAlertQueue()
    private static let log = Logger(subsystem: "com.graymatter.spread", category: "LocalAlerts")

    private static func authorization(prompt: Bool) async -> SpreadAlertOutcome {
        let center = UNUserNotificationCenter.current()
        var settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined && prompt {
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
                settings = await center.notificationSettings()
            } catch {
                return .failed
            }
        }
        log.debug("Authorization \(settings.authorizationStatus.rawValue), alert \(settings.alertSetting.rawValue), sound \(settings.soundSetting.rawValue), center \(settings.notificationCenterSetting.rawValue), scheduled delivery \(settings.scheduledDeliverySetting.rawValue)")
        switch settings.authorizationStatus {
        case .authorized, .ephemeral: return .authorized
        case .provisional: return .provisional
        default: return .denied
        }
    }

    @discardableResult
    static func scheduleFocus(_ session: SpreadFocusSession?, prompt: Bool = false) -> Task<SpreadAlertOutcome, Never> {
        focus.submit { isLatest in
            func stillCurrent() -> Bool {
                guard isLatest(), SpreadFocusPreferences.notifyWhenDone() else { return false }
                guard let session else { return true }
                guard let saved = SpreadFocusStore.load(), let endAt = session.endAt else { return false }
                return saved.id == session.id && saved.profileId == SpreadFocusStore.activeProfile()
                    && saved.phase == .running && saved.endAt == endAt && endAt > Date()
            }
            guard stillCurrent() else { return .stale }
            let permission = await authorization(prompt: prompt)
            guard stillCurrent() else { return .stale }
            let outcome: SpreadAlertOutcome
            if (permission == .authorized || permission == .provisional),
               let session, let endAt = session.endAt {
                let content = UNMutableNotificationContent()
                content.title = session.currentKind == .rest ? "Break is over" : "Focus time finished"
                content.body = body(for: session)
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, endAt.timeIntervalSinceNow),
                                                                repeats: false)
                outcome = await add(UNNotificationRequest(identifier: focusId, content: content, trigger: trigger),
                                    permission: permission, stillCurrent: stillCurrent)
            } else {
                outcome = permission
            }
            if stillCurrent() {
                log.info("Focus reminder: \(outcome.rawValue, privacy: .public)")
                NotificationCenter.default.post(name: focusResultChanged, object: outcome)
            }
            return outcome
        }
    }

    static func body(for session: SpreadFocusSession) -> String {
        if session.currentKind == .rest {
            return "Start your next focus round when you're ready."
        }
        if SpreadFocusMachine.nextLabel(after: session) != nil {
            return "Round \(session.roundNumber) is done. Start your break when you're ready."
        }
        return "Your focus session has ended. Open Spread to review your plan."
    }

    static func cancelFocus() { cancel([focusId], on: focus) }
    static func cancelDailyRituals() { cancel(SpreadDailyRitual.allCases.map(\.id), on: daily) }

    private static func cancel(_ ids: [String], on queue: SpreadAlertQueue) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        queue.submit { _ in
            center.removePendingNotificationRequests(withIdentifiers: ids)
            return .inactive
        }
    }

    @discardableResult
    static func scheduleDailyRituals(prompt: Bool = false, enabling: Bool = false) -> Task<SpreadAlertOutcome, Never> {
        daily.submit { isLatest in
            let defaults = UserDefaults.standard
            let rituals = SpreadDailyRitual.allCases
            let times = rituals.map { $0.time(in: defaults) }
            func stillCurrent() -> Bool {
                isLatest() && (enabling || defaults.bool(forKey: SpreadDailyRitual.enabledKey))
                    && rituals.map { $0.time(in: defaults) } == times
            }
            func report(_ outcome: SpreadAlertOutcome) -> SpreadAlertOutcome {
                guard stillCurrent() else { return .stale }
                log.info("Daily rituals: \(outcome.rawValue, privacy: .public)")
                NotificationCenter.default.post(name: dailyResultChanged, object: outcome)
                return outcome
            }

            guard stillCurrent() else { return .stale }
            let permission = await authorization(prompt: prompt || enabling)
            guard stillCurrent() else { return .stale }
            let center = UNUserNotificationCenter.current()
            let ids = rituals.map(\.id)
            guard permission == .authorized || permission == .provisional else {
                center.removePendingNotificationRequests(withIdentifiers: ids)
                return report(permission)
            }
            let pending = await center.pendingNotificationRequests()
            guard stillCurrent() else { return .stale }
            for (ritual, time) in zip(rituals, times) {
                if pending.contains(where: { request in
                    guard request.identifier == ritual.id, request.content.title == ritual.title,
                          request.content.body == ritual.message,
                          let trigger = request.trigger as? UNCalendarNotificationTrigger else { return false }
                    return trigger.repeats && trigger.dateComponents == time
                }) { continue }

                let content = UNMutableNotificationContent()
                content.title = ritual.title
                content.body = ritual.message
                content.sound = .default
                // Hour and minute only: repeat at this local wall-clock time.
                let trigger = UNCalendarNotificationTrigger(dateMatching: time, repeats: true)
                if let next = trigger.nextTriggerDate() {
                    log.debug("Ritual next trigger: \(next.timeIntervalSince1970, privacy: .private)")
                }
                let outcome = await add(UNNotificationRequest(identifier: ritual.id, content: content, trigger: trigger),
                                        permission: permission, stillCurrent: stillCurrent)
                if outcome == .failed || outcome == .stale {
                    center.removePendingNotificationRequests(withIdentifiers: ids)
                    return report(outcome)
                }
            }
            guard stillCurrent() else { return .stale }
            // Onboarding records the opt-in only once iOS has accepted both requests.
            if enabling { defaults.set(true, forKey: SpreadDailyRitual.enabledKey) }
            return report(permission == .provisional ? .provisional : .scheduled)
        }
    }

    private static func add(_ request: UNNotificationRequest, permission: SpreadAlertOutcome,
                            stillCurrent: () -> Bool) async -> SpreadAlertOutcome {
        let center = UNUserNotificationCenter.current()
        do {
            // Adding the same identifier replaces the old request. The queue waits through cleanup.
            try await center.add(request)
        } catch {
            center.removePendingNotificationRequests(withIdentifiers: [request.identifier])
            log.error("Adding local reminder failed: \((error as NSError).code, privacy: .public)")
            return stillCurrent() ? .failed : .stale
        }
        guard stillCurrent() else {
            center.removePendingNotificationRequests(withIdentifiers: [request.identifier])
            return .stale
        }
        return permission == .provisional ? .provisional : .scheduled
    }
}
#endif
