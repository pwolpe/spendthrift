import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers

/// Dedicated "Means" page: what your life costs ex-taxes (and what retirement requires),
/// whether you lived within after-tax cash comp, how it trends across years, and what is left to invest.
struct MeansView: View {
    @Environment(BudgetStore.self) private var store

    var scrolls = true

    private var currentMonth: Month? {
        store.meansMonth.flatMap { store.months.contains($0) ? $0 : nil } ?? store.months.last
    }
    private var periods: [ReportPeriod] {
        let all = ReportData.periods(for: store)
        return all.filter { $0 == .last12 } + all.filter { $0 != .last12 }
    }
    private var currentPeriod: ReportPeriod? {
        store.meansPeriod.flatMap { periods.contains($0) ? $0 : nil } ?? periods.first
    }

    private var flowData: CashFlowData? {
        let owner = store.meansOwner
        let ownerTag = owner.map { "|owner:\($0)" } ?? ""
        if store.meansShowsYear {
            return currentPeriod.map { period in
                let ttmFlag = period == .last12 && store.ttmIncludeCurrentMonth ? "|cur" : ""
                return store.cached("flow|\(period.id)\(ttmFlag)\(ownerTag)") {
                    CashFlowData(store: store, period: period, owner: owner)
                }
            }
        }
        return currentMonth.map { month in
            store.cached("flow|\(month.key)\(ownerTag)") {
                CashFlowData(store: store, month: month, owner: owner)
            }
        }
    }

    private var multiYear: MultiYearMeans {
        let ownerTag = store.meansOwner ?? "-"
        let compHash = store.compProfile?.hashValue ?? 0
        return store.cached("means-multiyear|\(ownerTag)|\(compHash)") {
            MultiYearMeans.build(store: store, owner: store.meansOwner)
        }
    }

    var body: some View {
        if scrolls {
            ScrollView { content }.navigationTitle("Means")
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 22) {
            header
            if store.months.count > 1 { scopeBar }
            if let data = flowData {
                let analysis = store.meansAnalysis(for: data)
                let history = multiYear
                if store.meansShowsYear, let period = currentPeriod, store.meansOwner == nil {
                    let _ = store.readsChecked
                    let effectiveBasis = store.effectiveIncomeBasis(for: data)
                    let readKey = "overview-\(period.id)-\(effectiveBasis.rawValue)-\(store.payOnlyIncludesTaxes ? 1 : 0)-\(period == .last12 && store.ttmIncludeCurrentMonth ? 1 : 0)"
                    FlowHero(data: data, written: store.glancedRead(readKey))
                        .task(id: "\(readKey)|\(store.revision)|\(store.compProfile?.hashValue ?? 0)") {
                            try? await Task.sleep(for: .seconds(1))
                            guard !Task.isCancelled else { return }
                            let given = store.overviewFacts(data, period: period)
                            await store.confirmRead(readKey, basis: given.basis, facts: given.facts)
                        }
                } else {
                    FlowHero(data: data)
                }

                if !analysis.hasCompProfile {
                    compSetupCallout
                } else if let owner = store.meansOwner {
                    HStack(spacing: 8) {
                        Image(systemName: "person.2").font(.caption).foregroundStyle(Theme.accent)
                        Text("Showing \(owner)'s accounts against your household Comp & Tax Profile.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Show Everyone") { store.meansOwner = nil }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.accent.opacity(0.07), in: .rect(cornerRadius: 9, style: .continuous))
                }

                LivingCostCard(
                    data: data,
                    analysis: analysis,
                    multiYear: history,
                    openSpending: { store.openFromMeans(.spending) },
                    openOneOffs: { openOneOffs(in: data) },
                    openLargeCharges: { openLargeCharges(in: data) }
                )

                if analysis.hasCompProfile {
                    MeansWaterfallCard(
                        data: data,
                        analysis: analysis,
                        openCategory: { open($0, in: data) },
                        openInvesting: { store.openFromMeans(.investing) },
                        openIncomeSources: { store.openFromMeans(.income) }
                    )
                }

                if history.rows.count >= 2 {
                    MultiYearMeansCard(history: history, activeYear: activeCalendarYear) { year in
                        withAnimation(.snappy(duration: 0.2)) {
                            store.meansShowsYear = true
                            store.meansPeriod = .year(year)
                        }
                    }
                }

                HStack(alignment: .top, spacing: 22) {
                    StatementCard(
                        data: data,
                        open: { open($0, in: data) },
                        openSpending: { store.openFromMeans(.spending) }
                    )
                    MonthlyFlowCard(
                        data: data,
                        interactive: true,
                        cashCompReference: analysis.hasCompProfile ? analysis.cashCompBreakdown.afterTax : nil,
                        owner: store.meansOwner
                    )
                    .frame(minWidth: 380)
                }

                if !data.investmentLines.isEmpty {
                    InvestmentsCard(data: data, open: { store.showPlace(key: $0) })
                }

                Text("Money moved between your own accounts and payments to cards whose statements are here are left out (\(Money.format(data.transfersHidden, cents: false)) in all), so nothing is counted twice.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
            } else {
                EmptyState(title: "Nothing here yet", message: "Drop a statement into this window to see what your life costs and whether you lived within your means.", art: "welcome")
            }
        }
        .padding(28)
        .frame(maxWidth: 1200)
        .frame(maxWidth: .infinity)
    }

    private var activeCalendarYear: Int? {
        guard store.meansShowsYear, case .year(let y)? = currentPeriod else { return nil }
        return y
    }

    // MARK: - Header & Scope

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Living Within Your Means")
                    .font(.system(size: 30, weight: .bold, design: .serif))
                Text("What your life costs ex-taxes, what your pay covers, and what is left to invest.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if let profile = store.compProfile, profile.isConfigured {
                let annualCash = profile.current.grossCashComp
                let tax = TaxEngine.estimate(
                    gross: annualCash,
                    preTaxDeductions: profile.current.preTaxDeductions,
                    status: profile.filingStatus,
                    jurisdiction: profile.jurisdiction,
                    customStateRate: profile.customStateRate,
                    effectiveRateOverride: profile.effectiveRateOverride,
                    itemizedDeductions: profile.itemizedDeductions,
                    dualEarner: profile.dualEarner
                )
                Button { store.showsCompProfile = true } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "slider.horizontal.3").font(.caption.weight(.semibold))
                        if annualCash > 0.5 {
                            Text("\(compact(annualCash)) cash comp · \(profile.jurisdiction.shortLabel) · \(FlowHero.percent(tax.effectiveRate)) tax")
                                .font(.callout.weight(.medium)).monospacedDigit()
                        } else {
                            Text("Comp & Tax Profile").font(.callout.weight(.medium))
                        }
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Theme.accent.opacity(0.09), in: .capsule)
                }
                .buttonStyle(.plain)
                .help("Edit your base salary, bonus, RSUs, and tax settings")
            } else {
                Button { store.showsCompProfile = true } label: {
                    Label("Comp & Tax Profile…", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .help("Optional: enter base, bonus, RSUs, and tax jurisdiction for a true after-tax view")
            }
        }
    }

    private var scopeBar: some View {
        let years = Array(Set(store.months.map(\.year))).sorted()
        let selectedTab = Binding<Int>(
            get: {
                guard store.meansShowsYear else { return 0 }
                return currentPeriod == .last12 ? 1 : 2
            },
            set: { new in
                switch new {
                case 0:
                    store.meansShowsYear = false
                case 1:
                    store.meansShowsYear = true
                    store.meansPeriod = .last12
                default:
                    store.meansShowsYear = true
                    if case .year = store.meansPeriod { break }
                    store.meansPeriod = years.last.map(ReportPeriod.year) ?? periods.first
                }
            }
        )
        let owners = store.accountOwners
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
            if store.meansShowsYear, let current = currentPeriod {
                if case .year(let y) = current, years.count > 1 {
                    StretchStepper(
                        title: String(y),
                        older: years.last { $0 < y }.map { earlier in { store.meansPeriod = .year(earlier) } },
                        newer: years.first { $0 > y }.map { later in { store.meansPeriod = .year(later) } }
                    )
                    .fixedSize()
                } else if case .year(let y) = current {
                    Text(String(y)).font(.headline).foregroundStyle(.secondary).fixedSize()
                }
            } else if !store.meansShowsYear, let month = currentMonth {
                let idx = store.months.firstIndex(of: month)
                let olderMonth: (() -> Void)? = idx.flatMap { i in i > 0 ? { store.meansMonth = store.months[i - 1] } : nil }
                let newerMonth: (() -> Void)? = idx.flatMap { i in i + 1 < store.months.count ? { store.meansMonth = store.months[i + 1] } : nil }
                StretchStepper(title: month.title, older: olderMonth, newer: newerMonth)
                    .fixedSize()
            }
        }

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                periodPicker
                if !owners.isEmpty {
                    OwnerSwitcher(selection: Bindable(store).meansOwner, owners: owners)
                        .controlSize(.large)
                }
                stepper
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    periodPicker
                    stepper
                    Spacer(minLength: 0)
                }
                if !owners.isEmpty {
                    OwnerSwitcher(selection: Bindable(store).meansOwner, owners: owners)
                        .controlSize(.large)
                }
            }
        }
    }

    private var compSetupCallout: some View {
        Card(padding: 16) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "building.columns.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Bonus, RSUs, or large tax bills?")
                        .font(.headline)
                    Text("Right now this page measures checking deposits against spending. Add an optional Comp & Tax Profile — or let Spendthrift estimate one from your statements — to see true after-tax cash comp, stress-test bonuses, and track surplus cash available to invest.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                Button("Set Up Profile…") { store.showsCompProfile = true }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func open(_ category: Category, in data: CashFlowData) {
        let months = Set(data.months)
        let owner = store.meansOwner
        if category == .unsorted {
            let ids = Set(store.transactions.filter { $0.isUnsortedDeposit && months.contains($0.month) && store.matchesOwner($0.accountID, owner) }.map(\.id))
            store.showCharges(TransactionFilter(ids: ids, title: "Deposits not labelled yet · \(data.title)"))
        } else if data.months.count == 1, let month = data.months.first {
            store.showCharges(TransactionFilter(category: category, month: month, owner: owner))
        } else {
            let ids = Set(store.transactions.filter { $0.category == category && months.contains($0.month) && store.matchesOwner($0.accountID, owner) }.map(\.id))
            store.showCharges(TransactionFilter(ids: ids, title: "\(category.displayName) · \(data.title)"))
        }
    }

    private func openOneOffs(in data: CashFlowData) {
        let months = Set(data.months)
        let owner = store.meansOwner
        let ids = Set(store.transactions.filter { $0.countsAsSpending && $0.isOneOff && months.contains($0.month) && store.matchesOwner($0.accountID, owner) }.map(\.id))
        store.showCharges(TransactionFilter(ids: ids, title: "One-off expenses · \(data.title)"))
    }

    private func openLargeCharges(in data: CashFlowData) {
        let months = Set(data.months)
        let owner = store.meansOwner
        let ids = Set(store.transactions.filter { $0.countsAsSpending && $0.amount >= CashflowExport.largeCharge && months.contains($0.month) && store.matchesOwner($0.accountID, owner) }.map(\.id))
        store.showCharges(TransactionFilter(ids: ids, title: "Large charges (\(Money.format(CashflowExport.largeCharge, cents: false))+) · \(data.title)"))
    }

    private func compact(_ v: Double) -> String {
        let a = abs(v)
        let s = a >= 1_000_000 ? String(format: "$%.2fM", a / 1_000_000)
            : a >= 10_000 ? String(format: "$%.0fK", a / 1000)
            : a >= 1_000 ? String(format: "$%.1fK", a / 1000)
            : String(format: "$%.0f", a)
        return v < 0 ? "−" + s : s
    }
}

