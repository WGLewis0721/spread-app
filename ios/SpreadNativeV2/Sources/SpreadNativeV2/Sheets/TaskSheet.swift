#if os(iOS)
import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import QuickLook
import CryptoKit

// MARK: Rich task content (wire shape of `TaskContent` in src/lib/spread/model.ts)

/// The four content kinds the native editor can write. Any other kind is shown read-only and never re-sent,
/// so a newer or unknown block is preserved in the store rather than downgraded here.
private let editableKinds: Set<String> = ["notes", "outline", "table", "photo", "file"]

/// The task sheet (`TaskSheet` in task-sheet.tsx): the title, the rich blocks (Notes, Outline, Table, Photo) with
/// their remove controls, the Add menu of formats, and Delete. Content is read with `readTaskContent` and saved with
/// `setTaskContent` after each change; the store's acknowledgement is what the sheet shows.
struct TaskSheet: View {
    @ObservedObject var planner: LivePlanner
    let roleId: String
    let taskId: String
    var lifeMode = true
    var guideDone: (() -> Void)? = nil
    @AppStorage("native.life.touchFeedback") private var lifeTouchFeedback = true

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var title = ""
    @State private var content = NativeTaskContent()
    @State private var loaded = false
    @State private var originProfile: String?
    @State private var originWeek: String?
    @State private var baseContent = NativeTaskContent()
    @State private var baseTitle = ""
    @State private var conflictingDraft: PendingDraft?
    @State private var expandedNote: String?
    @State private var showFormats = false
    @State private var saveTask: Task<Void, Never>?
    // A revision is acknowledged only after the real planner store commits its content.
    // A dismissed sheet waits for any in-flight debounce before flushing the final revision.
    @State private var contentRevision = 0
    @State private var savedContentRevision = 0
    @State private var finishing = false
    @State private var photoPick: PhotosPickerItem?
    @State private var confirmDelete = false
    @State private var importingFile = false
    @State private var previewURL: URL?
    @State private var attachmentError: String?
    /// Which rich-content field has the keyboard. Only set when the user adds a line, row or column.
    @FocusState private var focusedField: String?

    private var task: PlannerTask? {
        if let originProfile, planner.state?.envelope.profileId != originProfile { return nil }
        if let originWeek, planner.snapshot?.weekKey != originWeek { return nil }
        return planner.snapshot?.tasks.first { $0.id == taskId }
    }
    private var supported: Bool { content.blocks.allSatisfy { editableKinds.contains($0.type) && ($0.richText == nil || $0.richText?.version == 1) && !($0.preserved["richText"] != nil && $0.richText == nil) } }

