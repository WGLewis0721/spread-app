#if os(iOS)
import SwiftUI

enum LifeDestination: String, CaseIterable, Identifiable {
    case life = "Life", hours = "Hours", week = "Week"
    var id: String { rawValue }
    var icon: String { self == .life ? "icon-spread-list" : self == .hours ? "icon-rollover" : "icon-week" }
}
private enum LifeLocalSheet: Identifiable {
    case manage(String), reserve(String), priority(String), actualTime(String), help
    var id: String {
        switch self {
        case .manage(let id): return "manage-" + id
        case .reserve(let id): return "reserve-" + id
        case .priority(let id): return "priority-" + id
        case .actualTime(let id): return "actual-time-" + id
        case .help: return "help"
        }
    }
}

private struct FirstWeekScope: Equatable {
    let sessionID: String
    let profileID: String
    let weekKey: String

    init(_ state: LiveState) {
        sessionID = state.sessionId
        profileID = state.envelope.profileId
        weekKey = state.envelope.snapshot.weekKey
    }
}

/// Life owns transient presentation only. Every edit is an awaited planner intent.
struct LifeRoot: View {
    @ObservedObject var planner: LivePlanner
    @ObservedObject var focusTimer: SpreadFocusTimer
    let onMore: () -> Void
    let onOpenTask: (String, String) -> Void
    let onNewRole: () -> Void
    let canOfferFirstWeek: Bool
    let firstWeekReplay: Int
    @Binding var ritualWeekDay: String?
    @Binding var firstWeekActive: Bool
    @AccessibilityFocusState private var navigationFocused: Bool
    @AccessibilityFocusState private var openerFocused: Bool
    @State private var destination: LifeDestination = .life
    @State private var pageDirection: CGFloat = 1
    @State private var focusedRole: String?
    @State private var hoursSelectedRole: String?
    @State private var weekSelectedRole: String?
    @State private var tasksOpen = false
    @State private var budgetExpanded = false
    @State private var budgetRoleID: String?
    @State private var budgetCapacityText = ""
    @State private var capacityEntryVisible = false
    @FocusState private var capacityInputFocused: Bool
    @State private var pendingWeekMoves = 0
    @State private var weekMoveRunning = false
    @State private var budgetError: String?
    @State private var showPlanAhead = false
    @State private var navigationOpen = false
    @State private var navigationDrag: CGFloat = 0
    @State private var localSheet: LifeLocalSheet?
    @State private var dockControlsHeight: CGFloat = 62
    @State private var dockOpenerCenterY: CGFloat = 31
    @State private var weekTick = 0
    @State private var historyVisible = false
    @State private var showFocusTimer = false
    @State private var preferredFocusRoleId: String?
    @State private var checkedFirstWeekOffer = false
    @State private var firstWeekScope: FirstWeekScope?
    @State private var firstWeekStep: LifeFirstWeekStep?
    private enum CardStage: Equatable {
        case card, placeDays, tasks, name, saved(String), detail(String)

