import SwiftUI
import Charts

struct OverviewView: View {
    @Environment(BudgetStore.self) private var store
    /// Whether the notices behind the first are on show.
    @State private var showsAllNotices = false

    /// False when rendered for a test snapshot (ImageRenderer can't draw scroll views).
    var scrolls = true

    private var currentMonth: Month? { store.overviewMonth.flatMap { store.months.contains($0) ? $0 : nil } ?? store.months.last }

    var body: some View {
        if scrolls {
            ScrollView { content }.navigationTitle("Overview")
        } else {
            content
        }
    }

    private var content: some View {
        let _ = Launch.mark("overview body")
        return VStack(alignment: .leading, spacing: 20) {
            if let detail = store.overviewDetail, flowData != nil {
                detailPage(detail)
            } else {
                summary
            }
        }
        .padding(28)
        .frame(maxWidth: 1200)
        .frame(maxWidth: .infinity)
    }

    /// The stretch on screen, summed: a month, the last 12 months, or a calendar year (optionally for one account owner).
    private var flowData: CashFlowData? {
        let owner = store.overviewOwner
        let ownerTag = owner.map { "|owner:\($0)" } ?? ""
        // Kept until the data changes: this page redraws on every hover, and the sums read every transaction.
        if store.overviewShowsYear {
            return currentPeriod.map { period in
                let ttmFlag = period == .last12 && store.ttmIncludeCurrentMonth ? "|cur" : ""
                return store.cached("flow|\(period.id)\(ttmFlag)\(ownerTag)") { CashFlowData(store: store, period: period, owner: owner) }
            }
        }
        return currentMonth.map { month in store.cached("flow|\(month.key)\(ownerTag)") { CashFlowData(store: store, month: month, owner: owner) } }
    }

    // MARK: The summary: Spending & Pulse home (Means lives on its own tab)

    @ViewBuilder
    private var summary: some View {
        if !DebugHooks.off("daily") { BannerCard() }
        tray
        if store.months.count > 1 { scopePicker }
        if let data = flowData {
            let shownMonth = store.overviewShowsYear ? nil : currentMonth
            let owner = store.overviewOwner
            let figures = store.cached("overview-figures|\(data.title)|\(data.dateRangeLabel)|\(shownMonth?.key ?? "")|\(owner ?? "-")") {
                OverviewFigures(store: store, data: data, month: shownMonth, owner: owner)
            }
            if !DebugHooks.off("hero") {
                SpendingHeroCard(
                    data: data,
                    figures: figures,
                    period: store.overviewShowsYear ? currentPeriod : nil,
                    month: shownMonth,
                    owner: owner,
                    openSpending: { store.stepInto(.spending) },
                    openMeans: { store.go(to: .means) },
                    openCategory: { openCategory($0, in: data, month: shownMonth, owner: owner) }
                )
            }
            if !store.overviewShowsYear, let m = currentMonth {
                // A month: what repeats beside what was planned, then anything noticed in it.
                HStack(alignment: .top, spacing: 16) {
                    if !DebugHooks.off("coming") { recurringCard }
                    budgetCard(m)
                }
                if !DebugHooks.off("noticed") { noticed }
            } else {
                // Below the hero: Things I noticed beside Bills & Subscriptions.
                AfterFirstFrame {
                    HStack(alignment: .top, spacing: 16) {
                        if !DebugHooks.off("noticed") { noticed }
                        if !DebugHooks.off("coming") { recurringCard }
                    }
                }
            }
            // Ways to save are about today's habits: they have no place on a year that is over.
            if store.overviewAsOf == nil {
                AfterFirstFrame {
                    let beside: Set<String> = store.overviewShowsYear ? {
                        let curTag = data.period == .last12 && store.ttmIncludeCurrentMonth ? "|cur" : ""
                        let stretch = store.cached("stretch|\(data.period.id)\(curTag)") { store.transactions(inMonths: data.months) }
                        let called = data.period == .last12 ? "the last 12 months" : data.period.title
                        return store.trimTop(stretch, stretch: called, month: nil)
                    }() : []
                    SavingsStrip(besides: beside)
                }
            }
            if !store.overviewShowsYear, let m = currentMonth, !DebugHooks.off("stories") { storiesThisMonth(m) }
        } else {
            EmptyState(title: "Nothing here yet", message: "Drop a statement into this window and it all gets added up.", art: "welcome")
        }
    }

    private func openCategory(_ category: Category, in data: CashFlowData, month: Month?, owner: String?) {
        if let month {
            if category == .unsorted {
                let ids = Set(store.spending(in: month).filter { $0.category == .unsorted && store.matchesOwner($0.accountID, owner) }.map(\.id))
                store.showCharges(TransactionFilter(ids: ids, title: "\(category.displayName) · \(month.title)"))
            } else {
                store.showCharges(TransactionFilter(category: category, month: month, owner: owner))
            }
        } else {
            var ids: Set<UUID> = []
            for m in data.months {
                for t in store.spending(in: m) where t.category == category && store.matchesOwner(t.accountID, owner) {
                    ids.insert(t.id)
                }
            }
            let ownerSuffix = owner.map { " (\($0))" } ?? ""
            store.showCharges(TransactionFilter(ids: ids, title: "\(category.displayName) · \(data.title)\(ownerSuffix)"))
        }
    }

    @ViewBuilder
    private func budgetCard(_ month: Month) -> some View {
        let summary = store.budget(for: month)
        if !summary.lines.isEmpty { BudgetCard(summary: summary) }
    }

