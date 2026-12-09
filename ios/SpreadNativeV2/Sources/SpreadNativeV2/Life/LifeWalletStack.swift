#if os(iOS)
import SwiftUI

/// One full-width overlapping stack. Selection reveals a separate task field in the caller.
struct LifeWalletStack: View {
    @ObservedObject var planner: LivePlanner
    let snapshot: PlannerSnapshot
    let roles: [Responsibility]
    @Binding var selectedRole: String?
    var day: String? = nil
    var viewportHeight: CGFloat = 800
    var viewportWidth: CGFloat = 393
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AccessibilityFocusState private var focusedRole: String?
    @State private var lastSelected: String?
    // Wallet-style stack: each collapsed card shows its name strip.
    // The front card shows the complete face with hours and the week strip.
    // Owner-retired Chalk/doodle presentation; editorial art is now the only style.
    private let editorialArt = true
    @ScaledMetric(relativeTo: .body) private var minimumFaceHeight: CGFloat = 232
    // Preserve enough room for live weekdays on narrow phones without
    // stretching every wide-scene card to an arbitrary fixed ratio.
    private var closedHeight: CGFloat {
        let available = min(700, max(0, viewportWidth - 32))
        return max(minimumFaceHeight, min(318, available * 0.58))
    }
    private var focusedHeight: CGFloat { closedHeight + 12 }
    private var intentionHeight: CGFloat { 52 }
    private var visibleFaceHeight: CGFloat {
        let front = selectedRole.flatMap { id in roles.first { $0.id == id } } ?? ordered.last
        return (selectedRole == nil ? closedHeight : focusedHeight) + (front?.intention == nil ? 0 : intentionHeight)
    }
    private var stackStep: CGFloat { (closedHeight * 0.40).rounded() }

    private var ordered: [Responsibility] {
        let priority = snapshot.life?.priorityRoleId
        return roles.filter { $0.id == priority } + roles.filter { $0.id != priority }
    }
    private var focusActive: Bool { day == nil && selectedRole != nil }
    private var stackOrder: [Responsibility] {
        if !focusActive, let selectedRole {
            return ordered.filter { $0.id != selectedRole } + ordered.filter { $0.id == selectedRole }
        }
        return ordered
    }
    private var shown: [Responsibility] {
        focusActive ? ordered.filter { $0.id == selectedRole } : ordered
    }

    private func page(_ delta: Int) {
        guard let selectedRole,
              let index = ordered.firstIndex(where: { $0.id == selectedRole }),
              ordered.count > 1 else { return }
        let next = (index + delta + ordered.count) % ordered.count
        select(ordered[next].id)
    }

