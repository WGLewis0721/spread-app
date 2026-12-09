#if DEBUG && os(iOS)
import ActivityKit
import AppIntents
import Foundation
import os
import WidgetKit

/// Synthetic-only instrumentation. It neither reads profile data nor mutates the planner or V1 Focus.
struct SpreadCaptureProbeActivity: ActivityAttributes {
    enum ContentState: String, Codable, Hashable {
        case ready, recorded, storageUnavailable

        var label: String {
            switch self {
            case .ready: return "Ready for test action"
            case .recorded: return "Test action recorded"
            case .storageUnavailable: return "Test storage unavailable"
            }
        }
    }

    let id: UUID
}

enum SpreadCaptureRouteProbe {
    static let widgetKind = "SpreadCaptureRouteProbe"
    static let log = Logger(subsystem: "com.graymatter.spread.V2CaptureProbe", category: "entry")

    static func marker(for id: UUID?) throws -> URL {
        let group = "group.com.graymatter.spread"
        guard let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw Failure.unavailable
        }
        // One synthetic widget record and one record for the current synthetic activity.
        return groupURL.appendingPathComponent(id == nil ? "v2-probe-widget" : "v2-probe-activity")
    }

    static func recorded(_ id: UUID?) -> Bool {
        guard let url = try? marker(for: id), let record = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return record == (id?.uuidString ?? "widget")
    }

    static func write(_ id: UUID?) throws {
        try Data((id?.uuidString ?? "widget").utf8).write(to: marker(for: id), options: .atomic)
    }

    enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? { "Spread capture probe storage is unavailable." }
    }
}

struct SpreadWidgetRouteProbeIntent: AppIntent {
    static var title: LocalizedStringResource = "Test widget action"
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        SpreadCaptureRouteProbe.log.notice("Widget intent entered")
        try SpreadCaptureRouteProbe.write(nil)
        WidgetCenter.shared.reloadTimelines(ofKind: SpreadCaptureRouteProbe.widgetKind)
        return .result()
    }
}

struct SpreadActivityRouteProbeIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Test activity action"
    static var isDiscoverable: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Probe ID")
    var probeId: String

    init() {}
    init(id: UUID) { probeId = id.uuidString }

    @MainActor
    func perform() async throws -> some IntentResult {
        SpreadCaptureRouteProbe.log.notice("Live Activity intent entered")
        guard let activity = Activity<SpreadCaptureProbeActivity>.activities.first(where: {
            $0.attributes.id.uuidString == probeId && $0.activityState == .active
        }) else {
            SpreadCaptureRouteProbe.log.notice("No matching active synthetic activity")
            return .result()
        }
        let outcome: SpreadCaptureProbeActivity.ContentState
        do {
            try SpreadCaptureRouteProbe.write(activity.attributes.id)
            SpreadCaptureRouteProbe.log.notice("Synthetic activity marker recorded")
            outcome = .recorded
        } catch SpreadCaptureRouteProbe.Failure.unavailable {
            SpreadCaptureRouteProbe.log.error("Shared App Group container unavailable")
            outcome = .storageUnavailable
        } catch {
            SpreadCaptureRouteProbe.log.error("Synthetic activity marker could not be written")
            outcome = .storageUnavailable
        }
        await activity.update(ActivityContent(state: outcome, staleDate: nil))
        return .result()
    }
}

public enum SpreadCaptureProbeLauncher {
    @MainActor private static var started = false

    /// Launch explicitly using -SpreadV2StartCaptureProbe in the Debug scheme.
    @MainActor
    public static func startIfRequested() {
        guard !started, ProcessInfo.processInfo.arguments.contains("-SpreadV2StartCaptureProbe") else { return }
        started = true
        Task {
            for activity in Activity<SpreadCaptureProbeActivity>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                SpreadCaptureRouteProbe.log.notice("Live Activities disabled")
                return
            }
            do {
                _ = try Activity.request(
                    attributes: SpreadCaptureProbeActivity(id: UUID()),
                    content: ActivityContent(state: .ready, staleDate: nil)
                )
                SpreadCaptureRouteProbe.log.notice("Synthetic activity requested")
            } catch {
                // Avoid logging anything beyond the synthetic probe's categorical outcome.
                SpreadCaptureRouteProbe.log.error("Synthetic activity request failed")
            }
        }
    }
}
#endif
