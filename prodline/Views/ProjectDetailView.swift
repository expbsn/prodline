import SwiftUI
import SwiftData
import Charts

/// Opens on top of Dash without moving the card: the hero card is laid out at the tapped card's exact
/// screen frame and stays put, while everything around it fades in with a blur.
struct ProjectDetailView: View {
    @Bindable var project: Project
    /// Global frame of the tapped card. nil when opened from elsewhere (then the card fades in too).
    var cardFrame: CGRect? = nil
    var onClose: () -> Void = {}
    @Environment(\.modelContext) private var context
    @Environment(DataRefresher.self) private var refresher
    @Environment(CelebrationCenter.self) private var celebration
    @Query private var profiles: [Profile]
    @Query private var allProjects: [Project]

    /// The selected tile's key; falls back to the first shown one.
    @State private var metric = ""
    /// Momentum or Traction when picked by hand; nil follows the stage.
    @State private var statsPick: StatsCard?
    @State private var showEdit = false
    @State private var showConnection = false
    @State private var showCriteria = false
    @State private var showVerdict = false
    @State private var showShare = false
    @State private var confirmFinish = false
    @State private var editingIntegration: Integration?
    @State private var pickingIntegration = false
    @State private var confirmDelete = false
    @State private var drafting = false
    @State private var draftError: String?
    @State private var addingGoalTo: Milestone?
    @State private var newGoalTitle = ""
    /// Checkpoint being edited; `.some(nil)` adds a new one.
    @State private var checkpointSheet: Milestone?? = nil
    @State private var undoing: Milestone?
    @Environment(GitHubService.self) private var github
    @State private var revealed = false
    @State private var scrolledAway = false
    /// How far the page is pulled down past the top; the glow stretches to fill it.
    @State private var overscroll: CGFloat = 0

    private var accent: Accent { project.accent }
    /// Same size and spot as on Dash, also when opened from elsewhere.
    private var heroFrame: CGRect? { cardFrame ?? DashLayout.lastCardFrame }
    private var heroWidth: CGFloat { heroFrame?.width ?? 240 }
    /// The card stays fully visible only while it sits exactly on top of its carousel twin.
    private var cardOpacity: Double { revealed || (cardFrame != nil && !scrolledAway) ? 1 : 0 }

    private func reveal(_ on: Bool, then: @escaping () -> Void = {}) {
        withAnimation(.easeOut(duration: on ? 0.38 : 0.26)) { revealed = on } completion: { then() }
    }