    /// A focused Life card supports swipe-up to the next card.
    /// The existing downward Wallet pull still closes the focused card.
    @ViewBuilder private var pageDots: some View {
        if focusActive, ordered.count > 1, let selectedRole,
           let selected = ordered.firstIndex(where: { $0.id == selectedRole }) {
            let count = min(ordered.count, 9)
            let first = min(max(selected - 4, 0), max(0, ordered.count - count))
            VStack(spacing: 6) {
                ForEach(0..<count, id: \.self) { index in
                    Circle()
                        .fill(first + index == selected ? Spread.tileGlyph : Spread.tileGlyph.opacity(0.35))
                        .frame(width: first + index == selected ? 6 : 4,
                               height: first + index == selected ? 6 : 4)
                }
            }
            .padding(6)
            .background(Color.black.opacity(0.25), in: Capsule())
            .padding(.trailing, 5)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
    }
    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: Spread.space2) {
                    ForEach(shown) { role in card(role) }
                }
            } else {
                // Preserve every role's identity and full width during focus.
                // Only the card's vertical position changes; sibling removal must
                // never cause the selected face or its text to interpolate width.
                ZStack(alignment: .top) {
                    ForEach(Array(ordered.enumerated()), id: \.element.id) { index, role in
                        let hidden = focusActive && selectedRole != role.id
                        card(role)
                            .offset(y: focusActive
                                ? (selectedRole == role.id ? 0 :
                                   max(viewportHeight + focusedHeight + CGFloat(index) * 24,
                                       CGFloat(index) * stackStep + viewportHeight))
                                : CGFloat(index) * stackStep)
                            .allowsHitTesting(!hidden)
                            .accessibilityHidden(hidden)
                            .opacity(hidden ? 0.35 : 1)
                            .blur(radius: hidden && !reduceMotion && !reduceTransparency ? 10 : 0)
                            .zIndex(selectedRole == role.id ? Double(ordered.count + 1) : Double(index))
                            .animation(reduceMotion ? nil : SpreadTactile.walletFocus,
                                       value: focusActive)
                    }
                    // Layout-only markers at each card's resting strip, so closing can
                    // scroll back to where that card sits in the stack.
                    ForEach(Array(ordered.enumerated()), id: \.element.id) { index, role in
                        Color.clear.frame(height: stackStep)
                            .alignmentGuide(VerticalAlignment.top) { _ in -CGFloat(index) * stackStep }
                            .id("life-slot-" + role.id)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
                    .frame(height: focusActive ? visibleFaceHeight :
                        CGFloat(max(0, ordered.count - 1)) * stackStep + visibleFaceHeight,
                    alignment: .top)
                // Intentionally no stack-level clipping: outgoing sibling faces
                // remain whole while the scroll viewport clips their device exit.
                // This also avoids an oversized animated GPU mask.
            }
        }
        .overlay(alignment: .trailing) { pageDots }
        .animation(reduceMotion ? nil : SpreadTactile.walletFocus, value: selectedRole)
        .onChange(of: selectedRole) { old, new in
            if let new { lastSelected = new; focusedRole = new }
            else { focusedRole = old ?? lastSelected }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Life area cards")
        .accessibilityIdentifier("life-wallet-stack")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: page(1)
            case .decrement: page(-1)
            @unknown default: break
            }
        }
    }
    private func card(_ role: Responsibility) -> some View {
        LifeWalletFace(role: role, snapshot: snapshot, day: day,
                       selected: selectedRole == role.id,
                       keyboardReachable: !focusActive || selectedRole == role.id,
                       onSelect: { select(role.id) },
                       closedHeight: closedHeight,
                       focusedHeight: focusedHeight,
                       intentionHeight: intentionHeight,
                       presentationWidth: min(700, max(0, viewportWidth - 32)),
                       editorialArt: editorialArt)
            // Editorial cards are capped at the presentation width. Artwork must never
            // widen the card beyond the margins, which it did at height x 5/3.
            .frame(maxWidth: editorialArt ? min(700, max(0, viewportWidth - 32)) : .infinity)
            .accessibilityFocused($focusedRole, equals: role.id)
            .simultaneousGesture(pullToClose(role.id))
    }
    /// In foreground Life, swipe up changes to the next card; pull down retains
    /// the existing Wallet exit. The two gestures use opposite directions.
    private func pullToClose(_ id: String) -> some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .global)
            .onEnded { value in
                guard focusActive, selectedRole == id else { return }
                switch TactilePrecisionMath.walletSwipe(
                    horizontal: value.translation.width, vertical: value.translation.height,
                    projectedVertical: value.predictedEndTranslation.height
                ) {
                case .next: page(1)
                case .close: select(id)
                case .none: break
                }
            }
    }
    private func select(_ id: String) {
        withAnimation(reduceMotion ? nil : SpreadTactile.walletFocus) {
            selectedRole = selectedRole == id ? nil : id
        }
        LifeFeedback.selection()
    }
}