// MARK: - Ex-Tax Living Cost & Retirement Lens

/// Layer 0: What your life actually costs completely ex-taxes, capital equivalent of each bucket,
/// and what investments would need to produce to fund it (plus live Portfolio Coverage).
private struct LivingCostCard: View {
    @Environment(BudgetStore.self) private var store
    let data: CashFlowData
    let analysis: MeansAnalysis
    let multiYear: MultiYearMeans
    let openSpending: () -> Void
    let openOneOffs: () -> Void
    let openLargeCharges: () -> Void
    @State private var useMultiYearAvg = false

    private static let needsColor = Color(red: 0.54, green: 0.33, blue: 0.35)
    private static let taxRateChoices: [Double] = [0.15, 0.20, 0.25, 0.30, 0.35]
    private static let wrChoices: [Double] = [0.03, 0.035, 0.04, 0.045]

    var body: some View {
        @Bindable var store = store
        let retTax = store.compProfile?.retirementTaxRate ?? 0.25
        let wr = store.compProfile?.withdrawalRate ?? 0.04
        let lens = store.meansBurnLens
        let canUseAvg = multiYear.yearsAveraged >= 2 && multiYear.averageAnnualBurn > 0.5
        let usingAvg = canUseAvg && useMultiYearAvg
        let burn = usingAvg ? multiYear.averageBurn(for: lens) : analysis.annualBurn(for: lens)
        let preTax = MeansAnalysis.preTaxIncome(forAnnualSpend: burn, retirementTaxRate: retTax)
        let portfolio = MeansAnalysis.capitalEquivalent(annualSpend: burn, retirementTaxRate: retTax, withdrawalRate: wr)
        let coverage = analysis.investmentCoverageRate(forBurn: burn)
        let total = max(analysis.annualizedSpending, 1)

        Card(padding: 22) {
            HStack(alignment: .top, spacing: 26) {
                // Left: Pure Ex-Tax Living Cost breakdown with Capital Equivalents
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("EX-TAX LIVING COST")
                                .font(Theme.mono(10, .bold)).tracking(1.2).foregroundStyle(.secondary)
                            if analysis.isProrated {
                                Text("·").foregroundStyle(.tertiary)
                                Text("ANNUALIZED FROM \(analysis.monthSpan) \(analysis.monthSpan == 1 ? "MONTH" : "MONTHS")")
                                    .font(Theme.mono(10, .semibold)).foregroundStyle(Theme.caution)
                            }
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(Money.format(analysis.annualizedSpending, cents: false))
                                .font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                            Text("a year")
                                .font(.title3).foregroundStyle(.secondary)
                        }
                        Text("\(Money.format(analysis.annualizedSpending / 12, cents: false))/mo · Strictly everyday spending. Income taxes, investing, and transfers are excluded.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // Stacked composition bar: Needs / Choices / Trips & Events
                    if analysis.annualizedSpending > 0.5 {
                        GeometryReader { geo in
                            let w = max(geo.size.width - 4, 1)
                            HStack(spacing: 2) {
                                if analysis.annualizedNeeds > 0.5 {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Self.needsColor.gradient)
                                        .frame(width: max(4, w * CGFloat(analysis.annualizedNeeds / total)))
                                }
                                if analysis.annualizedChoices > 0.5 {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Theme.spent.gradient)
                                        .frame(width: max(4, w * CGFloat(analysis.annualizedChoices / total)))
                                }
                                if analysis.annualizedTrips > 0.5 {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Theme.caution.gradient)
                                        .frame(width: max(4, w * CGFloat(analysis.annualizedTrips / total)))
                                }
                            }
                        }
                        .frame(height: 14)
                    }

                    VStack(spacing: 8) {
                        burnRow(
                            name: "Needs",
                            detail: "Baseline essentials (includes home mortgage)",
                            annual: analysis.annualizedNeeds,
                            share: analysis.annualizedNeeds / total,
                            capitalNeeded: MeansAnalysis.capitalEquivalent(annualSpend: analysis.annualizedNeeds, retirementTaxRate: retTax, withdrawalRate: wr),
                            color: Self.needsColor,
                            action: openSpending
                        )
                        burnRow(
                            name: "Choices",
                            detail: "Dining, shopping & discretionary",
                            annual: analysis.annualizedChoices,
                            share: analysis.annualizedChoices / total,
                            capitalNeeded: MeansAnalysis.capitalEquivalent(annualSpend: analysis.annualizedChoices, retirementTaxRate: retTax, withdrawalRate: wr),
                            color: Theme.spent,
                            action: openSpending
                        )
                        if analysis.annualizedTrips > 0.5 {
                            burnRow(
                                name: "Trips & Events",
                                detail: "Travel & one-off events",
                                annual: analysis.annualizedTrips,
                                share: analysis.annualizedTrips / total,
                                capitalNeeded: MeansAnalysis.capitalEquivalent(annualSpend: analysis.annualizedTrips, retirementTaxRate: retTax, withdrawalRate: wr),
                                color: Theme.caution,
                                action: { store.go(to: .stories) }
                            )
                        }
                    }