    @ViewBuilder
    private var noticed: some View {
        if store.overviewShowsYear {
            switch currentPeriod {
            case .year(let year)?: NoticedCard(scope: .year(year))
            case .last12?: NoticedCard(scope: .last12)
            case nil: EmptyView()
            }
        } else if let m = currentMonth {
            NoticedCard(scope: .month(m))
        }
    }

    /// Cached spending breakdown & monthly rhythm for the redesigned Overview hero.
    private struct OverviewFigures {
        struct MonthSpend: Identifiable {
            var id: Month { month }
            let month: Month
            let label: String
            let amount: Double
        }

        let categories: [(category: Category, total: Double)]
        let monthly: [MonthSpend]
        let litIndex: Int?
        let priorMonthDelta: (diff: Double, priorName: String)?

        @MainActor init(store: BudgetStore, data: CashFlowData, month: Month?, owner: String?) {
            let window: [Month]
            if let month {
                let first = store.months.first ?? month
                window = (0..<6).reversed().map { month.adding(-$0) }.filter { $0 >= first }
                litIndex = window.count - 1
            } else {
                window = data.months
                litIndex = window.isEmpty ? nil : window.count - 1
            }

            monthly = window.map { m in
                let amt: Double = if let owner {
                    store.spending(in: m).filter { store.matchesOwner($0.accountID, owner) }.reduce(0) { $0 + $1.amount }
                } else {
                    store.totalSpent(in: m)
                }
                let label = window.count > 6 ? String(m.shortName.prefix(1)) : m.shortName
                return MonthSpend(month: m, label: label, amount: max(0, amt))
            }

            if let month {
                if let owner {
                    var totals: [Category: Double] = [:]
                    for t in store.spending(in: month) where store.matchesOwner(t.accountID, owner) { totals[t.category, default: 0] += t.amount }
                    categories = totals.filter { $0.value > 0.005 }.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
                    let before = month.adding(-1)
                    if store.months.contains(before) {
                        let cur = store.spending(in: month).filter { store.matchesOwner($0.accountID, owner) }.reduce(0) { $0 + $1.amount }
                        let prev = store.spending(in: before).filter { store.matchesOwner($0.accountID, owner) }.reduce(0) { $0 + $1.amount }
                        priorMonthDelta = (cur - prev, before.name)
                    } else {
                        priorMonthDelta = nil
                    }
                } else {
                    categories = store.categoryTotals(in: month)
                    let before = month.adding(-1)
                    priorMonthDelta = store.months.contains(before)
                        ? (store.totalSpent(in: month) - store.totalSpent(in: before), before.name)
                        : nil
                }
            } else {
                var totals: [Category: Double] = [:]
                for m in window {
                    for t in store.spending(in: m) where store.matchesOwner(t.accountID, owner) { totals[t.category, default: 0] += t.amount }
                }
                categories = totals.filter { $0.value > 0.005 }.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
                priorMonthDelta = nil
            }
        }
    }

    /// Redesigned Overview hero: unified Spending total, Needs/Choices/Trips composition,
    /// integrated "What changed" drivers, top categories breakdown, monthly rhythm, and a quiet pill linking to Means.
    private struct SpendingHeroCard: View {
        @Environment(BudgetStore.self) private var store
        let data: CashFlowData
        let figures: OverviewFigures
        let period: ReportPeriod?
        let month: Month?
        let owner: String?
        let openSpending: () -> Void
        let openMeans: () -> Void
        let openCategory: (Category) -> Void

        @State private var hoveredTotal = false
        @State private var hoveredMeans = false
        @State private var hoveredMonth: Month?

        private static let needsColor = Color(red: 0.54, green: 0.33, blue: 0.35)

