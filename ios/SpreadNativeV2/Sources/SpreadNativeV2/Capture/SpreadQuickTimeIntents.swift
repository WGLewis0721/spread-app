#if os(iOS)
import ActivityKit
import AppIntents
import Foundation
import WidgetKit

enum SpreadQuickTime {
    static let changed = Notification.Name("spread.quickTime.changed")

    static func context(profile: String, generation: String, area: String) throws -> SpreadCaptureDestinationSnapshot {
        guard let context = SpreadCaptureDestinationSnapshot.read(), context.profileId == profile,
              context.generation == UUID(uuidString: generation), context.destinations.contains(where: { $0.id == area }) else {
            throw SpreadQuickTimeSession.Failure.staleDestination
        }
        return context
    }

    static func refresh() {
        WidgetCenter.shared.reloadTimelines(ofKind: SpreadCaptureDestinationSnapshot.widgetKind)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func duration(_ seconds: Int) -> String {
        let magnitude = abs(seconds)
        if magnitude < 60 { return "\(magnitude)s" }
        if magnitude < 3600 { return "\(magnitude / 60)m" }
        let remainder = (magnitude % 3600) / 60
        return remainder == 0 ? "\(magnitude / 3600)h" : "\(magnitude / 3600)h \(remainder)m"
    }

    static func fixed(_ minutes: Int, id: UUID, at date: Date, context: SpreadCaptureDestinationSnapshot, area: String) throws {
        let request = SpreadPendingCapture(id: id, profileID: context.profileId, destinationID: area,
            generation: context.generation, capturedAt: date, day: SpreadCaptureDestinationSnapshot.dayKey(date),
            payload: .fixedTime(minutes: minutes))
        _ = try SpreadCaptureDestinationSnapshot.inbox().capture(request)
        refresh()
    }
}

struct SpreadQuickLogIntent: AppIntent {
    static var title: LocalizedStringResource = "Log time in Spread"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Profile") var profile: String
    @Parameter(title: "Planner generation") var generation: String
    @Parameter(title: "Life area") var area: String
    @Parameter(title: "Minutes") var minutes: Int
    @Parameter(title: "Request") var request: String
    @Parameter(title: "Displayed at") var displayedAt: Date

    init() {}
    init(context: SpreadCaptureDestinationSnapshot, area: String, minutes: Int, id: UUID, displayedAt: Date) {
        profile = context.profileId
        generation = context.generation.uuidString
        self.area = area
        self.minutes = minutes
        request = id.uuidString
        self.displayedAt = displayedAt
    }

    func perform() async throws -> some IntentResult {
        let context = try SpreadQuickTime.context(profile: profile, generation: generation, area: area)
        guard let id = UUID(uuidString: request),
              SpreadCaptureDestinationSnapshot.dayKey(displayedAt) == SpreadCaptureDestinationSnapshot.dayKey(.now) else {
            throw SpreadQuickTimeSession.Failure.staleDestination
        }
        try SpreadQuickTime.fixed(minutes, id: id, at: displayedAt, context: context, area: area)
        return .result()
    }
}

struct SpreadQuickTimeActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let revision: Int
        let name: String
        let phase: String
        let elapsedOrigin: Date?
        let closedSeconds: Int
    }
    let session: UUID
    let profile: String
    let generation: UUID
    let area: String
}

@MainActor enum SpreadQuickTimeActivities {
    static func update(_ session: SpreadQuickTimeSession?, context: SpreadCaptureDestinationSnapshot, start: Bool = false) async {
        let activities = Activity<SpreadQuickTimeActivity>.activities
        guard let session else {
            for item in activities where item.attributes.profile == context.profileId {
                await item.end(nil, dismissalPolicy: .immediate)
            }
            return
        }
        let name = context.showNamesOnWidgets ? context.destinations.first(where: { $0.id == session.area })?.name : nil
        let state = SpreadQuickTimeActivity.ContentState(revision: session.revision, name: name ?? "Quick Time",
            phase: session.phase.rawValue, elapsedOrigin: session.elapsedOrigin, closedSeconds: Int(session.closedSeconds))
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity = activities.first(where: { $0.attributes.session == session.id && $0.activityState == .active }) {
            await activity.update(content)
        } else if start, ActivityAuthorizationInfo().areActivitiesEnabled {
            let attributes = SpreadQuickTimeActivity(session: session.id, profile: session.profile,
                generation: session.generation, area: session.area)
            _ = try? Activity.request(attributes: attributes, content: content)
        }
    }

    static func revoke(except profile: String?, generation: UUID?) async {
        for item in Activity<SpreadQuickTimeActivity>.activities {
            let otherProfile = item.attributes.profile != profile
            let retiredGeneration = generation.map { item.attributes.generation != $0 } ?? false
            if otherProfile || retiredGeneration { await item.end(nil, dismissalPolicy: .immediate) }
        }
    }
}

struct SpreadStartQuickTimeIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Start tracking in Spread"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Profile") var profile: String
    @Parameter(title: "Planner generation") var generation: String
    @Parameter(title: "Life area") var area: String

    init() {}
    init(context: SpreadCaptureDestinationSnapshot, area: String) {
        profile = context.profileId
        generation = context.generation.uuidString
        self.area = area
    }

    @MainActor func perform() async throws -> some IntentResult {
        let context = try SpreadQuickTime.context(profile: profile, generation: generation, area: area)
        guard let destination = context.destinations.first(where: { $0.id == area }) else {
            throw SpreadQuickTimeSession.Failure.staleDestination
        }
        let store = SpreadQuickTimeSessionStore(inbox: try SpreadCaptureDestinationSnapshot.inbox())
        let session = try store.start(destination, in: context)
        await SpreadQuickTimeActivities.update(session, context: context, start: true)
        SpreadQuickTime.refresh()
        return .result()
    }
}

struct SpreadChangeQuickTimeIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Change tracked time"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Profile") var profile: String
    @Parameter(title: "Planner generation") var generation: String
    @Parameter(title: "Life area") var area: String
    @Parameter(title: "Session") var sessionID: String
    @Parameter(title: "Session revision") var revision: Int
    @Parameter(title: "Action") var action: String

    init() {}
    init(attributes: SpreadQuickTimeActivity, revision: Int, action: SpreadQuickTimeSessionStore.Change) {
        profile = attributes.profile
        generation = attributes.generation.uuidString
        area = attributes.area
        sessionID = attributes.session.uuidString
        self.revision = revision
        self.action = action.rawValue
    }

    @MainActor func perform() async throws -> some IntentResult {
        let context = try SpreadQuickTime.context(profile: profile, generation: generation, area: area)
        let store = SpreadQuickTimeSessionStore(inbox: try SpreadCaptureDestinationSnapshot.inbox())
        guard let change = SpreadQuickTimeSessionStore.Change(rawValue: action),
              let session = try store.read(profile), session.id.uuidString == sessionID,
              session.generation == context.generation, session.revision == revision else { return .result() }
        do { try store.change(change, matching: session) }
        catch {
            await SpreadQuickTimeActivities.update(try? store.read(profile), context: context)
            SpreadQuickTime.refresh()
            throw error
        }
        await SpreadQuickTimeActivities.update(try store.read(profile), context: context)
        SpreadQuickTime.refresh()
        return .result()
    }
}
#endif