private struct LifeWalletFace: View {
    let role: Responsibility
    let snapshot: PlannerSnapshot
    let day: String?
    let selected: Bool
    let keyboardReachable: Bool
    let onSelect: () -> Void
    let closedHeight: CGFloat
    let focusedHeight: CGFloat
    let intentionHeight: CGFloat
    let presentationWidth: CGFloat
    let editorialArt: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    private var cardHeight: CGFloat {
        (selected ? focusedHeight : closedHeight) + (role.intention == nil ? 0 : intentionHeight)
    }
    private var reserved: Double {
        snapshot.allocations.filter { $0.roleId == role.id && (day == nil || $0.day == day) }.reduce(0) { $0 + $1.hours }
    }
    private var hours: Double { day == nil ? role.hours : reserved }
    private var openCount: Int {
        let ids = Set(snapshot.allocations.filter { $0.roleId == role.id && $0.day == day }.map(\.id))
        return snapshot.tasks.filter { $0.roleId == role.id && !$0.done && (day == nil || ids.contains($0.allocationId ?? "")) }.count
    }
    var body: some View {
        selectionButton
            .accessibilityIdentifier("life-card-\(role.id)")
            .shadow(color: roleColor.opacity(selected ? 0.18 : 0.09),
                    radius: selected ? 16 : 8, y: 4)
    }
    // Resolve formatting as String before entering SwiftUI's overloaded text builders.
    private var spokenLabel: String {
        // Keep the selected week, not baked artwork values, in the spoken card.
        // The same unassigned and over-budget words as the editorial face, so the spoken card never omits status.
        let weekly = SpreadHours.spoken(role.hours)
        let booked = SpreadHours.spoken(snapshot.placedHours(for: role.id))
        let remaining = role.hours - snapshot.placedHours(for: role.id)
        let status = remaining >= 0
            ? SpreadHours.spoken(remaining) + " unassigned"
            : SpreadHours.spoken(-remaining) + " over budget"
        var parts: [String] = [role.name, weekly + " weekly budget", booked + " assigned", status]
        if let intention = role.intention { parts.append("Intention: " + intention) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var selectionButton: some View {
        if editorialArt {
            editorialSelection
        } else {
            Button {
                onSelect()
            } label: {
                // Editorial only: the whole rounded card is the target, so a tap in its open
                // middle reaches the action. The main-head card keeps its original hit area.
                cardSurface
                    .modifier(EditorialTapTarget(enabled: editorialArt))
            }
            .buttonStyle(.spreadPress)
            .accessibilityLabel(Text(spokenLabel))
            .accessibilityValue(selected ? "Focused" : "Closed")
            .accessibilityHint(selected ? "Return to Life area stack" : "Focus this Life area")
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    /// Editorial cards use a tap gesture so horizontal browsing cannot select a card.
    /// Accessibility still exposes the same focus action as the non-editorial Button.
    private var editorialSelection: some View {
        cardSurface
            .modifier(EditorialTapTarget(enabled: editorialArt))
            .onTapGesture { onSelect() }
            .focusable(keyboardReachable, interactions: .activate)
            .onKeyPress(keys: [.space, .return], phases: .down) { _ in
                onSelect()
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(spokenLabel))
            .accessibilityValue(selected ? "Focused" : "Closed")
            .accessibilityHint(selected ? "Return to Life area stack" : "Focus this Life area")
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction { onSelect() }
    }

    private var roleColor: Color { Color(hex: role.color) }
    private var cardSurface: some View {
        face
            .frame(maxWidth: .infinity)
            .frame(height: typeSize.isAccessibilitySize ? nil : cardHeight, alignment: .top)
            .background {
                LifeEditorialArtwork(category: role.category, roleColor: roleColor,
                                     editorial: editorialArt, protectsIntention: role.intention != nil)
            }
            .clipShape(RoundedRectangle(cornerRadius: Spread.radiusCard, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 23).strokeBorder(Color(hex: role.color).opacity(selected ? 0.85 : 0.48), lineWidth: 1))
    }

    private var face: some View {
        LifeEditorialFace(role: role, snapshot: snapshot, selected: selected,
                          titleSafeWidth: presentationWidth * 0.61)
    }

}

/// Editorial cards only: the whole rounded card is the tap target (see selectionButton).
private struct EditorialTapTarget: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.contentShape(RoundedRectangle(cornerRadius: Spread.radiusCard, style: .continuous))
        } else {
            content
        }
    }
}

struct LifeTaskRows: View {
    @ObservedObject var planner: LivePlanner
    let snapshot: PlannerSnapshot
    let tasks: [PlannerTask]
    /// Reordering is only available on a specific day's scheduled task list.
    var day: String? = nil
    var guideTaskID: String? = nil
    let onOpenTask: (String, String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var targetedTaskId: String?
    @State private var pendingTasks: Set<String> = []
    var body: some View {
        VStack(spacing: 0) {
            if tasks.isEmpty {
                // Designed empty state: an icon, a plain heading and one line of guidance. Spoken as one element.
                VStack(spacing: 6) {
                    SpreadIcon(name: "lucide-list-todo", size: 28)
                    Text(day == nil ? "No tasks yet" : "Nothing scheduled")
                        .font(.headline).foregroundStyle(LifePalette.ink)
                    Text(day == nil ? "Add a task below to start planning this Life area." : "Add a task to plan this day.")
                        .font(.subheadline).foregroundStyle(LifePalette.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spread.space4)
                .foregroundStyle(LifePalette.secondary)
                .accessibilityElement(children: .combine)
            }
            ForEach(tasks) { task in
                HStack(spacing: 0) {
                    Button {
                        guard !pendingTasks.contains(task.id) else { return }
                        pendingTasks.insert(task.id)
                        Task {
                            _ = await planner.send(["type": "toggleTask", "roleId": task.roleId, "taskId": task.id],
                                                   completionHaptic: !task.done)
                            pendingTasks.remove(task.id)
                        }
                    } label: {
                        SpreadIcon(name: task.done ? "lucide-circle-check" : "lucide-circle", size: 22)
                            .font(.title3).frame(width: Spread.minimumTarget, height: Spread.minimumTarget)
                    }.buttonStyle(.spreadPress).foregroundStyle(task.done ? LifePalette.accent : LifePalette.secondary)
                        .disabled(guideTaskID != nil || planner.busy || pendingTasks.contains(task.id))
                        .opacity(planner.busy || pendingTasks.contains(task.id) ? Spread.disabledOpacity : 1)
                        .accessibilityValue(pendingTasks.contains(task.id) ? "Saving" : task.done ? "Completed" : "Incomplete")
                        .accessibilityLabel("\(task.done ? "Reopen" : "Complete") \(task.text)")
                    Button { onOpenTask(task.roleId, task.id) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: Spread.space1) {
                                Text(task.text).font(.body).strikethrough(task.done).foregroundStyle(LifePalette.ink)
                                if task.important == true {
                                    // One shared marker on every task row (OD1). The mark speaks "High priority";
                                    // the visible words are hidden from VoiceOver so the phrase is heard once.
                                    HStack(spacing: Spread.space2) {
                                        TaskPriorityMark()
                                        Text("High priority").accessibilityHidden(true)
                                    }
                                    .font(.caption.weight(.semibold))
                                }
                                Text(placement(task)).font(.subheadline).foregroundStyle(LifePalette.secondary)
                            }
                            Spacer(minLength: 6)
                            SpreadIcon(name: "lucide-chevron-right", size: 16).font(.caption).foregroundStyle(LifePalette.secondary)
                        }.frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                    }.buttonStyle(.spreadPress)
                        .disabled(guideTaskID != nil && guideTaskID != task.id)
                        .firstWeekSpotlight(guideTaskID.map { $0 == task.id })
                        .accessibilityIdentifier(guideTaskID == task.id ? "first-week-open-saved-task" : "life-open-task-" + task.id)
                        .accessibilityActions {
                            if day != nil, let index = tasks.firstIndex(where: { $0.id == task.id }) {
                                if index > 0 {
                                    Button("Move up") { reorder(task, before: tasks[index - 1].id) }
                                }
                                if index + 1 < tasks.count {
                                    Button("Move down") {
                                        reorder(task, before: index + 2 < tasks.count ? tasks[index + 2].id : nil)
                                    }
                                }
                            }
                        }
                    Button {
                        guard !planner.busy, !pendingTasks.contains(task.id) else { return }
                        pendingTasks.insert(task.id)
                        Task {
                            let ok = await planner.send([
                                "type": "setTaskImportant", "roleId": task.roleId,
                                "taskId": task.id, "important": task.important != true
                            ])
                            pendingTasks.remove(task.id)
                            _ = ok
                        }
                    } label: {
                        SpreadIcon(name: "lucide-flag", size: 20)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(task.important == true ? Spread.danger : LifePalette.secondary)
                            .frame(width: Spread.minimumTarget, height: Spread.minimumTarget)
                    }
                    .buttonStyle(.spreadPress)
                    .disabled(guideTaskID != nil || planner.busy || pendingTasks.contains(task.id))
                    .opacity(planner.busy || pendingTasks.contains(task.id) ? Spread.disabledOpacity : 1)
                    .accessibilityLabel((task.important == true
                        ? "Remove high priority from " : "Mark high priority: ") + task.text)
                    // Priority is shown by the red flag and the "High priority" label, and spoken as a state.
                    .accessibilityValue(task.important == true ? "High priority" : "Not high priority")
                    .accessibilityAddTraits(task.important == true ? .isSelected : [])
                    .accessibilityIdentifier("life-task-priority-" + task.id)
                    if day != nil {
                        SpreadIcon(name: "icon-drag", size: 18)
                            .font(.footnote).foregroundStyle(LifePalette.secondary)
                            .frame(width: Spread.minimumTarget, height: Spread.minimumTarget)
                            .draggable(SpreadDragPayload.task(id: task.id, roleId: task.roleId, label: task.text))
                            .accessibilityHidden(true)
                    }
                }
                .background(targetedTaskId == task.id ? LifePalette.fill : Color.clear,
                            in: RoundedRectangle(cornerRadius: Spread.radiusSmall))
                .animation(reduceMotion ? nil : SpreadTactile.snap, value: targetedTaskId)
                .dropDestination(for: SpreadDragPayload.self) { items, _ in
                    guard let day, !planner.busy, let item = items.first, item.kind == .task,
                          item.roleId == task.roleId, item.itemId != task.id else { return false }
                    Task {
                        let ok = await planner.send([
                            "type": "reorderDayTask", "roleId": task.roleId, "day": day,
                            "taskId": item.itemId, "beforeId": task.id
                        ])
                        _ = ok
                    }
                    return true
                } isTargeted: { targeted in targetedTaskId = targeted ? task.id : nil }
                Divider().overlay(LifePalette.line)
            }
        }
        .padding(.horizontal, Spread.space3)
        .animation(reduceMotion ? nil : SpreadTactile.settle, value: tasks.map(\.id))
    }

