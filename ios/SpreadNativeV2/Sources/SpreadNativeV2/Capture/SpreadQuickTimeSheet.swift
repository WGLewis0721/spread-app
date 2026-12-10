#if os(iOS)
import SwiftUI

struct SpreadQuickTimeSheet: View {
    @ObservedObject var planner: LivePlanner
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("native.focus.showNameOutsideApp") private var showNames = false
    @State private var area = ""
    @State private var session: SpreadQuickTimeSession?
    @State private var notice: String?
    @State private var acting = false
    @State private var discard: SpreadPendingCapture?
    @State private var editing: LiveCaptureContext.History?
    @State private var undo: Correction?

    private struct Correction {
        let row: LiveCaptureContext.History
        let toSeconds: Int
        let context: LiveCaptureContext
    }

    init(planner: LivePlanner, area: String = "") {
        self.planner = planner
        _area = State(initialValue: area)
    }

    private var destinations: [SpreadCaptureDestinationSnapshot.Destination] { planner.captureContext?.destinations ?? [] }
    private var published: SpreadCaptureDestinationSnapshot? { SpreadCaptureDestinationSnapshot.read() }

    var body: some View {
        SpreadSheetStack {
            Form {
                if let notice {
                    Section { Text(notice).accessibilityAddTraits(.updatesFrequently) }
                        .listRowBackground(LifePalette.surface)
                }
                if let session { sessionSection(session) }
                if !destinations.isEmpty {
                    timeSection
                    if !area.isEmpty { history }
                }
                Section("Pending captures") {
                    if !planner.captureInboxAvailable {
                        Text("Shared capture storage is unavailable.").foregroundStyle(LifePalette.secondary)
                    } else if planner.pendingCaptures.isEmpty {
                        Text("No captures waiting to be saved.").foregroundStyle(LifePalette.secondary)
                    }
                    ForEach(planner.pendingCaptures, id: \.id) { item in pendingRow(item) }
                    if !planner.pendingCaptures.isEmpty || !planner.captureInboxAvailable {
                        Button("Retry pending captures") { perform { await reload() } }
                            .frame(minHeight: Spread.minimumTarget)
                    }
                }
                .listRowBackground(LifePalette.surface)
            }
            .navigationTitle("Quick Time and imports")
            .navigationBarTitleDisplayMode(.inline)
            .lifeSheetListSurface()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.frame(minHeight: 44) } }
            .disabled(acting)
        }
        .task { await reload() }
        .sheet(item: $editing) { row in
            TimeCorrectionSheet(row: row) { seconds in
                guard let context = planner.captureContext else { return false }
                let corrected = await planner.correctActualTime(row, from: row.seconds, to: seconds, revision: row.revision, context: context)
                if corrected {
                    undo = Correction(row: row, toSeconds: seconds, context: context)
                    await reload()
                }
                return corrected
            }
        }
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
            }
            .pickerStyle(.navigationLink)
            .frame(minHeight: 44)
            .accessibilityIdentifier("quick-time-area")
            if let destination = destinations.first(where: { $0.id == area }) {
                let balance = destination.budgetSeconds - destination.actualSeconds
                let toPlace = destination.budgetSeconds - destination.placedSeconds
                timeValue("Actual time", seconds: destination.actualSeconds)
                    .accessibilityIdentifier("quick-time-actual-total")
                timeValue(balance < 0 ? "Over budget" : "Left to spend", seconds: balance)
                timeValue(toPlace < 0 ? "Placed over budget" : "Left to place", seconds: toPlace)
                logControls(destination)
                if session == nil {
                    Button {
                        perform {
                            guard let published else { return }
                            let store = SpreadQuickTimeSessionStore(inbox: try SpreadCaptureDestinationSnapshot.inbox())
                            let started = try store.start(destination, in: published)
                            session = started
                            await SpreadQuickTimeActivities.update(started, context: published, start: true)
                            SpreadQuickTime.refresh()
                        }
                    } label: {
                        Label("Start tracking", systemImage: "play.fill")
                            .frame(maxWidth: .infinity, minHeight: Spread.minimumTarget)
                    }
                    .buttonStyle(SpreadRefinedControlStyle(prominent: true))
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("quick-time-start")
                }
            }
        }
        .listRowBackground(LifePalette.surface)
    }

    private func logControls(_ destination: SpreadCaptureDestinationSnapshot.Destination) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: Spread.space2))
            : AnyLayout(HStackLayout(spacing: Spread.space2))
        return VStack(alignment: .leading, spacing: Spread.space2) {
            Text("Log time").font(.subheadline.weight(.semibold)).foregroundStyle(LifePalette.ink)
            layout {
                ForEach([15, 30, 60], id: \.self) { minutes in
                    Button { log(minutes, in: destination) } label: {
                        Text("\(minutes) min")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: Spread.minimumTarget)
                    }
                    .buttonStyle(SpreadRefinedControlStyle(usesLifePalette: true))
                    .accessibilityLabel("Log \(minutes) minutes")
                    .accessibilityIdentifier("quick-time-log-\(minutes)")
                }
            }
        }
        .padding(.vertical, Spread.space1)
    }

    private func timeValue(_ title: String, seconds: Int) -> some View {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .full
        let spoken = formatter.string(from: TimeInterval(abs(seconds))) ?? SpreadQuickTime.duration(seconds)
        return LabeledContent(title) {
            Text(SpreadQuickTime.duration(seconds)).monospacedDigit().foregroundStyle(LifePalette.ink)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spoken)
    }

    private var history: some View {
        let entries = (planner.captureContext?.history ?? []).filter { $0.roleId == area }
        return Section("Recent actual time") {
            if let undo {
                Button("Undo time correction") {
                    perform {
                        let confirmed = await planner.correctActualTime(undo.row, from: undo.toSeconds, to: undo.row.seconds,
                            revision: undo.row.revision + 1, context: undo.context)
                        if confirmed { self.undo = nil; await reload() }
                        else { notice = "The correction couldn’t be undone. Check the latest entry and try again." }
                    }
                }.frame(minHeight: 44)
            }
            if !area.isEmpty, entries.isEmpty { Text("No time logged yet.").foregroundStyle(LifePalette.secondary) }
            ForEach(entries) { entry in
                Button { editing = entry } label: {
                    let label = PlannerDates.label(PlannerDates.date(entry.day), pattern: "MMM d, yyyy")
                    timeValue(label, seconds: entry.seconds).frame(minHeight: 44)
                }.accessibilityHint("Edit logged time")
            }
        }
        .listRowBackground(LifePalette.surface)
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
            case .pending: Text("Time captured. Waiting for the planner to confirm the save.").foregroundStyle(LifePalette.secondary)
            case .review:
                Text("The device clock changed. You can save previously verified time or discard the session.")
                sessionButton("Save verified time", .saveClosed, session: session)
            }
            if session.phase == .paused || session.phase == .running { sessionButton("Save time", .save, session: session) }
            if session.phase != .pending { sessionButton("Discard session", .discard, session: session) }
        }
        .listRowBackground(LifePalette.surface)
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
            let id = UUID()
            try SpreadQuickTime.fixed(minutes, id: id, at: .now, context: published, area: destination.id)
            await reload()
            notice = planner.hasConfirmedCapture(id) ? "Time saved." : "Time captured. Waiting for Spread to confirm the save."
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
        }.frame(minHeight: 44).accessibilityIdentifier("quick-time-\(change.rawValue)")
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