                    // One-offs strip: lets you inspect tagged one-offs or review large charges to separate steady burn from lumpy expenses.
                    HStack(spacing: 10) {
                        if analysis.annualizedOneOffs > 0.5 {
                            Button(action: openOneOffs) {
                                Label("One-offs tagged: \(Money.format(analysis.periodOneOffs, cents: false)) (excluded from Steady)", systemImage: "sparkles")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Theme.accent)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text("Exclude lumpy expenses (remodels, tuition) from Steady Burn:")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 4)
                        Button("Review Large Charges ›", action: openLargeCharges)
                            .buttonStyle(.plain)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .help("Open charges of $2,500+ in this stretch to mark any as one-offs in the inspector")
                    }
                    .padding(.top, 2)

                    if data.uncoveredCards > 0.5 {
                        Text("Includes \(Money.format(data.uncoveredCards, cents: false)) paid to cards whose statements haven't been added yet.")
                            .font(.caption).foregroundStyle(Theme.caution)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Right: Retirement / Portfolio Translator on a Receipt Slip
                ReceiptPaper(padding: 18) {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(alignment: .center) {
                            Text("RETIREMENT LENS")
                                .font(Theme.mono(10, .bold)).tracking(1.2).foregroundStyle(.secondary)
                            Spacer()
                            if canUseAvg {
                                Button(usingAvg ? "\(multiYear.yearsAveraged)-yr avg" : "This stretch") {
                                    withAnimation(.snappy(duration: 0.18)) { useMultiYearAvg.toggle() }
                                }
                                .buttonStyle(.plain)
                                .font(Theme.mono(10, .semibold))
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Theme.accent.opacity(0.09), in: .capsule)
                                .help("Switch between this stretch's burn and your \(multiYear.yearsAveraged)-year average so a single unusual year doesn't skew your target")
                            }
                        }

                        Picker("Lens", selection: $store.meansBurnLens) {
                            ForEach(MeansAnalysis.BurnLens.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)

                        VStack(alignment: .leading, spacing: 7) {
                            ReceiptLine("After-tax spend needed", value: "\(Money.format(burn, cents: false))/yr")
                            ReceiptLine("Est. retirement taxes (\(FlowHero.percent(retTax)))",
                                        value: "+\(Money.format(max(0, preTax - burn), cents: false))/yr",
                                        valueColor: .secondary)
                            ReceiptRule().padding(.vertical, 2)
                            ReceiptLine("Pre-tax income needed",
                                        value: "\(Money.format(preTax, cents: false))/yr",
                                        valueColor: Theme.accent, bold: true)
                            ReceiptLine("Portfolio at \(formatPercent1(wr))",
                                        value: compactMillions(portfolio),
                                        valueColor: Theme.goldDeep, bold: true)
                        }

                        // Portfolio Coverage ("Crossover Meter") when real investment payouts are present
                        if analysis.annualizedAfterTaxInvestments > 0.5, burn > 0.5 {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text("PORTFOLIO COVERAGE")
                                        .font(Theme.mono(9, .bold)).tracking(1.0).foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(FlowHero.percent(min(coverage, 9.99))) covered")
                                        .font(.caption.weight(.bold)).monospacedDigit()
                                        .foregroundStyle(coverage >= 1.0 ? Theme.good : Category.investmentIncome.color)
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(0.07))
                                        Capsule()
                                            .fill((coverage >= 1.0 ? Theme.good : Category.investmentIncome.color).gradient)
                                            .frame(width: max(4, geo.size.width * CGFloat(min(coverage, 1.0))))
                                    }
                                }
                                .frame(height: 6)
                                Text("Measured investment payouts (~\(Money.format(analysis.annualizedAfterTaxInvestments, cents: false))/yr after est. tax) cover \(FlowHero.percent(coverage)) of this burn.")
                                    .font(.caption2).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(9)
                            .background(Color.primary.opacity(0.035), in: .rect(cornerRadius: 8, style: .continuous))
                        }

                        Divider()

                        // Quick interactive assumption pills
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text("Ret. tax:")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .frame(width: 58, alignment: .leading)
                                ForEach(Self.taxRateChoices, id: \.self) { rate in
                                    let active = abs(retTax - rate) < 0.005
                                    Button(FlowHero.percent(rate)) {
                                        store.updateMeansAssumptions(retirementTaxRate: rate)
                                    }
                                    .buttonStyle(.plain)
                                    .font(Theme.mono(10.5, active ? .bold : .medium))
                                    .foregroundStyle(active ? .white : .secondary)
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(active ? Theme.accent : Color.primary.opacity(0.06), in: .capsule)
                                }
                            }
                            HStack(spacing: 6) {
                                Text("Draw rate:")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .frame(width: 58, alignment: .leading)
                                ForEach(Self.wrChoices, id: \.self) { rate in
                                    let active = abs(wr - rate) < 0.001
                                    Button(formatPercent1(rate)) {
                                        store.updateMeansAssumptions(withdrawalRate: rate)
                                    }
                                    .buttonStyle(.plain)
                                    .font(Theme.mono(10.5, active ? .bold : .medium))
                                    .foregroundStyle(active ? .white : .secondary)
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(active ? Theme.goldDeep : Color.primary.opacity(0.06), in: .capsule)
                                }
                            }
                        }

                        Text("What your investments would need to produce each year to sustain this spending without a paycheck.")
                            .font(.caption).foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(width: 410)
            }
        }
    }

    private func burnRow(name: String, detail: String, annual: Double, share: Double, capitalNeeded: Double, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Circle().fill(color).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.body.weight(.medium))
                    Text("\(detail) · needs \(compactMillions(capitalNeeded)) capital")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(Money.format(annual, cents: false))/yr")
                        .font(.body.weight(.semibold)).monospacedDigit()
                    Text("\(Money.format(annual / 12, cents: false))/mo · \(FlowHero.percent(share))")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func formatPercent1(_ v: Double) -> String {
        let pct = v * 100
        return pct.rounded() == pct ? String(format: "%.0f%%", pct) : String(format: "%.1f%%", pct)
    }

    private func compactMillions(_ v: Double) -> String {
        if v >= 1_000_000 { return String(format: "$%.2fM", v / 1_000_000) }
        if v >= 10_000 { return String(format: "$%.0fK", v / 1_000) }
        return Money.format(v, cents: false)
    }
}

// MARK: - Multi-Year Annual Burn History

/// Shows measured ex-tax annual burn by calendar year (Steady vs. Trips & One-Offs) without assuming past comp stayed flat.
private struct MultiYearMeansCard: View {
    let history: MultiYearMeans
    let activeYear: Int?
    let selectYear: (Int) -> Void