    private func close(then: @escaping () -> Void = {}) {
        reveal(false) {
            onClose()
            then()
        }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                hero
                VStack(spacing: 16) {
                    if VerdictEngine.isDue(project) {
                        SuccessCard(project: project, onSetTargets: { showCriteria = true }, onDecide: { showVerdict = true },
                                    onUndo: undoVerdict)
                    }
                    timelineCard
                    // Building: is it moving? Shipped: is anyone coming? The stage picks, the title switches.
                    if statsView.wrappedValue == .momentum {
                        MomentumCard(project: project, onConnect: { showConnection = true }, view: statsView)
                            .transition(.opacity)
                    } else {
                        metricsCard.transition(.opacity)
                    }
                    if project.phase() != .upcoming && !VerdictEngine.isDue(project) {
                        SuccessCard(project: project, onSetTargets: { showCriteria = true }, onDecide: { showVerdict = true },
                                    onUndo: undoVerdict)
                    }
                    milestonesCard
                    connectionCard
                    Button("Delete project") { confirmDelete = true }
                        .buttonStyle(.chunky(.danger, height: 50))
                        .padding(.top, 8)
                }
                .opacity(revealed ? 1 : 0)
                .blur(radius: revealed ? 0 : 18)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 40)
        }
        // Moving on: always at hand at the bottom of the screen, whatever is scrolled into view.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StageBar(project: project, onFinish: { confirmFinish = true }, onDecide: { showVerdict = true })
                .opacity(revealed ? 1 : 0)
        }
        .confirmationDialog(finishTitle, isPresented: $confirmFinish, titleVisibility: .visible) {
            Button(finishTitle) { finishStage() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(finishMessage) }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 2 } action: { _, away in
            scrolledAway = away
        }
        .onScrollGeometryChange(for: CGFloat.self) { max(0, -($0.contentOffset.y + $0.contentInsets.top)) } action: { _, v in
            overscroll = v
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Theme.background.opacity(revealed ? 1 : 0).ignoresSafeArea())
        .overlay(alignment: .top) {
            topBar.opacity(revealed ? 1 : 0).blur(radius: revealed ? 0 : 8)
        }
        .onAppear { reveal(true) }
        .environment(\.accent, accent)
        // Opening a project asks its services for fresh numbers (unless they answered in the last minute).
        .task { await refresher.refresh(projects: [project], context: context, force: true) }
        #if DEBUG
        .onAppear {
            switch UserDefaults.standard.string(forKey: "PRODLINE_SHEET") {
            case "connection": showConnection = true
            case "verdict": showVerdict = true
            case "targets": showCriteria = true
            case "share": showShare = true
            case "picker": pickingIntegration = true
            default: break
            }
        }
        #endif
        .sheet(isPresented: $showEdit) { EditProjectSheet(project: project) }
        .sheet(isPresented: $showConnection) { ConnectionSheet(project: project) }
        .sheet(isPresented: $showCriteria) { CriteriaSheet(project: project) }
        .sheet(isPresented: $showVerdict) { VerdictSheet(project: project) }
        .sheet(isPresented: $showShare) { ShareCardSheet(project: project) }
        .sheet(isPresented: Binding(get: { checkpointSheet != nil }, set: { if !$0 { checkpointSheet = nil } })) {
            if let m = checkpointSheet { CheckpointSheet(project: project, milestone: m) }
        }
        .confirmationDialog("Delete \(project.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                let p = project
                close {
                    for m in p.milestones ?? [] { Notifier.cancel(m) }
                    Keychain.delete(p.id.uuidString)
                    Keychain.delete("gh-" + p.id.uuidString)
                    for i in p.integrations { Keychain.delete(i.keychainAccount) }
                    context.delete(p)
                    try? context.save()
                }
            }
        } message: { Text("This also removes its deadlines and metrics history.") }
    }

    // MARK: Top

    private var topBar: some View {
        HStack {
            CircleIconButton(systemName: "xmark") { close() }
            Spacer()
            Menu {
                Button("Share card", systemImage: "square.and.arrow.up") { showShare = true }
                Button("Edit project & schedule", systemImage: "paintbrush") { showEdit = true }
                Button("Connection", systemImage: "bolt.horizontal") { showConnection = true }
                Button("Success targets", systemImage: "target") { showCriteria = true }
                if VerdictEngine.canDecide(project) {
                    Button("Keep, pivot or kill", systemImage: "scalemass") { showVerdict = true }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Theme.card))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .background(alignment: .top) {
            LinearGradient(colors: [Theme.background, Theme.background.opacity(0)], startPoint: .top, endPoint: .bottom)
                .padding(.top, -80)
                .ignoresSafeArea()
                .opacity(0.9)
                .allowsHitTesting(false)
        }
    }

    private var hero: some View {
        VStack(spacing: 18) {
            ProjectCardFace(project: project, refresher: refresher)
                .frame(width: heroWidth)
                .opacity(cardOpacity)
                // The carousel already draws a shadow at this spot; ours takes over as the page fades in.
                .cardFloorShadow(width: heroWidth, strength: revealed ? 1 : 0)
                .padding(.top, heroFrame?.minY ?? 150)
                // Mirrors Dash: the phase pill sits where the page dots are.
                .padding(.bottom, DashLayout.shadowGap - 18)
            Group {
            HStack(spacing: 8) {
                Image(systemName: project.phase().symbol)
                Text(project.currentStage?.name ?? project.phase().title)
            }
            .font(.ui(14, .semibold))
            .foregroundStyle(accent.on)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Capsule().fill(accent.base))
            if !project.details.isEmpty {
                Text(project.details)
                    .font(.ui(16))
                    .foregroundStyle(Theme.inkSoft)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .fixedSize(horizontal: false, vertical: true)
            }
            integrationStrip
            }
            .opacity(revealed ? 1 : 0)
            .blur(radius: revealed ? 0 : 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 8)
        .background(alignment: .top) {
            AccentGlow(accent: accent)
                .frame(height: (heroFrame?.maxY ?? 480) + 60 + overscroll)
                .offset(y: -overscroll)
                .padding(.horizontal, -16)
                .opacity(revealed ? 1 : 0)
        }
    }

    /// The connected services as icons, tap one to edit it; + adds another.
    private var integrationStrip: some View {
        let row = HStack(spacing: 10) {
            ForEach(project.integrations) { i in
                Button {
                    Haptics.tap()
                    editingIntegration = i
                } label: { IntegrationIcon(kind: i.kind, size: 38) }
                .buttonStyle(.plain)
                .accessibilityLabel(i.kind.title)
            }
            Button {
                Haptics.tap()
                pickingIntegration = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 38 * 0.3, style: .continuous).fill(Theme.inset))
                    .overlay(RoundedRectangle(cornerRadius: 38 * 0.3, style: .continuous)
                        .strokeBorder(Theme.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add integration")
        }
        .padding(.horizontal, 8)
        // Centered while it fits; scrolls sideways once there are many.
        return ViewThatFits(in: .horizontal) {
            row
            ScrollView(.horizontal, showsIndicators: false) { row }
        }
        .padding(.top, 2)
        .sheet(isPresented: $pickingIntegration) {
            IntegrationPicker(connected: Set(project.integrations.map(\.kind))) { kind in
                pickingIntegration = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    editingIntegration = Integration(kind: kind)
                }
            }
        }
        .sheet(item: $editingIntegration) { i in
            IntegrationEditor(project: project, integration: i, isNew: !project.integrations.contains { $0.id == i.id })
        }
    }

    // MARK: Timeline

    private var timelineCard: some View {
        let spans = project.spans()
        let total = spans.map(\.length).reduce(0, +)
        let day = max(Date.days(from: project.startDate, to: .now) + 1, 0)
        return VStack(alignment: .leading, spacing: 14) {
            SectionTitle("Stages", trailing: project.phase() == .upcoming ? "Starts \(project.startDate.dayMonth)" : "Day \(min(day, total)) of \(total)")
            StageTimelineBar(spans: spans)
            StageLegend(spans: spans)
        }
        .card()
    }

    private func label(_ title: String, _ date: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).eyebrow(size: 10)
            Text(date.dayMonth).font(.ui(15, .semibold)).foregroundStyle(Theme.ink)
        }
    }

    // MARK: Metrics

    /// The card shown in the numbers spot. Picking the one the stage suggests clears the pick, so it follows the stage again.
    private var statsView: Binding<StatsCard> {
        let suggested = StatsCard.suggested(for: project)
        return Binding(get: { statsPick ?? suggested },
                       set: { statsPick = $0 == suggested ? nil : $0 })
    }

    private var metricsCard: some View {
        let points = project.sortedSnapshots
        let available = refresher.availableMetrics(for: project)
        let shown = refresher.shownMetrics(for: project)
        let current = shown.contains(metric) ? metric : (shown.first ?? MetricKey.visits.rawValue)
        let extras = refresher.extras(for: project).filter { !shown.contains($0.key) }
        return VStack(alignment: .leading, spacing: 16) {
            StatsCardHeader(view: statsView) { statusLabel }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(shown, id: \.self) { key in
                        metricTile(key, selected: current == key, shown: shown, available: available)
                    }
                }
                .animation(.snappy, value: shown)
                if available.count > shown.count {
                    MetricSwapHint()
                }
            }

            if points.count < 2 {
                VStack(spacing: 6) {
                    Image(systemName: "chart.xyaxis.line").font(.system(size: 28)).foregroundStyle(Theme.tertiary)
                    Text("The chart fills in after a couple of syncs.").font(.ui(14)).foregroundStyle(Theme.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                let series = ChartSeries.make(project, key: current)
                ZStack {
                    Chart(Array(series.enumerated()), id: \.offset) { _, s in
                        AreaMark(x: .value("Time", s.date), y: .value(Stat.title(current), s.value))
                            .interpolationMethod(.linear)
                            .foregroundStyle(LinearGradient(colors: [accent.mark.opacity(0.32), accent.mark.opacity(0)],
                                                            startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("Time", s.date), y: .value(Stat.title(current), s.value))
                            .interpolationMethod(.linear)
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                            .foregroundStyle(accent.mark)
                    }
                    .chartYAxis {
                        AxisMarks(position: .trailing) { v in
                            AxisGridLine().foregroundStyle(Theme.line)
                            AxisValueLabel {
                                if let d = v.as(Double.self) { Text(Stat.format(current, d)) }
                            }
                        }
                    }
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
                    // A new metric fades in rather than the line morphing point by point into the other one.
                    .id(current)
                    .transition(.opacity)
                }
                .frame(height: 190)
                .animation(.easeInOut(duration: 0.25), value: current)
            }

            if !extras.isEmpty {
                VStack(spacing: 8) {
                    ForEach(extras, id: \.key) { e in
                        HStack {
                            Text(IntegrationMetric.title(e.key))
                                .font(.ui(15)).foregroundStyle(Theme.secondary)
                            Spacer()
                            Text(IntegrationMetric.format(e.key, e.value)).font(.ui(15, .semibold)).foregroundStyle(Theme.ink)
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .card()
    }

    /// One number; tap to chart it, hold to swap it for another one the project gets.
    private func metricTile(_ key: String, selected: Bool, shown: [String], available: [String]) -> some View {
        Button {
            Haptics.select()
            withAnimation(.snappy) { metric = key }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: Stat.symbol(key)).font(.system(size: 15, weight: .semibold))
                Text(refresher.value(key, for: project).map { Stat.format(key, $0) } ?? "–")
                    .display(22, 700)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                Text(Stat.title(key)).font(.ui(11, .semibold)).opacity(0.75).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? accent.on : Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(selected ? accent.mark : Theme.background))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            #if os(iOS)
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
            #endif
        }
        .buttonStyle(PressableStyle(scale: 0.95))
        .contextMenu {
            MetricSwapMenu(key: key, shown: shown, available: available, value: { refresher.value($0, for: project) }) { new in
                project.pickedMetrics = Stat.swap(key, for: new, shown: shown)
                try? context.save()
                withAnimation(.snappy) { metric = new }
            }
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch refresher.status[project.id] {
        case .live(let at):
            HStack(spacing: 5) {
                Circle().fill(Theme.success).frame(width: 7, height: 7)
                Text("Live · ") + Text(at, style: .relative)
            }
            .font(.ui(12, .semibold)).foregroundStyle(Theme.secondary)
        case .failing:
            HStack(spacing: 5) {
                Circle().fill(Theme.danger).frame(width: 7, height: 7)
                Text("Sync issue")
            }
            .font(.ui(12, .semibold)).foregroundStyle(Theme.danger)
        default:
            Text(project.hasDataSource ? "Connecting" : "Sample data").eyebrow(size: 10)
        }
    }

    // MARK: Milestones

    private var milestonesCard: some View {
        let ms = project.sortedMilestones
        let done = ms.filter(\.isDone).count
        let fromFile = project.followsPlanFile
        let canSuggest = !fromFile && GoalPlanner.isEnabled && ms.dropLast().contains { !$0.isDone && !$0.hasGoals }
        return VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Deadlines", trailing: "\(done)/\(ms.count) done")
            goalSources(ms)
            ChunkyProgressBar(value: ms.isEmpty ? 0 : Double(done) / Double(ms.count), height: 12)
                .padding(.bottom, 4)
            if canSuggest || drafting {
                Button { Task { await suggestGoals() } } label: {
                    HStack(spacing: 8) {
                        if drafting { ProgressView().tint(accent.text) } else { Image(systemName: "sparkles") }
                        Text(drafting ? "Planning goals on device" : "Suggest goals for open checkpoints")
                            .font(.ui(15, .semibold))
                        Spacer()
                    }
                    .foregroundStyle(accent.text)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(accent.soft))
                }
                .buttonStyle(PressableStyle())
                .disabled(drafting)
            }
            if let draftError {
                Text(draftError).font(.ui(13)).foregroundStyle(Theme.danger)
            }
            ForEach(project.spans()) { span in
                let inStage = ms.filter { project.stageIndex(of: $0) == span.index }
                if !inStage.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Text(span.stage.name).font(.ui(15, .semibold))
                            .foregroundStyle(span.state == .ahead ? Theme.secondary : accent.text)
                        if span.state == .current {
                            Text("Now").font(.ui(11, .semibold)).foregroundStyle(accent.text)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Capsule().fill(accent.soft))
                        }
                        Spacer()
                        Text(span.dateRange).font(.ui(12)).foregroundStyle(Theme.secondary)
                    }
                    .padding(.top, 6)
                    ForEach(inStage) { m in
                        MilestoneLine(milestone: m,
                                      onDone: { complete(m) },
                                      onToggleGoal: { toggle($0) },
                                      onDeleteGoal: { g in context.delete(g); try? context.save() },
                                      onAddGoal: fromFile ? nil : { checkpointSheet = .some(m) },
                                      onEdit: fromFile ? nil : { checkpointSheet = .some(m) },
                                      onUndo: fromFile && m.hasGoals ? nil : { undoing = m },
                                      canToggle: !(fromFile && m.hasGoals))
                        if m.id != inStage.last?.id { Divider().padding(.leading, 44) }
                    }
                }
            }
            if fromFile {
                Label("Checkpoints and goals follow prodline.json in \(project.githubRepo). Edit the file to change them.",
                      systemImage: "doc.text")
                    .font(.ui(13)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
            } else {
                Button { checkpointSheet = .some(nil) } label: {
                    Label("Add checkpoint", systemImage: "plus.circle")
                        .font(.ui(15, .semibold)).foregroundStyle(accent.text)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 4)
            }
            Divider()
            GuideDisclosure(title: "How do goals work?") { GoalsGuideView() }
        }
        .card()
        .confirmationDialog(undoTitle, isPresented: Binding(get: { undoing != nil }, set: { if !$0 { undoing = nil } }),
                            titleVisibility: .visible) {
            if let m = undoing, !(m.hasGoals && m.openGoals.isEmpty) {
                Button("Mark as not done", role: .destructive) { undo(m) }
            }
            Button("Cancel", role: .cancel) { undoing = nil }
        } message: { Text(undoMessage) }
        .alert("New goal", isPresented: Binding(get: { addingGoalTo != nil }, set: { if !$0 { addingGoalTo = nil } })) {
            TextField("e.g. Ship pricing page", text: $newGoalTitle)
            Button("Add") {
                if let m = addingGoalTo {
                    GoalEngine.addGoals([newGoalTitle], source: .manual, to: m, context: context)
                    try? context.save()
                    Haptics.success()
                }
                addingGoalTo = nil
            }
            Button("Cancel", role: .cancel) { addingGoalTo = nil }
        } message: {
            Text("The checkpoint completes once all of its goals are done.")
        }
    }

    /// Where this project's goals come from, said once instead of under every goal.
    @ViewBuilder
    private func goalSources(_ ms: [Milestone]) -> some View {
        let present = Set(ms.flatMap { $0.goals ?? [] }.map(\.source))
        let order: [GoalSource] = [.repoFile, .github, .api, .metric, .ai, .manual]
        let sources = order.filter(present.contains)
        if !sources.isEmpty {
            HStack(spacing: 12) {
                Text("Goals from").font(.ui(12, .medium)).foregroundStyle(Theme.secondary)
                ForEach(sources, id: \.self) { src in
                    Label(src.shortName, systemImage: src.symbol)
                        .font(.ui(12, .semibold)).foregroundStyle(Theme.inkSoft)
                        .labelStyle(.titleAndIcon)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private var undoTitle: String { undoing.map { "Reopen \($0.title)?" } ?? "" }

    private var undoMessage: String {
        guard let m = undoing else { return "" }
        if m.hasGoals && m.openGoals.isEmpty {
            return "It finished because all its goals are done. Untick a goal to reopen it."
        }
        return m.xpEarned > 0 ? "You'll lose the \(m.xpEarned) XP it earned." : "It goes back to open."
    }

    private var finishTitle: String { "Finish \(project.currentStage?.name ?? "this stage")?" }

    private var finishMessage: String {
        guard let span = project.currentSpan() else { return "" }
        let next = project.stages[safe: span.index + 1]
        let early = Date.days(from: .now.startOfDay, to: span.plannedLastDay)
        var parts: [String] = []
        if let next { parts.append("\(next.name) starts today and runs \(next.days.durationText).") }
        else { parts.append("That's the last stage: the project is done.") }
        if early > 0 { parts.append("\(early) day\(early == 1 ? "" : "s") early: +\(min(ScheduleEngine.earlyXPCap, early * ScheduleEngine.earlyXPPerDay)) XP.") }
        parts.append("You can't go back to it.")
        return parts.joined(separator: " ")
    }

    private func finishStage() {
        guard let profile = profiles.first else { return }
        Haptics.success()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            StageEngine.finishStageNow(project, profile: profile, projects: allProjects, celebration: celebration, context: context)
        }
    }

    private func undoVerdict() {
        guard let profile = profiles.first else { return }
        Haptics.warning()
        withAnimation(.snappy) { VerdictEngine.reopen(project, profile: profile) }
        try? context.save()
    }

    private func undo(_ m: Milestone) {
        guard let profile = profiles.first else { return }
        Haptics.warning()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            ScheduleEngine.uncomplete(m, profile: profile)
        }
        undoing = nil
        Streak.update(profile, projects: allProjects)
        try? context.save()
    }

    private func complete(_ m: Milestone) {
        guard let profile = profiles.first else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
            ScheduleEngine.complete(m, profile: profile, celebration: celebration)
        }
        Streak.refresh(profile, projects: allProjects, celebration: celebration)
        try? context.save()
    }

    private func toggle(_ g: Goal) {
        guard !g.source.isAutomatic else { return }
        Haptics.select()
        withAnimation(.spring(response: 0.25, dampingFraction: 0.75)) { g.setDone(!g.isDone) }
        // The tick shows this frame; XP, the checkpoint, the streak and saving follow on the next one.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            settleToggle(g)
        }
    }

    private func settleToggle(_ g: Goal) {
        if let profile = profiles.first {
            // Pays for a tick, takes it back for an untick.
            GoalEngine.awardGoalXP(projects: [project], profile: profile, celebration: celebration)
            if g.isDone {
                GoalEngine.autoComplete(projects: [project], profile: profile, celebration: celebration)
            } else if let m = g.milestone, m.isDone {
                // A finished checkpoint with an open goal isn't finished anymore.
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { ScheduleEngine.uncomplete(m, profile: profile) }
            }
            Streak.refresh(profile, projects: allProjects, celebration: celebration)
        }
        try? context.save()
    }

    private func suggestGoals() async {
        drafting = true
        draftError = nil
        defer { drafting = false }
        let ms = project.sortedMilestones
        do {
            let plan = try await GoalPlanner.draft(
                name: project.name, details: project.details, buildDays: project.totalPlannedDays,
                deadlines: ms.map { .init(title: $0.title, date: $0.dueDate) },
                github: github.snapshots[project.id])
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                for (i, titles) in plan where (1...ms.count).contains(i) {
                    let m = ms[i - 1]
                    guard !m.isDone, !m.hasGoals else { continue }
                    GoalEngine.addGoals(titles, source: .ai, to: m, context: context)
                }
            }
            try? context.save()
            Haptics.success()
        } catch {
            draftError = "Couldn't plan goals right now. Try again in a moment."
        }
    }

    // MARK: Connection

    private var connectionCard: some View {
        Button { showConnection = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "bolt.horizontal.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(accent.on)
                    .frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(accent.base))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Data connection").font(.ui(17, .semibold)).foregroundStyle(Theme.ink)
                    Text(connectionSubtitle).font(.ui(14)).foregroundStyle(Theme.secondary).lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.tertiary)
            }
            .card()
        }
        .buttonStyle(PressableStyle())
    }

    /// "RevenueCat, Plausible" or the endpoint's address.
    private var sourceNames: String {
        var names = project.integrations.map(\.kind.title)
        if project.hasEndpoint { names.append(URL(string: project.endpoint)?.host() ?? project.endpoint) }
        return names.joined(separator: ", ")
    }

    private var connectionSubtitle: String {
        switch refresher.status[project.id] {
        case .failing(let msg, let retry): "\(msg) Retrying \(retry.formatted(.relative(presentation: .named)))."
        case .live: sourceNames
        default: project.hasDataSource ? sourceNames : "Not connected · showing sample data"
        }
    }
}

