import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct SpreadQuickArea: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Life area"
    static let defaultQuery = SpreadQuickAreaQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    static func id(profile: String, area: String) -> String { "\(profile.utf8.count):\(profile)\(area)" }
}

struct SpreadQuickAreaQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [SpreadQuickArea] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [SpreadQuickArea] {
        guard let context = SpreadCaptureDestinationSnapshot.read() else { return [] }
        return context.destinations.enumerated().map { index, area in
            SpreadQuickArea(id: SpreadQuickArea.id(profile: context.profileId, area: area.id),
                name: context.showNamesOnWidgets ? area.name : "Life area \(index + 1)")
        }
    }
}

struct SpreadQuickWidgetConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Quick Time"
    @Parameter(title: "Life area") var area: SpreadQuickArea?
}

private struct SpreadQuickEntry: TimelineEntry {
    let date: Date
    var context: SpreadCaptureDestinationSnapshot?
    var area: SpreadCaptureDestinationSnapshot.Destination?
    var pending = false
    var storageUnavailable = false
    var tracking = false
    let logIDs = [15: UUID(), 30: UUID(), 60: UUID()]
}

private struct SpreadQuickTimeline: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SpreadQuickEntry { SpreadQuickEntry(date: .now) }
    func snapshot(for configuration: SpreadQuickWidgetConfiguration, in context: Context) async -> SpreadQuickEntry {
        entry(configuration)
    }
    func timeline(for configuration: SpreadQuickWidgetConfiguration, in context: Context) async -> Timeline<SpreadQuickEntry> {
        let entry = entry(configuration)
        let nextDay = Calendar.current.dateInterval(of: .day, for: entry.date)?.end ?? entry.date.addingTimeInterval(3600)
        return Timeline(entries: [entry], policy: .after(nextDay))
    }

    private func entry(_ configuration: SpreadQuickWidgetConfiguration) -> SpreadQuickEntry {
        var entry = SpreadQuickEntry(date: .now)
        guard let context = SpreadCaptureDestinationSnapshot.read(), let id = configuration.area?.id,
              let area = context.destinations.first(where: { SpreadQuickArea.id(profile: context.profileId, area: $0.id) == id }) else {
            return entry
        }
        entry.context = context
        entry.area = area
        do {
            let inbox = try SpreadCaptureDestinationSnapshot.inbox()
            let session = try SpreadQuickTimeSessionStore(inbox: inbox).read(context.profileId)
            entry.tracking = session != nil && session?.phase != .pending
            entry.pending = try inbox.requests(for: context.profileId).contains {
                guard $0.destinationID == area.id else { return false }
                if case .calendarTask = $0.payload { return false }
                return true
            } || (session?.area == area.id && session?.phase == .pending)
        } catch { entry.storageUnavailable = true }
        return entry
    }
}

