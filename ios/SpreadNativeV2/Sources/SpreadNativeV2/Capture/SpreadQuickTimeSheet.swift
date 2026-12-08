#if os(iOS)
import SwiftUI

struct SpreadQuickTimeSheet: View {
    @ObservedObject var planner: LivePlanner
    @Environment(\.dismiss) private var dismiss
    @AppStorage("native.focus.showNameOutsideApp") private var showNames = false
    @State private var area = ""
    @State private var session: SpreadQuickTimeSession?
    @State private var notice: String?
    @State private var acting = false
    @State private var discard: SpreadPendingCapture?

    private var destinations: [SpreadCaptureDestinationSnapshot.Destination] { planner.captureContext?.destinations ?? [] }
    private var published: SpreadCaptureDestinationSnapshot? { SpreadCaptureDestinationSnapshot.read() }

    var body: some View {
        NavigationStack {
            Form {
                if let notice { Section { Text(notice).accessibilityAddTraits(.updatesFrequently) } }
                if let session { sessionSection(session) }
                if !destinations.isEmpty { timeSection }
                Section("Pending captures") {
                    if !planner.captureInboxAvailable {
                        Text("Shared capture storage is unavailable.").foregroundStyle(.secondary)
                    } else if planner.pendingCaptures.isEmpty {
                        Text("No captures waiting to be saved.").foregroundStyle(.secondary)
                    }
                    ForEach(planner.pendingCaptures, id: \.id) { item in pendingRow(item) }
                    Button("Retry pending captures") { perform { await reload() } }.frame(minHeight: 44)
                }
            }
            .navigationTitle("Quick Time and imports")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(LifePalette.canvas)
            .tint(Spread.accent)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.frame(minHeight: 44) } }
            .disabled(acting)
        }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: SpreadQuickTime.changed)) { _ in readSession() }
        .confirmationDialog("Remove pending capture?", isPresented: Binding(get: { discard != nil }, set: { if !$0 { discard = nil } })) {
            Button("Remove from inbox", role: .destructive) {
                guard let discard else { return }
                if !planner.discardCapture(discard) { notice = "The capture couldn’t be removed. Try again." }
                readSession()
                self.discard = nil
            }
        } message: { Text("If the planner already saved this capture, removing it from the inbox won’t remove that entry.") }
    }

    private var timeSection: some View {
        Section("This week") {
            Picker("Life area", selection: $area) {
                Text("Choose an area").tag("")
                ForEach(destinations) { destination in Text(destination.name).tag(destination.id) }
            }.frame(minHeight: 44)
            if let destination = destinations.first(where: { $0.id == area }) {
                let balance = destination.budgetSeconds - destination.actualSeconds
                LabeledContent("Actual time", value: SpreadQuickTime.duration(destination.actualSeconds))
                LabeledContent(balance < 0 ? "Over budget" : "Left to spend", value: SpreadQuickTime.duration(balance))
                ForEach([15, 30, 60], id: \.self) { minutes in
                    Button("Log \(minutes) minutes") { log(minutes, in: destination) }.frame(minHeight: 44)
                }
                if session == nil {
                    Button("Start tracking") {
                        perform {
                            guard let published else { return }
                            let store = SpreadQuickTimeSessionStore(inbox: try SpreadCaptureDestinationSnapshot.inbox())
                            let started = try store.start(destination, in: published)
                            session = started
                            await SpreadQuickTimeActivities.update(started, context: published, start: true)
                            SpreadQuickTime.refresh()
                        }
                    }.frame(minHeight: 44)
                }
            }
        }
    }

    private func sessionSection(_ session: SpreadQuickTimeSession) -> some View {
        Section("Tracked session") {
            Text(destinations.first(where: { $0.id == session.area })?.name ?? "Life area unavailable")
            Group {
                if let origin = session.elapsedOrigin { Text(timerInterval: origin...Date.distantFuture, countsDown: false) }
                else { Text(SpreadQuickTime.duration(Int(session.closedSeconds))) }
            }.font(.title2).monospacedDigit()
            switch session.phase {
            case .running: sessionButton("Pause", .pause, session: session)
            case .paused: sessionButton("Resume", .resume, session: session)
            case .pending: Text("Time captured. Waiting for the planner to confirm the save.").foregroundStyle(.secondary)
            case .review:
                Text("The device clock changed. You can save previously verified time or discard the session.")
                sessionButton("Save verified time", .saveClosed, session: session)
            }
            if session.phase == .paused || session.phase == .running { sessionButton("Save time", .save, session: session) }
            if session.phase != .pending { sessionButton("Discard session", .discard, session: session) }
        }
    }

    private func pendingRow(_ item: SpreadPendingCapture) -> some View {
        VStack(alignment: .leading, spacing: Spread.space1) {
            switch item.payload {
            case let .calendarTask(summary, _, _): Text(summary).font(.subheadline.weight(.semibold))
            case let .fixedTime(minutes): Text("\(minutes) min captured").font(.subheadline.weight(.semibold))
            case .trackedTime: Text("Tracked time captured").font(.subheadline.weight(.semibold))
            }
            if planner.capturesNeedingDestination.contains(item.id) {
                Menu("Choose another Life area") {
                    ForEach(destinations) { destination in
                        Button(destination.name) {
                            perform {
                                let accepted = await planner.reassignCapture(item, to: destination.id, showNames: showNames)
                                if !accepted {
                                    notice = "The destination couldn’t be changed. Try again."
                                }
                                readSession()
                            }
                        }
                    }
                }.frame(minHeight: 44)
            } else if let generation = planner.captureContext?.generation, item.generation != generation {
                Text("This capture belongs to an earlier version of the plan.").font(.caption)
            }
            Button("Remove from inbox", role: .destructive) { discard = item }.frame(minHeight: 44)
        }
    }

    private func log(_ minutes: Int, in destination: SpreadCaptureDestinationSnapshot.Destination) {
        perform {
            guard let published else { return }
            try SpreadQuickTime.fixed(minutes, id: UUID(), at: .now, context: published, area: destination.id)
            await reload()
            notice = "Time captured. Check Actual time and Pending captures for the result."
        }
    }

    private func sessionButton(_ title: String, _ change: SpreadQuickTimeSessionStore.Change, session: SpreadQuickTimeSession) -> some View {
        Button(title, role: change == .discard ? .destructive : nil) {
            perform {
                let inbox = try SpreadCaptureDestinationSnapshot.inbox()
                let store = SpreadQuickTimeSessionStore(inbox: inbox)
                let next = try store.change(change, matching: session)
                if let published { await SpreadQuickTimeActivities.update(next, context: published) }
                SpreadQuickTime.refresh()
                await reload()
            }
        }.frame(minHeight: 44)
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !acting else { return }
        acting = true
        notice = nil
        Task { @MainActor in
            defer { acting = false }
            do { try await action() }
            catch { notice = (error as? SpreadQuickTimeSession.Failure)?.errorDescription ?? "Couldn’t update time. Try again in Spread."; readSession() }
        }
    }

    private func reload() async {
        await planner.reconcileCaptures(showNames: showNames)
        if !destinations.contains(where: { $0.id == area }) { area = destinations.count == 1 ? destinations[0].id : "" }
        readSession()
    }

    private func readSession() {
        guard let profile = planner.state?.envelope.profileId, let inbox = try? SpreadCaptureDestinationSnapshot.inbox() else {
            session = nil
            return
        }
        session = try? SpreadQuickTimeSessionStore(inbox: inbox).read(profile)
    }
}
#endif
