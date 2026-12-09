import SwiftUI
import UIKit

final class CalendarShareController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        guard let context = extensionContext else { return }
        let items = context.inputItems.compactMap { $0 as? NSExtensionItem }
        let providers = items.flatMap { $0.attachments ?? [] }
        let sheet = CalendarShareSheet(providers: providers, finish: { saved in
            if saved { context.completeRequest(returningItems: nil) }
            else { context.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)) }
        })
        let host = UIHostingController(rootView: sheet)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
    }
}

private struct CalendarShareSheet: View {
    let providers: [NSItemProvider]
    let finish: (Bool) -> Void
    @State private var destinations: SpreadCaptureDestinationSnapshot?
    @State private var events: [SpreadCalendarEvent] = []
    @State private var selected: SpreadCalendarEvent?
    @State private var summary = ""
    @State private var destination = ""
    @State private var estimate: Int?
    @State private var day = Date.now
    @State private var loading = true
    @State private var captured = false
    @State private var problem: String?
    @FocusState private var editingTitle: Bool

    private let estimates = [15, 30, 45, 60, 90, 120, 180, 240, 480]
    private var normalizedSummary: String {
        summary.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        NavigationStack {
            Group {
                if captured {
                    ContentUnavailableView("Import captured", systemImage: "checkmark.circle",
                        description: Text("Open Spread to finish adding this task to your plan."))
                } else if loading {
                    ProgressView("Reading calendar event")
                } else if let selected {
                    Form {
                        if let problem { Section { Label(problem, systemImage: "exclamationmark.circle") } }
                        Section("Task") {
                            TextField("One-line summary", text: $summary)
                                .focused($editingTitle)
                                .submitLabel(.done)
                                .onSubmit { editingTitle = false }
                                .frame(minHeight: 44)
                            NavigationLink {
                                CalendarShareDestinationPicker(areas: destinations?.destinations ?? [], selected: $destination)
                            } label: {
                                LabeledContent("Life area", value: destinations?.destinations.first(where: { $0.id == destination })?.name ?? "Choose an area")
                            }
                            .frame(minHeight: 44)
                            DatePicker("Plan week", selection: $day, displayedComponents: .date)
                                .frame(minHeight: 44)
                            Picker("Estimate", selection: $estimate) {
                                Text("Set later").tag(Int?.none)
                                ForEach(estimates, id: \.self) { minutes in Text("\(minutes) min").tag(Optional(minutes)) }
                            }
                            .frame(minHeight: 44)
                        }
                        Section("Event details in Notes") {
                            Text(selected.notes).textSelection(.enabled)
                        }
                        if events.count > 1 {
                            Button("Choose another event") { self.selected = nil }
                                .frame(minHeight: 44)
                        }
                    }
                } else if !events.isEmpty {
                    List(events, id: \.uid) { event in
                        Button { select(event) } label: {
                            Text(event.summary).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                } else {
                    ContentUnavailableView("Calendar import unavailable", systemImage: "calendar.badge.exclamationmark",
                        description: Text(problem ?? "Share a supported calendar file to try again."))
                }
            }
            .navigationTitle("Add to Spread")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !captured { Button("Cancel") { finish(false) }.frame(minHeight: 44) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if captured { Button("Done") { finish(true) }.frame(minHeight: 44) }
                    else if selected != nil {
                        Button("Save", action: capture)
                            .frame(minHeight: 44)
                            .disabled(destination.isEmpty || normalizedSummary.isEmpty || normalizedSummary.utf8.count > 4096)
                    }
                }
            }
        }
        .task {
            guard loading else { return }
            defer { loading = false }
            guard let context = SpreadCaptureDestinationSnapshot.read(), !context.destinations.isEmpty else {
                problem = "Open Spread and choose a local profile with a Life area, then share the event again."
                return
            }
            destinations = context
            guard providers.count == 1, let provider = providers.first else {
                problem = "Share one calendar file at a time."
                return
            }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            do {
                let contents = try await SpreadCalendarProvider.inspect(provider, in: directory)
                guard !Task.isCancelled else { return }
                events = contents.events
                if events.count == 1, let event = events.first { select(event) }
            } catch {
                problem = "Spread couldn’t read this calendar file. Try sharing a single event as an .ics file."
            }
        }
    }

    private func select(_ event: SpreadCalendarEvent) {
        selected = event
        summary = event.summary
        estimate = nil
        let start: String
        switch event.timing {
        case let .allDay(date, _): start = date
        case let .timed(date, _, _, _): start = String(date.prefix(10))
        }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.dateFormat = "yyyy-MM-dd"
        day = format.date(from: start) ?? .now
        problem = nil
    }

    private func capture() {
        guard !captured, let selected, let context = destinations,
              let fresh = SpreadCaptureDestinationSnapshot.read(), fresh.profileId == context.profileId,
              fresh.generation == context.generation, fresh.destinations.contains(where: { $0.id == destination }) else {
            problem = "The Life destination changed. Return to Spread, then share the event again."
            return
        }
        do {
            let pending = SpreadPendingCapture(id: UUID(), profileID: fresh.profileId, destinationID: destination,
                generation: fresh.generation, capturedAt: .now, day: SpreadCaptureDestinationSnapshot.dayKey(day),
                payload: .calendarTask(summary: normalizedSummary, notes: selected.notes, estimateMinutes: estimate))
            _ = try SpreadCaptureDestinationSnapshot.inbox().capture(pending)
            captured = true
        } catch {
            problem = "The import couldn’t be captured. Open Spread to check pending captures, then try again."
        }
    }
}

private struct CalendarShareDestinationPicker: View {
    let areas: [SpreadCaptureDestinationSnapshot.Destination]
    @Binding var selected: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let matches = areas.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
        List(matches) { area in
            Button {
                selected = area.id
                dismiss()
            } label: {
                HStack {
                    Text(area.name)
                    Spacer()
                    if selected == area.id { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
                .frame(minHeight: 44)
            }
            .accessibilityAddTraits(selected == area.id ? [.isSelected] : [])
        }
        .overlay {
            if matches.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .navigationTitle("Life area")
        .searchable(text: $query, prompt: "Search Life areas")
    }
}