    var body: some View {
        let rows = history.rows
        let maxSpend = max(rows.map(\.annualizedSpending).max() ?? 1, 1)
        let byYear = Dictionary(uniqueKeysWithValues: rows.map { ($0.year, $0) })

        Card(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    SectionHeader(
                        title: "Annual Burn by Year",
                        subtitle: history.yearsAveraged >= 2
                            ? "\(history.yearsAveraged)-year average ex-tax burn: \(Money.format(history.averageAnnualBurn, cents: false))/yr (\(Money.format(history.averageAnnualBurn / 12, cents: false))/mo) · Steady avg \(Money.format(history.averageAnnualSteady, cents: false))/yr. Click a year to inspect."
                            : "Measured ex-tax living cost each calendar year. Click a year to inspect."
                    )
                    Spacer(minLength: 8)
                    HStack(spacing: 12) {
                        HStack(spacing: 5) {
                            Circle().fill(Theme.spent).frame(width: 7, height: 7)
                            Text("Steady").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 5) {
                            Circle().fill(Theme.caution).frame(width: 7, height: 7)
                            Text("Trips & one-offs").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize()
                }

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
                    GridRow {
                        Text("Year")
                        Text("Ex-Tax Burn")
                        Text("Annual Burn").gridColumnAlignment(.trailing)
                        Text("Per Month").gridColumnAlignment(.trailing)
                        Text("Steady Burn").gridColumnAlignment(.trailing)
                        Text("vs. Prior").gridColumnAlignment(.trailing)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .padding(.bottom, 8)

                    ForEach(rows) { row in
                        let isSelected = activeYear == row.year
                        let extra = max(0, row.annualizedSpending - row.steadySpending)
                        let prior = byYear[row.year - 1]
                        let yoy: Double? = prior.flatMap { p in p.annualizedSpending > 0.5 ? (row.annualizedSpending - p.annualizedSpending) / p.annualizedSpending : nil }

                        Divider().gridCellUnsizedAxes(.horizontal)
                        GridRow {
                            HStack(spacing: 6) {
                                Text(String(row.year)).font(.body.weight(isSelected ? .bold : .semibold)).monospacedDigit()
                                    .foregroundStyle(isSelected ? Theme.accent : .primary)
                                if row.isPartial {
                                    Text("\(row.months)m")
                                        .font(Theme.mono(9, .semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.06), in: .capsule)
                                }
                            }

                            GeometryReader { geo in
                                let w = max(geo.size.width, 1)
                                let totalW = max(4, w * CGFloat(row.annualizedSpending / maxSpend))
                                let steadyW = row.annualizedSpending > 0.5 ? totalW * CGFloat(row.steadySpending / row.annualizedSpending) : 0
                                let extraW = max(0, totalW - steadyW)
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color.primary.opacity(0.05))
                                        .frame(width: w, height: 10)
                                    HStack(spacing: 1.5) {
                                        if steadyW > 0.5 {
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill((isSelected ? Theme.accent : Theme.spent).gradient)
                                                .frame(width: max(3, steadyW), height: 10)
                                        }
                                        if extra > 0.5, extraW > 1 {
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(Theme.caution.gradient)
                                                .frame(width: max(3, extraW), height: 10)
                                        }
                                    }
                                }
                                .frame(maxHeight: .infinity)
                            }
                            .frame(minWidth: 140)
                            .frame(height: 22)

                            VStack(alignment: .trailing, spacing: 0) {
                                Text(Money.format(row.annualizedSpending, cents: false))
                                    .font(.body.weight(.semibold)).monospacedDigit()
                                if row.isPartial {
                                    Text("\(Money.format(row.spending, cents: false)) YTD")
                                        .font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                                }
                            }

                            Text("\(Money.format(row.annualizedSpending / 12, cents: false))/mo")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)

                            Text(Money.format(row.steadySpending, cents: false))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)

                            if let yoy {
                                Text("\(yoy >= 0 ? "+" : "−")\(FlowHero.percent(abs(yoy)))")
                                    .font(.callout.weight(.semibold)).monospacedDigit()
                                    .foregroundStyle(yoy <= 0.01 ? Theme.good : Theme.caution)
                            } else {
                                Text("–").foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .onTapGesture { selectYear(row.year) }
                        .accessibilityAddTraits(.isButton)
                    }
                }
            }
        }
    }
}

// MARK: - Layered Means Waterfall, Bonus Stress Test & Investing Surplus

/// Layers 1–4: Base Salary → Cash Comp (+ Bonus) → Total Earned Comp (+ RSUs) → Full Cash Available to Invest.
private struct MeansWaterfallCard: View {
    @Environment(BudgetStore.self) private var store
    let data: CashFlowData
    let analysis: MeansAnalysis
    let openCategory: (Category) -> Void
    let openInvesting: () -> Void
    let openIncomeSources: () -> Void
    @State private var showTaxDetail = false
    @State private var bonusStress: Double = 1.0

    private static let invTaxChoices: [Double] = [0.20, 0.25, 0.30, 0.35, 0.40]
    private static let stressChoices: [(label: String, fraction: Double)] = [
        ("100% Bonus", 1.0),
        ("75%", 0.75),
        ("50%", 0.50),
        ("0% (Base Only)", 0.0),
    ]