        var tasksVisible: Bool {
            switch self {
            case .tasks, .name, .saved, .detail: return true
            case .card, .placeDays: return false
            }
        }
    }
    @State private var cardStage = CardStage.card
    @State private var nameInstruction = ""
    @State private var firstWeekEditor: LifeFirstWeekStep?
    @State private var firstWeekStartingAreas: Set<String> = []
    @AppStorage(LifeFirstWeekStep.remindersSkippedKey) private var firstWeekRemindersSkipped = false
    @AppStorage(SpreadDailyRitual.enabledKey) private var dailyRemindersEnabled = false
    /// A Life card a widget asked to open. It waits for today's week to be on screen, then focuses.
    @State private var pendingWidgetCard: String?
    // The Crown position setting is retired (owner decision, 2026-11-11): the tray always opens from the leading edge.
    private let crownRight = true
    @AppStorage("native.life.navigationExpanded") private var navigationExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    private var plannerSurface: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                LifePalette.canvas.ignoresSafeArea()
                HStack(spacing: 0) {
                    if geometry.size.width >= 820 {
                        VStack(spacing: Spread.space2) {
                            compactRail
                                }
                    }
                    VStack(spacing: 0) {
                    header
                    if let snapshot = planner.snapshot {
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(alignment: .leading, spacing: Spread.space5) {
                                    Color.clear.frame(height: 0).id("life-top")
                                    if let notice = planner.recoveryNotice {
                                        Text(notice).font(.body)
                                        Button("Open More", action: onMore).frame(minHeight: Spread.minimumTarget)
                                    }
                                    if planner.saveFailure != nil {
                                        Label("Changes are not saved. Open More to back up your plan.", systemImage: "exclamationmark.triangle")
                                            .font(.body).foregroundStyle(Spread.danger)
                                        Button("Open More", action: onMore).frame(minHeight: Spread.minimumTarget)
                                    }
                                    // Animate the page body only. Header, dock and week selector stay fixed.
                                    ZStack(alignment: .topLeading) {
                                        surface(snapshot, viewportHeight: geometry.size.height,
                                                viewportWidth: geometry.size.width)
                                            .id(destination)
                                            .transition(pageTransition)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(maxWidth: 700).frame(maxWidth: .infinity)
                                .padding(.horizontal, Spread.space4).padding(.top, Spread.space2).padding(.bottom, 28)
                            }
                            .scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
                            // Wallet cards still pass through the scroll area (clip disabled).
                            .scrollClipDisabled()
                            // The dock is an inset on the scroll area, not a sibling above it. The scroll
                            // area runs under the dock, and the inset reserves the dock's measured height,
                            // so the last card rests above the dock instead of beneath it.
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                bottom(snapshot, wide: geometry.size.width >= 820)
                            }
                            .onChange(of: destination) { _, _ in proxy.scrollTo("life-top", anchor: .top) }
                            // Stack, Focus, Stack in one motion. Opening returns the page to its
                            // top so the card lands in a fixed slot. Closing scrolls only as far
                            // as needed to show the closed card's strip in the stack.
                            .onChange(of: focusedRole) { old, new in
                                tasksOpen = false
                                if new != nil { budgetExpanded = false }
                                withAnimation(reduceMotion ? nil : SpreadTactile.walletFocus) {
                                    if new != nil {
                                        proxy.scrollTo("life-top", anchor: .top)
                                    } else if let old {
                                        proxy.scrollTo("life-slot-" + old)
                                    }
                                }
                            }
                        }
                    } else {
                        ProgressView("Opening your plan…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    }
                }
                .accessibilityHidden(navigationOpen && geometry.size.width < 820)
                if geometry.size.width < 820 {
                    // Always mounted. Changing the offset moves the tray both
                    // IN and OUT; removing the view early used to cut exit short.
                    navigation(width: geometry.size.width)
                        .allowsHitTesting(navigationOpen)
                        .accessibilityHidden(!navigationOpen)
                }
            }
            .onChange(of: geometry.size.width) { _, newWidth in
                if newWidth >= 820 { navigationOpen = false }
            }
        }
    }

    var body: some View {
        Group {
            if showsFirstWeek {
                firstWeekSurface
            } else if blocksPlanner {
                ZStack {
                    Spread.artGround.ignoresSafeArea()
                    if let error = planner.error {
                        VStack(spacing: Spread.space4) {
                            Text(error)
                            Button("Try again") { Task { await planner.refresh() } }
                                .buttonStyle(.borderedProminent)
                                .frame(minHeight: Spread.minimumTarget)
                        }
                        .padding(Spread.space5)
                        .foregroundStyle(.white)
                    } else {
                        ProgressView("Opening your plan…").tint(.white).foregroundStyle(.white)
                    }
                }
            } else {
                plannerSurface
                    .foregroundStyle(LifePalette.ink).tint(LifePalette.accent)
            }
        }
        .onChange(of: blocksPlanner, initial: true) { _, blocked in
            firstWeekActive = blocked
            if !blocked { openPendingWidgetRoutes() }
        }
        .onChange(of: planner.snapshot, initial: true) { _, _ in refreshFirstWeek() }
        .onChange(of: planner.busy) { _, _ in refreshFirstWeek() }
        .onChange(of: planner.saveFailure) { _, _ in refreshFirstWeek() }
        .onChange(of: planner.recoveryNotice) { _, _ in refreshFirstWeek() }
        .onChange(of: currentFirstWeekScope) { _, scope in
            guard let firstWeekScope, firstWeekScope != scope else { return }
            if firstWeekReplay > 0 {
                dismissFirstWeek()
            } else if let scope, let snapshot = planner.snapshot {
                beginRequiredFirstWeek(in: snapshot, scope: scope)
            }
        }
        .onChange(of: firstWeekReplay) { _, _ in
            guard let scope = currentFirstWeekScope, let snapshot = planner.snapshot else { return }
            focusedRole = nil
            tasksOpen = false
            budgetExpanded = false
            firstWeekStartingAreas = Set(snapshot.roles.map(\.id))
            firstWeekScope = scope
            firstWeekStep = .next(in: snapshot)
            navigationOpen = false
            navigate(.life)
        }
        .onChange(of: ritualWeekDay) { _, day in
            if day != nil { navigate(.week) }
        }
        .task { await planner.refresh() }
        .task(id: planner.snapshot != nil) {
            openPendingWidgetRoutes()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("SpreadOpenToday"))) { _ in
            openTodayFromWidgetIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("SpreadOpenLifeCard"))) { _ in
            openLifeCardFromWidgetIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("SpreadOpenFocus"))) { _ in
            openFocusFromActivityIfNeeded()
        }
        // A deadline, not a background stopwatch, owns elapsed time across suspension.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                focusTimer.reconcile()
                Task { await planner.refresh() }
            } else { navigationOpen = false }
        }
        // Reset transient UI only on a real profile or week change. The first load
        // (nil to loaded) is not a change, so a selection made before it survives.
        .onChange(of: planner.state?.envelope.profileId) { old, _ in
            guard old != nil else { return }
            focusedRole = nil; tasksOpen = false; budgetExpanded = false; localSheet = nil
            hoursSelectedRole = nil; weekSelectedRole = nil
            if let id = planner.state?.envelope.profileId { focusTimer.pauseForProfileSwitch(to: id) }
        }
        .onChange(of: planner.snapshot?.weekKey) { old, _ in
            guard old != nil else { return }
            focusedRole = nil; tasksOpen = false; budgetExpanded = false; localSheet = nil
            // A widget card waits for this reset, then opens once today's week is on screen.
            applyPendingWidgetCard()
        }
        .onChange(of: planner.snapshot?.roles.map(\.id)) { _, roleIDs in
            if let focusedRole, !(roleIDs ?? []).contains(focusedRole) {
                self.focusedRole = nil
                tasksOpen = false
            }
        }
        .onChange(of: navigationOpen) { _, open in
            navigationFocused = open
            if !open { openerFocused = true }
        }
        .onChange(of: weekTick) { _, _ in LifeFeedback.selection() }
        .sheet(isPresented: $showFocusTimer) {
            if let snapshot = planner.snapshot, let profileId = planner.state?.envelope.profileId {
                SpreadFocusTimerSheet(timer: focusTimer, profileId: profileId,
                                      roles: snapshot.roles, preferredRoleId: preferredFocusRoleId)
                    .preferredColorScheme(colorScheme)
            }
        }
        .sheet(isPresented: $showPlanAhead) {
            if let snapshot = planner.snapshot {
                LifePlanAheadSheet(planner: planner, snapshot: snapshot)
                    // Sheets are separate presentations: match Life’s resolved system/app appearance.
                    .preferredColorScheme(colorScheme)
            }
        }
        .sheet(item: $localSheet, content: sheetContent)
        .task(id: planner.state?.revision) {
            guard planner.undoId != nil || planner.redoId != nil else {
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : SpreadMotion.historyExit) {
                    historyVisible = false
                }
                return
            }
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : SpreadMotion.historyEntrance) {
                historyVisible = true
            }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : SpreadMotion.historyExit) {
                historyVisible = false
            }
        }
        // A container identifier on a non-element view is pushed onto every
        // descendant element, replacing ids such as life-navigation and
        // life-more. Making the root a containing element keeps its own id
        // while each child keeps its id, label and VoiceOver order.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("life-root")
        #if DEBUG
        .modifier(LifeDebugDynamicTypeOverride())
        #endif
    }

    private var pageTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .offset(x: pageDirection * 28).combined(with: .opacity),
            removal: .offset(x: -pageDirection * 28).combined(with: .opacity)
        )
    }
    /// True while one Life card is in the Wallet-style focus state.
    private var lifeFocused: Bool { destination == .life && focusedRole != nil }
    private var header: some View {
        HStack(spacing: Spread.space2) {
            if lifeFocused {
                Button {
                    withAnimation(reduceMotion ? nil : SpreadTactile.walletFocus) { focusedRole = nil }
                } label: {
                    SpreadIcon(name: "lucide-x", size: 20).frame(width: Spread.minimumTarget, height: Spread.minimumTarget)
                        .background(LifePalette.surface, in: Circle())
                }.accessibilityLabel("Close Life area").accessibilityIdentifier("life-close-focus")
                    .transition(.opacity)
            } else {
                Button { navigate(.life) } label: {
                    HStack(spacing: Spread.space2) { SpreadBrandMark(size: 27); Text("Spread").font(.title3.bold()) }
                        .frame(minHeight: Spread.minimumTarget)
                }.buttonStyle(.plain).accessibilityLabel("Spread, Life").accessibilityIdentifier("life-home")
                    .transition(.opacity)
            }
            Spacer(minLength: 4)
            Button(action: onMore) {
                SpreadIcon(name: "lucide-ellipsis", size: 20).frame(width: Spread.minimumTarget, height: Spread.minimumTarget)
                    .background(LifePalette.surface, in: Circle())
            }.accessibilityLabel("More").accessibilityIdentifier("life-more")
        }.padding(.horizontal, Spread.space4).padding(.vertical, Spread.space1)
            .background(LifePalette.canvas, ignoresSafeAreaEdges: .top)
            .zIndex(1)
    }
    @ViewBuilder private func surface(_ snapshot: PlannerSnapshot, viewportHeight: CGFloat, viewportWidth: CGFloat) -> some View {
        switch destination {
        case .life: life(snapshot, viewportHeight: viewportHeight, viewportWidth: viewportWidth)
        case .hours:
            LifeHoursView(planner: planner, snapshot: snapshot, onHelp: { localSheet = .help }, selectedRole: $hoursSelectedRole)
        case .week:
            VStack(alignment: .leading, spacing: Spread.space3) {
                HStack(alignment: .center, spacing: Spread.space3) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Your week").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Text("One day at a time.")
                            .font(.subheadline).foregroundStyle(LifePalette.secondary)
                    }
                    Spacer(minLength: 0)
                    Button {
                        showPlanAhead = true
                    } label: {
                        Label { Text("Planner") } icon: { SpreadIcon(name: "lucide-calendar-clock", size: 18) }
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: Spread.minimumTarget)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("life-plan-ahead-open")
                }
                LifeWeekView(planner: planner, snapshot: snapshot, onOpenTask: onOpenTask,
                             onReserve: { localSheet = .reserve($0) },
                             onManage: { localSheet = .manage($0) }, onDelete: { _ in },

                             selectedRole: $weekSelectedRole, ritualDay: $ritualWeekDay)
            }.accessibilityElement(children: .contain).accessibilityIdentifier("life-week-page")
        }
    }
    private func life(_ snapshot: PlannerSnapshot, viewportHeight: CGFloat, viewportWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Spread.space4) {
            if !lifeFocused {
                lifeOverview(snapshot)
                    .transition(.opacity)
            }
            if snapshot.roles.isEmpty {
                // Designed empty state: a heading, one plain sentence and the single creation action.
                VStack(alignment: .leading, spacing: 6) {
                    Text("No Life areas yet").font(.title3.bold()).foregroundStyle(LifePalette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text("Add one for each Life area you want to plan, such as Work, Family or Health.")
                        .font(.body).foregroundStyle(LifePalette.secondary)
                }
                newLifeArea
            } else if !snapshot.roles.isEmpty {
                LifeWalletStack(planner: planner, snapshot: snapshot, roles: snapshot.roles,
                                selectedRole: $focusedRole,
                                viewportHeight: viewportHeight, viewportWidth: viewportWidth)
                    .zIndex(2)
            }
            if let id = focusedRole, let role = snapshot.roles.first(where: { $0.id == id }) {
                cardButtons(role)
                details(role, snapshot: snapshot)
                    .id(id)
                    // Keep old and new fields visually connected as focus changes.
                    .transition(SpreadTactile.walletDetailReveal(
                        reduceMotion: reduceMotion, reduceTransparency: reduceTransparency))
            } else if !snapshot.roles.isEmpty {
                Text("Tap a card to view its details and tasks.").font(.subheadline).foregroundStyle(LifePalette.secondary)
                    .frame(maxWidth: .infinity).padding(.top, Spread.space3)
            }
            if !snapshot.roles.isEmpty && !lifeFocused { newLifeArea }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("life-page")
    }

    private var currentFirstWeekScope: FirstWeekScope? {
        planner.state.map(FirstWeekScope.init)
    }

    private var showsFirstWeek: Bool {
        firstWeekScope != nil && firstWeekScope == currentFirstWeekScope
    }

    private var blocksPlanner: Bool {
        firstWeekScope != nil || (canOfferFirstWeek && !checkedFirstWeekOffer)
    }

    private func refreshFirstWeek() {
        guard let scope = currentFirstWeekScope, let snapshot = planner.snapshot, !planner.busy else { return }
        if let firstWeekScope {
            guard firstWeekScope == scope, let firstWeekStep, planner.saveFailure == nil else { return }
            // A deleted area cannot leave the guide in an editor with no target.
            if let id = firstWeekEditor?.roleID, !snapshot.roles.contains(where: { $0.id == id }) {
                firstWeekEditor = nil
            }
            var roleID = firstWeekStep.roleID
            if firstWeekStep == .area {
                // Seeded areas already exist when the guide asks the person to add their first one.
                guard let created = snapshot.roles.first(where: { !firstWeekStartingAreas.contains($0.id) }) else { return }
                roleID = created.id
                let defaults = UserDefaults.standard
                if defaults.string(forKey: LifeFirstWeekStep.pendingProfileKey) == scope.profileID {
                    defaults.set(scope.weekKey, forKey: LifeFirstWeekStep.pendingWeekKey)
                    defaults.set(created.id, forKey: LifeFirstWeekStep.pendingRoleKey)
                }
            }
            let next = LifeFirstWeekStep.next(in: snapshot, preferredRoleID: roleID)
            // Keep the editor in place while a person finishes making changes.
            if firstWeekEditor == nil { self.firstWeekStep = next }
        } else if canOfferFirstWeek && !checkedFirstWeekOffer {
            checkedFirstWeekOffer = true
            let defaults = UserDefaults.standard
            guard planner.recoveryNotice == nil, planner.saveFailure == nil,
                  LifeFirstWeekStep.canStart(in: snapshot, profileID: scope.profileID, defaults: defaults) else { return }
            beginRequiredFirstWeek(in: snapshot, scope: scope)
        }
    }

    private func beginRequiredFirstWeek(in snapshot: PlannerSnapshot, scope: FirstWeekScope) {
        let defaults = UserDefaults.standard
        let resumesProfile = defaults.string(forKey: LifeFirstWeekStep.pendingProfileKey) == scope.profileID
        let pendingRole = resumesProfile ? defaults.string(forKey: LifeFirstWeekStep.pendingRoleKey) : nil
        let hasProgress = resumesProfile && (pendingRole != nil
            || defaults.string(forKey: LifeFirstWeekStep.pendingWeekKey) == scope.weekKey
            || !snapshot.isUntouchedFirstRun)

        firstWeekScope = scope
        firstWeekEditor = nil
        firstWeekStartingAreas = Set(snapshot.roles.map(\.id))
        firstWeekStep = hasProgress ? .next(in: snapshot, preferredRoleID: pendingRole) : nil

        if !resumesProfile {
            defaults.removeObject(forKey: LifeFirstWeekStep.pendingWeekKey)
            defaults.removeObject(forKey: LifeFirstWeekStep.pendingRoleKey)
        }
        defaults.set(scope.profileID, forKey: LifeFirstWeekStep.pendingProfileKey)
    }

    private func dismissFirstWeek() {
        firstWeekScope = nil
        firstWeekStep = nil
        firstWeekEditor = nil
        firstWeekStartingAreas = []
    }

    private func finishFirstWeek() {
        UserDefaults.standard.set(true, forKey: LifeFirstWeekStep.handledKey)
        UserDefaults.standard.removeObject(forKey: LifeFirstWeekStep.pendingProfileKey)
        UserDefaults.standard.removeObject(forKey: LifeFirstWeekStep.pendingWeekKey)
        UserDefaults.standard.removeObject(forKey: LifeFirstWeekStep.pendingRoleKey)
        dismissFirstWeek()
    }

    private var firstWeekChapter: LifeFirstWeekChapter {
        let chapter = firstWeekStep?.chapter ?? .welcome
        return chapter == .complete && !dailyRemindersEnabled && !firstWeekRemindersSkipped ? .reminders : chapter
    }

    // Each guide editor replaces the story at the root. The planner is mounted only after leaving the guide.
    @ViewBuilder private var firstWeekSurface: some View {
        switch firstWeekEditor {
        case .area:
            NewSpreadSheet(planner: planner, onClose: closeFirstWeekEditor)
        case .hours(let id):
            if let snapshot = planner.snapshot {
                firstWeekBudgetEditor(snapshot, roleID: id)
            }
        case .days(let id), .task(let id):
            if let snapshot = planner.snapshot, let role = snapshot.roles.first(where: { $0.id == id }) {
                switch cardStage {
                case .placeDays:
                    LifeReserveSheet(planner: planner, roleId: id, onClose: closeFirstWeekEditor)
                case .detail(let taskID):
                    TaskSheet(planner: planner, roleId: id, taskId: taskID, guideDone: closeFirstWeekEditor)
                default:
                    firstWeekCard(role, snapshot: snapshot)
                }
            }
        case .complete, nil:
            LifeFirstWeekStory(chapter: firstWeekChapter, onAction: performFirstWeekAction,
                               onExit: firstWeekReplay > 0 ? dismissFirstWeek : nil,
                               onSkipReminders: { firstWeekRemindersSkipped = true })
        }
    }

    private func firstWeekCard(_ role: Responsibility, snapshot: PlannerSnapshot) -> some View {
        let instruction: String
        switch cardStage {
        case .card: instruction = firstWeekEditor == .days(role.id) ? "Tap Plan days on your card." : "Tap Tasks on your card."
        case .tasks: instruction = "Tap Add a task."
        case .name: instruction = nameInstruction
        case .saved: instruction = "Tap your task to see its details."
        case .detail, .placeDays: instruction = ""
        }
        return GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: Spread.space3) {
                        LifeWalletStack(planner: planner, snapshot: snapshot, roles: [role],
                                        selectedRole: .constant(role.id), viewportHeight: viewport.size.height,
                                        viewportWidth: viewport.size.width)
                            .allowsHitTesting(false)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(role.name)
                        cardButtons(role, coaching: true)
                        details(role, snapshot: snapshot, coaching: true)
                    }
                    .frame(maxWidth: 700).padding(Spread.space4).frame(maxWidth: .infinity)
                }
                .firstWeekInstruction(instruction, onBack: closeFirstWeekEditor, backDisabled: planner.busy)
                .onChange(of: cardStage) { _, next in
                    if next.tasksVisible { proxy.scrollTo("guided-task-notebook", anchor: .center) }
                }
            }
        }
        .background(LifePalette.canvas.ignoresSafeArea())
        .foregroundStyle(LifePalette.ink)
    }

    private func closeFirstWeekEditor() {
        guard showsFirstWeek else { return }
        firstWeekEditor = nil
        planner.error = nil
        planner.hoursShortage = nil
        refreshFirstWeek()
    }

    private func performFirstWeekAction() {
        guard firstWeekChapter != .reminders else { return }
        switch firstWeekStep {
        case nil:
            // The seed includes default Life areas, but a new planner should choose an area first.
            firstWeekStartingAreas = Set(planner.snapshot?.roles.map(\.id) ?? [])
            firstWeekStep = .area
        case .hours(let id):
            prepareBudget(for: id)
            firstWeekEditor = firstWeekStep
        case .area, .days, .task:
            cardStage = .card
            nameInstruction = "Type one thing to do, like “Water the plant.”"
            firstWeekEditor = firstWeekStep
        case .complete:
            finishFirstWeek()
            navigate(.week)
        }
    }

    private var newLifeArea: some View {
        Button(action: onNewRole) {
            HStack(spacing: 10) {
                SpreadIcon(name: "lucide-circle-plus", size: 22)
                    .font(.title3)
                    .foregroundStyle(Spread.accent)
                Text("Add Life")
                    .font(.headline)
                    .foregroundStyle(LifePalette.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spread.space4)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(LifePalette.surface, in: RoundedRectangle(cornerRadius: Spread.radiusRow))
            .overlay(RoundedRectangle(cornerRadius: Spread.radiusRow)
                .strokeBorder(LifePalette.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.spreadPress)
        .accessibilityIdentifier("life-new-area")
    }

    /// Weekly Time is now the primary full-width Life control, not a sidebar
    /// alongside a redundant Life heading. The budget editor stays attached.
    private func lifeOverview(_ snapshot: PlannerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Spread.space3) {
            timeBudgetControl(snapshot, compact: true)
                .frame(maxWidth: .infinity)
            if let issue = snapshot.recurrenceIssue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Spread.danger)
                    .accessibilityIdentifier("life-recurrence-issue")
            }
            if budgetExpanded {
                budgetEditor(snapshot)
                    .transition(SpreadTactile.walletDetailReveal(
                        reduceMotion: reduceMotion, reduceTransparency: reduceTransparency))
                    .accessibilityIdentifier("life-budget-editor")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("life-time-overview")
    }

    private func timeBudgetControl(_ snapshot: PlannerSnapshot, compact: Bool) -> some View {
        LifeWeeklyTimeBudget(
            roles: snapshot.roles,
            capacity: snapshot.life?.capacityHours,
            compact: compact,
            expanded: budgetExpanded,
            onToggle: {
                if budgetExpanded {
                    withAnimation(reduceMotion ? nil : SpreadTactile.walletFocus) {
                        budgetExpanded = false
                    }
                } else {
                    openBudget(for: nil)
                }
            },
            onSelectRole: { id in openBudget(for: id) }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("life-weekly-time-summary")
    }

    private func prepareBudget(for roleID: String?) {
        budgetRoleID = roleID
        budgetCapacityText = planner.snapshot?.life?.capacityHours.map(SpreadHours.text) ?? ""
        capacityEntryVisible = false
        budgetError = nil
    }

    private func openBudget(for roleID: String?) {
        prepareBudget(for: roleID)
        withAnimation(reduceMotion ? nil : SpreadTactile.walletFocus) {
            focusedRole = nil
            budgetExpanded = true
        }
        LifeFeedback.selection()
    }

    private enum GuideBudgetTarget: Hashable {
        case weeklyTotal, entry, areaHours, retry, done

        var instruction: String {
            switch self {
            case .weeklyTotal: return "Tap the number or Set hours."
            case .entry: return "Use these hours or type your own. Then tap Set."
            case .areaHours: return "Tap the right arrow to give your Life area some hours."
            case .retry: return "Tap Retry saving to keep your hours."
            case .done: return "Tap Done to continue."
            }
        }
    }

    private func firstWeekBudgetEditor(_ snapshot: PlannerSnapshot, roleID: String) -> some View {
        let capacity = snapshot.life?.capacityHours ?? 0
        let areaHours = snapshot.roles.first { $0.id == roleID }?.hours ?? 0
        let target: GuideBudgetTarget
        if planner.saveFailure != nil {
            target = .retry
        } else if capacityEntryVisible {
            target = .entry
        } else if capacity <= 0 || (areaHours <= 0 && capacity - LifeBudgetBarMath.assigned(snapshot.roles) < 0.5) {
            target = .weeklyTotal
        } else {
            target = areaHours > 0 ? .done : .areaHours
        }

        return ScrollViewReader { proxy in
            ScrollView {
                budgetEditor(snapshot, guideTarget: target)
                    .frame(maxWidth: 620).padding(Spread.space4).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .firstWeekInstruction(target.instruction, onBack: closeFirstWeekEditor, backDisabled: planner.busy)
            .foregroundStyle(LifePalette.ink)
            .tint(LifePalette.accent)
            .background(LifePalette.canvas.ignoresSafeArea())
            .onChange(of: target, initial: true) { _, next in
                switch next {
                case .done, .areaHours, .retry:
                    proxy.scrollTo(next, anchor: next == .done ? .top : .center)
                case .weeklyTotal, .entry: break
                }
            }
        }
    }

    private func budgetEditor(_ snapshot: PlannerSnapshot, guideTarget: GuideBudgetTarget? = nil) -> some View {
        let assigned = LifeBudgetBarMath.assigned(snapshot.roles)
        let capacity = snapshot.life?.capacityHours
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Your weekly hours").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") {
                    if guideTarget != nil { closeFirstWeekEditor() }
                    else {
                        withAnimation(reduceMotion ? nil : SpreadTactile.walletFocus) {
                            budgetExpanded = false
                        }
                    }
                }
                .frame(minHeight: Spread.minimumTarget)
                .disabled(guideTarget != nil && (guideTarget != .done || planner.busy))
                .accessibilityIdentifier("life-budget-done")
                .firstWeekSpotlight(guideTarget.map { $0 == .done })
                .id(GuideBudgetTarget.done)
            }
            if snapshot.recurringPlans?.isEmpty == false {
                Text("Changes here affect only this week. Edit repeating schedules in Planner.")
                    .font(.caption)
                    .foregroundStyle(LifePalette.secondary)
            }
            SpreadArrowValueControl(
                value: capacity.map { SpreadHours.text($0) + "h" } ?? "Set hours",
                detail: "Weekly total",
                onValue: {
                    if guideTarget != nil {
                        let needsAreaTime = snapshot.roles.first { $0.id == budgetRoleID }?.hours == 0
                        let minimum = max(1, assigned + (needsAreaTime ? 0.5 : 0))
                        budgetCapacityText = SpreadHours.text(min(168, max(capacity ?? 0, minimum)))
                    } else {
                        budgetCapacityText = capacity.map(SpreadHours.text) ?? ""
                    }
                    capacityEntryVisible = true
                    capacityInputFocused = true
                },
                valueIdentifier: "life-budget-capacity-value",
                guideValue: guideTarget.map { $0 == .weeklyTotal },
                leftDisabled: planner.busy || capacity == nil || (capacity ?? 0) - 1 < assigned,
                rightDisabled: planner.busy || (capacity ?? 0) + 1 > 168,
                leftLabel: "Remove one weekly hour",
                rightLabel: "Add one weekly hour",
                onMove: { direction in
                    adjustCapacity(by: Double(direction), snapshot: snapshot)
                }
            )
            .accessibilityIdentifier("life-budget-capacity-controls")
            if capacity == nil {
                Text("Set your weekly total first. Area hours unlock after that.")
                    .font(.caption)
                    .foregroundStyle(LifePalette.secondary)
                    .accessibilityIdentifier("life-budget-capacity-required")
            }
            if capacityEntryVisible {
                let entryLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spread.space2))
                    : AnyLayout(HStackLayout(spacing: 10))
                entryLayout {
                    TextField("Weekly hours", text: $budgetCapacityText)
                        .keyboardType(.decimalPad)
                        .focused($capacityInputFocused)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: Spread.minimumTarget)
                        .background(LifePalette.fill, in: RoundedRectangle(cornerRadius: Spread.radiusSmall))
                        .accessibilityIdentifier("life-budget-capacity-input")
                        .onAppear { capacityInputFocused = true }
                    Button("Set") {
                        commitBudgetCapacity(snapshot)
                        if budgetError == nil {
                            capacityInputFocused = false
                            capacityEntryVisible = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(planner.busy)
                    .frame(minHeight: Spread.minimumTarget)
                    .accessibilityIdentifier("life-budget-save-capacity")
                    Button("Cancel") {
                        budgetError = nil
                        capacityInputFocused = false
                        capacityEntryVisible = false
                    }
                    .buttonStyle(.bordered)
                    .frame(minHeight: Spread.minimumTarget)
                }
                .firstWeekSpotlight(guideTarget.map { $0 == .entry })
            }
            HStack {
                Text(SpreadHours.text(assigned) + "h budgeted")
                Spacer()
                Text(capacity.map { SpreadHours.text(max(0, $0 - assigned)) + "h available" }
                     ?? "Set weekly hours")
            }
            .font(.subheadline)
            .foregroundStyle(LifePalette.secondary)
            .accessibilityElement(children: .combine)
            if !snapshot.roles.isEmpty {
                Text("Choose a Life area to adjust").font(.subheadline.weight(.semibold))
                ScrollView(.horizontal) {
                    HStack(spacing: Spread.space2) {
                        ForEach(snapshot.roles) { role in
                            let isSelected: Bool = budgetRoleID == role.id
                            let hoursText: String = SpreadHours.text(role.hours)
                            let spokenName: String = role.name + ", " + SpreadHours.spoken(role.hours)
                            let traits: AccessibilityTraits = isSelected ? AccessibilityTraits.isSelected : []
                            Button {
                                budgetRoleID = role.id
                                LifeFeedback.selection()
                            } label: {
                                LifeBudgetChip(
                                    name: role.name,
                                    hours: hoursText + "h",
                                    color: chipColor(role),
                                    selected: isSelected)
                            }
                            .buttonStyle(.spreadPress)
                            .accessibilityLabel(spokenName)
                            .accessibilityAddTraits(traits)
                            .disabled(guideTarget != nil && !isSelected)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if let selected = snapshot.roles.first(where: { $0.id == budgetRoleID }) {
                VStack(alignment: .leading, spacing: Spread.space2) {
                    Text(selected.name).font(.headline)
                    SpreadArrowValueControl(
                        value: SpreadHours.text(selected.hours) + "h",
                        detail: "This week",
                        valueIdentifier: "life-budget-role-value",
                        guideIncrease: guideTarget.map { $0 == .areaHours },
                        leftDisabled: planner.busy ||
                            selected.hours - 0.5 < snapshot.placedHours(for: selected.id),
                        rightDisabled: planner.busy || capacity == nil ||
                            assigned + 0.5 > (capacity ?? 0),
                        leftLabel: "Remove half an hour from " + selected.name,
                        rightLabel: "Add half an hour to " + selected.name,
                        onMove: { direction in
                            adjustRole(selected, by: Double(direction) * 0.5, snapshot: snapshot)
                        }
                    )
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("life-budget-role-controls")
                .id(GuideBudgetTarget.areaHours)
            }
            if let message = budgetError ?? (guideTarget == nil ? nil : (planner.error ?? planner.saveFailure)) {
                Text(message).font(.callout).foregroundStyle(Spread.danger)
                    .accessibilityIdentifier("life-budget-error")
            }
            if guideTarget == .retry {
                Button("Retry saving") { Task { _ = await planner.send(["type": "retrySave"]) } }
                    .frame(minHeight: Spread.minimumTarget)
                    .disabled(planner.busy)
                    .firstWeekSpotlight(true)
                    .id(GuideBudgetTarget.retry)
            }
        }
        .padding(Spread.space4)
        .background(LifePalette.surface, in: RoundedRectangle(cornerRadius: Spread.radiusCard))
        .overlay(RoundedRectangle(cornerRadius: Spread.radiusCard)
            .strokeBorder(LifePalette.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private func commitBudgetCapacity(_ snapshot: PlannerSnapshot) {
        let text = budgetCapacityText.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(text), value.isFinite, value >= LifeBudgetBarMath.assigned(snapshot.roles),
              value <= 168, value >= 0, (value * 2).rounded() == value * 2 else {
            budgetError = "Enter a valid weekly total in half-hour steps, no less than the hours already budgeted."
            return
        }
        budgetError = nil
        Task {
            _ = await planner.send(["type": "setLifeCapacity", "hours": value])
        }
    }

    private func adjustCapacity(by delta: Double, snapshot: PlannerSnapshot) {
        guard let capacity = snapshot.life?.capacityHours else { return }
        let next = capacity + delta
        guard next >= LifeBudgetBarMath.assigned(snapshot.roles), next <= 168 else { return }
        budgetCapacityText = SpreadHours.text(next)
        commitBudgetCapacity(snapshot)
    }

    private func adjustRole(_ role: Responsibility, by delta: Double, snapshot: PlannerSnapshot) {
        guard let capacity = snapshot.life?.capacityHours else {
            budgetError = "Set weekly hours first."
            return
        }
        let next = role.hours + delta
        let reserved = snapshot.placedHours(for: role.id)
        guard next >= reserved, next >= 0, next <= 168,
              LifeBudgetBarMath.assigned(snapshot.roles) + delta <= capacity else { return }
        budgetError = nil
        Task {
            _ = await planner.send(["type": "setLifeBudget", "roleId": role.id, "hours": next])
        }
    }

    private func cardButtons(_ role: Responsibility, coaching: Bool = false) -> some View {
        let isOpen = coaching ? cardStage.tasksVisible : tasksOpen
        let roleTint = Color(hex: role.color)
        return HStack(spacing: Spread.space3) {
            Button {
                localSheet = .manage(role.id)
            } label: {
                Label { Text("Details") } icon: { SpreadIcon(name: "lucide-sliders-horizontal", size: 18) }
                    .frame(maxWidth: .infinity, minHeight: Spread.minimumTarget)
            }
            .buttonStyle(.spreadPress)
            .foregroundStyle(LifePalette.ink)
            .background(LifePalette.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(LifePalette.line, lineWidth: 1))
            .accessibilityHint("Edit the name, intention, weekly hours, symbol and color, or delete this Life area")
            .accessibilityIdentifier("life-details-button")
            .disabled(coaching)
            Button {
                withAnimation(reduceMotion ? nil : SpreadTactile.snap) {
                    if coaching { cardStage = .tasks } else { tasksOpen.toggle() }
                }
            } label: {
                Label {
                    Text("Tasks")
                } icon: {
                    SpreadIcon(name: isOpen ? "lucide-chevron-up" : "lucide-list-todo", size: 18)
                }
                    .frame(maxWidth: .infinity, minHeight: Spread.minimumTarget)
            }
            .buttonStyle(.spreadPress)
            .foregroundStyle(LifePalette.ink)
            .background(isOpen ? LifePalette.fill : LifePalette.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(isOpen ? roleTint.opacity(0.72) : LifePalette.line, lineWidth: 1))
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityHint("Show or hide this area's tasks")
            .accessibilityIdentifier("life-tasks-button")
            .disabled(coaching && !(firstWeekEditor == .task(role.id) && cardStage == .card))
            .firstWeekSpotlight(coaching ? firstWeekEditor == .task(role.id) && cardStage == .card : nil, radius: 24)
        }
        .padding(.horizontal, Spread.space1)
    }

    /// One obvious planning action, with extra details shown only when needed.
    private func details(_ role: Responsibility, snapshot: PlannerSnapshot, coaching: Bool = false) -> some View {
        let roleTint = Color(hex: role.color)
        let weekdayHours = LifeCardWeekDistribution.hours(for: role.id, snapshot: snapshot)
        let placed = LifeCardWeekDistribution.assigned(weekdayHours)
        let remaining = snapshot.remainingHours(for: role.id)
        return VStack(alignment: .leading, spacing: Spread.space3) {
            if coaching ? cardStage.tasksVisible : tasksOpen {
                VStack(alignment: .leading, spacing: 0) {
                    if coaching {
                        guidedNotebook(role, snapshot: snapshot)
                    } else {
                        LifeTaskRows(planner: planner, snapshot: snapshot,
                                     tasks: snapshot.tasks(for: role.id), onOpenTask: onOpenTask)
                        LifeQuickAdd(planner: planner, roleId: role.id, onOpenTask: onOpenTask)
                            .padding(.horizontal, Spread.space3).padding(.vertical, 6)
                    }
                }
                .background(LifePalette.fill, in: RoundedRectangle(cornerRadius: Spread.radiusInset))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("life-task-notebook")
                .id("guided-task-notebook")
            }
            HStack(spacing: Spread.space3) {
                VStack(alignment: .leading, spacing: Spread.space1) {
                    Text(SpreadHours.text(max(0, remaining)) + "h to plan")
                        .font(.headline)
                    Text(role.name + " · " + SpreadHours.text(placed) + "h on days")
                        .font(.subheadline).foregroundStyle(LifePalette.secondary)
                }
                Spacer(minLength: 0)
                Button("Plan days") {
                    if coaching { cardStage = .placeDays } else { localSheet = .reserve(role.id) }
                }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: Spread.minimumTarget)
                    .padding(.horizontal, 14)
                    .foregroundStyle(LifePalette.ink)
                    .background(roleTint.opacity(0.14), in: Capsule())
                    .background(LifePalette.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(roleTint.opacity(0.82), lineWidth: 1.5))
                    .buttonStyle(.spreadPress)
                    .accessibilityIdentifier("life-place-hours")
                    .disabled(coaching && firstWeekEditor != .days(role.id))
                    .firstWeekSpotlight(coaching ? firstWeekEditor == .days(role.id) : nil, radius: 24)
            }
            Button {
                preferredFocusRoleId = role.id
                showFocusTimer = true
            } label: {
                Label { Text("Focus timer") } icon: { SpreadIcon(name: "lucide-timer", size: 18) }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: Spread.minimumTarget, alignment: .leading)
            }
            .foregroundStyle(LifePalette.ink)
            .buttonStyle(.spreadPress)
            .accessibilityIdentifier("life-focus-timer")
                .disabled(coaching)
            if let context = planner.captureContext, context.week == snapshot.weekKey,
               let area = context.destinations.first(where: { $0.id == role.id }) {
                Button {
                    localSheet = .actualTime(role.id)
                } label: {
                    let balance = area.budgetSeconds - area.actualSeconds
                    Label("\(SpreadQuickTime.duration(balance)) \(balance < 0 ? "over budget" : "left to spend")", systemImage: "clock.badge.checkmark")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: Spread.minimumTarget, alignment: .leading)
                }
                .foregroundStyle(LifePalette.ink)
                .buttonStyle(.spreadPress)
                .accessibilityIdentifier("life-actual-time")
                .disabled(coaching)
            }
            Button {
                openBudget(for: role.id)
            } label: {
                Label { Text("Adjust weekly hours") } icon: { SpreadIcon(name: "lucide-sliders-horizontal", size: 18) }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: Spread.minimumTarget, alignment: .leading)
            }
            .foregroundStyle(LifePalette.ink)
            .buttonStyle(.spreadPress)
            .accessibilityIdentifier("life-change-area-hours")
                .disabled(coaching)
            if placed > 0 {
                DisclosureGroup("Days on your calendar") {
                    VStack(spacing: 6) {
                        ForEach(0..<7, id: \.self) { index in
                            if weekdayHours[index] > 0 {
                                HStack {
                                    Text(PlannerDates.label(
                                        PlannerDates.date(PlannerDates.dayISO(
                                            weekKey: snapshot.weekKey, index: index)),
                                        pattern: "EEEE"))
                                    Spacer()
                                    Text(SpreadHours.text(weekdayHours[index]) + "h")
                                        .monospacedDigit()
                                }
                                .font(.subheadline)
                            }
                        }
                    }
                }
                .tint(LifePalette.ink)
                .accessibilityIdentifier("life-planned-days")
                .disabled(coaching)
            }
        }
        .padding(Spread.space4)
        .background(LifePalette.surface, in: RoundedRectangle(cornerRadius: Spread.radiusCard))
        .overlay(RoundedRectangle(cornerRadius: Spread.radiusCard)
            .strokeBorder(LifePalette.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("life-task-details")
    }
    @ViewBuilder private func guidedNotebook(_ role: Responsibility, snapshot: PlannerSnapshot) -> some View {
        let savedID: String? = {
            if case .saved(let id) = cardStage { return id }
            return nil
        }()
        LifeTaskRows(planner: planner, snapshot: snapshot, tasks: snapshot.tasks(for: role.id),
                     guideTaskID: savedID, onOpenTask: { _, id in cardStage = .detail(id) })
            .disabled(savedID == nil)
        if cardStage == .tasks {
            Button { cardStage = .name } label: {
                Label("Add a task", systemImage: "plus")
                    .frame(maxWidth: .infinity, minHeight: Spread.minimumTarget, alignment: .leading)
            }
            .buttonStyle(.spreadPress)
            .firstWeekSpotlight(true)
            .padding(Spread.space3)
        } else if cardStage == .name {
            LifeQuickAdd(planner: planner, roleId: role.id, onOpenTask: { _, id in cardStage = .saved(id) },
                         onCancel: { cardStage = .tasks }, inlineInstruction: { nameInstruction = $0 })
                .padding(Spread.space3)
        }
    }

    private var history: some View {
        HStack {
            Button("Undo") {
                guard let id = planner.undoId else { return }
                Task { _ = await planner.send(["type": "undo", "editId": id]) }
            }.disabled(planner.undoId == nil || planner.busy).accessibilityIdentifier("life-undo")
            Button("Redo") {
                guard let id = planner.redoId else { return }
                Task { _ = await planner.send(["type": "redo", "editId": id]) }
            }.disabled(planner.redoId == nil || planner.busy).accessibilityIdentifier("life-redo")
        }
        .buttonStyle(.bordered)
        .tint(LifePalette.accent)
        .padding(.horizontal, 10).padding(.vertical, Spread.space1)
        .background(LifePalette.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(LifePalette.line, lineWidth: 0.5))
        .shadow(color: Spread.shadow, radius: 8, y: 4)
        .transition(reduceMotion ? .opacity : .asymmetric(
            insertion: .offset(y: 16).combined(with: .opacity),
            removal: .offset(y: 12).combined(with: .opacity)
        ))
    }
    private func bottom(_ snapshot: PlannerSnapshot, wide: Bool) -> some View {
        VStack(spacing: 6) {
            if let profileId = planner.state?.envelope.profileId,
               let session = focusTimer.visibleSession(for: profileId), SpreadFocusMachine.isOnScreen(session) {
                Button {
                    preferredFocusRoleId = session.roleId
                    showFocusTimer = true
                } label: {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        HStack(spacing: 8) {
                            SpreadIcon(name: session.currentKind == .rest ? "lucide-coffee" : "lucide-timer", size: 18)
                            Text(session.roleName).lineLimit(1)
                            Spacer(minLength: 8)
                            // A finished stretch with a next step waits for a tap, so it shows "Next", not 00:00.
                            Text(session.phase == .finished ? "Next"
                                 : SpreadFocusClock.display(session.remaining(at: context.date)))
                                .monospacedDigit()
                            SpreadIcon(name: "lucide-chevron-up", size: 18)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LifePalette.ink)
                        .padding(.horizontal, 14)
                        .frame(minHeight: Spread.minimumTarget)
                        .background(LifePalette.surface, in: Capsule())
                    }
                }
                .buttonStyle(.spreadPress)
                .accessibilityLabel("Focus timer, " + session.roleName)
                .accessibilityIdentifier("spread-focus-mini")
            }
            // Shared anchored feedback: independent of Life/Week page content.
            if historyVisible && (planner.undoId != nil || planner.redoId != nil) { history }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spread.space2) {
                    lifeWeekToggle
                    crown(snapshot)
                }
                VStack(spacing: Spread.space2) {
                    lifeWeekToggle
                    crown(snapshot)
                }
            }
        }
        .padding(.horizontal, Spread.space4)
        .padding(.vertical, Spread.space2)
        .background(LifePalette.surface, ignoresSafeAreaEdges: .bottom)
    }

    /// Two destinations, one consistent control. Hours editing now lives on Life.
    private var lifeWeekToggle: some View {
        HStack(spacing: 2) {
            ForEach([LifeDestination.life, LifeDestination.week]) { item in
                lifeWeekToggleButton(item)
            }
        }
        .padding(3)
        .background(LifePalette.fill, in: RoundedRectangle(cornerRadius: Spread.radiusRow))
        .overlay(RoundedRectangle(cornerRadius: Spread.radiusRow)
            .strokeBorder(LifePalette.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("life-week-toggle")
    }

    // Keep the ForEach content small. Xcode's release optimizer timed out
    // type-checking the original nested Button/VStack/modifier expression.
    private func lifeWeekToggleButton(_ item: LifeDestination) -> some View {
        let selected = destination == item
        return Button {
            navigate(item)
        } label: {
            lifeWeekToggleLabel(item, selected: selected)
        }
        .buttonStyle(.spreadPress)
        .accessibilityLabel(item.rawValue)
        .accessibilityHint(item == .life ? "Show Life areas" : "Show the calendar week")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("life-nav-" + item.rawValue.lowercased())
    }

    private func lifeWeekToggleLabel(_ item: LifeDestination, selected: Bool) -> some View {
        VStack(spacing: 2) {
            if item == .life {
                SpreadBrandMark(size: 23)
            } else {
                SpreadIcon(name: "lucide-calendar-days", size: 18)
                    .font(.subheadline)
            }
            Text(item.rawValue)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(selected ? Spread.onAccent : Spread.ink)
        .frame(width: 51).frame(minHeight: 52)
        .background(selected ? Spread.accent : Color.clear,
                    in: RoundedRectangle(cornerRadius: Spread.radiusSmall))
        .contentShape(Rectangle())
    }
    private func crown(_ snapshot: PlannerSnapshot) -> some View {
        WeekCrownView(title: PlannerDates.label(PlannerDates.date(snapshot.weekKey), pattern: "MMM d"),
                      detail: "Calendar week", onDetail: today, onMove: goWeek)
            .accessibilityIdentifier("life-week-navigator")
    }
    private func navigation(width: CGFloat) -> some View {
        let trayWidth = min(CGFloat(300), max(CGFloat(0), width - CGFloat(32)))
        let dragProgress = min(1.0, Double(abs(navigationDrag) / max(CGFloat(1), trayWidth)))
        return ZStack(alignment: crownRight ? .leading : .trailing) {
            Color.black.opacity(navigationOpen ? 0.35 * (1 - dragProgress) : 0)
                .ignoresSafeArea()
                .onTapGesture { closeNavigation() }.accessibilityHidden(true)
            VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        SpreadBrandMark(size: 27); Text("Spread").font(.title2.bold()); Spacer()

                    }
                    ForEach(LifeDestination.allCases) { item in
                        Button { navigate(item) } label: {
                            HStack {
                                // Life carries the Spread logo everywhere it appears (toggle, header, tray).
                                if item == .life { SpreadBrandMark(size: 24) } else { SpreadIcon(name: item.icon) }
                                Text(item.rawValue).font(.headline)
                                Spacer()
                                SpreadIcon(name: destination == item ? "lucide-circle-check" : "lucide-chevron-right", size: 19)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, Spread.space3).frame(minHeight: 52)
                            .spreadChip(selected: destination == item)
                        }.buttonStyle(.spreadPress)
                            .accessibilityAddTraits(destination == item ? .isSelected : [])
                            .accessibilityIdentifier("life-nav-\(item.rawValue.lowercased())")
                    }
                    Button("Gesture help") { closeNavigation(); localSheet = .help }.frame(minHeight: Spread.minimumTarget)
                    Button("More") { closeNavigation(); onMore() }.frame(minHeight: Spread.minimumTarget)
                }.padding(Spread.space5)
            }
            HStack {
                if !crownRight { Spacer(minLength: 0) }
                Button {
                    closeNavigation()
                } label: {
                    SpreadIcon(name: "lucide-x", size: 20).frame(width: Spread.minimumTarget, height: Spread.minimumTarget)
                }
                .accessibilityLabel("Close navigation")
                .accessibilityIdentifier("life-navigation-close")
                .accessibilityFocused($navigationFocused)
                .offset(y: max(0, dockOpenerCenterY - 22))
                if crownRight { Spacer(minLength: 0) }
            }
            .frame(height: dockControlsHeight, alignment: .top)
            .padding(.horizontal, Spread.space4).padding(.vertical, Spread.space2)
            }
            .frame(width: trayWidth).frame(maxHeight: .infinity)
            .background(LifePalette.surface)
            .shadow(color: .black.opacity(0.3125), radius: 20, x: crownRight ? 8.75 : -8.75)
            .offset(x: navigationDrag + (navigationOpen ? 0 : (crownRight ? -trayWidth : trayWidth)))
            .simultaneousGesture(navigationPan(width: trayWidth))
            .animation(reduceMotion ? nil : SpreadTactile.traySlide, value: navigationOpen)
            // The tray is one modal container. Without its own element the modal trait and
            // escape action were pushed onto every control inside, and Close navigation
            // reported the whole tray as its frame, so tray controls were not hittable.
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { closeNavigation() }
        }
    }
    /// The Life area's own colour for its budget chip. Kept in a function so the chip stays quick to type-check.
    private func chipColor(_ role: Responsibility) -> Color {
        Color(hex: role.color)
    }

    private func openPendingWidgetRoutes() {
        openTodayFromWidgetIfNeeded()
        openFocusFromActivityIfNeeded()
        openLifeCardFromWidgetIfNeeded()
    }

    private func openFocusFromActivityIfNeeded() {
        guard !blocksPlanner, UserDefaults.standard.bool(forKey: "native.widget.openFocus"),
              planner.snapshot != nil else { return }
        UserDefaults.standard.removeObject(forKey: "native.widget.openFocus")
        preferredFocusRoleId = focusTimer.session?.roleId
        showFocusTimer = true
    }

    /// A Life card widget shows this week's cards, so a tap goes to today's week first, then to that card.
    private func openLifeCardFromWidgetIfNeeded() {
        guard !blocksPlanner, let id = UserDefaults.standard.string(forKey: "native.widget.openLifeCard"),
              let snapshot = planner.snapshot else { return }
        UserDefaults.standard.removeObject(forKey: "native.widget.openLifeCard")
        pendingWidgetCard = id
        if snapshot.weekKey == PlannerDates.currentWeekKey() {
            applyPendingWidgetCard()
        } else {
            // The week change clears any focused card, then applyPendingWidgetCard opens this one.
            Task {
                let opened = await planner.send(["type": "openWeek", "weekKey": PlannerDates.currentWeekKey()])
                // If the week could not change, do not leave the card waiting for some later week change.
                if !opened { pendingWidgetCard = nil }
            }
        }
    }

    private func applyPendingWidgetCard() {
        guard let id = pendingWidgetCard, let snapshot = planner.snapshot,
              snapshot.weekKey == PlannerDates.currentWeekKey() else { return }
        pendingWidgetCard = nil
        navigate(.life)
        // A card that was deleted, or that belongs to another profile, simply opens Life.
        guard snapshot.roles.contains(where: { $0.id == id }) else { return }
        withAnimation(reduceMotion ? nil : SpreadTactile.walletFocus) { focusedRole = id }
    }

    private func openTodayFromWidgetIfNeeded() {
        guard !blocksPlanner, UserDefaults.standard.bool(forKey: "native.widget.openToday"),
              planner.snapshot != nil else { return }
        UserDefaults.standard.removeObject(forKey: "native.widget.openToday")
        navigate(.week)
        Task { _ = await planner.send(["type": "openWeek", "weekKey": PlannerDates.currentWeekKey()]) }
    }

    private func navigate(_ value: LifeDestination) {
        if destination != value {
            LifeFeedback.selection()
            pageDirection = value == .week ? 1 : -1
        }
        withAnimation(reduceMotion ? nil : SpreadMotion.lifeWeekPage) {
            destination = value
        }
        withAnimation(reduceMotion ? nil : SpreadTactile.traySlide) {
            navigationOpen = false
        }
    }

    private func closeNavigation() {
        // Keep the finger's last offset during dismissal, so the tray never
        // jumps backward before leaving the screen. The opener resets it.
        withAnimation(reduceMotion ? nil : SpreadTactile.traySlide) {
            navigationOpen = false
        }
    }

    /// A physical drawer tracks the finger toward its owning edge; vertical menu
    /// scrolling keeps precedence. Releasing snaps open or dismisses the tray.
    private func navigationPan(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let horizontal = value.translation.width
                guard abs(horizontal) > abs(value.translation.height) * 1.5 else { return }
                let towardExit = crownRight ? min(0, horizontal) : max(0, horizontal)
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    navigationDrag = min(width, max(-width, towardExit))
                }
            }
            .onEnded { value in
                if TactilePrecisionMath.drawerShouldClose(
                    horizontal: Double(value.translation.width),
                    vertical: Double(value.translation.height),
                    projected: Double(value.predictedEndTranslation.width),
                    width: Double(width), onLeft: crownRight
                ) {
                    closeNavigation()
                } else {
                    withAnimation(reduceMotion ? nil : SpreadTactile.settle) { navigationDrag = 0 }
                }
            }
    }

    /// Persistent compact navigation only when there is enough actual width.
    /// On narrow phones the existing bottom control opens an overlay instead.
    private var compactRail: some View {
        PlannerNavigationRail(items: LifeDestination.allCases.map {
            PlannerNavigationItem(id: $0.rawValue.lowercased(), title: $0.rawValue, icon: $0.icon)
        }, selected: destination.rawValue.lowercased(), expanded: $navigationExpanded) { id in
            if let item = LifeDestination.allCases.first(where: { $0.rawValue.lowercased() == id }) { navigate(item) }
        }
        .accessibilityIdentifier("life-compact-rail")
    }
    /// Held week arrows may emit several steps before the bridge acknowledges
    /// the previous write. Coalesce them against the latest *acknowledged* week.
    private func goWeek(_ delta: Int) {
        guard delta != 0 else { return }
        pendingWeekMoves += delta
        guard !weekMoveRunning else { return }
        weekMoveRunning = true
        Task {
            defer { weekMoveRunning = false }
            while pendingWeekMoves != 0 {
                let move = pendingWeekMoves
                pendingWeekMoves = 0
                guard let week = planner.snapshot?.weekKey,
                      let target = PlannerDates.calendar.date(byAdding: .weekOfYear,
                                                               value: move, to: PlannerDates.date(week)) else {
                    pendingWeekMoves = 0
                    return
                }
                guard await planner.send(["type": "openWeek", "weekKey": PlannerDates.weekKey(for: target)]) else {
                    pendingWeekMoves = 0
                    return
                }
                weekTick += 1
            }
        }
    }
    private func today() {
        pendingWeekMoves = 0
        Task { if await planner.send(["type": "changeWeek", "direction": "today"]) { weekTick += 1 } }
    }
    @ViewBuilder private func sheetContent(_ item: LifeLocalSheet) -> some View {
        switch item {
        case .manage(let id): LifeManageSheet(planner: planner, roleId: id)
        case .reserve(let id): LifeReserveSheet(planner: planner, roleId: id)
        case .priority(let id): LifePrioritySheet(planner: planner, roleId: id)
        case .actualTime(let id): SpreadQuickTimeSheet(planner: planner, area: id)
        case .help: LifeGestureHelp()
        }
    }
}