private struct TimeCorrectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let row: LiveCaptureContext.History
    let save: (Int) async -> Bool
    @State private var seconds: String
    @State private var failed = false
    @State private var saving = false

    init(row: LiveCaptureContext.History, save: @escaping (Int) async -> Bool) {
        self.row = row
        self.save = save
        _seconds = State(initialValue: String(row.seconds))
    }

    var body: some View {
        SpreadSheetStack {
            Form {
                LabeledContent("Day", value: row.day)
                    .listRowBackground(LifePalette.surface)
                TextField("Actual seconds", text: $seconds)
                    .keyboardType(.numberPad).frame(minHeight: Spread.minimumTarget)
                    .listRowBackground(LifePalette.surface)
                if failed { Text("The correction couldn’t be confirmed. Check the entry or retry.").listRowBackground(LifePalette.surface) }
            }
            .lifeSheetListSurface()
            .navigationTitle("Edit actual time")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.frame(minHeight: 44) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let value = Int(seconds), (0...90_000).contains(value) else { return }
                        saving = true
                        Task { @MainActor in
                            let confirmed = await save(value)
                            saving = false
                            if confirmed { dismiss() } else { failed = true }
                        }
                    }.frame(minHeight: 44)
                        .disabled(saving || Int(seconds).map { !(0...90_000).contains($0) || $0 == row.seconds } != false)
                }
            }
        }.interactiveDismissDisabled(saving)
    }
}
#endif
