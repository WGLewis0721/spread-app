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

#if os(iOS)
import OSLog
import UserNotifications

/// Shared with Focus intents. Notification state never changes the timer or planner.
@MainActor
enum SpreadLocalAlerts {
    static let focusId = "spread.focus.finished"
    static let dailyId = "spread.daily.planning"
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

    static func cancelFocus() { cancel(focusId, on: focus) }
    static func cancelDailyReminder() { cancel(dailyId, on: daily) }

    private static func cancel(_ id: String, on queue: SpreadAlertQueue) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        queue.submit { _ in
            center.removePendingNotificationRequests(withIdentifiers: [id])
            return .inactive
        }
    }

    static func scheduleDailyReminder(hour: Int, minute: Int, prompt: Bool)
        -> Task<SpreadAlertOutcome, Never> {
        daily.submit { isLatest in
            func stillCurrent() -> Bool {
                let settings = UserDefaults.standard
                return isLatest() && settings.bool(forKey: "native.reminder.enabled")
                    && (settings.object(forKey: "native.reminder.hour") as? Int ?? 8) == hour
                    && settings.integer(forKey: "native.reminder.minute") == minute
            }
            guard (0...23).contains(hour), (0...59).contains(minute) else { return .failed }
            guard stillCurrent() else { return .stale }
            let permission = await authorization(prompt: prompt)
            guard stillCurrent() else { return .stale }
            guard permission == .authorized || permission == .provisional else { return permission }
            let content = UNMutableNotificationContent()
            content.title = "Today"
            content.body = "Your hours are ready. View today's plan."
            content.userInfo = ["destination": "today"]
            content.sound = .default
            var components = DateComponents()
            components.hour = hour
            components.minute = minute
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
            if let next = trigger.nextTriggerDate() {
                log.debug("Daily request next trigger: \(next.timeIntervalSince1970, privacy: .private)")
            }
            let outcome = await add(UNNotificationRequest(identifier: dailyId, content: content, trigger: trigger),
                                    permission: permission, stillCurrent: stillCurrent)
            log.info("Daily reminder: \(outcome.rawValue, privacy: .public)")
            return outcome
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