    var body: some View {
        SpreadSheetStack {
            Group {
                if let task {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Spread.space5) {
                            taskHeader(task)
                            TextField("Task title", text: $title, prompt: Spread.fieldPrompt("Task title"), axis: .vertical)
                                .font(.system(.title2, weight: .bold))
                                .padding(.vertical, 10)
                                .frame(minHeight: 52)
                                .lineLimit(1...4)
                                .submitLabel(.done)
                                .onSubmit { commitTitle() }
                                .accessibilityLabel("Task title")
                                .accessibilityIdentifier("task-editor")
                            if lifeMode { taskEstimateControl(task) }
                            if lifeMode, let draft = conflictingDraft {
                                VStack(alignment: .leading, spacing: Spread.space2) {
                                    Text("This task changed after an earlier draft was saved on this iPhone.")
                                    Button("Restore saved draft") {
                                        title = draft.title
                                        content = draft.content
                                        conflictingDraft = nil
                                        scheduleSave()
                                    }
                                    .frame(minHeight: Spread.minimumTarget, alignment: .leading)
                                    Button("Keep current task") {
                                        conflictingDraft = nil
                                        if let key = draftKey { UserDefaults.standard.removeObject(forKey: key) }
                                    }
                                    .frame(minHeight: Spread.minimumTarget, alignment: .leading)
                                }.font(.subheadline)
                            }
                            if !loaded {
                                ProgressView("Opening task content…")
                            } else if !supported {
                                Text("This content requires a newer version of Spread. It will be preserved.")
                                    .font(Spread.footnote).foregroundStyle(LifePalette.secondary)
                            } else if let note = expandedNote, let block = content.blocks.first(where: { $0.id == note }) {
                                expandedNotes(block)
                            } else {
                                ForEach(content.blocks) { block in
                                    blockSection(block)
                                }
                                formatMenu
                            }
                            if expandedNote == nil {
                                Button(role: .destructive) { confirmDelete = true } label: {
                                    HStack(spacing: Spread.space2) {
                                        SpreadIcon(name: "icon-trash", size: 22, original: true)
                                        Text("Delete task").font(.system(.subheadline, weight: .semibold))
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                }
                                .accessibilityIdentifier("delete-task")
                                .padding(.top, Spread.space2)
                            }
                        }
                        .disabled(guideDone != nil)
                        .padding(Spread.space5)
                    }
                    // The rich-content Add control can sit below the keyboard.
                    // Dismiss on an intentional scroll so it stays reachable
                    // without ending the task editing session.
                    .scrollDismissesKeyboard(.immediately)
                    .onAppear { title = task.text }
                    // Adopt a changed stored title only while the field still shows the previous stored one. If the user
                    // has typed since (for example after a submit), the acknowledgement of an earlier edit must not
                    // overwrite those characters.
                    .onChange(of: task.text) { old, new in if title == old { title = new } }
                } else {
                    // A missing task is not a completed one, so the glyph is a removed day, not a check mark.
                    ContentUnavailableView("This task is no longer in the plan.", systemImage: "calendar.badge.minus",
                                           description: Text("It may have been deleted or moved. Tap Done to return to the plan."))
                }
            }
            .firstWeekInstruction(guideDone == nil ? nil : "Here are your task details. Tap Done to finish.")
            .navigationTitle("Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // An editor that saves as it goes dismisses with a trailing Done, like every other sheet.
                ToolbarItem(placement: .confirmationAction) {
                    Button { if let guideDone { guideDone() } else { finishEditing() } } label: { Text("Done").tapTarget() }
                        .accessibilityIdentifier("task-sheet-done")
                        .firstWeekSpotlight(guideDone == nil ? nil : true, radius: 22)
                }
            }
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { importManagedFile(url) }
            else if case .failure = result { attachmentError = "This file could not be added. Try again or choose another file." }
        }
        .quickLookPreview($previewURL)
        .interactiveDismissDisabled(lifeMode && (contentRevision > savedContentRevision || title != task?.text))
        .alert("File unavailable", isPresented: Binding(get: { attachmentError != nil }, set: { if !$0 { attachmentError = nil } })) {
            Button("OK") { attachmentError = nil }
        } message: { Text(attachmentError ?? "") }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task { await load() }
        .onDisappear { saveOnDismiss() }
        .onChange(of: title) { _, _ in cacheDraft() }
        // A sheet remains presented when the app leaves the foreground; onDisappear
        // does not run. Flush before suspension, while the local bridge is active.
        .onChange(of: scenePhase) { _, phase in
            if phase == .inactive { saveOnDismiss() }
        }
        .onChange(of: planner.details[taskId]) { _, value in
            if let value, !loaded { finishLoading(value) }
        }
        .onChange(of: photoPick) { _, item in
            guard let item else { return }
            Task { await addPhoto(item) }
        }
        .confirmationDialog("Delete this task?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete task", role: .destructive) {
                Task {
                    if await planner.send(["type": "deleteTask", "roleId": roleId, "taskId": taskId]) { dismiss() }
                }
            }
        } message: {
            // Tells the person where the task goes, so Recently Deleted is the recovery path they can find.
            Text("It moves to Recently Deleted and can be restored for 30 days.")
        }
    }

    // MARK: Life estimates (week-local task data, not an hour reservation)

    private func taskEstimateControl(_ task: PlannerTask) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Menu {
                Button("No estimate") { setEstimate(nil) }
                ForEach([15, 30, 45, 60, 90, 120, 180, 240, 480], id: \.self) { minutes in
                    Button("\(minutes) minutes") { setEstimate(minutes) }
                }
            } label: {
                HStack(spacing: Spread.space2) {
                    SpreadIcon(name: "lucide-clock", size: 19)
                    Text(task.estimateMinutes.map { "Estimated time: \($0) min" } ?? "Add time estimate")
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: Spread.minimumTarget)
                .padding(.horizontal, Spread.space3)
                .background(LifePalette.fill, in: RoundedRectangle(cornerRadius: Spread.radiusControl))
            }
            .accessibilityIdentifier("task-estimate")
            Text("Estimates help you plan; they don't reserve hours on a day.")
                .font(.caption).foregroundStyle(LifePalette.secondary)
        }
    }

    private func setEstimate(_ minutes: Int?) {
        Task {
            _ = await planner.send(["type": "setTaskEstimate", "roleId": roleId,
                                     "taskId": taskId, "minutes": minutes as Any? ?? NSNull()])
        }
    }

    // MARK: Header

    /// Whose task this is, where it sits this week, and a one-tap completion. The same store command as the
    /// checkbox in the list, so the haptic is felt only after the store has acknowledged it.
    @ViewBuilder private func taskHeader(_ task: PlannerTask) -> some View {
        if let role = planner.snapshot?.roles.first(where: { $0.id == roleId }) {
            HStack(spacing: Spread.space3) {
                RoleBadge(category: role.category == "custom" ? nil : role.category, color: role.color, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(role.name).font(.system(.headline, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Text(placementText(task)).font(.system(.footnote)).foregroundStyle(LifePalette.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button {
                    Task { await planner.send(["type": "toggleTask", "roleId": roleId, "taskId": taskId], completionHaptic: !task.done && (!lifeMode || lifeTouchFeedback)) }
                } label: {
                    HStack(spacing: 6) {
                        SpreadIcon(name: task.done ? "lucide-circle-check" : "lucide-circle", size: 22)
                        if !typeSize.isAccessibilitySize { Text(task.done ? "Done" : "Mark done") }
                    }
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(task.done ? Spread.onAccent : Spread.accent)
                    .padding(.horizontal, 14).frame(minHeight: Spread.minimumTarget)
                    .spreadChip(selected: task.done, usesLifePalette: true)
                }
                .buttonStyle(.spreadPress)
                .accessibilityLabel(task.done ? "Mark not done" : "Mark done")
                .accessibilityIdentifier("task-sheet-complete")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .spreadCard(edge: Color(hex: role.color), usesLifePalette: true)
        }
    }

    private func placementText(_ task: PlannerTask) -> String {
        guard let allocationId = task.allocationId,
              let allocation = planner.snapshot?.allocations.first(where: { $0.id == allocationId }) else {
            return "Not placed on a day"
        }
        let scope = "Life area"
        return PlannerDates.label(PlannerDates.date(allocation.day), pattern: "EEEE, MMM d") + " · " + SpreadHours.text(allocation.hours) + "h for this " + scope
    }

    // MARK: Loading and saving

    private func load() async {
        originProfile = planner.state?.envelope.profileId
        originWeek = planner.snapshot?.weekKey
        if await planner.send(["type": "readTaskContent", "roleId": roleId, "taskId": taskId]), let value = planner.details[taskId] {
            if !loaded { finishLoading(value) }
        }
    }

    private struct PendingDraft: Codable {
        let title: String
        let content: NativeTaskContent
        let baseTitle: String
        let baseContent: NativeTaskContent
    }
    private var draftKey: String? {
        guard let originProfile, let originWeek else { return nil }
        let identity = [originProfile, originWeek, taskId].joined(separator: "\u{0}")
        return "native.life.taskDraft." + SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func cacheDraft() {
        guard guideDone == nil, lifeMode, loaded, supported, conflictingDraft == nil, let key = draftKey else { return }
        let draft = PendingDraft(title: title, content: content, baseTitle: baseTitle, baseContent: baseContent)
        if let data = try? JSONEncoder().encode(draft) { UserDefaults.standard.set(data, forKey: key) }
    }
    private func finishLoading(_ value: NativeTaskContent) {
        baseContent = value
        baseTitle = task?.text ?? title
        content = value
        loaded = true
        guard guideDone == nil, lifeMode, let key = draftKey, let data = UserDefaults.standard.data(forKey: key),
              let draft = try? JSONDecoder().decode(PendingDraft.self, from: data) else { return }
        guard draft.baseContent == value, draft.baseTitle == baseTitle else {
            conflictingDraft = draft
            return
        }
        title = draft.title
        content = draft.content
        if content != value { scheduleSave() }
    }

    /// Store acknowledgements, not the debounce timer, determine whether content is saved.
    private func persistContent(_ draft: NativeTaskContent) async -> Bool {
        guard task != nil, planner.state?.envelope.profileId == originProfile, planner.snapshot?.weekKey == originWeek else { return false }
        guard let encoded = try? JSONEncoder().encode(draft),
              let object = try? JSONSerialization.jsonObject(with: encoded) else { return false }
        let accepted = await planner.send(["type": "setTaskContent", "roleId": roleId, "taskId": taskId, "content": object])
        if accepted { baseContent = draft; cacheDraft() }
        return accepted
    }

    /// Serialize debounced edits, so an older send cannot finish after a newer one and
    /// replace the latest notes, outline or table cells with stale content.
    private func scheduleSave() {
        guard loaded, supported else { return }
        cacheDraft()
        contentRevision += 1
        let revision = contentRevision
        let snapshot = content
        let preceding = saveTask
        preceding?.cancel()
        saveTask = Task {
            await preceding?.value
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            guard await persistContent(snapshot) else { return }
            if contentRevision == revision { savedContentRevision = revision }
        }
    }

    /// Done waits for the earlier write and flushes the final revision before leaving.
    /// A failed store acknowledgement keeps the sheet open for retry.
    private func finishEditing() {
        guard !finishing else { return }
        finishing = true
        let preceding = saveTask
        preceding?.cancel()
        let draft = content
        let revision = contentRevision
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            await preceding?.value
            if loaded && supported && revision > savedContentRevision {
                guard await persistContent(draft) else { finishing = false; return }
                if contentRevision == revision { savedContentRevision = revision }
            }
            if task != nil, !newTitle.isEmpty, newTitle != task?.text {
                guard await planner.send(["type": "editTask", "roleId": roleId, "taskId": taskId, "text": newTitle]) else {
                    finishing = false
                    return
                }
            }
            if lifeMode, conflictingDraft == nil, let key = draftKey { UserDefaults.standard.removeObject(forKey: key) }
            dismiss()
        }
    }

    /// System swipe-to-dismiss has no async dismissal callback. Drain the pending
    /// debouncer, then save the newest dirty revision and title in store order.
    /// Deleting a task must never recreate it from an outgoing sheet.
    private func saveOnDismiss() {
        guard guideDone == nil else { return }
        cacheDraft()
        guard !finishing, task != nil else { return }
        let preceding = saveTask
        preceding?.cancel()
        let draft = content
        let revision = contentRevision
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            await preceding?.value
            if loaded && supported && revision > savedContentRevision {
                if await persistContent(draft), contentRevision == revision {
                    savedContentRevision = revision
                }
            }
            if !newTitle.isEmpty, newTitle != task?.text {
                _ = await planner.send(["type": "editTask", "roleId": roleId, "taskId": taskId, "text": newTitle])
            }
        }
    }

    /// Submit can commit just the title without closing the editor.
    private func commitTitle() {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard task != nil, !value.isEmpty, value != task?.text else { return }
        Task {
            if await planner.send(["type": "editTask", "roleId": roleId, "taskId": taskId, "text": value]) { baseTitle = value; cacheDraft() }
        }
    }

    /// Moves the keyboard to a field the user just added, so they can keep typing. The field exists only once this
    /// update has rendered, so focus it on the next turn of the main run loop. SwiftUI scrolls a focused field into view.
    private func focusNewField(_ id: String) {
        DispatchQueue.main.async { focusedField = id }
    }

    private func update(_ block: NativeContentBlock) {
        guard let index = content.blocks.firstIndex(where: { $0.id == block.id }) else { return }
        content.blocks[index] = block
        scheduleSave()
    }

    private func remove(_ id: String) {
        content.blocks.removeAll { $0.id == id }
        scheduleSave()
    }

    private func append(_ block: NativeContentBlock) {
        content.blocks.append(block)
        showFormats = false
        scheduleSave()
    }

    private func importManagedFile(_ source: URL) {
        guard let profile = planner.state?.envelope.profileId else { return }
        do {
            let file = try LifeAttachmentStore.importFile(source, profile: profile, task: taskId, existing: content.blocks.compactMap(\.file))
            append(NativeContentBlock(type: "file", file: file))
        } catch { attachmentError = error.localizedDescription }
    }

    private func managedFileView(_ block: NativeContentBlock) -> some View {
        Button {
            guard let file = block.file, let profile = planner.state?.envelope.profileId else { return }
            do { previewURL = try LifeAttachmentStore.url(profile: profile, task: taskId, file: file) }
            catch { attachmentError = "The saved file could not be opened. Its reference is preserved. Restore the file from a full local backup." }
        } label: {
            VStack(alignment: .leading, spacing: Spread.space1) {
                Label(block.file?.name ?? "File", systemImage: "doc")
                Text("Saved on this iPhone").font(.caption)
            }.frame(maxWidth: .infinity, minHeight: Spread.minimumTarget, alignment: .leading)
        }.accessibilityLabel("Open file, \(block.file?.name ?? "File")")
    }

    private func addPhoto(_ item: PhotosPickerItem) async {
        defer { photoPick = nil }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data),
              let jpeg = image.jpegData(compressionQuality: 0.8) else {
            if lifeMode { attachmentError = "This file could not be added. Try again or choose another file." }
            return
        }
        if lifeMode {
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
            defer { try? FileManager.default.removeItem(at: temporary) }
            do { try jpeg.write(to: temporary, options: .atomic); importManagedFile(temporary) }
            catch { attachmentError = error.localizedDescription }
            return
        }
        append(NativeContentBlock(type: "photo", src: "data:image/jpeg;base64," + jpeg.base64EncodedString()))
    }

    // MARK: Blocks

    private func blockSection(_ block: NativeContentBlock) -> some View {
        VStack(alignment: .leading, spacing: Spread.space2) {
            HStack {
                Text(label(for: block.type))
                    .font(.system(.footnote, weight: .medium))
                    .foregroundStyle(LifePalette.secondary)
                Spacer()
                if block.type == "notes" {
                    Button { expandedNote = block.id } label: {
                        Text("Expand").font(.system(.footnote, weight: .semibold)).foregroundStyle(Spread.accent).tapTarget(minWidth: Spread.minimumTarget)
                    }
                }
                Button { remove(block.id) } label: {
                    Text("Remove").font(.system(.footnote, weight: .semibold)).foregroundStyle(Spread.danger).tapTarget(minWidth: Spread.minimumTarget)
                }
                .accessibilityIdentifier("remove-block-\(block.id)")
            }
            switch block.type {
            case "notes": if lifeMode { lifeNotesEditor(block) } else { notesEditor(block) }
            case "outline": outlineEditor(block)
            case "table": tableEditor(block)
            case "photo": photoView(block)
            case "file": managedFileView(block)
            default: EmptyView()
            }
        }
    }

    private func lifeNotesEditor(_ block: NativeContentBlock) -> some View {
        LifeNotesEditor(text: Binding(get: {
            content.blocks.first(where: { $0.id == block.id })?.text ?? ""
        }, set: { text in
            guard var current = content.blocks.first(where: { $0.id == block.id }) else { return }
            current.text = text
            update(current)
        }), richText: Binding(get: {
            content.blocks.first(where: { $0.id == block.id })?.richText
        }, set: { value in
            guard var current = content.blocks.first(where: { $0.id == block.id }) else { return }
            current.richText = value
            update(current)
        }))
        .frame(minHeight: 240)
        .lifeSurface()
    }

    private func notesEditor(_ block: NativeContentBlock) -> some View {
        TextEditor(text: Binding(get: {
            content.blocks.first(where: { $0.id == block.id })?.text ?? ""
        }, set: { value in
            guard var current = content.blocks.first(where: { $0.id == block.id }) else { return }
            current.text = value
            update(current)
        }))
            .frame(minHeight: 120)
            .scrollContentBackground(.hidden)
            .padding(Spread.space2)
            .background(LifePalette.surface, in: RoundedRectangle(cornerRadius: Spread.radiusRow))
            .accessibilityLabel("Notes")
            .accessibilityIdentifier("content-notes")
    }

    /// Notes opened full height (the React `expanded` note). Done returns to the block list.
    private func expandedNotes(_ block: NativeContentBlock) -> some View {
        VStack(alignment: .leading, spacing: Spread.space2) {
            HStack {
                Text("Notes").font(.system(.footnote, weight: .medium)).foregroundStyle(LifePalette.secondary)
                Spacer()
                Button { expandedNote = nil } label: { Text("Done").font(.system(.subheadline, weight: .semibold)).tapTarget() }
            }
            if lifeMode {
                lifeNotesEditor(block).frame(minHeight: 360)
            } else {
            TextEditor(text: Binding(get: {
            content.blocks.first(where: { $0.id == block.id })?.text ?? ""
        }, set: { value in
            guard var current = content.blocks.first(where: { $0.id == block.id }) else { return }
            current.text = value
            update(current)
        }))
                .frame(minHeight: 360)
                .scrollContentBackground(.hidden)
                .accessibilityLabel("Notes, expanded")
            }
        }
    }

    private func outlineEditor(_ block: NativeContentBlock) -> some View {
        let items = block.items ?? []
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                HStack(spacing: 6) {
                    Text(outlineMarker(index: index, level: Int(item.level)))
                        .font(.system(.subheadline, weight: .medium)).foregroundStyle(LifePalette.secondary)
                        .frame(width: 34 + CGFloat(item.level) * 16, alignment: .trailing)
                    TextField(item.level == 0 ? "Point" : "Detail", text: Binding(get: {
                        guard let items = content.blocks.first(where: { $0.id == block.id })?.items,
                              items.indices.contains(index) else { return "" }
                        return items[index].text
                    }, set: { value in
                        guard var copy = content.blocks.first(where: { $0.id == block.id }),
                              copy.items?.indices.contains(index) == true else { return }
                        copy.items?[index].text = value
                        update(copy)
                    }), prompt: Spread.fieldPrompt(item.level == 0 ? "Point" : "Detail"), axis: .vertical)
                    .font(.system(.body))
                    .lineLimit(1...3)
                    .frame(minHeight: Spread.minimumTarget)
                    .focused($focusedField, equals: "outline-\(block.id)-\(index)")
                    .accessibilityIdentifier("content-outline-\(index)")
                    Button {
                        guard var copy = content.blocks.first(where: { $0.id == block.id }),
                              copy.items?.indices.contains(index) == true else { return }
                        let level = copy.items?[index].level ?? 0
                        copy.items?[index].level = max(0, level - 1)
                        update(copy)
                    } label: { Image(systemName: "decrease.indent").tapTarget() }
                    .accessibilityLabel("Outdent")
                    Button {
                        guard var copy = content.blocks.first(where: { $0.id == block.id }),
                              copy.items?.indices.contains(index) == true else { return }
                        let level = copy.items?[index].level ?? 0
                        copy.items?[index].level = min(4, level + 1)
                        update(copy)
                    } label: { Image(systemName: "increase.indent").tapTarget() }
                    .accessibilityLabel("Indent")
                }
            }
            Button {
                guard var copy = content.blocks.first(where: { $0.id == block.id }) else { return }
                copy.items = (copy.items ?? []) + [NativeOutlineItem(id: UUID().uuidString, text: "", level: 0)]
                update(copy)
                focusNewField("outline-\(block.id)-\(max(0, (copy.items?.count ?? 1) - 1))")
            } label: { Text("Add line").font(.system(.subheadline, weight: .semibold)).foregroundStyle(Spread.accent).tapTarget() }
        }
    }

    private func tableEditor(_ block: NativeContentBlock) -> some View {
        let cells = block.cells ?? [["", ""], ["", ""]]
        return ScrollView(.horizontal) {
            VStack(spacing: 6) {
                ForEach(cells.indices, id: \.self) { row in
                    let values = cells[row]
                    HStack(spacing: 6) {
                        ForEach(values.indices, id: \.self) { column in
                            TextField("Row \(row + 1), column \(column + 1)", text: Binding(get: {
                                guard let current = content.blocks.first(where: { $0.id == block.id }),
                                      let rows = current.cells, rows.indices.contains(row),
                                      rows[row].indices.contains(column) else { return "" }
                                return rows[row][column]
                            }, set: { text in
                                guard var current = content.blocks.first(where: { $0.id == block.id }),
                                      let rows = current.cells, rows.indices.contains(row),
                                      rows[row].indices.contains(column) else { return }
                                current.cells?[row][column] = text
                                update(current)
                            }), prompt: Spread.fieldPrompt("Row \(row + 1), column \(column + 1)"), axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body))
                            .lineLimit(1...3)
                            .frame(width: 140)
                            .frame(minHeight: Spread.minimumTarget)
                            .focused($focusedField, equals: "cell-\(block.id)-\(row)-\(column)")
                            .accessibilityLabel("Row \(row + 1), column \(column + 1)")
                            .accessibilityIdentifier("content-cell-\(row)-\(column)")
                        }
                    }
                }
                HStack {
                    Button {
                        guard var copy = content.blocks.first(where: { $0.id == block.id }) else { return }
                        let latest = copy.cells ?? [["", ""], ["", ""]]
                        copy.cells = latest + [Array(repeating: "", count: latest.first?.count ?? 2)]
                        update(copy)
                        focusNewField("cell-\(block.id)-\(latest.count)-0")
                    } label: { Text("Add row").font(.system(.subheadline, weight: .semibold)).tapTarget() }
                    Button {
                        guard var copy = content.blocks.first(where: { $0.id == block.id }) else { return }
                        let latest = copy.cells ?? [["", ""], ["", ""]]
                        copy.cells = latest.map { $0 + [""] }
                        update(copy)
                        focusNewField("cell-\(block.id)-0-\(latest.first?.count ?? 2)")
                    } label: { Text("Add column").font(.system(.subheadline, weight: .semibold)).tapTarget() }
                }
            }
        }
    }

    private func photoView(_ block: NativeContentBlock) -> some View {
        Group {
            if let src = block.src, let comma = src.firstIndex(of: ","),
               let data = Data(base64Encoded: String(src[src.index(after: comma)...])), let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 260)
                    .accessibilityLabel("Task photo")
            } else {
                Text("This photo could not be decoded. The original is preserved until you remove it.")
                    .font(Spread.footnote).foregroundStyle(LifePalette.secondary)
            }
        }
    }

    private var formatMenu: some View {
        VStack(alignment: .leading, spacing: Spread.space3) {
            if showFormats || content.blocks.isEmpty {
                VStack(spacing: 0) {
                    formatRow(type: "notes", label: "Notes", detail: "Write. I. or A. starts an outline.", icon: "icon-notes") {
                        append(NativeContentBlock(type: "notes", text: ""))
                    }
                    formatRow(type: "outline", label: "Outline", detail: "Numbered like a traditional outline.", icon: "icon-outline") {
                        append(NativeContentBlock(type: "outline", items: [NativeOutlineItem(id: UUID().uuidString, text: "", level: 0)]))
                    }
                    formatRow(type: "table", label: "Table", detail: "Rows and columns.", icon: "icon-table") {
                        append(NativeContentBlock(type: "table", cells: [["", ""], ["", ""]]))
                    }
                    if lifeMode {
                        Button { importingFile = true } label: {
                            formatLabel(label: "Add files", detail: "Saved on this iPhone", icon: "icon-add")
                        }.accessibilityIdentifier("life-add-files")
                    }
                    PhotosPicker(selection: $photoPick, matching: .images) {
                        formatLabel(label: "Photo", detail: "A picture from this device.", icon: "icon-photo")
                    }
                    .accessibilityIdentifier("format-photo")
                }
                .background(LifePalette.canvas, in: RoundedRectangle(cornerRadius: Spread.radiusCard))
            } else {
                Button { showFormats = true } label: {
                    HStack(spacing: Spread.space2) {
                        SpreadIcon(name: "icon-add", size: 22)
                        Text("Add").font(.system(.subheadline, weight: .semibold))
                    }
                    .foregroundStyle(Spread.accent).frame(minHeight: Spread.minimumTarget)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("add-block")
            }
        }
    }

    private func formatRow(type: String, label: String, detail: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { formatLabel(label: label, detail: detail, icon: icon) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("format-\(type)")
    }

    private func formatLabel(label: String, detail: String, icon: String) -> some View {
        HStack(spacing: Spread.space3) {
            SpreadIcon(name: icon, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(.body, weight: .semibold))
                Text(detail).font(Spread.footnote).foregroundStyle(LifePalette.secondary)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(LifePalette.ink)
        .padding(.horizontal, Spread.space4).padding(.vertical, Spread.space3)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(LifePalette.line).frame(height: 0.5) }
    }

    private func label(for type: String) -> String {
        switch type {
        case "notes": return "Notes"
        case "outline": return "Outline"
        case "table": return "Table"
        case "photo": return "Photo"
        default: return "Content"
        }
    }

    /// Outline markers: I, II, III at level 0; A, B, C at level 1; 1, 2, 3 at level 2 and deeper (`formatOutlineLabel`).
    private func outlineMarker(index: Int, level: Int) -> String {
        switch level {
        case 0: return ["I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X"][min(index, 9)] + "."
        case 1: return String(Character(UnicodeScalar(UInt8(65 + index % 26)))) + "."
        default: return "\(index + 1)."
        }
    }
}
#endif
