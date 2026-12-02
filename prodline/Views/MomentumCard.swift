import SwiftUI
import Charts

/// The project's numbers while it's being built: commits, goals done and active days.
struct MomentumCard: View {
    let project: Project
    var onConnect: () -> Void = {}
    /// Set where the card shares its spot with Traction: the title then switches between the two.
    var view: Binding<StatsCard>? = nil
    @Environment(\.accent) private var accent
    @State private var stat: Stat = .commits

    enum Stat: CaseIterable { case commits, goals, active }

    var body: some View {
        let m = Momentum.make(project: project)
        VStack(alignment: .leading, spacing: 16) {
            if let view {
                StatsCardHeader(view: view) { Text("Day \(m.elapsedDays) of \(m.buildLength)").eyebrow(size: 10) }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text("Momentum").cardTitle(24).foregroundStyle(Theme.ink)
                    Spacer()
                    Text("Day \(m.elapsedDays) of \(m.buildLength)").eyebrow(size: 10)
                }
            }
            HStack(spacing: 8) {
                tile(.commits, symbol: "chevron.left.forwardslash.chevron.right",
                     value: m.hasCommitData ? "\(m.totalCommits)" : "–", label: "Commits")
                tile(.goals, symbol: "checkmark.circle.fill",
                     value: "\(m.goalsDone)/\(m.goalsTotal)", label: "Goals done")
                tile(.active, symbol: "flame.fill", value: "\(m.activeDays)/\(m.elapsedDays)", label: "Active days")
            }
            chart(m)
                .frame(height: 150)
                .animation(.snappy, value: stat)
            Text(caption(m)).font(.ui(13)).foregroundStyle(Theme.secondary).lineLimit(1)
            if !m.hasCommitData && stat == .commits {
                Button(action: onConnect) {
                    Label("Link the GitHub repo to count commits", systemImage: "link")
                        .font(.ui(14, .semibold)).foregroundStyle(accent.text)
                }
                .buttonStyle(.plain)
            }
        }
        .card()
    }

    private func tile(_ s: Stat, symbol: String, value: String, label: String) -> some View {
        let selected = stat == s
        return Button {
            Haptics.select()
            withAnimation(.snappy) { stat = s }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                Text(value).display(22, 700).lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
                Text(label).font(.ui(11, .semibold)).opacity(0.75).lineLimit(1)
            }
            .foregroundStyle(selected ? accent.on : Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(selected ? accent.base : Theme.background))
        }
        .buttonStyle(PressableStyle(scale: 0.95))
    }

    @ViewBuilder
    private func chart(_ m: Momentum) -> some View {
        switch stat {
        case .commits:
            Chart(m.days) { d in
                BarMark(x: .value("Day", d.date, unit: .day), y: .value("Commits", d.commits))
                    .foregroundStyle(Calendar.current.isDateInToday(d.date) ? accent.base : accent.base.opacity(0.45))
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .chartXScale(domain: project.startDate...project.buildEnd)
            .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: max(1, m.buildLength / 4))) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
            } }
            .opacity(m.hasCommitData ? 1 : 0.25)
        case .goals:
            Chart(m.days) { d in
                AreaMark(x: .value("Day", d.date, unit: .day), y: .value("Goals done", d.goalsDone))
                    .foregroundStyle(LinearGradient(colors: [accent.base.opacity(0.3), accent.base.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.stepEnd)
                LineMark(x: .value("Day", d.date, unit: .day), y: .value("Goals done", d.goalsDone))
                    .foregroundStyle(accent.base)
                    .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
                    .interpolationMethod(.stepEnd)
            }
            .chartXScale(domain: project.startDate...project.buildEnd)
            .chartYScale(domain: 0...max(1, m.goalsTotal))
            .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: max(1, m.buildLength / 4))) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
            } }
        case .active:
            activeStrip(m)
        }
    }

    /// One box per build day, filling the chart area: filled when something moved, outlined for days ahead.
    private func activeStrip(_ m: Momentum) -> some View {
        GeometryReader { geo in
            let gap: CGFloat = 6
            let columns = min(7, m.buildLength)
            let rows = Int((Double(m.buildLength) / Double(columns)).rounded(.up))
            let width = (geo.size.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            // Fill the same height as the other charts.
            let height = (geo.size.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
            VStack(alignment: .leading, spacing: gap) {
                ForEach(0..<rows, id: \.self) { r in
                    HStack(spacing: gap) {
                        ForEach(0..<columns, id: \.self) { c in
                            let i = r * columns + c
                            if i < m.buildLength {
                                dayBox(index: i, day: m.days[safe: i]).frame(width: width, height: height)
                            } else {
                                Color.clear.frame(width: width, height: height)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    private func dayBox(index: Int, day: Momentum.Day?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let date = project.startDate.adding(days: index)
        let isToday = Calendar.current.isDateInToday(date)
        return ZStack {
            if let day {
                shape.fill(day.isActive ? accent.base : Theme.background)
            } else {
                shape.strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            }
            if isToday { shape.strokeBorder(Theme.ink, lineWidth: 2) }
            Text(date.formatted(.dateTime.day()))
                .font(.display(17, 700))
                .foregroundStyle(day?.isActive == true ? accent.on : (day == nil ? Theme.tertiary : Theme.secondary))
        }
    }

    private func caption(_ m: Momentum) -> String {
        switch stat {
        case .commits:
            guard m.hasCommitData else { return "Commits per day while building." }
            return m.commitsToday > 0 ? "\(m.commitsToday) commit\(m.commitsToday == 1 ? "" : "s") today." : "Nothing committed yet today."
        case .goals:
            let left = m.goalsTotal - m.goalsDone
            return m.goalsTotal == 0 ? "No goals yet." : left == 0 ? "Every goal of the build is done." : "\(left) goal\(left == 1 ? "" : "s") left before launch."
        case .active:
            return "Days with a commit or a finished goal."
        }
    }
}

/// The project screen's numbers card: Momentum (is it moving?) or Traction (is anyone coming?).
enum StatsCard: Hashable {
    case momentum, traction

    var title: String { self == .momentum ? "Momentum" : "Traction" }

    /// The one the current stage calls for: Momentum up to the end of the launch stage, Traction after.
    static func suggested(for project: Project) -> StatsCard {
        let phase = project.phase()
        return phase == .building || phase == .upcoming ? .momentum : .traction
    }
}

/// The card's title doubles as its switch: the shown card's name in ink, the other one greyed beside it.
struct StatsCardHeader<Trailing: View>: View {
    @Binding var view: StatsCard
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                titles
                Spacer(minLength: 0)
                trailing
            }
            VStack(alignment: .leading, spacing: 6) {
                titles
                trailing
            }
        }
    }

    private var titles: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            ForEach([StatsCard.momentum, .traction], id: \.self) { card in
                let on = card == view
                Button {
                    guard !on else { return }
                    Haptics.select()
                    withAnimation(.snappy) { view = card }
                } label: {
                    Text(card.title)
                        .cardTitle(22)
                        .foregroundStyle(on ? Theme.ink : Theme.tertiary)
                        .fixedSize()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityHint(on ? "" : "Shows \(card.title) instead")
            }
        }
    }
}