struct SpreadQuickTimeWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: SpreadCaptureDestinationSnapshot.widgetKind,
            intent: SpreadQuickWidgetConfiguration.self, provider: SpreadQuickTimeline()) { entry in
            SpreadQuickTimeWidgetView(entry: entry)
                .containerBackground(Color(uiColor: .secondarySystemBackground), for: .widget)
        }
        .configurationDisplayName("Quick Time")
        .description("See time left to spend and log time for one Life area.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct SpreadQuickTimeWidgetView: View {
    let entry: SpreadQuickEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let context = entry.context, let area = entry.area {
                Label(context.showNamesOnWidgets ? area.name : "Quick Time", systemImage: "clock")
                    .font(.subheadline.weight(.semibold)).lineLimit(2).privacySensitive()
                if entry.storageUnavailable {
                    Text("Open Spread to reconnect").font(.caption)
                } else if entry.pending {
                    Text("Time pending").font(.headline)
                    Text("Open Spread to finish saving.").font(.caption)
                } else if context.week == SpreadCaptureDestinationSnapshot.weekKey(entry.date) {
                    let balance = area.budgetSeconds - area.actualSeconds
                    Text(SpreadQuickTime.duration(balance)).font(.title2.weight(.semibold)).monospacedDigit().privacySensitive()
                    Text(balance < 0 ? "Over budget this week" : "Left to spend this week").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Open Spread to refresh your balance.").font(.caption)
                }
                Spacer(minLength: 0)
                if !entry.storageUnavailable {
                    HStack(spacing: 5) {
                        log(15, in: context, area: area.id)
                        if family == .systemMedium, !typeSize.isAccessibilitySize {
                            log(30, in: context, area: area.id)
                            log(60, in: context, area: area.id)
                            if !entry.tracking, !entry.pending {
                                Button(intent: SpreadStartQuickTimeIntent(context: context, area: area.id)) {
                                    Image(systemName: "play.fill").frame(minWidth: 44, minHeight: 44)
                                }.accessibilityLabel("Start tracking")
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                }
            } else {
                Label("Quick Time", systemImage: "clock").font(.headline)
                Text("Open Spread, then edit this widget to choose a Life area.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func log(_ minutes: Int, in context: SpreadCaptureDestinationSnapshot, area: String) -> some View {
        Button(intent: SpreadQuickLogIntent(context: context, area: area, minutes: minutes,
            id: entry.logIDs[minutes] ?? UUID(), displayedAt: entry.date)) {
            Text(minutes == 60 ? "+1h" : "+\(minutes)m").font(.subheadline.weight(.semibold))
                .monospacedDigit().frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Log \(minutes) minutes")
    }
}

struct SpreadQuickTimeLiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SpreadQuickTimeActivity.self) { context in
            VStack(alignment: .leading, spacing: 4) {
                header(context)
                controls(context)
            }
            .padding(14)
            .activityBackgroundTint(Color(uiColor: .secondarySystemBackground))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        header(context)
                        controls(context)
                    }.padding(.horizontal, 8)
                }
            } compactLeading: {
                Image(systemName: "clock").accessibilityLabel("Quick Time")
            } compactTrailing: {
                Image(systemName: statusIcon(context.state.phase)).accessibilityLabel(status(context.state.phase))
            } minimal: {
                Image(systemName: statusIcon(context.state.phase)).accessibilityLabel(status(context.state.phase))
            }
        }
    }

    private func statusIcon(_ phase: String) -> String {
        switch phase {
        case "paused": return "pause.circle"
        case "pending": return "tray.and.arrow.down"
        case "review": return "exclamationmark.circle"
        default: return "timer"
        }
    }

    private func status(_ phase: String) -> String {
        switch phase {
        case "paused": return "Paused"
        case "pending": return "Time pending. Open Spread to finish saving."
        case "review": return "Open Spread to review time"
        default: return "Tracking time"
        }
    }

    private func header(_ context: ActivityViewContext<SpreadQuickTimeActivity>) -> some View {
        HStack {
            Label(context.state.name, systemImage: "clock").font(.headline).lineLimit(2).privacySensitive()
            Spacer()
            Group {
                if let origin = context.state.elapsedOrigin {
                    Text(timerInterval: origin...Date.distantFuture, countsDown: false)
                } else { Text(SpreadQuickTime.duration(context.state.closedSeconds)) }
            }.font(.headline).monospacedDigit().fixedSize(horizontal: true, vertical: false)
        }
    }

    private func controls(_ context: ActivityViewContext<SpreadQuickTimeActivity>) -> some View {
        Group {
            if context.state.phase == "pending" || context.state.phase == "review" {
                Text(status(context.state.phase)).font(.subheadline).frame(minHeight: 44)
            } else {
                HStack {
                    let running = context.state.phase == "running"
                    action(running ? "Pause" : "Resume", running ? .pause : .resume, context: context)
                    Spacer(minLength: 4)
                    action("Save time", .save, context: context)
                }
            }
        }
    }

    private func action(_ title: String, _ change: SpreadQuickTimeSessionStore.Change,
                        context: ActivityViewContext<SpreadQuickTimeActivity>) -> some View {
        Button(intent: SpreadChangeQuickTimeIntent(attributes: context.attributes, revision: context.state.revision, action: change)) {
            Text(title).font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
        }.buttonStyle(.bordered)
    }
}
