#if DEBUG
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private struct ProbeEntry: TimelineEntry {
    let date: Date
    let recorded: Bool
}

private struct ProbeProvider: TimelineProvider {
    func placeholder(in context: Context) -> ProbeEntry { ProbeEntry(date: .now, recorded: false) }
    func getSnapshot(in context: Context, completion: @escaping (ProbeEntry) -> Void) {
        completion(ProbeEntry(date: .now, recorded: SpreadCaptureRouteProbe.recorded(nil)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ProbeEntry>) -> Void) {
        getSnapshot(in: context) { completion(Timeline(entries: [$0], policy: .never)) }
    }
}

struct SpreadCaptureProbeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SpreadCaptureRouteProbe.widgetKind, provider: ProbeProvider()) { entry in
            VStack(alignment: .leading) {
                Text("Capture probe").font(.headline)
                Text(entry.recorded ? "Test action recorded" : "Ready for test action").font(.caption)
                Button(intent: SpreadWidgetRouteProbeIntent()) {
                    Text("Test action").frame(minHeight: 44)
                }
            }
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Capture Route Probe")
        .description("Tests a synthetic V2 action.")
        .supportedFamilies([.systemSmall])
    }
}

struct SpreadCaptureProbeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SpreadCaptureProbeActivity.self) { context in
            VStack(alignment: .leading) {
                Text("Capture probe").font(.headline)
                controls(context)
            }
            .padding()
            .activityBackgroundTint(Color(uiColor: .systemBackground))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { controls(context) }
            } compactLeading: {
                Image(systemName: "clock").accessibilityLabel("Capture probe")
            } compactTrailing: {
                Image(systemName: context.state.actionRecorded ? "checkmark" : "circle")
                    .accessibilityLabel(context.state.actionRecorded ? "Recorded" : "Ready")
            } minimal: {
                Image(systemName: "clock").accessibilityLabel("Capture probe")
            }
        }
    }

    private func controls(_ context: ActivityViewContext<SpreadCaptureProbeActivity>) -> some View {
        HStack {
            Text(context.state.actionRecorded ? "Test action recorded" : "Ready for test action")
            Spacer()
            Button(intent: SpreadActivityRouteProbeIntent(id: context.attributes.id)) {
                Text("Test action").frame(minHeight: 44)
            }
        }
    }
}
#endif