// Each key has one real source. Sibling views report the default, so the reducers keep
// the largest value: `value = nextValue()` let a later sibling's default replace the
// measured one, and the tray's Close control then sat lower than the dock opener.
private struct LifeDockOpenerCenterKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct LifeDockHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// One Life area's budget chip. Its own view with plain inputs, so the Swift type-checker finishes quickly.
private struct LifeBudgetChip: View {
    let name: String
    let hours: String
    let color: Color
    let selected: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(name).lineLimit(1)
            Text(hours).monospacedDigit()
        }
        .font(.subheadline)
        .foregroundStyle(LifePalette.ink)
        .padding(.horizontal, 10)
        .frame(minHeight: Spread.minimumTarget)
        .background(selected ? LifePalette.fill : LifePalette.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(selected ? Spread.accent : LifePalette.line, lineWidth: 1.5))
    }
}

private struct LifeGestureHelp: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("native.life.touchFeedback") private var touchFeedback = true
    @AppStorage("native.life.showTips") private var showTips = true
    var body: some View {
        SpreadSheetStack {
            Form {
                Section("Changing time") {
                    Text("Flick up or down by 1 hour. Hold and drag to change faster.")
                    Text("Choose an area. Turn right to add time. Turn left to return it.")
                    Text("Tap the center number to pause and separate Life areas.")
                }
                Section("Feedback") {
                    Toggle("Touch feedback", isOn: $touchFeedback)
                    Button("Show tips again") { showTips = true }
                }
            }.spreadListSurface()
            .navigationTitle("Gesture help")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.presentationDetents([.medium, .large])
    }
}

#if DEBUG
/// Test seam for accessibility text size. `-SpreadTestDynamicType accessibility3` applies
/// that size to the Life view. XCUITest launch arguments populate the defaults domain, and
/// the simulator's own content-size launch argument does not reach this SwiftUI tree.
/// Release builds never compile this.
private struct LifeDebugDynamicTypeOverride: ViewModifier {
    func body(content: Content) -> some View {
        if UserDefaults.standard.string(forKey: "SpreadTestDynamicType") == "accessibility3" {
            content.environment(\.dynamicTypeSize, .accessibility3)
        } else {
            content
        }
    }
}
#endif
#endif