    private func reorder(_ task: PlannerTask, before id: String?) {
        guard let day, !planner.busy else { return }
        let target: Any = id.map { $0 as Any } ?? NSNull()
        Task {
            let ok = await planner.send([
                "type": "reorderDayTask", "roleId": task.roleId, "day": day,
                "taskId": task.id, "beforeId": target
            ])
            _ = ok
        }
    }

    private func placement(_ task: PlannerTask) -> String {
        let day = snapshot.allocations.first { $0.id == task.allocationId }
            .map { PlannerDates.label(PlannerDates.date($0.day), pattern: "EEEE") } ?? "To place"
        return day + (task.estimateMinutes.map { " · \($0) min" } ?? "")
    }
}

struct LifeQuickAdd: View {
    @ObservedObject var planner: LivePlanner
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let roleId: String
    var day: String? = nil
    let onOpenTask: (String, String) -> Void
    var onCancel: (() -> Void)? = nil
    var inlineInstruction: ((String) -> Void)? = nil
    @State private var expanded = false
    @State private var title = ""
    @State private var saving = false
    @State private var pendingTaskID: String?
    @FocusState private var focused: Bool
    private var taskName: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var taskInstruction: String {
        if saving { return "Saving your task…" }
        if pendingTaskID != nil { return "Tap Retry saving to keep your task." }
        if taskName.isEmpty { return "Type one thing to do, like “Water the plant.”" }
        return "Tap Add task to save it."
    }