/// A deadline with its goals. Without goals it's ticked by hand; with goals it completes itself.
struct MilestoneLine: View {
    let milestone: Milestone
    var onDone: () -> Void
    var onToggleGoal: (Goal) -> Void = { _ in }
    var onDeleteGoal: (Goal) -> Void = { _ in }
    var onAddGoal: (() -> Void)? = {}
    var onEdit: (() -> Void)? = nil
    /// Tapping a finished checkpoint asks to undo it.
    var onUndo: (() -> Void)? = nil
    /// False when the plan file decides (a checkpoint finishes with its goals).
    var canToggle: Bool = true
    @Environment(\.accent) private var accent
    @Environment(DataRefresher.self) private var refresher

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Button {
                    if milestone.isDone { onUndo?() } else { onDone() }
                } label: {
                    ZStack {
                        if milestone.hasGoals && !milestone.isDone {
                            // Progress ring: the checkpoint closes when the ring does.
                            Circle().stroke(Theme.line, lineWidth: 3)
                            Circle().trim(from: 0, to: progress)
                                .stroke(accent.mark, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        } else {
                            Circle().strokeBorder(milestone.isDone ? accent.mark : Theme.tertiary, lineWidth: 2.5)
                        }
                        if milestone.isDone {
                            Circle().fill(accent.mark)
                            Image(systemName: "checkmark").font(.system(size: 13, weight: .heavy)).foregroundStyle(accent.on)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .frame(width: 30, height: 30)
                    .animation(.spring(response: 0.5, dampingFraction: 0.8), value: progress)
                }
                .buttonStyle(PressableStyle(scale: 0.85))
                .disabled(!canToggle || (milestone.isDone && onUndo == nil))
                .accessibilityLabel(milestone.isDone ? "Done, tap to undo" : "Mark \(milestone.title) done")

                Button { onEdit?() } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(milestone.title).font(.ui(16, .semibold))
                                    .foregroundStyle(milestone.isDone ? Theme.secondary : Theme.ink)
                                if milestone.isLaunch { Image(systemName: "flag.checkered").font(.system(size: 12)).foregroundStyle(accent.text) }
                            }
                            Text(subtitle).font(.ui(13)).foregroundStyle(milestone.isOverdue ? Theme.danger : Theme.secondary)
                        }
                        Spacer()
                        if onEdit != nil, !milestone.isDone {
                            Image(systemName: "pencil").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(onEdit == nil || milestone.isDone)
            }

            if milestone.hasGoals || (!milestone.isDone && onAddGoal != nil) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(milestone.displayGoals) { g in goalRow(g) }
                    if !milestone.isDone, let onAddGoal {
                        Button(action: onAddGoal) {
                            Label(milestone.hasGoals ? "Edit goals" : "Add goals", systemImage: milestone.hasGoals ? "pencil" : "plus")
                                .font(.ui(13, .semibold))
                                .foregroundStyle(Theme.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 44)
            }
        }
        .padding(.vertical, 6)
    }