    var body: some View {
        let profile = analysis.profile ?? CompProfile()
        let scaleNote = analysis.isProrated
            ? "Prorated to \(analysis.monthSpan) of 12 months (\(data.title))."
            : "Full 12-month view (\(data.title))."
        let isStressed = analysis.hasBonus && abs(bonusStress - 1.0) > 0.001
        let stressed = isStressed ? analysis.stressTest(bonusFraction: bonusStress) : nil
        let activeCashComp = stressed?.afterTaxCashComp ?? analysis.afterTaxCashComp
        let activeAfterTaxBonus = max(0, activeCashComp - analysis.afterTaxBase)
        let activeEffectiveRate = stressed?.effectiveTaxRate ?? analysis.cashCompBreakdown.effectiveRate
        let activeGrossCash = stressed?.grossCashComp ?? (analysis.comp.grossCashComp * analysis.scale)
        let activeTotalComp = activeCashComp + analysis.afterTaxRSUVests + analysis.afterTaxRSUDividends
        let activeCashCompSurplus = activeCashComp - analysis.periodSpending
        let activeCashAvailable = activeCashCompSurplus + analysis.afterTaxRSUDividends + analysis.afterTaxInvestmentPayouts

        let maxBar = max(
            activeTotalComp + analysis.afterTaxInvestmentPayouts,
            analysis.periodSpending,
            1
        )

        Card(padding: 22) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 12) {
                    SectionHeader(
                        title: "Your Means, Layer by Layer",
                        subtitle: "\(scaleNote) \(profile.jurisdiction.shortLabel), \(profile.filingStatus.shortLabel) · \(FlowHero.percent(activeEffectiveRate)) eff. tax on cash comp."
                    )
                    Spacer()
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { showTaxDetail.toggle() }
                    } label: {
                        Label(showTaxDetail ? "Hide Tax Breakdown" : "Tax Breakdown", systemImage: showTaxDetail ? "chevron.up" : "doc.text")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("Edit Profile") { store.showsCompProfile = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                // Bonus Stress Test strip (when a cash bonus is part of comp)
                if analysis.hasBonus {
                    HStack(spacing: 10) {
                        Label("Bonus stress test", systemImage: "dial.low")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 5) {
                            ForEach(Self.stressChoices, id: \.fraction) { choice in
                                let active = abs(bonusStress - choice.fraction) < 0.005
                                Button(choice.label) {
                                    withAnimation(.snappy(duration: 0.2)) { bonusStress = choice.fraction }
                                }
                                .buttonStyle(.plain)
                                .font(Theme.mono(10.5, active ? .bold : .medium))
                                .foregroundStyle(active ? .white : .secondary)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(active ? (choice.fraction < 1 ? Theme.caution : Theme.accent) : Color.primary.opacity(0.06), in: .capsule)
                            }
                        }
                        Spacer(minLength: 6)
                        if let s = stressed {
                            Text(s.isWithin
                                 ? "Still within cash comp (+\(Money.format(max(0, s.gap), cents: false)) · \(FlowHero.percent(s.savingsRate)) kept)"
                                 : "Short by \(Money.format(abs(s.gap), cents: false)) at \(Int((s.bonusFraction * 100).rounded()))% bonus")
                                .font(.caption.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(s.isWithin ? Theme.good : Theme.spent)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background((isStressed ? Theme.caution : Color.primary).opacity(isStressed ? 0.08 : 0.03), in: .rect(cornerRadius: 9, style: .continuous))
                }

                if showTaxDetail {
                    taxDetailStrip(profile: profile)
                }

                // YTD Runway & Pace strip for an in-progress calendar year
                if let pace = analysis.ytdPace, !isStressed {
                    ytdPaceStrip(pace)
                }

                // Layered Ladder
                VStack(spacing: 12) {
                    if analysis.comp.baseSalary > 0.5 {
                        layerRow(
                            step: "LAYER 1",
                            title: "Base Salary (After-Tax)",
                            subtitle: "\(Money.format(analysis.comp.baseSalary * analysis.scale, cents: false)) gross · \(FlowHero.percent(analysis.baseBreakdown.effectiveRate)) tax",
                            afterTaxAmount: analysis.afterTaxBase,
                            spending: analysis.periodSpending,
                            maxBar: maxBar,
                            accent: Category.income.color.opacity(0.78),
                            emphasized: !analysis.hasBonus
                        )
                    }

                    if analysis.hasBonus {
                        let bonusTag = isStressed ? " (\(Int((bonusStress * 100).rounded()))% Bonus Stress Test)" : ""
                        layerRow(
                            step: "LAYER 2",
                            title: "All Cash Comp (Base + Bonus, After-Tax)\(bonusTag)",
                            subtitle: "\(Money.format(activeGrossCash, cents: false)) gross (\(Money.format(activeAfterTaxBonus, cents: false)) after-tax bonus added · \(FlowHero.percent(activeEffectiveRate)) eff. tax)",
                            afterTaxAmount: activeCashComp,
                            spending: analysis.periodSpending,
                            maxBar: maxBar,
                            accent: isStressed ? Theme.caution : Category.income.color,
                            emphasized: true
                        )
                    }

                    if analysis.hasEquity {
                        let rsuParts = [
                            analysis.afterTaxRSUVests > 0.5 ? "\(Money.format(analysis.afterTaxRSUVests, cents: false)) \(analysis.comp.rsuIsNetSettled ? "net-settled" : "after-tax") RSUs" : nil,
                            analysis.afterTaxRSUDividends > 0.5 ? "\(Money.format(analysis.afterTaxRSUDividends, cents: false)) after-tax RSU dividends" : nil,
                        ].compactMap { $0 }.joined(separator: " + ")
                        layerRow(
                            step: analysis.hasBonus ? "LAYER 3" : "LAYER 2",
                            title: "Total Earned Comp (+ Equity)",
                            subtitle: "Adds \(rsuParts)",
                            afterTaxAmount: activeTotalComp,
                            spending: analysis.periodSpending,
                            maxBar: maxBar,
                            accent: Theme.accent,
                            emphasized: false
                        )
                    }

                    if analysis.measuredInvestmentPayouts > 0.5 {
                        let layerNum = 1 + (analysis.hasBonus ? 1 : 0) + (analysis.hasEquity ? 1 : 0) + 1
                        layerRow(
                            step: "LAYER \(layerNum)",
                            title: "Full Economic Means (+ Investments, Net of Est. Tax)",
                            subtitle: "Adds \(Money.format(analysis.measuredInvestmentPayouts, cents: false)) dividends & distributions minus \(Money.format(analysis.estimatedInvestmentTax, cents: false)) est. tax (\(FlowHero.percent(profile.investmentTaxRate)))\(analysis.measuredLoanInterest > 0.5 ? " & \(Money.format(analysis.measuredLoanInterest, cents: false)) loan interest" : "")",
                            afterTaxAmount: activeTotalComp + analysis.afterTaxInvestmentPayouts,
                            spending: analysis.periodSpending,
                            maxBar: maxBar,
                            accent: Category.investmentIncome.color,
                            emphasized: false
                        )
                    }
                }

                Divider()

                // Layer 4: Cash Available to Plow Into Investments & Clickable Bank Tax Tie-Out
                HStack(alignment: .top, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("LEFT OVER TO INVEST")
                            .font(Theme.mono(10, .bold)).tracking(1.2).foregroundStyle(.secondary)
                        ReceiptLine("From cash comp (after-tax − spending)",
                                    value: signed(activeCashCompSurplus),
                                    valueColor: activeCashCompSurplus >= 0 ? Theme.good : Theme.spent,
                                    bold: true)
                        if analysis.afterTaxRSUDividends > 0.5 {
                            ReceiptLine("+ RSU dividends (after-tax)",
                                        value: "+\(Money.format(analysis.afterTaxRSUDividends, cents: false))",
                                        valueColor: Theme.good)
                        }
                        if analysis.measuredInvestmentPayouts > 0.5 {
                            ReceiptLine("+ Investment payouts (net of \(FlowHero.percent(profile.investmentTaxRate)) tax)",
                                        value: "+\(Money.format(analysis.afterTaxInvestmentPayouts, cents: false))",
                                        valueColor: Category.investmentIncome.color)
                        }
                        if analysis.measuredLoanInterest > 0.5 {
                            ReceiptLine(
                                value: "−\(Money.format(analysis.measuredLoanInterest, cents: false))",
                                valueColor: Category.investmentLoan.color,
                                help: "Open investment loan charges (netted against investment payouts, kept out of Ex-Tax Living Cost)",
                                action: { openCategory(.investmentLoan) }
                            ) {
                                Text("Investment loan interest (netted above)")
                            }
                        }
                        ReceiptRule().padding(.vertical, 2)
                        ReceiptLine("Est. cash available to invest",
                                    value: signed(activeCashAvailable),
                                    valueColor: activeCashAvailable >= 0 ? Theme.goldDeep : Theme.spent,
                                    bold: true)
                        if analysis.afterTaxRSUVests > 0.5 {
                            ReceiptLine("+ Net-settled RSUs retained in brokerage",
                                        value: "+\(Money.format(analysis.afterTaxRSUVests, cents: false))",
                                        valueColor: Theme.accent)
                        }
                        ReceiptLine(
                            value: Money.format(analysis.measuredInvested, cents: false),
                            valueColor: Theme.goldDeep,
                            bold: true,
                            help: "Open the Investing breakdown",
                            action: openInvesting
                        ) {
                            Text("Actually put into investments (statements)")
                        }
                        if analysis.measuredLoanInterest > 0.5 {
                            Text("Home mortgage belongs in Ex-Tax Living Cost (Home); interest on investment credit lines is netted here against investment payouts.")
                                .font(.caption2).foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if analysis.measuredInvestmentPayouts > 0.5 {
                            HStack(spacing: 6) {
                                Text("Inv. tax rate:")
                                    .font(.caption).foregroundStyle(.secondary)
                                ForEach(Self.invTaxChoices, id: \.self) { rate in
                                    let active = abs(profile.investmentTaxRate - rate) < 0.005
                                    Button(FlowHero.percent(rate)) {
                                        store.updateMeansAssumptions(investmentTaxRate: rate)
                                    }
                                    .buttonStyle(.plain)
                                    .font(Theme.mono(10, active ? .bold : .medium))
                                    .foregroundStyle(active ? .white : .secondary)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(active ? Category.investmentIncome.color : Color.primary.opacity(0.06), in: .capsule)
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Tax & Checking Tie-Out Box (every measured line clicks through to its charges)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("BANK & TAX TIE-OUT")
                                .font(Theme.mono(10, .bold)).tracking(1.2).foregroundStyle(.secondary)
                            Spacer()
                            Button("Income Sources ›", action: openIncomeSources)
                                .buttonStyle(.plain)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                                .help("See every payer behind your earned and investment income")
                        }
                        ReceiptLine(
                            value: Money.format(analysis.measuredBankPay, cents: false),
                            help: "Open payroll & earned income deposits in this stretch",
                            action: analysis.measuredBankPay > 0.5 ? { openCategory(.income) } : nil
                        ) {
                            Text("Payroll deposits seen in bank")
                        }
                        ReceiptLine("Modeled after-tax cash comp",
                                    value: Money.format(analysis.afterTaxCashComp, cents: false),
                                    valueColor: Theme.accent)
                        ReceiptLine(
                            value: analysis.measuredBankTaxes >= 0
                                ? "−\(Money.format(analysis.measuredBankTaxes, cents: false))"
                                : "+\(Money.format(-analysis.measuredBankTaxes, cents: false))",
                            valueColor: Category.taxes.color,
                            help: "Open out-of-pocket tax payments in this stretch",
                            action: abs(analysis.measuredBankTaxes) > 0.5 ? { openCategory(.taxes) } : nil
                        ) {
                            Text("Out-of-pocket bank tax bills")
                        }
                        ReceiptRule().padding(.vertical, 2)
                        Text(tieOutExplanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .background(Color.primary.opacity(0.03), in: .rect(cornerRadius: 10, style: .continuous))
                    .frame(width: 380, alignment: .leading)
                }
            }
        }
    }

    private func ytdPaceStrip(_ pace: MeansAnalysis.YTDPace) -> some View {
        HStack(spacing: 14) {
            Image(systemName: pace.aheadOfPace >= 0 ? "gauge.with.dots.needle.33percent" : "gauge.with.dots.needle.67percent")
                .font(.title3)
                .foregroundStyle(pace.aheadOfPace >= 0 ? Theme.good : Theme.caution)
            VStack(alignment: .leading, spacing: 2) {
                Text("Year-to-date pace (\(pace.monthsElapsed) of 12 months · \(FlowHero.percent(pace.pctOfYearElapsed)) of year elapsed)")
                    .font(.callout.weight(.semibold))
                Text("Spent \(Money.format(pace.ytdSpending, cents: false)) (\(FlowHero.percent(pace.pctOfCompSpent)) of annual after-tax cash comp) — \(Money.format(abs(pace.aheadOfPace), cents: false)) \(pace.aheadOfPace >= 0 ? "ahead of" : "behind") pace. For the remaining \(pace.monthsRemaining) \(pace.monthsRemaining == 1 ? "month" : "months"): \(Money.format(pace.remainingMonthlyAt25PctSave, cents: false))/mo saves 25%, or \(Money.format(pace.remainingMonthlyBreakEven, cents: false))/mo breaks even.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((pace.aheadOfPace >= 0 ? Theme.good : Theme.caution).opacity(0.07), in: .rect(cornerRadius: 10, style: .continuous))
    }

    private var tieOutExplanation: String {
        let diff = analysis.bankVsModeledCashCompDiff
        let taxBills = analysis.measuredBankTaxes
        if analysis.measuredBankPay <= 0.5 {
            return "No payroll deposits appeared in your statements for this stretch, so modeled after-tax cash comp stands in cleanly."
        }
        if diff > 2_500 {
            let underwithheldNote = taxBills > 0.5
                ? " Of your \(Money.format(taxBills, cents: false)) in bank tax bills, roughly \(Money.format(min(taxBills, diff), cents: false)) looks like payroll/bonus underwithholding (or RSU dividend tax) and the rest (\(Money.format(max(0, taxBills - diff), cents: false))) aligns with investment or partnership taxes."
                : " That typically happens when bonus withholding is below your marginal bracket or RSU dividend equivalents flow through payroll—expect a tax true-up later."
            return "Checking payroll deposits ran \(Money.format(diff, cents: false)) higher than modeled after-tax cash comp." + underwithheldNote
        } else if diff < -2_500 {
            return "Checking payroll deposits ran \(Money.format(-diff, cents: false)) below modeled after-tax cash comp (common before an annual bonus lands, or when extra payroll deductions/withholding apply)."
        } else {
            return "Checking payroll deposits closely match modeled after-tax cash comp (within \(Money.format(abs(diff), cents: false))). Out-of-pocket bank tax bills (\(Money.format(max(0, taxBills), cents: false))) are likely driven by investments or partnership distributions."
        }
    }

    @ViewBuilder
    private func taxDetailStrip(profile: CompProfile) -> some View {
        let b = analysis.cashCompBreakdown
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                taxPill("Gross Cash Comp", Money.format(b.gross, cents: false), .primary)
                if b.preTaxDeductions > 0.5 {
                    taxPill("Pre-Tax Ded.", "−\(Money.format(b.preTaxDeductions, cents: false))", .secondary)
                }
                if b.usedOverride {
                    taxPill("Taxes (Custom \(FlowHero.percent(b.effectiveRate)))", "−\(Money.format(b.totalTax, cents: false))", Category.taxes.color)
                } else {
                    taxPill("Federal", "−\(Money.format(b.federal, cents: false))", Category.taxes.color)
                    taxPill("FICA", "−\(Money.format(b.fica, cents: false))", Category.taxes.color)
                    if b.state > 0.5 { taxPill("State", "−\(Money.format(b.state, cents: false))", Category.taxes.color) }
                    if b.local > 0.5 { taxPill("Local (NYC)", "−\(Money.format(b.local, cents: false))", Category.taxes.color) }
                }
                Spacer(minLength: 0)
                taxPill("Annual After-Tax", Money.format(b.afterTax, cents: false), Theme.good)
            }
            let dedNote = profile.itemizedDeductions > 0.5 ? "itemized deductions \(Money.format(profile.itemizedDeductions, cents: false))" : "standard deduction"
            let earnerNote = (profile.filingStatus == .marriedJoint && profile.dualEarner) ? " · dual-earner FICA" : ""
            Text("Deterministic \(analysis.taxYear) \(profile.jurisdiction.rawValue) estimate (\(profile.filingStatus.rawValue), \(dedNote)\(earnerNote)). Every figure is calculated locally in code.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: .rect(cornerRadius: 10, style: .continuous))
    }

    private func taxPill(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(Theme.mono(8.5, .bold)).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(color)
        }
    }

    private func layerRow(
        step: String,
        title: String,
        subtitle: String,
        afterTaxAmount: Double,
        spending: Double,
        maxBar: Double,
        accent: Color,
        emphasized: Bool
    ) -> some View {
        let gap = afterTaxAmount - spending
        let pctKept = afterTaxAmount > 0.5 ? gap / afterTaxAmount : 0
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(step)
                    .font(Theme.mono(9, .bold)).tracking(1.0)
                    .foregroundStyle(emphasized ? Theme.accent : .secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background((emphasized ? Theme.accent : Color.primary).opacity(0.08), in: .capsule)
                Text(title).font(emphasized ? .headline : .body.weight(.semibold))
                Spacer(minLength: 8)
                Text(Money.format(afterTaxAmount, cents: false))
                    .font(.body.weight(.semibold)).monospacedDigit()
                Text("→").foregroundStyle(.tertiary)
                Text(gap >= 0
                     ? "+\(Money.format(gap, cents: false)) (\(FlowHero.percent(pctKept)) kept)"
                     : "−\(Money.format(-gap, cents: false)) short")
                    .font(.callout.weight(.bold)).monospacedDigit()
                    .foregroundStyle(gap >= 0 ? Theme.good : Theme.spent)
            }

            // Shared-scale bar with vertical Spending marker line
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let incomeW = max(4, w * CGFloat(max(0, afterTaxAmount) / maxBar))
                let spendX = min(w, max(2, w * CGFloat(max(0, spending) / maxBar)))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                        .frame(width: w, height: 14)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(accent.gradient)
                        .frame(width: incomeW, height: 14)
                    Rectangle()
                        .fill(Theme.spent)
                        .frame(width: 2.5, height: 20)
                        .offset(x: spendX - 1.25)
                }
            }
            .frame(height: 20)

            HStack {
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("Ex-tax spending line: \(Money.format(spending, cents: false))")
                    .font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(emphasized ? Theme.accent.opacity(0.045) : Color.primary.opacity(0.02))
        )
        .overlay {
            if emphasized {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.accent.opacity(0.22), lineWidth: 1)
            }
        }
    }

    private func signed(_ v: Double) -> String {
        (v >= 0 ? "+" : "−") + Money.format(abs(v), cents: false)
    }
}

// MARK: - Comp & Tax Profile Editor Sheet

struct CompProfileSheet: View {
    @Environment(BudgetStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var draft: CompProfile
    /// "default" for Current / Run-Rate, or a 4-digit year string (e.g. "2025") for year-specific overrides.
    @State private var selectedYearKey: String = "default"
    @State private var useCustomEffectiveRate: Bool = false
    @State private var effectiveRatePct: Double = 35.0
    @State private var customStatePct: Double = 5.0
    @State private var detectNote: String? = nil
    @State private var isDropTargeted = false

    // Working text fields for the selected year
    @State private var baseText = ""
    @State private var bonusText = ""
    @State private var rsuText = ""
    @State private var rsuDivsText = ""
    @State private var preTaxText = ""
    @State private var itemizedText = ""
    @State private var rsuIsNetSettled = true

    init(existing: CompProfile?) {
        let initial = existing ?? CompProfile()
        _draft = State(initialValue: initial)
        _useCustomEffectiveRate = State(initialValue: initial.effectiveRateOverride != nil)
        _effectiveRatePct = State(initialValue: (initial.effectiveRateOverride ?? 0.35) * 100)
        _customStatePct = State(initialValue: initial.customStateRate * 100)
    }

    private var availableYears: [Int] {
        Array(Set(store.months.map(\.year))).sorted(by: >)
    }

    private var currentCompYear: CompYear {
        CompYear(
            baseSalary: parseMoney(baseText),
            cashBonus: parseMoney(bonusText),
            rsuVests: parseMoney(rsuText),
            rsuIsNetSettled: rsuIsNetSettled,
            rsuDividends: parseMoney(rsuDivsText),
            preTaxDeductions: parseMoney(preTaxText)
        )
    }

    private var previewBreakdown: (base: TaxEngine.Breakdown, cash: TaxEngine.Breakdown, rsuAfterTax: Double, rsuDivAfterTax: Double) {
        let comp = currentCompYear
        let overrideRate = useCustomEffectiveRate ? (effectiveRatePct / 100.0) : nil
        let customState = customStatePct / 100.0
        let itemized = parseMoney(itemizedText)
        let taxYear = Int(selectedYearKey) ?? Calendar.current.component(.year, from: .now)
        let base = TaxEngine.estimate(gross: comp.baseSalary, preTaxDeductions: comp.preTaxDeductions,
                                      status: draft.filingStatus, jurisdiction: draft.jurisdiction,
                                      customStateRate: customState, effectiveRateOverride: overrideRate,
                                      itemizedDeductions: itemized, dualEarner: draft.dualEarner, taxYear: taxYear)
        let cash = TaxEngine.estimate(gross: comp.grossCashComp, preTaxDeductions: comp.preTaxDeductions,
                                      status: draft.filingStatus, jurisdiction: draft.jurisdiction,
                                      customStateRate: customState, effectiveRateOverride: overrideRate,
                                      itemizedDeductions: itemized, dualEarner: draft.dualEarner, taxYear: taxYear)
        let withDivs = TaxEngine.estimate(gross: comp.grossCashComp + max(0, comp.rsuDividends), preTaxDeductions: comp.preTaxDeductions,
                                          status: draft.filingStatus, jurisdiction: draft.jurisdiction,
                                          customStateRate: customState, effectiveRateOverride: overrideRate,
                                          itemizedDeductions: itemized, dualEarner: draft.dualEarner, taxYear: taxYear)
        let rsuDivAfterTax = max(0, withDivs.afterTax - cash.afterTax)
        let rsuAfterTax: Double
        if comp.rsuIsNetSettled {
            rsuAfterTax = max(0, comp.rsuVests)
        } else {
            let full = TaxEngine.estimate(gross: comp.grossCashComp + max(0, comp.rsuDividends) + max(0, comp.rsuVests),
                                          preTaxDeductions: comp.preTaxDeductions,
                                          status: draft.filingStatus, jurisdiction: draft.jurisdiction,
                                          customStateRate: customState, effectiveRateOverride: overrideRate,
                                          itemizedDeductions: itemized, dualEarner: draft.dualEarner, taxYear: taxYear)
            rsuAfterTax = max(0, full.afterTax - withDivs.afterTax)
        }
        return (base, cash, rsuAfterTax, rsuDivAfterTax)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Comp & Tax Profile")
                        .font(.system(size: 24, weight: .bold, design: .serif))
                    Text("Optional. Drop a W-2 or year-end paystub PDF here (read locally on your Mac), or enter your annual numbers.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                HStack(spacing: 8) {
                    Button {
                        pickPayDoc()
                    } label: {
                        Label("Import W-2 / Paystub…", systemImage: "doc.badge.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .help("Read a W-2 or year-end paystub PDF locally on your Mac (nothing leaves your Mac)")
                    Button {
                        autoEstimateFromStatements()
                    } label: {
                        Label("Estimate from Statements", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.bordered)
                    .help("Inspect your last 12 months of payroll deposits to pre-fill estimated gross base and bonus")
                }
            }
            .padding(22)

            if let detectNote {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").foregroundStyle(Theme.accent)
                    Text(detectNote).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { self.detectNote = nil } label: {
                        Image(systemName: "xmark").font(.caption2).foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 22).padding(.vertical, 8)
                .background(Theme.accent.opacity(0.07))
            }

            Divider()

            HStack(alignment: .top, spacing: 22) {
                // Left: Inputs
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        // Year Scope Selector
                        if !availableYears.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("COMPENSATION YEAR")
                                    .font(Theme.mono(9.5, .bold)).tracking(1.1).foregroundStyle(.secondary)
                                HStack(spacing: 8) {
                                    Picker("Year", selection: $selectedYearKey) {
                                        Text("Current / Run-Rate").tag("default")
                                        ForEach(availableYears, id: \.self) { y in
                                            let hasOverride = draft.byYear?[String(y)]?.hasAnyComp == true
                                            Text(hasOverride ? "\(String(y)) (custom)" : String(y)).tag(String(y))
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(maxWidth: 200)
                                    if selectedYearKey != "default", draft.byYear?[selectedYearKey] != nil {
                                        Button("Use Default") {
                                            draft.byYear?[selectedYearKey] = nil
                                            loadFields(for: selectedYearKey)
                                        }
                                        .buttonStyle(.plain)
                                        .font(.caption).foregroundStyle(Theme.accent)
                                    }
                                }
                                Text(selectedYearKey == "default"
                                     ? "Used for Last 12 Months and any calendar year without its own numbers."
                                     : "Optional override just for \(selectedYearKey). Leave blank to inherit Current / Run-Rate.")
                                    .font(.caption).foregroundStyle(.tertiary)
                            }
                        }

                        // Cash Comp
                        VStack(alignment: .leading, spacing: 10) {
                            Text("CASH COMPENSATION (ANNUAL GROSS)")
                                .font(Theme.mono(9.5, .bold)).tracking(1.1).foregroundStyle(.secondary)
                            moneyField("Base salary", placeholder: "e.g. 100,000", text: $baseText)
                            moneyField("Cash bonus", placeholder: "e.g. 15,000", text: $bonusText)
                            moneyField("Pre-tax deductions (401k, HSA)", placeholder: "Optional, e.g. 23,500", text: $preTaxText)
                        }

                        // Equity / RSUs (Optional)
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("EQUITY / RSUS (OPTIONAL)")
                                    .font(Theme.mono(9.5, .bold)).tracking(1.1).foregroundStyle(.secondary)
                                Spacer()
                                Picker("RSU basis", selection: $rsuIsNetSettled) {
                                    Text("Net-settled").tag(true)
                                    Text("Gross vest").tag(false)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .controlSize(.small)
                                .fixedSize()
                            }
                            moneyField(rsuIsNetSettled ? "RSU vests (net-settled value)" : "RSU vests (gross value)",
                                       placeholder: "Optional", text: $rsuText)
                            moneyField("RSU dividend equivalents (gross)", placeholder: "Optional", text: $rsuDivsText)
                        }

                        // Tax Settings
                        VStack(alignment: .leading, spacing: 10) {
                            Text("TAX SETTINGS")
                                .font(Theme.mono(9.5, .bold)).tracking(1.1).foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Filing status").font(.caption).foregroundStyle(.secondary)
                                    Picker("Filing status", selection: $draft.filingStatus) {
                                        ForEach(FilingStatus.allCases) { Text($0.shortLabel).tag($0) }
                                    }
                                    .labelsHidden()
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Jurisdiction").font(.caption).foregroundStyle(.secondary)
                                    Picker("Jurisdiction", selection: $draft.jurisdiction) {
                                        ForEach(TaxJurisdiction.allCases) { Text($0.rawValue).tag($0) }
                                    }
                                    .labelsHidden()
                                }
                            }
                            if draft.jurisdiction == .custom {
                                HStack {
                                    Text("State + local effective rate").font(.callout)
                                    Spacer()
                                    TextField("5.0", value: $customStatePct, format: .number.precision(.fractionLength(0...2)))
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 68)
                                        .multilineTextAlignment(.trailing)
                                    Text("%").foregroundStyle(.secondary)
                                }
                            }
                            if !useCustomEffectiveRate {
                                moneyField("Itemized deductions (if > standard)", placeholder: "Optional", text: $itemizedText)
                                if draft.filingStatus == .marriedJoint {
                                    Toggle("Two earners (models dual Social Security wage cap)", isOn: $draft.dualEarner)
                                        .font(.callout)
                                }
                            }
                            Toggle("Override with my CPA's effective tax rate", isOn: $useCustomEffectiveRate)
                                .font(.callout)
                            if useCustomEffectiveRate {
                                HStack {
                                    Text("Effective tax rate on cash comp").font(.callout).foregroundStyle(.secondary)
                                    Spacer()
                                    TextField("35", value: $effectiveRatePct, format: .number.precision(.fractionLength(0...1)))
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 68)
                                        .multilineTextAlignment(.trailing)
                                    Text("%").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(22)
                }
                .frame(maxWidth: .infinity)

                // Right: Live After-Tax Receipt Preview
                VStack(alignment: .leading, spacing: 14) {
                    let prev = previewBreakdown
                    let afterTaxBonus = max(0, prev.cash.afterTax - prev.base.afterTax)
                    let totalAfterTax = prev.cash.afterTax + prev.rsuAfterTax + prev.rsuDivAfterTax

                    ReceiptPaper(padding: 18) {
                        VStack(alignment: .leading, spacing: 9) {
                            Text("LIVE AFTER-TAX PREVIEW")
                                .font(Theme.mono(10, .bold)).tracking(1.2).foregroundStyle(.secondary)
                            Text(selectedYearKey == "default" ? "Annual Run-Rate" : "Tax Year \(selectedYearKey)")
                                .font(.headline)

                            ReceiptRule().padding(.vertical, 2)

                            ReceiptLine("Gross cash comp", value: Money.format(prev.cash.gross, cents: false))
                            if prev.cash.preTaxDeductions > 0.5 {
                                ReceiptLine("Pre-tax deductions", value: "−\(Money.format(prev.cash.preTaxDeductions, cents: false))", valueColor: .secondary)
                            }
                            if prev.cash.usedOverride {
                                ReceiptLine("Taxes (\(FlowHero.percent(prev.cash.effectiveRate)))",
                                            value: "−\(Money.format(prev.cash.totalTax, cents: false))",
                                            valueColor: Category.taxes.color)
                            } else {
                                ReceiptLine("Federal income tax", value: "−\(Money.format(prev.cash.federal, cents: false))", valueColor: Category.taxes.color)
                                ReceiptLine("FICA (SS + Medicare)", value: "−\(Money.format(prev.cash.fica, cents: false))", valueColor: Category.taxes.color)
                                if prev.cash.state > 0.5 {
                                    ReceiptLine("State income tax", value: "−\(Money.format(prev.cash.state, cents: false))", valueColor: Category.taxes.color)
                                }
                                if prev.cash.local > 0.5 {
                                    ReceiptLine("Local (NYC) tax", value: "−\(Money.format(prev.cash.local, cents: false))", valueColor: Category.taxes.color)
                                }
                            }
                            ReceiptLine("Effective tax rate", value: FlowHero.percent(prev.cash.effectiveRate), valueColor: .secondary)

                            ReceiptRule().padding(.vertical, 2)

                            if currentCompYear.baseSalary > 0.5, currentCompYear.cashBonus > 0.5 {
                                ReceiptLine("After-tax base", value: Money.format(prev.base.afterTax, cents: false), valueColor: .secondary)
                                ReceiptLine("After-tax bonus", value: Money.format(afterTaxBonus, cents: false), valueColor: .secondary)
                            }
                            ReceiptLine("After-tax cash comp",
                                        value: "\(Money.format(prev.cash.afterTax, cents: false))/yr",
                                        valueColor: Theme.good, bold: true)
                            ReceiptLine("Monthly cash comp",
                                        value: "\(Money.format(prev.cash.afterTax / 12, cents: false))/mo",
                                        valueColor: Theme.good)

                            if prev.rsuAfterTax > 0.5 || prev.rsuDivAfterTax > 0.5 {
                                ReceiptRule().padding(.vertical, 2)
                                if prev.rsuAfterTax > 0.5 {
                                    ReceiptLine("+ RSUs (after-tax)", value: "+\(Money.format(prev.rsuAfterTax, cents: false))", valueColor: Theme.accent)
                                }
                                if prev.rsuDivAfterTax > 0.5 {
                                    ReceiptLine("+ RSU dividends", value: "+\(Money.format(prev.rsuDivAfterTax, cents: false))", valueColor: Theme.accent)
                                }
                                ReceiptLine("Total after-tax comp", value: "\(Money.format(totalAfterTax, cents: false))/yr", valueColor: Theme.accent, bold: true)
                            }
                        }
                    }

                    Text("Everything stays on your Mac in library.json. Nothing is sent anywhere.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                .frame(width: 330)
                .padding(.top, 22)
                .padding(.trailing, 22)
            }
            .frame(maxHeight: .infinity)

            Divider()

            // Footer actions
            HStack {
                if store.hasCompProfile {
                    Button("Clear Profile", role: .destructive) {
                        store.saveCompProfile(nil)
                        dismiss()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.spent)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save Profile") { saveAndClose() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
        }
        .frame(width: 860, height: 640)
        .background(Theme.paper)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
                    .background(Theme.accent.opacity(0.08), in: .rect(cornerRadius: 12, style: .continuous))
                    .overlay {
                        Label("Drop W-2 or year-end paystub PDF (read locally)", systemImage: "doc.badge.arrow.up")
                            .font(.headline)
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(Theme.sheet, in: .capsule)
                    }
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let pdf = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) else {
                detectNote = "Drop a PDF file of your Form W-2 or year-end paystub."
                return false
            }
            importPayDoc(url: pdf)
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .onAppear {
            loadFields(for: selectedYearKey)
            itemizedText = formatInput(draft.itemizedDeductions)
        }
        .onChange(of: selectedYearKey) { oldKey, newKey in
            commitFields(to: oldKey)
            loadFields(for: newKey)
        }
    }

    private func autoEstimateFromStatements() {
        let overrideRate = useCustomEffectiveRate ? (effectiveRatePct / 100.0) : nil
        let customState = customStatePct / 100.0
        let itemized = parseMoney(itemizedText)
        guard let est = PayrollDetector.detect(
            in: store.transactions,
            status: draft.filingStatus,
            jurisdiction: draft.jurisdiction,
            customStateRate: customState,
            effectiveRateOverride: overrideRate,
            itemizedDeductions: itemized,
            dualEarner: draft.dualEarner
        ) else {
            detectNote = "Not enough regular payroll deposits found in the last 12 months to estimate automatically."
            return
        }
        baseText = formatInput(est.estimatedGrossBase)
        bonusText = formatInput(est.estimatedGrossBonus)
        let who = est.employerHint.map { " from \($0)" } ?? ""
        let bonusPart = est.lumpSumCount > 0
            ? " + \(est.lumpSumCount) lump sum (\(Money.format(est.annualNetBonus, cents: false)) net)"
            : ""
        detectNote = "Estimated from \(est.regularCount) regular paychecks (\(Money.format(est.annualNetBase, cents: false))/yr net)\(bonusPart)\(who). Adjust to match your W-2."
    }

    private func pickPayDoc() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a Form W-2 or year-end paystub PDF (read locally on your Mac)"
        if panel.runModal() == .OK, let url = panel.url {
            importPayDoc(url: url)
        }
    }

    private func importPayDoc(url: URL) {
        guard let result = PayDocReader.read(url: url) else {
            detectNote = "Couldn't read wages from \(url.lastPathComponent). If it's a scanned image, enter the numbers manually."
            return
        }
        if let y = result.taxYear, availableYears.contains(y) {
            commitFields(to: selectedYearKey)
            selectedYearKey = String(y)
        }
        if result.baseSalary > 0.5 { baseText = formatInput(result.baseSalary) }
        if result.cashBonus > 0.5 { bonusText = formatInput(result.cashBonus) }
        if result.rsuVests > 0.5 {
            rsuText = formatInput(result.rsuVests)
            rsuIsNetSettled = false
        }
        if result.rsuDividends > 0.5 { rsuDivsText = formatInput(result.rsuDividends) }
        if result.preTaxDeductions > 0.5 { preTaxText = formatInput(result.preTaxDeductions) }
        if let j = result.jurisdiction { draft.jurisdiction = j }
        var parts = ["Read \(result.kind.rawValue)\(result.taxYear.map { " (\($0))" } ?? "") locally"]
        if result.baseSalary > 0.5 { parts.append("base \(Money.format(result.baseSalary, cents: false))") }
        if result.cashBonus > 0.5 { parts.append("bonus \(Money.format(result.cashBonus, cents: false))") }
        if result.rsuVests > 0.5 { parts.append("RSUs \(Money.format(result.rsuVests, cents: false))") }
        if let eff = result.effectiveWithheldRate { parts.append("\(FlowHero.percent(eff)) withheld") }
        detectNote = parts.joined(separator: " · ") + ". Review and click Save."
    }

    private func moneyField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        HStack {
            Text(label).font(.callout)
            Spacer(minLength: 10)
            HStack(spacing: 4) {
                Text("$").foregroundStyle(.secondary)
                TextField(placeholder, text: text)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 150)
            }
        }
    }

    private func loadFields(for key: String) {
        let comp: CompYear = key == "default"
            ? draft.current
            : (draft.byYear?[key] ?? CompYear())
        baseText = formatInput(comp.baseSalary)
        bonusText = formatInput(comp.cashBonus)
        rsuText = formatInput(comp.rsuVests)
        rsuDivsText = formatInput(comp.rsuDividends)
        preTaxText = formatInput(comp.preTaxDeductions)
        rsuIsNetSettled = comp.rsuIsNetSettled
    }

    private func commitFields(to key: String) {
        let comp = currentCompYear
        if key == "default" {
            draft.current = comp
        } else {
            var map = draft.byYear ?? [:]
            map[key] = comp.hasAnyComp ? comp : nil
            draft.byYear = map.isEmpty ? nil : map
        }
    }

    private func saveAndClose() {
        commitFields(to: selectedYearKey)
        draft.customStateRate = min(max(customStatePct / 100.0, 0), 0.25)
        draft.effectiveRateOverride = useCustomEffectiveRate ? min(max(effectiveRatePct / 100.0, 0), 0.75) : nil
        draft.itemizedDeductions = parseMoney(itemizedText)
        store.saveCompProfile(draft.isConfigured ? draft : nil)
        dismiss()
    }

    private func formatInput(_ v: Double) -> String {
        guard v > 0.5 else { return "" }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: v.rounded())) ?? ""
    }

    private func parseMoney(_ s: String) -> Double {
        let cleaned = s.replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return max(0, Double(cleaned) ?? 0)
    }
}