    var body: some View {
        if let inlineInstruction {
            controls.onChange(of: taskInstruction, initial: true) { _, instruction in inlineInstruction(instruction) }
        } else if onCancel != nil {
            ScrollView {
                controls
                    .padding(Spread.space4)
                    .lifeSurface()
                    .frame(maxWidth: 620).padding(Spread.space4).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .foregroundStyle(LifePalette.ink)
            .firstWeekInstruction(taskInstruction)
        } else {
            controls
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: Spread.space2) {
            if expanded || onCancel != nil {
                TextField("Task name", text: $title).focused($focused).submitLabel(.done)
                    .frame(minHeight: Spread.minimumTarget).onSubmit { Task { await save() } }
                    .disabled(pendingTaskID != nil)
                    .accessibilityIdentifier("life-add-task-name")
                    .firstWeekSpotlight(onCancel == nil ? nil : taskName.isEmpty)
                HStack {
                    Button { Task { await save() } } label: {
                        Text(pendingTaskID == nil ? "Add task" : "Retry saving")
                            .frame(minHeight: onCancel == nil ? nil : Spread.minimumTarget)
                            .contentShape(Rectangle())
                    }
                        .disabled(saving || taskName.isEmpty)
                        .opacity(saving || taskName.isEmpty ? Spread.disabledOpacity : 1)
                        .firstWeekSpotlight(onCancel == nil ? nil : !taskName.isEmpty && !saving)
                        .accessibilityIdentifier("life-quick-add-save")
                    Button("Cancel") {
                        withAnimation(reduceMotion ? nil : SpreadTactile.snap) { expanded = false }
                        title = ""
                        pendingTaskID = nil
                        focused = false
                        onCancel?()
                    }.disabled(saving).opacity(saving ? Spread.disabledOpacity : 1)
                }.frame(minHeight: Spread.minimumTarget)
                if onCancel != nil, let error = planner.error ?? planner.saveFailure {
                    Text(error).font(.callout).foregroundStyle(Spread.danger)
                }
            } else {
                Button {
                    withAnimation(reduceMotion ? nil : SpreadTactile.settle) { expanded = true }
                    focused = true
                    LifeFeedback.selection()
                } label: {
                    Label { Text("Add a task") } icon: { SpreadIcon(name: "icon-add", size: 18) }.frame(maxWidth: .infinity, minHeight: Spread.minimumTarget, alignment: .leading)
                }
            }
        }.font(.body).tint(LifePalette.accent)
            .buttonStyle(.spreadPress)
    }
    private func save() async {
        guard !saving else { return }
        let name = taskName
        guard !name.isEmpty else { return }
        saving = true
        defer { saving = false }
        let session = planner.state?.sessionId
        let profile = planner.state?.envelope.profileId
        let week = planner.snapshot?.weekKey
        let task: PlannerTask?
        let saved: Bool
        if let pendingTaskID, let pending = planner.snapshot?.tasks.first(where: { $0.id == pendingTaskID }) {
            // Retry persisting the task already in the store instead of adding it again.
            task = pending
            if planner.saveFailure == nil { saved = true }
            else { saved = await planner.send(["type": "retrySave"]) }
        } else {
            let before = Set(planner.snapshot?.tasks.map(\.id) ?? [])
            var action: [String: Any] = ["type": day == nil ? "addTask" : "addTaskForDay",
                                         "roleId": roleId, "text": name, "life": true]
            if let day { action["day"] = day }
            saved = await planner.send(action)
            task = planner.snapshot?.tasks.first { $0.roleId == roleId && !before.contains($0.id) }
        }
        guard planner.state?.sessionId == session, planner.state?.envelope.profileId == profile,
              planner.snapshot?.weekKey == week else { return }
        guard saved, let task else {
            pendingTaskID = planner.saveFailure != nil ? task?.id : nil
            return
        }
        pendingTaskID = nil
        title = ""
        withAnimation(reduceMotion ? nil : SpreadTactile.snap) { expanded = false }
        onOpenTask(roleId, task.id)
    }
}
#endif