        var body: some View {
            let total = max(data.spending, 0)
            let months = Double(max(1, data.monthSpan))

            Card(padding: 22) {
                VStack(alignment: .leading, spacing: 18) {
                    // Eyebrow + quiet Means status pill
                    HStack(alignment: .center, spacing: 10) {
                        HStack(spacing: 6) {
                            Text(eyebrowText)
                                .font(Theme.mono(10, .bold)).tracking(1.2).foregroundStyle(.secondary)
                            if let owner {
                                Text("·").foregroundStyle(.tertiary)
                                Text(owner.uppercased())
                                    .font(Theme.mono(10, .bold)).tracking(1.0).foregroundStyle(Theme.accent)
                            }
                            if let w = data.ttmWindow, let cur = w.inProgress {
                                Text("·").foregroundStyle(.tertiary)
                                Button(w.excludedInProgress ? "\(cur.shortName) in progress — include" : "Full months only") {
                                    withAnimation(.snappy(duration: 0.2)) { store.ttmIncludeCurrentMonth.toggle() }
                                }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .foregroundStyle(Theme.accent)
                                .help(w.excludedInProgress ? "Include the in-progress month (\(cur.title)) in the last 12 months" : "Exclude the in-progress month (\(cur.title)) so only completed months are compared")
                            }
                        }
                        Spacer(minLength: 8)
                        meansPill
                    }

                    // Main 2-column body: Spending + What Changed on the left; Top Categories + Monthly Rhythm on the right.
                    HStack(alignment: .top, spacing: 28) {
                        VStack(alignment: .leading, spacing: 16) {
                            // Big Spending Figure
                            Button(action: openSpending) {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Text(Money.format(total, cents: false))
                                            .font(.system(size: 40, weight: .bold, design: .rounded))
                                            .monospacedDigit()
                                            .lineLimit(1).minimumScaleFactor(0.65)
                                        if data.monthSpan > 1 {
                                            Text("\(Money.format(total / months, cents: false))/mo")
                                                .font(.title3.weight(.medium))
                                                .foregroundStyle(.secondary)
                                                .monospacedDigit()
                                        }
                                        Spacer(minLength: 4)
                                        Image(systemName: "chevron.right")
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(hoveredTotal ? Theme.accent : Color.secondary.opacity(0.45))
                                    }
                                    if let delta = figures.priorMonthDelta {
                                        Text("\(Money.format(abs(delta.diff), cents: false)) \(delta.diff <= 0 ? "less" : "more") than \(delta.priorName)")
                                            .font(.callout.weight(.medium))
                                            .foregroundStyle(delta.diff <= 0 ? Theme.good : Theme.caution)
                                    } else if data.uncoveredCards > 0.5 {
                                        Text("Includes \(Money.format(data.uncoveredCards, cents: false)) paid to cards without statements yet")
                                            .font(.caption)
                                            .foregroundStyle(Theme.caution)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hoveredTotal = $0 }
                            .help("Open the full Spending breakdown")

                            // Needs / Choices / Trips composition bar
                            if total > 0.5 {
                                compositionStrip(total: total)
                            }

                            // Integrated "What changed" drivers (only for household-wide view so owner filter never contradicts)
                            if owner == nil {
                                if let month, let why = store.changes(in: month) {
                                    Divider()
                                    inlineChanges(why)
                                } else if let period {
                                    AfterFirstFrame {
                                        if let why = store.changes(in: period) {
                                            VStack(alignment: .leading, spacing: 12) {
                                                Divider()
                                                inlineChanges(why)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        // Right Column: Top Categories + Monthly Rhythm
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("WHERE IT WENT")
                                    .font(Theme.mono(9.5, .bold)).tracking(1.1).foregroundStyle(.secondary)
                                Spacer()
                                if figures.categories.count > 5 {
                                    Button { openSpending() } label: {
                                        HStack(spacing: 3) {
                                            Text("All \(figures.categories.count)")
                                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                                        }
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Theme.accent)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            if figures.categories.isEmpty {
                                Text("No spending in this stretch.")
                                    .font(.callout).foregroundStyle(.secondary)
                            } else {
                                let sum = max(figures.categories.reduce(0) { $0 + $1.total }, 1)
                                VStack(spacing: 8) {
                                    ForEach(figures.categories.prefix(5), id: \.category) { item in
                                        topCategoryRow(item.category, total: item.total, share: item.total / sum)
                                    }
                                }
                            }

                            if figures.monthly.count >= 2 {
                                Divider().padding(.top, 2)
                                monthlyRhythm
                            }
                        }
                        .frame(width: 390, alignment: .leading)
                    }
                }
            }
        }

        private var eyebrowText: String {
            let base = "SPENDING · \(data.title.uppercased())"
            if data.dateRangeLabel.isEmpty { return base }
            return "\(base) · \(data.dateRangeLabel.uppercased())"
        }

        @ViewBuilder
        private var meansPill: some View {
            let basis = store.effectiveIncomeBasis(for: data)
            let includeTaxes = store.payOnlyIncludesTaxes
            let means = basis == .cashComp ? store.meansAnalysis(for: data) : nil
            let income: Double = switch basis {
            case .cashComp: means?.afterTaxCashComp ?? 0
            case .payOnly: data.income
            case .withInvestments: data.totalIncome
            }
            let used: Double = switch basis {
            case .cashComp: data.spending
            case .payOnly: data.spending + (includeTaxes ? data.taxes : 0)
            case .withInvestments: data.consumed
            }
            let gap = income - used
            let verdict = FlowHero.verdict(for: data, basis: basis, includeTaxes: includeTaxes, profile: store.compProfile)
            let color: Color = switch verdict {
            case .within: Theme.good
            case .even: Theme.caution
            case .over: Theme.spent
            case .unknown: .secondary
            }
            let label: String = switch verdict {
            case .within: basis == .cashComp ? "Under cash comp" : (basis == .payOnly ? "Under pay" : "Within means")
            case .even: "About even"
            case .over: basis == .cashComp ? "Over cash comp" : (basis == .payOnly ? "Over pay" : "Over income")
            case .unknown: "Open Means"
            }
            let months = Double(max(1, data.monthSpan))

            Button(action: openMeans) {
                HStack(spacing: 7) {
                    Circle().fill(color).frame(width: 7, height: 7)
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(color)
                    if income > 0.5, verdict != .unknown {
                        Text("·").foregroundStyle(.tertiary)
                        Text(data.monthSpan > 1
                             ? "\(gap >= 0 ? "+" : "−")\(Money.format(abs(gap) / months, cents: false))/mo"
                             : "\(gap >= 0 ? "+" : "−")\(Money.format(abs(gap), cents: false))")
                            .font(.caption.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(.primary)
                    }
                    Text("Means")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(hoveredMeans ? Theme.accent : .secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(hoveredMeans ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
                }
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(color.opacity(hoveredMeans ? 0.14 : 0.08), in: .capsule)
                .overlay { Capsule().strokeBorder(hoveredMeans ? color.opacity(0.35) : .clear, lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .onHover { hoveredMeans = $0 }
            .help("Open the Means tab for your ex-tax living cost, retirement lens, and full compensation breakdown")
        }

        @ViewBuilder
        private func compositionStrip(total: Double) -> some View {
            let needs = data.neededSpending
            let choices = data.optionalNonStorySpending
            let trips = data.storySpending
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    let w = max(geo.size.width - 4, 1)
                    HStack(spacing: 2) {
                        if needs > 0.5 {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Self.needsColor.gradient)
                                .frame(width: max(4, w * CGFloat(needs / total)))
                        }
                        if choices > 0.5 {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Theme.spent.gradient)
                                .frame(width: max(4, w * CGFloat(choices / total)))
                        }
                        if trips > 0.5 {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Theme.caution.gradient)
                                .frame(width: max(4, w * CGFloat(trips / total)))
                        }
                    }
                }
                .frame(height: 10)

                FlowLayout(spacing: 14) {
                    if needs > 0.5 {
                        compositionLegend("Needs", amount: needs, share: needs / total, color: Self.needsColor, action: openSpending)
                    }
                    if choices > 0.5 {
                        compositionLegend("Choices", amount: choices, share: choices / total, color: Theme.spent, action: openSpending)
                    }
                    if trips > 0.5 {
                        compositionLegend("Trips & Events", amount: trips, share: trips / total, color: Theme.caution) {
                            store.go(to: .stories)
                        }
                    }
                }
            }
        }

        private func compositionLegend(_ name: String, amount: Double, share: Double, color: Color, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(spacing: 5) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    Text(name).font(.caption).foregroundStyle(.secondary)
                    Text(Money.format(amount, cents: false)).font(.caption.weight(.semibold)).monospacedDigit()
                    Text(FlowHero.percent(share)).font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        @ViewBuilder
        private func inlineChanges(_ explanation: ChangeEngine.Explanation) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.arrow.down.circle.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                    Text("WHAT CHANGED")
                        .font(Theme.mono(9.5, .bold)).tracking(1.1).foregroundStyle(.secondary)
                }
                Text(explanation.headline)
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if !explanation.drivers.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(explanation.drivers.prefix(3).enumerated()), id: \.element.id) { idx, driver in
                            if idx > 0 { Divider() }
                            let color = driver.amount > 0 ? Theme.caution : Theme.good
                            let deltaStr = (driver.amount > 0 ? "+" : "\u{2212}") + Money.format(abs(driver.amount), cents: driver.kind == .priceRise)
                            Button { store.show(driver) } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: driver.kind.symbol)
                                        .font(.caption).foregroundStyle(color).frame(width: 18)
                                    Text(driver.sentence)
                                        .font(.callout).multilineTextAlignment(.leading)
                                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 6)
                                    Text(deltaStr)
                                        .font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(color)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Open the charges behind this")
                        }
                    }
                }
            }
        }