    /// Metric goals show live progress ("412 of 500"), others their source.
    /// Live progress for number goals ("412 of 500"); where goals come from is said once in the card heading.
    private func goalCaption(_ g: Goal) -> String? {
        guard let key = g.metricKey, let target = g.target, !g.isDone, let project = milestone.project,
              let v = GoalEngine.value(for: key, project: project, refresher: refresher) else { return nil }
        let isMoney = key == MetricKey.revenue.rawValue
        let fmt: (Double) -> String = { isMoney ? MetricKey.money($0) : MetricKey.count($0) }
        return "\(fmt(v)) of \(fmt(target))"
    }

    private var progress: Double {
        let gs = milestone.goals ?? []
        return gs.isEmpty ? 0 : Double(gs.filter(\.isDone).count) / Double(gs.count)
    }

    @ViewBuilder
    private func goalRow(_ g: Goal) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button { onToggleGoal(g) } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(g.isDone ? accent.mark : Theme.tertiary, lineWidth: 2)
                    if g.isDone {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(accent.mark)
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(accent.on)
                    }
                }
                .frame(width: 20, height: 20)
            }
            .buttonStyle(PressableStyle(scale: 0.85))
            .disabled(g.source.isAutomatic)
            .accessibilityLabel(g.source.isAutomatic ? "\(g.title), completes automatically" : "Toggle \(g.title)")

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(g.title)
                        .font(.ui(14, .medium))
                        .foregroundStyle(g.isDone ? Theme.secondary : Theme.ink)
                        .strikethrough(g.isDone, color: Theme.secondary)
                    if let link = URL(string: g.url), !g.url.isEmpty {
                        Link(destination: link) {
                            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.tertiary)
                        }
                        .accessibilityLabel("Open \(g.title)")
                    }
                }
                if let caption = goalCaption(g) {
                    Text(caption).font(.ui(11, .medium)).foregroundStyle(Theme.tertiary)
                }
            }
            // On the title only: a long-press menu around the checkbox makes every tap wait to see
            // whether it turns into a long press, which made ticking feel laggy.
            .contextMenu {
                if !g.source.isAutomatic {
                    Button("Delete goal", systemImage: "trash", role: .destructive) { onDeleteGoal(g) }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var subtitle: String {
        if let done = milestone.completedAt {
            return milestone.completedOnTime ? "Done \(done.dayMonth) · on time" : "Done \(done.dayMonth) · late"
        }
        var s: String
        if milestone.isOverdue { s = "Overdue since \(milestone.dueDate.shortDay)" }
        else if milestone.isDueToday { s = "Due today" }
        else { s = milestone.dueDate.shortDay }
        if milestone.hasGoals {
            let gs = milestone.goals ?? []
            s += " · \(gs.filter(\.isDone).count)/\(gs.count) goals"
        }
        return s
    }
}

// MARK: - Sheets

struct EditProjectSheet: View {
    @Bindable var project: Project
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var name = ""
    @State private var details = ""
    @State private var imageData: Data?
    @State private var photoHex: Int?
    @State private var locked = false
    @State private var accentHex = 0
    @State private var startDate = Date.now
    @State private var stages: [Stage] = []
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Environment(\.wideLayout) private var wide

    private var canMoveStart: Bool { project.phase() == .upcoming }

    private var scheduleChanged: Bool {
        (canMoveStart && startDate.startOfDay != project.startDate) || stages != project.stages
    }

    private var stagesValid: Bool {
        !stages.isEmpty && stages.allSatisfy { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Edit project").display(26, 750).foregroundStyle(Theme.ink)
                Spacer()
                CircleIconButton(systemName: "xmark") { dismiss() }
            }
            .padding(20)
            if wide {
                // Mac: the card and its color on the left, the words and the schedule on the right.
                HStack(alignment: .top, spacing: 28) {
                    VStack(spacing: 18) {
                        CardCoverEditor(name: name, imageData: $imageData, accentHex: $accentHex,
                                        photoHex: $photoHex, lockedToPhoto: $locked)
                            .frame(width: 230)
                        AccentSlider(accentHex: $accentHex, locked: $locked, photoHex: photoHex)
                    }
                    .frame(width: 260)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            textFields
                            scheduleSection
                        }
                        .padding(.bottom, 20)
                    }
                }
                .padding(.horizontal, 24)
                .bottomActionBar { saveButton }
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    CardCoverEditor(name: name, imageData: $imageData, accentHex: $accentHex,
                                    photoHex: $photoHex, lockedToPhoto: $locked)
                        .frame(width: 220)
                        .frame(maxWidth: .infinity)
                    AccentSlider(accentHex: $accentHex, locked: $locked, photoHex: photoHex)
                    textFields
                    scheduleSection
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.immediately)
            .bottomActionBar { saveButton }
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .environment(\.accent, Accent(hex: accentHex))
        .onAppear {
            name = project.name
            details = project.details
            imageData = project.coverImage
            accentHex = project.accentHex
            photoHex = project.cover.flatMap(ImageTools.dominantAccentHex)
            locked = photoHex == project.accentHex
            startDate = project.startDate
            stages = project.stages
        }
    }

    @ViewBuilder
    private var textFields: some View {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Name").eyebrow()
                        TextField("Name", text: $name).inputField()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Description").eyebrow()
                        TextField("", text: $details, prompt: Text("What is it, who is it for?").foregroundStyle(Theme.tertiary),
                                  axis: .vertical)
                            .lineLimit(2...6)
                            .padding(.vertical, 14)
                            .inputField()
                    }
    }

    private var saveButton: some View {
            Button("Save") {
                let trimmed = name.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { project.name = trimmed }
                project.details = details.trimmingCharacters(in: .whitespacesAndNewlines)
                project.coverImage = imageData
                project.accentHex = accentHex
                if scheduleChanged {
                    StageEngine.replaceStages(project, with: stages.map { s in
                        var s = s
                        s.name = s.name.trimmingCharacters(in: .whitespaces)
                        return s
                    }, startDate: canMoveStart ? startDate : nil, profile: profiles.first)
                }
                try? context.save()
                Haptics.success()
                dismiss()
            }
            .buttonStyle(.chunky)
            .keyboardShortcut(.defaultAction)
            .disabled(!stagesValid)
    }

    private var scheduleSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Stages").eyebrow()
            HStack {
                Text(canMoveStart ? "Starts" : "Started").font(.ui(16, .semibold)).foregroundStyle(Theme.ink)
                Spacer()
                if canMoveStart {
                    DatePicker("Start", selection: $startDate, in: Date.now.startOfDay..., displayedComponents: .date)
                        .labelsHidden()
                        .tint(project.accent.text)
                } else {
                    Text(project.startDate.shortDay).font(.ui(16)).foregroundStyle(Theme.secondary)
                }
            }
            .card(padding: 16, radius: 22)
            if project.stagesFromFile {
                StageLegend(spans: project.spans()).card()
                Text("These stages come from prodline.json in \(project.githubRepo). Change them in the file; finishing a stage still happens here.")
                    .font(.ui(13)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
            StageListEditor(stages: $stages, start: canMoveStart ? startDate : project.startDate,
                            spans: canMoveStart ? [] : project.spans())
            Text(scheduleChanged
                 ? "Open checkpoints keep their day within their stage and move with it. Checkpoints of a removed stage move to the stage before it."
                 : "Finished stages stay as they were. Change what's ahead, or add a stage.")
                .font(.ui(13)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Where a project's numbers and plan come from: a short menu, each part on its own page.
struct ConnectionSheet: View {
    @Bindable var project: Project
    @Environment(\.dismiss) private var dismiss
    @Environment(\.wideLayout) private var wide
    @State private var path: [ConnectionPage] = []
    @State private var selected: ConnectionPage = .integrations

    var body: some View {
        if wide { wideBody } else { phoneBody }
    }

    /// Mac: the menu stays on the left, the picked part fills the right.
    private var wideBody: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Connection").display(26, 750).foregroundStyle(Theme.ink)
                Text("Numbers and goals flow in on their own from these.")
                    .font(.ui(13)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 4) {
                    ForEach(pages) { page in
                        Button {
                            Haptics.select()
                            selected = page
                        } label: {
                            wideMenuRow(page)
                                .padding(.horizontal, 10)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(selected == page ? Theme.card : .clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer()
            }
            .padding(20)
            .frame(width: 280)
            .background(Theme.inset.opacity(0.5))

            Group {
                switch selected {
                case .integrations: ConnectionPageView(title: selected.title) { IntegrationsSection(project: project) }
                case .github: GitHubPage(project: project)
                case .instant:
                    ConnectionPageView(title: selected.title) {
                        InstantUpdatesSection(project: project, repo: project.githubRepo)
                    }
                case .endpoint: EndpointPage(project: project)
                }
            }
            .id(selected)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topTrailing) {
                CircleIconButton(systemName: "xmark") { dismiss() }.padding(18)
            }
        }
        .environment(\.accent, project.accent)
    }

    private var phoneBody: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Text("Connection").display(26, 750).foregroundStyle(Theme.ink)
                        Spacer()
                        CircleIconButton(systemName: "xmark") { dismiss() }
                    }
                    .padding(.top, 20)
                    Text("Numbers and goals flow in on their own from these. Set up what you use; skip the rest.")
                        .font(.ui(15)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 0) {
                        ForEach(pages) { page in
                            NavigationLink(value: page) { menuRow(page) }
                                .buttonStyle(.plain)
                            if page != pages.last { Divider().padding(.leading, 62) }
                        }
                    }
                    .card(padding: 14, radius: 22)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .background(Theme.background.ignoresSafeArea())
            .hiddenNavigationBar()
            .navigationDestination(for: ConnectionPage.self) { page in
                Group {
                    switch page {
                    case .integrations: ConnectionPageView(title: page.title) { IntegrationsSection(project: project) }
                    case .github: GitHubPage(project: project)
                    case .instant:
                        ConnectionPageView(title: page.title) {
                            InstantUpdatesSection(project: project, repo: project.githubRepo)
                        }
                    case .endpoint: EndpointPage(project: project)
                    }
                }
            }
        }
        .tint(Theme.ink)
        .environment(\.accent, project.accent)
    }

    /// Instant updates only make sense once a repo is linked.
    private var pages: [ConnectionPage] {
        var list: [ConnectionPage] = [.integrations, .github]
        if Relay.isEnabled && !project.githubRepo.isEmpty { list.append(.instant) }
        list.append(.endpoint)
        return list
    }

    private func status(_ page: ConnectionPage) -> (String, Bool) {
        switch page {
        case .integrations:
            let kinds = project.integrations.map(\.kind.title)
            if kinds.isEmpty { return ("Revenue, visitors, downloads", false) }
            return (kinds.count <= 2 ? kinds.joined(separator: ", ") : "\(kinds.count) connected", true)
        case .github:
            return project.githubRepo.isEmpty ? ("Plan, goals and commits from a repo", false) : (project.githubRepo, true)
        case .instant:
            return ("Goals tick seconds after you push", false)
        case .endpoint:
            let host = URL(string: project.endpoint)?.host()
            return host.map { ($0, true) } ?? ("For numbers nothing else covers", false)
        }
    }

    /// Mac menu row: compact, one line each, no arrow (the page shows beside it).
    private func wideMenuRow(_ page: ConnectionPage) -> some View {
        let (caption, on) = status(page)
        return HStack(spacing: 12) {
            Image(systemName: page.symbol)
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.inset))
            VStack(alignment: .leading, spacing: 1) {
                Text(page.title).font(.ui(15, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(caption).font(.ui(12)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if on { Circle().fill(Theme.success).frame(width: 7, height: 7).help("Set up") }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func menuRow(_ page: ConnectionPage) -> some View {
        let caption = status(page).0
        return HStack(spacing: 14) {
            Image(systemName: page.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Theme.inset))
            VStack(alignment: .leading, spacing: 2) {
                Text(page.title).font(.ui(17, .semibold)).foregroundStyle(Theme.ink)
                Text(caption).font(.ui(13)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.tertiary)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

enum ConnectionPage: String, Hashable, Identifiable {
    case integrations, github, instant, endpoint
    var id: String { rawValue }

    var title: String {
        switch self {
        case .integrations: "Integrations"
        case .github: "GitHub"
        case .instant: "Instant updates"
        case .endpoint: "Your own endpoint"
        }
    }

    var symbol: String {
        switch self {
        case .integrations: "square.grid.2x2.fill"
        case .github: "chevron.left.forwardslash.chevron.right"
        case .instant: "bolt.fill"
        case .endpoint: "antenna.radiowaves.left.and.right"
        }
    }
}

/// One page of the Connection menu: a scrolling column on the app background.
struct ConnectionPageView<Content: View, Bar: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @ViewBuilder var bar: Bar
    @Environment(\.dismiss) private var dismiss
    @Environment(\.wideLayout) private var wide

    var body: some View {
        VStack(spacing: 0) {
            // Our own header, like the other sheets: it's there from the first frame, no bar sliding in.
            HStack(spacing: 12) {
                // Wide: the menu is beside the page, there's nothing to go back to.
                if !wide { CircleIconButton(systemName: "chevron.left") { dismiss() } }
                Text(title).display(24, 750).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.8)
                Spacer()
            }
            .padding(20)
            ScrollView {
                content
                    .padding(.horizontal, 20)
                    .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
            .bottomActionBar { bar }
        }
        .background(Theme.background.ignoresSafeArea())
        .hiddenNavigationBar()
        .navigationBarBackButtonHidden()
    }
}

extension ConnectionPageView where Bar == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, content: content, bar: { EmptyView() })
    }
}

/// The linked repo: its plan file, issues and commits.
private struct GitHubPage: View {
    @Bindable var project: Project
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(GitHubService.self) private var github
    @State private var repo = ""
    @State private var token = ""
    @State private var check: RepoCheck = .idle

    var body: some View {
        ConnectionPageView(title: "GitHub") {
            GitHubFields(repo: $repo, token: $token, check: $check)
        } bar: {
            Button("Save") { save() }.buttonStyle(.chunky)
        }
        .onAppear {
            repo = project.githubRepo
            token = Keychain.get("gh-" + project.id.uuidString) ?? ""
        }
    }

    private func save() {
        project.githubRepo = GitHubRepoRef(repo)?.slug ?? ""
        Keychain.set(token.trimmingCharacters(in: .whitespaces), for: "gh-" + project.id.uuidString)
        if case .ok(let snap) = check { GoalEngine.syncGitHub(snap, project: project, context: context) }
        try? context.save()
        Haptics.success()
        let p = project
        Task {
            if !p.githubRepo.isEmpty { await Relay.follow(p) }
            if !(await github.refresh(projects: [p], force: true)).isEmpty, let snap = github.snapshots[p.id] {
                GoalEngine.syncGitHub(snap, project: p, context: context)
                try? context.save()
            }
        }
        dismiss()
    }
}

/// A custom metrics endpoint, for numbers the integrations don't cover.
private struct EndpointPage: View {
    @Bindable var project: Project
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(DataRefresher.self) private var refresher
    @State private var endpoint = ""
    @State private var apiKey = ""
    @State private var probe: ProbeState = .idle

    var body: some View {
        ConnectionPageView(title: "Your own endpoint") {
            VStack(alignment: .leading, spacing: 18) {
                Text("For anything the integrations don't cover. Its goals and extra numbers are used alongside them.")
                    .font(.ui(15)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ConnectionFields(endpoint: $endpoint, apiKey: $apiKey, probe: $probe, repo: project.githubRepo)
            }
        } bar: {
            Button("Save") { save() }.buttonStyle(.chunky)
        }
        .onAppear {
            endpoint = project.endpoint
            apiKey = Keychain.get(project.id.uuidString) ?? ""
        }
    }

    private func save() {
        project.endpoint = endpoint.trimmingCharacters(in: .whitespaces)
        Keychain.set(apiKey.trimmingCharacters(in: .whitespaces), for: project.id.uuidString)
        try? context.save()
        Haptics.success()
        let p = project
        Task { await refresher.refresh(projects: [p], context: context, force: true) }
        dismiss()
    }
}

/// Rename, move or delete a checkpoint, or add a new one.
struct CheckpointSheet: View {
    let project: Project
    /// nil adds a new checkpoint.
    let milestone: Milestone?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @State private var name = ""
    @State private var due = Date.now.startOfDay
    @State private var stageID: UUID?
    @State private var confirmDelete = false
    @State private var goalRows: [GoalRow] = []
    @State private var removedGoals: [Goal] = []
    @State private var newGoal = ""
    @FocusState private var newGoalFocused: Bool
    @Environment(\.wideLayout) private var wide

    /// A goal as edited in the sheet; `goal` is nil for ones added here and not saved yet.
    struct GoalRow: Identifiable {
        let id = UUID()
        var goal: Goal?
        var title: String
        var source: GoalSource
        var isDone: Bool
        /// Synced goals (GitHub, API, targets, plan file) change at their source.
        var editable: Bool { source == .manual || source == .ai }
    }

    /// Stages a checkpoint can go in: those not finished, plus the one it's in now.
    private var pickable: [StageSpan] {
        project.spans().filter { $0.state != .done || $0.stage.id.uuidString == milestone?.stageID }
    }
    private var span: StageSpan? { pickable.first { $0.stage.id == stageID } ?? pickable.first }

    /// Inside the stage's planned days (and today on, for open stages).
    private var range: ClosedRange<Date> {
        guard let span else { return Date.now.startOfDay...Date.now.startOfDay.adding(days: 365) }
        let lo = span.state == .done ? span.start : max(span.start, min(Date.now.startOfDay, span.plannedLastDay))
        return lo...max(lo, span.plannedLastDay, span.state == .current ? span.lastDay : lo)
    }
    private var autoName: String {
        guard let m = milestone else { return "Checkpoint" }
        return m.titleIsCustom ? "Checkpoint" : m.title
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(milestone == nil ? "New checkpoint" : "Edit checkpoint").display(26, 750).foregroundStyle(Theme.ink)
                Spacer()
                CircleIconButton(systemName: "xmark") { dismiss() }
            }
            .padding(20)
            if wide {
                // Mac: name and date on the left, the goals on the right.
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 22) {
                        nameField
                        stageField
                        dueField
                        if let m = milestone, !m.isLaunch {
                            Button("Delete checkpoint") { confirmDelete = true }
                                .font(.ui(14, .semibold)).foregroundStyle(Theme.danger)
                        }
                    }
                    .frame(width: 320)
                    ScrollView { goalsSection.padding(.bottom, 20) }
                }
                .padding(.horizontal, 24)
                .bottomActionBar {
                    Button(milestone == nil ? "Add checkpoint" : "Save", action: save).buttonStyle(.chunky)
                        .keyboardShortcut(.defaultAction)
                }
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    nameField
                    goalsSection
                    stageField
                    dueField
                    if let m = milestone, !m.isLaunch {
                        Button("Delete checkpoint") { confirmDelete = true }
                            .buttonStyle(.chunky(.danger, height: 50))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.immediately)
            .bottomActionBar {
                Button(milestone == nil ? "Add checkpoint" : "Save", action: save).buttonStyle(.chunky)
            }
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .environment(\.accent, project.accent)
        .onAppear {
            if let m = milestone {
                name = m.titleIsCustom || !ScheduleEngine.isAutoName(m.title) ? m.title : ""
                due = m.dueDate
                stageID = project.stageIndex(of: m).flatMap { project.stages[safe: $0]?.id }
                goalRows = m.displayGoals.map { GoalRow(goal: $0, title: $0.title, source: $0.source, isDone: $0.isDone) }
            } else {
                // Default: halfway between today and the next open deadline.
                let next = project.nextMilestone?.dueDate ?? project.launchDay
                due = max(Date.now.startOfDay, project.startDate).adding(days: max(1, Date.days(from: .now, to: next) / 2))
                stageID = (project.currentSpan() ?? pickable.first)?.stage.id
                due = min(max(due, range.lowerBound), range.upperBound)
            }
        }
        .confirmationDialog("Delete this checkpoint?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let m = milestone { ScheduleEngine.delete(m, context: context) }
                try? context.save()
                dismiss()
            }
        } message: { Text("Its goals are removed too.") }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name").eyebrow()
            TextField("", text: $name, prompt: Text(autoName).foregroundStyle(Theme.tertiary))
                .inputField()
            Text("Leave empty for the automatic name. A name you set here wins over one from prodline.json.")
                .font(.ui(13)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var stageField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stage").eyebrow()
            Picker("Stage", selection: Binding(get: { span?.stage.id }, set: { new in
                stageID = new
                due = min(max(due, range.lowerBound), range.upperBound)
            })) {
                ForEach(pickable) { s in
                    Text("\(s.stage.name) · \(s.dateRange)").tag(Optional(s.stage.id))
                }
            }
            .pickerStyle(.menu)
            .tint(project.accent.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        }
    }

    private var dueField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Due").eyebrow()
            DatePicker("Due", selection: $due, in: range, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .tint(project.accent.text)
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.card))
        }
    }

    private var goalsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Goals").eyebrow()
            VStack(spacing: 0) {
                ForEach($goalRows) { $row in
                    HStack(spacing: 12) {
                        Image(systemName: row.isDone ? "checkmark.square.fill" : "square")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(row.isDone ? project.accent.text : Theme.tertiary)
                        if row.editable {
                            TextField("Goal", text: $row.title, axis: .vertical)
                                .font(.ui(16)).foregroundStyle(Theme.ink)
                            Button {
                                Haptics.soft()
                                withAnimation(.snappy) {
                                    if let g = row.goal { removedGoals.append(g) }
                                    goalRows.removeAll { $0.id == row.id }
                                }
                            } label: {
                                Image(systemName: "minus.circle.fill").font(.system(size: 20)).foregroundStyle(Theme.danger)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(row.title)")
                        } else {
                            Text(row.title).font(.ui(16)).foregroundStyle(Theme.ink)
                            Spacer(minLength: 6)
                            Label(row.source.shortName, systemImage: row.source.symbol)
                                .font(.ui(11, .semibold)).foregroundStyle(Theme.tertiary)
                                .labelStyle(.titleAndIcon)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    Divider().padding(.leading, 44)
                }
                HStack(spacing: 12) {
                    Image(systemName: "plus").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.secondary)
                        .frame(width: 18)
                    TextField("", text: $newGoal, prompt: Text("Add a goal").foregroundStyle(Theme.tertiary))
                        .font(.ui(16))
                        .focused($newGoalFocused)
                        .submitLabel(.done)
                        .onSubmit(addGoalRow)
                    if !newGoal.trimmingCharacters(in: .whitespaces).isEmpty {
                        Button("Add", action: addGoalRow).font(.ui(15, .semibold)).foregroundStyle(project.accent.text)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))
            Text(goalRows.contains { !$0.editable }
                 ? "The checkpoint finishes once every goal is done. Synced goals change where they come from."
                 : "The checkpoint finishes once every goal is done.")
                .font(.ui(13)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func addGoalRow() {
        let title = newGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        Haptics.tap()
        withAnimation(.snappy) { goalRows.append(GoalRow(goal: nil, title: title, source: .manual, isDone: false)) }
        newGoal = ""
        newGoalFocused = true
    }

    /// Applies the goal edits to `m`: renamed, removed and added goals, in the order shown.
    private func applyGoals(to m: Milestone) {
        for g in removedGoals { context.delete(g) }
        for (i, row) in goalRows.enumerated() {
            let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if let g = row.goal {
                guard row.editable else { continue }
                if title.isEmpty { context.delete(g); continue }
                g.title = title
                g.order = i
            } else if !title.isEmpty {
                let g = Goal(title: title, source: .manual, order: i)
                context.insert(g)
                g.milestone = m
            }
        }
    }

    private func save() {
        addGoalRow()   // a goal typed but not added yet still counts
        if let m = milestone {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            // Keep a repo-given name unless the user typed something different.
            if trimmed != m.title || m.titleIsCustom { ScheduleEngine.rename(m, to: trimmed) }
            if m.dueDate != due.startOfDay || m.stageID != span?.stage.id.uuidString {
                ScheduleEngine.reschedule(m, to: due, stage: span?.stage, profile: profiles.first)
            }
            applyGoals(to: m)
        } else {
            let m = ScheduleEngine.addCheckpoint(to: project, title: name, due: due, stage: span?.stage, profile: profiles.first,
                                                 context: context)
            applyGoals(to: m)
        }
        try? context.save()
        Haptics.success()
        dismiss()
    }
}

/// The traction chart's points: only snapshots that carry the number (no drops to zero), at most one per
/// time slice (the slice's last value). Syncing every few seconds leaves thousands of snapshots, and drawn
/// as is the area fill frays into slivers.
enum ChartSeries {
    static func make(_ project: Project, key: String, limit: Int = 180) -> [(date: Date, value: Double)] {
        let all = project.sortedSnapshots.compactMap { s in s.valueIfPresent(key).map { (date: s.date, value: $0) } }
        guard all.count > limit, let first = all.first?.date, let last = all.last?.date, last > first else { return all }
        let span = last.timeIntervalSince(first)
        var out: [(date: Date, value: Double)] = [all[0]]
        var slice = 0
        for p in all.dropFirst() {
            let i = Int(p.date.timeIntervalSince(first) / span * Double(limit - 1))
            if i == slice, out.count > 1 { out[out.count - 1] = p } else { out.append(p); slice = i }
        }
        return out
    }
}