        private func topCategoryRow(_ category: Category, total: Double, share: Double) -> some View {
            Button { openCategory(category) } label: {
                HStack(spacing: 9) {
                    CategoryIcon(category: category, size: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(category.displayName).font(.callout.weight(.medium)).lineLimit(1)
                            Spacer(minLength: 6)
                            Text(Money.format(total, cents: false)).font(.callout.weight(.semibold)).monospacedDigit()
                            Text(FlowHero.percent(share))
                                .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                                .frame(width: 32, alignment: .trailing)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.06))
                                Capsule().fill(category.color.gradient)
                                    .frame(width: max(4, geo.size.width * CGFloat(share)))
                            }
                        }
                        .frame(height: 5)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open \(category.displayName) charges")
        }

        @ViewBuilder
        private var monthlyRhythm: some View {
            let maxAmt = max(figures.monthly.map(\.amount).max() ?? 1, 1)
            let focused = hoveredMonth.flatMap { m in figures.monthly.first { $0.month == m } }
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("MONTH BY MONTH")
                        .font(Theme.mono(9.5, .bold)).tracking(1.1).foregroundStyle(.secondary)
                    Spacer()
                    if let focused {
                        Text("\(focused.month.shortName) \(String(focused.month.year)) · \(Money.format(focused.amount, cents: false))")
                            .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.accent)
                    } else {
                        Text("Click a month to inspect")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(Array(figures.monthly.enumerated()), id: \.element.id) { idx, item in
                        let lit = hoveredMonth == item.month || (hoveredMonth == nil && figures.litIndex == idx)
                        Button { store.showSpending(in: item.month) } label: {
                            VStack(spacing: 3) {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(lit ? AnyShapeStyle(Theme.accent.gradient) : AnyShapeStyle(Theme.accent.opacity(0.30)))
                                    .frame(height: max(3, 40 * item.amount / maxAmt))
                                    .frame(maxHeight: 40, alignment: .bottom)
                                Text(item.label)
                                    .font(.system(size: 9, weight: lit ? .semibold : .medium))
                                    .foregroundStyle(lit ? .primary : .tertiary)
                                    .lineLimit(1).fixedSize()
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in hoveredMonth = hovering ? item.month : (hoveredMonth == item.month ? nil : hoveredMonth) }
                        .help("\(item.month.title): \(Money.format(item.amount, cents: false))")
                    }
                }
                .frame(height: 56)
            }
        }
    }

    // MARK: A card, stepped into

    @ViewBuilder
    private func detailPage(_ detail: BudgetStore.OverviewDetail) -> some View {
        if detail != .recurring, store.months.count > 1 { scopePicker }
        if let data = flowData {
            switch detail {
            case .recurring: RecurringView()
            case .budgets:
                if !store.overviewShowsYear, let m = currentMonth {
                    BudgetView(month: m)
                } else {
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("A budget is set one month at a time.").font(.body)
                            Button("Look at One Month") { store.overviewShowsYear = false }
                        }
                    }
                }
            case .flow: CashFlowContent(data: data, interactive: true)
            case .income: IncomeDetail(data: data)
            case .investing: InvestingDetail(data: data)
            case .spending: spendingDetail
            }
        }
    }

    /// Everyday spending, close up: where it went, the run of months, what's ahead.
    @ViewBuilder
    private var spendingDetail: some View {
        if store.overviewShowsYear, let period = currentPeriod {
            ReportContent(data: store.report(for: period), interactive: true)
        } else if let m = currentMonth {
            header(m)
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 20) {
                    if !DebugHooks.off("donut") { OverviewBreakdownCard(month: m) }
                }
                VStack(spacing: 20) {
                    if !DebugHooks.off("trend") { OverviewTrendCard(month: m) }
                }
                .frame(minWidth: 300, maxWidth: 420)
            }
            // Every payee and category of the month, ranked: where a cut would count for most.
            TrimCard(transactions: store.spending(in: m), stretch: m.name, month: m)
            // The ideas are always about the last twelve months, whatever month is on screen.
            SavingsCard(besides: store.trimTop(store.spending(in: m), stretch: m.name, month: m))
            if !DebugHooks.off("ceremony") { CeremonyCard(month: m) }
        }
    }

    // MARK: Month or year

    /// The last twelve months first: twelve months ending with the newest month on file, which may
    /// still be in progress (the figures that compare it with the year before say so). Then each
    /// calendar year, newest first.
    private var periods: [ReportPeriod] {
        let all = ReportData.periods(for: store)
        return all.filter { $0 == .last12 } + all.filter { $0 != .last12 }
    }
    private var currentPeriod: ReportPeriod? { store.overviewPeriod.flatMap { periods.contains($0) ? $0 : nil } ?? periods.first }

    private var scopePicker: some View {
        let years = Array(Set(store.months.map(\.year))).sorted()
        let selectedTab = Binding<Int>(
            get: {
                guard store.overviewShowsYear else { return 0 }
                return currentPeriod == .last12 ? 1 : 2
            },
            set: { new in
                switch new {
                case 0:
                    store.overviewShowsYear = false
                case 1:
                    store.overviewShowsYear = true
                    store.overviewPeriod = .last12
                default:
                    store.overviewShowsYear = true
                    if case .year = store.overviewPeriod { break }
                    store.overviewPeriod = years.last.map(ReportPeriod.year) ?? periods.first
                }
            }
        )
        let owners = store.accountOwners
        let showingDueBanner = !store.isImporting && store.statementsDue.contains(where: \.isWaiting)
            && !has(.cloud) && !has(.downloads)

        let periodPicker = Picker("Show", selection: selectedTab) {
            Text("Month").tag(0)
            Text("Last 12 Months").tag(1)
            Text("Year").tag(2)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .controlSize(.large)

        @ViewBuilder
        var stepper: some View {
            if store.overviewShowsYear, let current = currentPeriod {
                if case .year(let y) = current, years.count > 1 {
                    StretchStepper(title: String(y),
                                   older: years.last { $0 < y }.map { earlier in { store.overviewPeriod = .year(earlier) } },
                                   newer: years.first { $0 > y }.map { later in { store.overviewPeriod = .year(later) } })
                        .fixedSize()
                } else if case .year(let y) = current {
                    Text(String(y)).font(.headline).foregroundStyle(.secondary).fixedSize()
                }
            } else if !store.overviewShowsYear, let m = currentMonth {
                StretchStepper(title: m.title,
                               older: store.months.last { $0 < m }.map { earlier in { store.overviewMonth = earlier } },
                               newer: store.months.first { $0 > m }.map { later in { store.overviewMonth = later } })
                    .fixedSize()
            }
        }

        @ViewBuilder
        var trailingAction: some View {
            if store.overviewShowsYear, let current = currentPeriod {
                if store.overviewDetail == .spending {
                    Button {
                        ReportExporter.savePDF(data: store.report(for: current), store: store)
                    } label: {
                        Label("Save as PDF", systemImage: "square.and.arrow.down")
                    }
                    .fixedSize()
                    .help("Save the year as a PDF to print or share")
                } else if Boot.shared.drawn, store.overviewDetail == nil, store.statementsReadyCount > 0, !showingDueBanner {
                    Button { store.showsCheckIn = true } label: {
                        Label("Check In", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .help("Walk through the statements ready to download")
                }
            } else if !store.overviewShowsYear, let m = currentMonth, store.overviewDetail == nil, store.spending(in: m).count >= 5 {
                Button { store.playRecap(of: m) } label: {
                    Label("Play Recap", systemImage: "play.circle")
                }
                .buttonStyle(.bordered)
                .fixedSize()
                .help("Watch the animated recap of \(m.title)")
            }
        }

        // Detail reports are household-wide, so only show the OwnerSwitcher on the Overview home page where every card reflects it.
        let showOwnerSwitcher = !owners.isEmpty && store.overviewDetail == nil

        // Single row when everything fits without truncation; wraps the owner switcher cleanly onto a second row when narrow (e.g. Ask pane open).
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                periodPicker
                if showOwnerSwitcher {
                    OwnerSwitcher(selection: Bindable(store).overviewOwner, owners: owners)
                        .controlSize(.large)
                }
                stepper
                Spacer(minLength: 8)
                trailingAction
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    periodPicker
                    stepper
                    Spacer(minLength: 8)
                    trailingAction
                }
                if showOwnerSwitcher {
                    OwnerSwitcher(selection: Bindable(store).overviewOwner, owners: owners)
                        .controlSize(.large)
                }
            }
        }
    }

    // MARK: Header

    private func header(_ m: Month) -> some View {
        let total = store.totalSpent(in: m)
        let before = m.adding(-1)
        let previous = store.months.contains(before) ? store.totalSpent(in: before) : 0
        return VStack(alignment: .leading, spacing: 6) {
            BigFigure(title: "Spent in \(m.name)", amount: total)
            if previous > 0 {
                let diff = total - previous
                Label {
                    Text("\(Money.format(abs(diff), cents: false)) \(diff <= 0 ? "less" : "more") than \(before.name)")
                } icon: {
                    Image(systemName: diff <= 0 ? "arrow.down.right" : "arrow.up.right")
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(diff <= 0 ? Theme.good : Theme.caution)
            }
            // Refunds are taken off the figure above; say so, or a month with a big one just looks cheap.
            let refunds = store.refunds(in: m)
            if !refunds.isEmpty {
                let back = -refunds.reduce(0) { $0 + $1.amount }
                let from = Dictionary(grouping: refunds, by: \.merchant).map { (name: $0.key, back: -$0.value.reduce(0) { $0 + $1.amount }) }
                    .sorted { ($0.back, $0.name) > ($1.back, $1.name) }
                let names = from.prefix(2).map(\.name).joined(separator: ", ") + (from.count > 2 ? " and \(from.count - 2) more" : "")
                LinkText(text: "\(Money.format(total + back, cents: false)) charged, less \(Money.format(back, cents: false)) refunded (\(names))",
                         help: "See the refunds and credits that came back in \(m.name)") {
                    store.showCharges(TransactionFilter(ids: Set(refunds.map(\.id)), title: "Refunds in \(m.title)"))
                }
                .font(.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What repeats, what it costs a year, and what is due next; the header opens the whole page.
    @ViewBuilder
    private var recurringCard: some View {
        // A past year or month shows the bills of that time, not today's.
        let asOf = store.overviewAsOf
        let active = store.recurring(asOf: asOf).filter(\.isActive)
        if !active.isEmpty {
            let total = active.reduce(0) { $0 + $1.yearly }
            // Now: what is due next. Then: what cost the most.
            let due = asOf == nil ? active.filter { $0.next != nil }.sorted { ($0.next ?? .distantFuture) < ($1.next ?? .distantFuture) }.prefix(4) : active.prefix(4)
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Button { store.stepInto(.recurring) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 7) {
                                Image(systemName: "repeat.circle.fill").font(.callout.weight(.semibold)).foregroundStyle(.purple)
                                Text("Bills & Subscriptions").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            Text("\(Money.format(total, cents: false)) a year")
                                .font(.system(size: 32, weight: .bold, design: .rounded)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.55)
                            Text(asOf.map { "\(active.count) \(active.count == 1 ? "thing" : "things") repeating at the end of \($0.formatted(.dateTime.month(.wide).year()))" }
                                 ?? "\(active.count) \(active.count == 1 ? "thing that repeats" : "things that repeat")")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()
                    ForEach(Array(due), id: \.id) { item in
                        PayeeLine(name: item.merchant, category: item.category,
                                  detail: asOf == nil ? "Due " + (item.next?.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) ?? "")
                                                      : item.cadence.every.prefix(1).uppercased() + item.cadence.every.dropFirst(),
                                  amount: item.amount) { store.showPlace(item.merchant) }
                    }
                }
            }
        }
    }

    /// Trips and events that touch this month, so a big month explains itself.
    @ViewBuilder
    private func storiesThisMonth(_ m: Month) -> some View {
        let key = m.key
        let stories = store.stories.filter { $0.start.prefix(7) <= key && $0.end.prefix(7) >= key }
        if !stories.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionHeader(title: stories.count == 1 ? "This month's story" : "This month's stories")
                    Spacer()
                    Button("All Trips & Events") { store.go(to: .stories) }.buttonStyle(.borderless)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(stories) { StoryCard(story: $0, compact: true) }
                }
            }
        }
    }

    /// The picture is only as complete as the statements in it: say what's missing, in one line.
    // MARK: Notices: the one that matters most, and a way to the rest

    /// Everything that can ask for attention above the figures, most pressing first.
    private enum Notice: String, CaseIterable, Identifiable {
        case cloud, downloads, due, missing, card, since, review, tidy, memory
        var id: String { rawValue }
        /// For the "and two more" line.
        var name: String {
            switch self {
            case .cloud: "the AI has paused"
            case .downloads: "new statements in Downloads"
            case .due: "statements ready to download"
            case .missing: "missing statements"
            case .card: "a card"
            case .since: "what arrived since you last looked"
            case .review: "guesses to check"
            case .tidy: "payees tidied"
            case .memory: "on this day"
            }
        }
    }

    private func has(_ notice: Notice) -> Bool {
        switch notice {
        case .cloud: CloudStatus.shared.stopped != nil && CloudStatus.shared.hasKey
        case .downloads: !store.downloadCandidates.isEmpty
        case .due: !store.isImporting && store.statementsDue.contains(where: \.isWaiting)
        case .missing: !store.missingStatements.isEmpty && !store.isImporting
        // (These two are worked out after the page is up.)
        case .card: Boot.shared.drawn && store.overviewAsOf == nil && store.hasCards && (!store.creditArrivals().isEmpty || store.cardNudge() != nil)
        case .since: Boot.shared.drawn && store.sinceLastLooked != nil
        case .review: !store.reviewItems.isEmpty && !store.isSuggesting
        case .tidy: !store.newTidyChanges.isEmpty
        case .memory: Boot.shared.drawn && OnThisDayLine.hasSomething
        }
    }

    @ViewBuilder private func show(_ notice: Notice) -> some View {
        switch notice {
        case .cloud: CloudTroubleBanner()
        case .downloads: DownloadsBanner()
        case .due: StatementsDueBanner()
        case .missing: missingBanner
        case .card: CardNotice()
        case .since: SinceCard()
        case .review: reviewBanner
        case .tidy: TidyNotice()
        case .memory: OnThisDayLine()
        }
    }

    /// One notice, the most pressing; the others wait behind a line that says how many and what.
    /// (A page that opens with six banners has said nothing.)
    @ViewBuilder private var tray: some View {
        let _ = store.readsChecked
        let waiting = Notice.allCases.filter(has)
        VStack(alignment: .leading, spacing: 10) {
            if let first = waiting.first {
                show(first)
                if waiting.count > 1 {
                    if showsAllNotices { ForEach(Array(waiting.dropFirst())) { show($0) } }
                    Button { withAnimation(.snappy(duration: 0.25)) { showsAllNotices.toggle() } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showsAllNotices ? "chevron.up" : "chevron.down").font(.caption2.weight(.bold))
                            Text(showsAllNotices ? "Show only the first"
                                                 : "And \(waiting.count - 1) more: " + waiting.dropFirst().map(\.name).joined(separator: ", "))
                                .font(.callout).lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(showsAllNotices ? "Put the others away" : "Show the other notices")
                }
            }
        }
        // The card facts are worked out in the background whether or not a card has anything to say yet.
        .task(id: store.revision) {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, store.hasCards else { return }
            await store.warmCardFacts()
        }
    }

    private var missingBanner: some View {
        let missing = store.missingStatements
        let count = missing.reduce(0) { $0 + $1.months.count }
        return Button { store.go(to: .statements) } label: {
            HStack(spacing: 12) {
                Image(systemName: "calendar.badge.exclamationmark").font(.title3).foregroundStyle(Theme.caution)
                VStack(alignment: .leading, spacing: 1) {
                    Text(count == 1 ? "One statement seems to be missing" : "\(count) statements seem to be missing")
                        .font(.callout.weight(.semibold))
                    Text(missing.prefix(2).map(\.summary).joined(separator: ". ") + (missing.count > 2 ? ", and \(missing.count - 2) more accounts." : "."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.caution.opacity(0.08), in: .rect(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var reviewBanner: some View {
        let n = store.reviewItems.count
        return Card(padding: 14) {
            HStack(spacing: 14) {
                Image(systemName: "sparkles")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Theme.accent))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Everything is sorted. \(n) \(n == 1 ? "guess is" : "guesses are") worth a glance.")
                        .font(.headline)
                    Text("The AI sorted every payee, and flagged \(n == 1 ? "the one" : "the ones") it wasn't sure about.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Double-Check") { store.go(to: .review) }
                    .controlSize(.large)
            }
        }
    }

}

// MARK: Breakdown (donut + list)

private struct OverviewBreakdownCard: View {
    @Environment(BudgetStore.self) private var store
    let month: Month
    @State private var hoveredAngle: Double?

    var body: some View {
        let totals = store.categoryTotals(in: month)
        let sum = totals.reduce(0) { $0 + $1.total }
        let hovered = hoveredCategory(totals)

        Card {
            VStack(alignment: .leading, spacing: 20) {
                SectionHeader(title: "Where it went")
                if totals.isEmpty {
                    Text("No spending this month.").foregroundStyle(.secondary)
                } else {
                    // Slivers too thin to see are left out of the ring (they're still in the list below).
                    Chart(totals.filter { $0.total >= sum * 0.004 }, id: \.category) { item in
                        SectorMark(angle: .value("Amount", item.total),
                                   innerRadius: .ratio(0.64),
                                   outerRadius: hovered == item.category ? .ratio(1) : .ratio(0.94),
                                   angularInset: 1.5)
                            .cornerRadius(5)
                            .foregroundStyle(item.category.color.gradient)
                            .opacity(hovered == nil || hovered == item.category ? 1 : 0.4)
                    }
                    .chartAngleSelection(value: $hoveredAngle)
                    .chartBackground { proxy in
                        GeometryReader { geo in
                            if let anchor = proxy.plotFrame {
                                let frame = geo[anchor]
                                VStack(spacing: 2) {
                                    Text(hovered?.displayName ?? "Total")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                    Text(Money.format(hovered.flatMap { h in totals.first { $0.category == h }?.total } ?? store.totalSpent(in: month), cents: false))
                                        .font(.title2.weight(.bold))
                                        .monospacedDigit()
                                }
                                .position(x: frame.midX, y: frame.midY)
                            }
                        }
                    }
                    // A fixed size: Swift Charts crashes drawing a ring into a sliver, which a card
                    // can briefly be handed while the row beside it is laying itself out.
                    .frame(width: 240, height: 240)
                    // A click on a slice opens that category's charges for the month, like its row below.
                    .onTapGesture {
                        if let hovered { openCategory(hovered) }
                    }
                    .frame(maxWidth: .infinity)
                    .animation(.snappy, value: hovered)
                    // Swift Charts crashes when it animates a ring from one set of slices into another
                    // (a place changing category, statements arriving). Giving the ring a new identity
                    // whenever its data changes makes it redraw from scratch instead; hovering still animates.
                    .id(totals.map { "\($0.category.rawValue)=\(Int(($0.total * 100).rounded()))" }.joined(separator: "|"))
                    .transition(.identity)

                    VStack(spacing: 4) {
                        ForEach(totals, id: \.category) { item in
                            CategoryRow(category: item.category, total: item.total, fraction: item.total / max(sum, 1)) {
                                openCategory(item.category)
                            }
                        }
                    }
                }
            }
        }
    }

    private func openCategory(_ category: Category) {
        if category == .unsorted {
            // Spending breakdown excludes unsorted deposits (`isUnsortedDeposit`), so drill down to spending charges only.
            let ids = Set(store.spending(in: month).filter { $0.category == .unsorted }.map(\.id))
            store.showCharges(TransactionFilter(ids: ids, title: "\(category.displayName) · \(month.title)"))
        } else {
            store.showCharges(TransactionFilter(category: category, month: month))
        }
    }

    private func hoveredCategory(_ totals: [(category: Category, total: Double)]) -> Category? {
        guard let hoveredAngle else { return nil }
        var running = 0.0
        for item in totals {
            running += item.total
            if hoveredAngle <= running { return item.category }
        }
        return nil
    }
}

// MARK: Trend

private struct OverviewTrendCard: View {
    @Environment(BudgetStore.self) private var store
    let month: Month
    @State private var hoveredBar: String?

    var body: some View {
        let range = (0..<6).reversed().map { month.adding(-$0) }
        let first = store.months.first ?? month
        let data = range.filter { $0 >= first }.map { (month: $0, total: store.totalSpent(in: $0)) }

        Card {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader(title: "Month by month", subtitle: "Click a bar to see what's in it.")
                Chart(data, id: \.month) { item in
                    BarMark(x: .value("Month", item.month.shortName),
                            y: .value("Spent", max(item.total, 0)),
                            width: .ratio(0.6))
                        .cornerRadius(6)
                        .foregroundStyle(item.month == month || hoveredBar == item.month.shortName ? Theme.accent.gradient : Theme.accent.opacity(0.3).gradient)
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let v = value.as(Double.self) { Text(Money.format(v, cents: false)) }
                        }
                    }
                }
                // Anywhere in a bar's column counts, so a short bar is as easy to hit as a tall one.
                .chartOverlay { proxy in
                    Color.clear.barPointer(proxy, hover: { hoveredBar = $0 }) { label in
                        if let picked = data.first(where: { $0.month.shortName == label }) { store.showSpending(in: picked.month) }
                    }
                }
                .animation(.easeOut(duration: 0.12), value: hoveredBar)
                .frame(height: 150)
            }
        }
    }
}

private struct CategoryRow: View {
    let category: Category
    let total: Double
    let fraction: Double
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                CategoryIcon(category: category, size: 30)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(category.displayName).font(.body.weight(.medium))
                        Spacer()
                        Text(Money.format(total)).monospacedDigit()
                        Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.06))
                            Capsule().fill(category.color.gradient)
                                .frame(width: max(4, geo.size.width * fraction))
                        }
                    }
                    .frame(height: 5)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(isHovered ? 1 : 0)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(isHovered ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// What the analyst noticed reading every charge. Each line opens the charges behind it.
/// One line from the person's own history: what they were buying on this day in an earlier year.
struct OnThisDayLine: View {
    private var store: BudgetStore { .shared }

    /// Whether there is a memory to show today that the picture is not already showing.
    @MainActor static var hasSomething: Bool {
        guard !DailyPicture.shared.showsMemory, let memory = BudgetStore.shared.onThisDay() else { return false }
        return DailyPicture.shared.entry != memory.charge.id
    }

    var body: some View {
        // One memory a day. When today's picture is itself an "on this day", the picture is the memory
        // (whichever purchase it is of); this line is only for days when the picture is about something else.
        if !DailyPicture.shared.showsMemory, let memory = store.onThisDay(), DailyPicture.shared.entry != memory.charge.id {
            let ago = ["One year", "Two years", "Three years", "Four years", "Five years", "Six years"]
            let when = memory.years <= ago.count ? ago[memory.years - 1] : "\(memory.years) years"
            Button { store.showPlace(memory.charge.merchant) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.accent)
                    Text("ON THIS DAY").font(Theme.mono(10, .bold)).tracking(1.2).foregroundStyle(Theme.accent)
                    (Text("\(when) ago today: ") + Text(Money.format(memory.charge.amount)).fontWeight(.semibold)
                     + Text(" at ") + Text(memory.charge.merchant).fontWeight(.semibold) + Text("."))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .font(.callout)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Theme.sheet, in: .rect(cornerRadius: 11, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Everything you've spent at \(memory.charge.merchant)")
        }
    }
}

struct NoticedCard: View {
    private var store: BudgetStore { .shared }
    /// The month or year on screen: only what was noticed in it is shown, with that stretch's amounts.
    var scope: NoticedScope = .last12

    var body: some View {
        let found = store.noticed(in: scope)
        let reading = store.isReading(scope)
        // A stack, not a group: it has to exist even while empty, or an earlier year would never be read.
        VStack(spacing: 0) {
            if !found.isEmpty || reading {
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Things I noticed", subtitle: scope.label)
                        if found.isEmpty {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Reading every charge…").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        ForEach(Array(found.prefix(6).enumerated()), id: \.element.item.id) { i, entry in
                            let item = entry.item
                            let net = entry.charges.reduce(0) { $0 + $1.amount }
                            // A charge and its refund net to nothing; show what was charged rather than "$0".
                            let total = abs(net) >= 1 ? net : entry.charges.filter { $0.amount > 0 }.reduce(0) { $0 + $1.amount }
                            Button {
                                store.showCharges(TransactionFilter(ids: Set(entry.charges.map(\.id)), title: item.title))
                            } label: {
                                HStack(alignment: .top, spacing: 11) {
                                    Image(systemName: item.symbol).font(.title2).foregroundStyle(Theme.accent).frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(alignment: .firstTextBaseline) {
                                            Text(item.title).font(.body.weight(.semibold)).multilineTextAlignment(.leading)
                                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                            Spacer(minLength: 6)
                                            Text(Money.format(abs(total), cents: false)).font(.body.weight(.semibold)).monospacedDigit()
                                        }
                                        Text(item.detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu { Button("Not Interesting", systemImage: "xmark.circle") { store.dismissDiscovery(item) } }
                            if i < min(found.count, 6) - 1 { Divider().padding(.leading, 39) }
                        }
                    }
                }
            }
        }
        // A year further back than the last twelve months is read the first time it is looked at.
        .task(id: scope) { await store.readIfNeeded(scope) }
    }
}
