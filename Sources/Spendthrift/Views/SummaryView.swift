import SwiftUI

/// The top of the Overview: did living stay within what was earned?
///
/// Defaults to "Pay Only" (earned pay vs. everyday spending, strictly excluding investment gains,
/// losses, and payouts), with a one-click switch to "+ Investments" (including dividends, interest,
/// and distributions). Investing never counts against the verdict. Within 1% either way is called even.
struct FlowHero: View {
    private var store: BudgetStore { .shared }
    let data: CashFlowData
    /// A few sentences written about these figures, shown in place of the plain sum when present.
    var written: String?
    var action: (() -> Void)?
    @State private var hovered = false

    enum Verdict { case within, even, over, unknown }

    private struct Part: Identifiable {
        var id: String { name }
        let name: String
        let shortName: String
        let amount: Double
        let color: Color
        var onTap: (() -> Void)? = nil
    }

    /// Cool slate-blue (asagi) for investment payouts so Earned Pay (pine green) and Investments
    /// read as clearly distinct inflow segments on the same bar.
    private static let investmentInColor = Color(red: 0.24, green: 0.48, blue: 0.62)
    /// Lighter sage green (wakatake-tint) for after-tax cash bonus right beside base salary on Bar 1.
    private static let bonusInColor = Color(red: 0.36, green: 0.62, blue: 0.48)
    /// Deep dusty madder for Needs so it stays legible with white labels in both light and dark mode
    /// while remaining visibly quieter than discretionary Choices.
    private static let needsColor = Color(red: 0.54, green: 0.33, blue: 0.35)
    private static let unsortedColor = Color(red: 0.48, green: 0.50, blue: 0.52)

    static func verdict(for data: CashFlowData) -> Verdict {
        verdict(for: data, basis: .withInvestments, includeTaxes: true)
    }

    static func verdict(for data: CashFlowData, basis: BudgetStore.IncomeBasis, includeTaxes: Bool = false, profile: CompProfile? = nil) -> Verdict {
        switch basis {
        case .cashComp:
            let means = MeansAnalysis.build(data: data, profile: profile)
            switch means.cashCompVerdict {
            case .within: return .within
            case .even: return .even
            case .over: return .over
            case .unknown: return .unknown
            }
        case .withInvestments:
            guard data.totalIncome > 0.5 else { return .unknown }
            if abs(data.surplus) < data.totalIncome * 0.01 { return .even }
            return data.surplus > 0 ? .within : .over
        case .payOnly:
            guard data.income > 0.5 else { return .unknown }
            let gap = data.payGap(includingTaxes: includeTaxes)
            if abs(gap) < data.income * 0.01 { return .even }
            return gap > 0 ? .within : .over
        }
    }

    private var effectiveBasis: BudgetStore.IncomeBasis {
        store.effectiveIncomeBasis(for: data)
    }

    private var availableBases: [BudgetStore.IncomeBasis] {
        store.availableIncomeBases(for: data)
    }

    private var showBasisSwitcher: Bool {
        availableBases.count > 1
    }

    var body: some View {
        @Bindable var store = store
        let basis = effectiveBasis
        let includeTaxes = store.payOnlyIncludesTaxes
        let isCashComp = basis == .cashComp
        let isPayOnly = basis == .payOnly
        let means = isCashComp ? store.meansAnalysis(for: data) : nil
        let income = isCashComp ? (means?.afterTaxCashComp ?? 0) : (isPayOnly ? data.income : data.totalIncome)
        let verdict = Self.verdict(for: data, basis: basis, includeTaxes: includeTaxes, profile: store.compProfile)

        let taxRefund = max(0, -(isCashComp ? 0 : (isPayOnly ? (includeTaxes ? data.taxes : 0) : data.taxes)))
        let taxPaid = max(0, isCashComp ? 0 : (isPayOnly ? (includeTaxes ? data.taxes : 0) : data.taxes))
        let inParts: [Part] = {
            if isCashComp, let m = means {
                return [
                    Part(name: "Base (after-tax)", shortName: "Base", amount: m.afterTaxBase, color: Category.income.color),
                    Part(name: "Bonus (after-tax)", shortName: "Bonus", amount: m.afterTaxBonus, color: Self.bonusInColor),
                ].filter { $0.amount > 0.5 }
            }
            if isPayOnly {
                return [
                    Part(name: "Earned pay", shortName: "Pay", amount: data.income, color: Category.income.color),
                    Part(name: "Tax refund", shortName: "Tax refund", amount: taxRefund, color: Category.taxes.color),
                ].filter { $0.amount > 0.5 }
            }
            return [
                Part(name: "Earned pay", shortName: "Pay", amount: data.income, color: Category.income.color),
                Part(name: "Unnamed deposits", shortName: "Deposits", amount: data.unsortedIn, color: Self.unsortedColor),
                Part(name: "Investments", shortName: "Investments", amount: data.fromInvestments, color: Self.investmentInColor),
                Part(name: "Tax refund", shortName: "Tax refund", amount: taxRefund, color: Category.taxes.color),
            ].filter { $0.amount > 0.5 }
        }()

        // Keep living expenses first on the left of Bar 2 so they line up directly beneath Earned Pay on Bar 1.
        let splitLiving = data.spending > 0.5
            && (data.optionalNonStorySpending + data.storySpending <= data.spending + 0.5)
            && (data.optionalNonStorySpending > 0.5 || data.storySpending > 0.5)
        let livingParts: [Part] = splitLiving
            ? [
                Part(name: "Needs", shortName: "Needs", amount: data.neededSpending, color: Self.needsColor),
                Part(name: "Choices", shortName: "Choices", amount: data.optionalNonStorySpending, color: Theme.spent,
                     onTap: { store.stepInto(.spending) }),
                Part(name: "Trips & Events", shortName: "Trips", amount: data.storySpending, color: Theme.caution,
                     onTap: { store.go(to: .stories) }),
            ]
            : [
                Part(name: "Lived on", shortName: "Lived on", amount: max(0, data.spending), color: Theme.spent,
                     onTap: { store.stepInto(.spending) }),
            ]

        let extraOutParts: [Part] = isCashComp
            ? []
            : (isPayOnly
                ? [
                    Part(name: "Income taxes", shortName: "Taxes", amount: taxPaid, color: Category.taxes.color),
                ]
                : [
                    Part(name: "Income taxes", shortName: "Taxes", amount: taxPaid, color: Category.taxes.color),
                    Part(name: "Loan interest", shortName: "Interest", amount: max(0, data.loanInterest), color: Category.investmentLoan.color),
                ])
        let outParts = (livingParts + extraOutParts).filter { $0.amount > 0.5 }

        // Bar totals stay non-negative and match their segments: a net tax refund adds to Bar 1 instead of creating a negative Bar 2.
        let barIncome = income + taxRefund
        let barUsed = max(0, isCashComp ? data.spending : (isPayOnly ? (data.spending + taxPaid) : (data.spending + taxPaid + max(0, data.loanInterest))))
        let used = isCashComp ? data.spending : (isPayOnly ? (data.spending + (includeTaxes ? data.taxes : 0)) : data.consumed)
        let gap = income - used
        let left = max(0, gap)
        let over = max(0, -gap)

        // Vertical drop-down guide(s) anchored directly to the top bar.
        let primaryGuide: BarGuide? = {
            if isCashComp, let m = means {
                if m.afterTaxBase > 0.5, m.afterTaxBonus > 0.5 {
                    return BarGuide(amount: m.afterTaxBase, label: "Base \(Self.compact(m.afterTaxBase))", onPaySeam: true, emphasized: true)
                }
                if income > 0.5, used > income + 0.5 {
                    return BarGuide(amount: income, label: "Cash comp \(Self.compact(income))", onPaySeam: false, emphasized: true)
                }
                return nil
            }
            if isPayOnly {
                guard income > 0.5, used > income + 0.5 else { return nil }
                return BarGuide(amount: income, label: "Pay \(Self.compact(income))", onPaySeam: false, emphasized: true)
            }
            if data.income > 0.5, data.fromInvestments > 0.5 {
                return BarGuide(amount: data.income, label: "Pay \(Self.compact(data.income))", onPaySeam: true, emphasized: true)
            }
            if income > 0.5, used > income + 0.5 {
                return BarGuide(amount: income, label: "Came in \(Self.compact(income))", onPaySeam: false, emphasized: true)
            }
            return nil
        }()
        let overflowGuide: BarGuide? = {
            if isCashComp, let m = means, m.afterTaxBase > 0.5, m.afterTaxBonus > 0.5, used > income + 0.5 {
                return BarGuide(amount: income, label: "Cash comp \(Self.compact(income))", onPaySeam: false, emphasized: false)
            }
            if !isPayOnly, !isCashComp, data.income > 0.5, data.fromInvestments > 0.5, used > income + 0.5 {
                return BarGuide(amount: income, label: "Came in \(Self.compact(income))", onPaySeam: false, emphasized: false)
            }
            return nil
        }()

        Card(padding: 22) {
            VStack(alignment: .leading, spacing: 16) {
                // Eyebrow: exact stretch dates, optional partial-month toggle, and income basis switch.
                HStack(alignment: .center, spacing: 10) {
                    HStack(spacing: 6) {
                        Text(eyebrowText)
                            .font(Theme.mono(10, .bold)).tracking(1.2).foregroundStyle(.secondary)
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
                    if showBasisSwitcher {
                        Picker("Income", selection: Binding(get: { basis }, set: { store.overviewIncomeBasis = $0 })) {
                            ForEach(availableBases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                        .help("Compare ex-tax spending against after-tax cash comp, measured bank pay, or all income including investment payouts")
                    }
                }

                // Headline, monthly pace, and verdict stamp.
                HStack(alignment: .center, spacing: 18) {
                    if verdict == .within || verdict == .over { SpotArt(name: verdict == .within ? "within" : "over", height: 92) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(headline(verdict, basis: basis, gap: gap))
                            .font(.system(size: 26, weight: .bold, design: .serif))
                            .fixedSize(horizontal: false, vertical: true)
                        if data.monthSpan > 1, income > 0.5, used > 0.5 {
                            paceLine(income: income, used: used, gap: gap, basis: basis)
                        }
                        // The read a model wrote from these same figures, when there is one; else the sum in plain words.
                        Text(written ?? sentence(verdict, basis: basis, gap: gap, income: income, includeTaxes: includeTaxes, means: means))
                            .font(.body).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                    }
                    Spacer(minLength: 0)
                    // The stamp lands a beat after the page is up (it animates in anyway); its place is kept.
                    ZStack {
                        AfterFirstFrame {
                            switch verdict {
                            case .within: Stamp(text: isCashComp ? "UNDER CASH COMP" : (isPayOnly ? "UNDER PAY" : "WITHIN MEANS"), color: Theme.good, size: 13)
                            case .even: Stamp(text: "ABOUT EVEN", color: Theme.caution, size: 13)
                            case .over: Stamp(text: isCashComp ? "OVER CASH COMP" : (isPayOnly ? "OVER PAY" : "OVER"), color: Theme.spent, size: 13)
                            case .unknown: EmptyView()
                            }
                        }
                    }
                    .frame(width: verdict == .unknown ? 0 : 186, height: 44)
                    .padding(.trailing, 6)
                    if let action {
                        Button(action: action) {
                            Image(systemName: "chevron.right").font(.callout.weight(.semibold))
                                .foregroundStyle(hovered ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                                .padding(6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Open the Means page")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { action?() }

                if barUsed > 0.5 || barIncome > 0.5 {
                    pairedBars(
                        inLabel: isCashComp ? "CASH COMP" : (isPayOnly ? (taxRefund > 0.5 ? "PAY + REFUND" : "EARNED PAY") : "CAME IN"),
                        outLabel: isCashComp ? "EX-TAX SPEND" : (isPayOnly ? (includeTaxes && taxPaid > 0.5 ? "SPENT + TAX" : "SPENDING") : "WENT OUT"),
                        inParts: inParts,
                        outParts: outParts,
                        income: barIncome,
                        used: barUsed,
                        left: left,
                        leftLabel: isCashComp ? "Left from cash comp" : (isPayOnly ? "Kept from pay" : "Left to keep"),
                        primaryGuide: primaryGuide,
                        overflowGuide: overflowGuide
                    )

                    legendRows(
                        inParts: inParts,
                        outParts: outParts,
                        income: barIncome,
                        used: barUsed,
                        left: left,
                        over: over,
                        basis: basis
                    )

                    if isCashComp, let m = means, let p = m.profile {
                        HStack(spacing: 8) {
                            Text("Modeled after-tax cash comp: \(Money.format(m.comp.grossCashComp * m.scale, cents: false)) gross · \(p.jurisdiction.shortLabel) · \(Self.percent(m.cashCompBreakdown.effectiveRate)) eff. tax\(m.isProrated ? " (prorated \(m.monthSpan)/12 mo)" : ""). Excludes RSUs and investment payouts.")
                                .font(.caption).foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            Button("Edit Profile") { store.showsCompProfile = true }
                                .buttonStyle(.plain)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                                .fixedSize()
                        }
                    } else if isPayOnly, data.taxes > 0.5 {
                        HStack(spacing: 8) {
                            Button {
                                withAnimation(.snappy(duration: 0.2)) { store.payOnlyIncludesTaxes.toggle() }
                            } label: {
                                Label(includeTaxes
                                      ? "Including \(Money.format(data.taxes, cents: false)) in extra tax bills"
                                      : "Include \(Money.format(data.taxes, cents: false)) in extra tax bills",
                                      systemImage: includeTaxes ? "checkmark.circle.fill" : "plus.circle")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(includeTaxes ? Category.taxes.color : .secondary)
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(Color.primary.opacity(includeTaxes ? 0.07 : 0.04), in: .capsule)
                            }
                            .buttonStyle(.plain)
                            .help("Tax payments made directly from your bank account (estimated or April tax bills). Leave off if they were for investment gains; turn on if they were for salary or business income.")
                            if data.fromInvestments > 0.5 {
                                Text("· Investment payouts (\(Money.format(data.fromInvestments, cents: false))) excluded")
                                    .font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                    } else if isPayOnly, data.fromInvestments > 0.5 {
                        Text("Excludes \(Money.format(data.fromInvestments, cents: false)) paid out by investments and all investment gains or losses.")
                            .font(.caption).foregroundStyle(.tertiary)
                    } else if !isPayOnly, !isCashComp {
                        payAloneCallout
                    }

                    completenessStrip
                }
            }
        }
        .onHover { if action != nil { hovered = $0 } }
    }

    private var eyebrowText: String {
        let base = data.title.uppercased()
        if data.dateRangeLabel.isEmpty { return base }
        return "\(base) · \(data.dateRangeLabel.uppercased())"
    }

    private func paceLine(income: Double, used: Double, gap: Double, basis: BudgetStore.IncomeBasis) -> some View {
        let months = Double(data.monthSpan)
        let perMonthSpent = Money.format(used / months, cents: false)
        let perMonthIn = Money.format(income / months, cents: false)
        let perMonthGap = Money.format(abs(gap) / months, cents: false)
        let share = Self.percent(abs(gap) / income)
        let label: String = switch basis {
        case .cashComp: "after-tax cash comp"
        case .payOnly: "pay"
        case .withInvestments: "income"
        }
        return HStack(spacing: 6) {
            Text("\(perMonthSpent)/mo spent vs. \(perMonthIn)/mo \(label)")
                .font(.callout.weight(.medium)).monospacedDigit()
            Text("·").foregroundStyle(.tertiary)
            Text(gap >= 0 ? "+\(perMonthGap)/mo cushion (\(share) kept)" : "−\(perMonthGap)/mo over \(basis == .cashComp ? "cash comp" : label) (\(share))")
                .font(.callout.weight(.semibold)).monospacedDigit()
                .foregroundStyle(gap >= 0 ? Theme.good : Theme.spent)
        }
    }

    /// Shown only when missing statements, unnamed deposits, or uncovered card payments could skew the verdict.
    @ViewBuilder
    private var completenessStrip: some View {
        let hasMissing = data.missingStatementCount > 0
        let hasUnsorted = data.unsortedIn > 0.5
        let hasUncovered = data.uncoveredCards > 0.5
        if hasMissing || hasUnsorted || hasUncovered {
            HStack(spacing: 10) {
                Image(systemName: "info.circle").font(.caption).foregroundStyle(Theme.caution)
                HStack(spacing: 10) {
                    if hasMissing {
                        Button("\(data.missingStatementCount) \(data.missingStatementCount == 1 ? "statement" : "statements") missing in this stretch") {
                            store.go(to: .statements)
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.caution)
                    }
                    if hasUnsorted {
                        if hasMissing { Text("·").foregroundStyle(.tertiary) }
                        Button("\(Money.format(data.unsortedIn, cents: false)) in unnamed deposits") {
                            store.go(to: .review)
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.caution)
                    }
                    if hasUncovered {
                        if hasMissing || hasUnsorted { Text("·").foregroundStyle(.tertiary) }
                        Button("\(Money.format(data.uncoveredCards, cents: false)) paid to cards without statements") {
                            store.go(to: .statements)
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.caution.opacity(0.08), in: .rect(cornerRadius: 8, style: .continuous))
        }
    }

    private func headline(_ verdict: Verdict, basis: BudgetStore.IncomeBasis, gap: Double) -> String {
        switch basis {
        case .cashComp:
            switch verdict {
            case .within: return "You lived within your cash comp"
            case .even: return "You lived on about your after-tax cash comp"
            case .over: return "You spent \(Money.format(-gap, cents: false)) more than your cash comp"
            case .unknown: return data.spending > 0.5 ? "\(Money.format(data.spending, cents: false)) spent so far" : "Nothing here yet"
            }
        case .payOnly:
            switch verdict {
            case .within: return "You spent less than your pay"
            case .even: return "You lived on about what your pay brought in"
            case .over: return "You spent \(Money.format(-gap, cents: false)) more than your pay"
            case .unknown: return data.spending > 0.5 ? "\(Money.format(data.spending, cents: false)) spent so far" : "Nothing here yet"
            }
        case .withInvestments:
            switch verdict {
            case .within: return "You lived within your income"
            case .even: return "You lived on about what you took home"
            case .over: return "You lived on \(Money.format(-data.surplus, cents: false)) more than you took home"
            case .unknown: return data.spending > 0.5 ? "\(Money.format(data.spending, cents: false)) spent so far" : "Nothing here yet"
            }
        }
    }

    /// The sum, in words: what came in against what was lived on.
    private func sentence(_ verdict: Verdict, basis: BudgetStore.IncomeBasis, gap: Double, income: Double, includeTaxes: Bool, means: MeansAnalysis?) -> String {
        let money = { (v: Double) in Money.format(v, cents: false) }
        guard verdict != .unknown else {
            return "No \(basis == .payOnly ? "earned pay" : "income") has shown up for \(data.period == .last12 ? "the last 12 months" : data.title) yet, so there is nothing to measure it against."
        }
        switch basis {
        case .cashComp:
            let base: String = switch verdict {
            case .within: "\(money(gap)) of your after-tax cash comp was left after everything you lived on (ex-taxes)."
            case .even: "Your after-tax cash comp and ex-tax living cost were about even."
            default: "You lived on \(money(-gap)) more than your after-tax cash comp (ex-taxes)."
            }
            let trips = data.storySpending > 0.5 ? " Trips & events were \(money(data.storySpending))." : ""
            let rsu = (means?.afterTaxRSUVests ?? 0) > 0.5 ? " Net-settled RSUs and investment payouts sit on top of this." : ""
            return base + trips + rsu
        case .payOnly:
            let taxNote = includeTaxes && data.taxes > 0.5 ? " and extra tax bills" : ""
            let base: String = switch verdict {
            case .within: "\(money(gap)) of your pay was left after everything you lived on\(taxNote)."
            case .even: "Your pay and what you lived on\(taxNote) were about even."
            default: "You lived on \(money(-gap)) more than your pay brought in\(taxNote)."
            }
            let trips = data.storySpending > 0.5 ? " Trips & events were \(money(data.storySpending))." : ""
            let invested = data.built > 0.5 ? " Money you invested is never counted as spending." : ""
            return base + trips + invested
        case .withInvestments:
            let text: String = switch verdict {
            case .within: "\(money(data.surplus)) was left after taxes and everything you lived on."
            case .even: "What came in and what went out were about even."
            default: "You lived on \(money(-data.surplus)) more than came in."
            }
            return text + (data.built > 0.5 ? " Money you invested is never counted as spending." : "")
        }
    }

    private struct BarGuide {
        let amount: Double
        let label: String
        /// True when the guide drops from the right edge of the first segment (`Earned pay`) rather than the end of Bar 1.
        let onPaySeam: Bool
        let emphasized: Bool
    }

    /// Two stacked bars on one shared dollar scale ("Came in" directly above "Went out"),
    /// linked by a labeled vertical drop-line so Earned Pay vs. Living Expenses reads at a glance.
    @ViewBuilder
    private func pairedBars(
        inLabel: String,
        outLabel: String,
        inParts: [Part],
        outParts: [Part],
        income: Double,
        used: Double,
        left: Double,
        leftLabel: String,
        primaryGuide: BarGuide?,
        overflowGuide: BarGuide?
    ) -> some View {
        let barHeight: CGFloat = 28
        let barGap: CGFloat = 10
        let hasTopBar = income > 0.5 && !inParts.isEmpty
        let hasMarker = hasTopBar && (primaryGuide != nil || overflowGuide != nil)
        let markerHeight: CGFloat = hasMarker ? 22 : 0
        let trackHeight = (hasTopBar ? (barHeight + barGap) : 0) + barHeight + markerHeight
        let scale = max(income, used, 1)

        HStack(alignment: .top, spacing: 12) {
            // Left column: row titles aligned cleanly with each bar, completely out of the guide line's path.
            VStack(alignment: .leading, spacing: 0) {
                if hasTopBar {
                    Text(inLabel)
                        .font(Theme.mono(9.5, .bold)).tracking(1.0).foregroundStyle(.secondary)
                        .frame(height: barHeight, alignment: .leading)
                    Spacer().frame(height: barGap)
                }
                Text(outLabel)
                    .font(Theme.mono(9.5, .bold)).tracking(1.0).foregroundStyle(.secondary)
                    .frame(height: barHeight, alignment: .leading)
                if hasMarker { Spacer().frame(height: markerHeight) }
            }
            .frame(width: 78, alignment: .leading)

            // Center column: both bars locked to one shared GeometryReader scale, with drop-down guide(s).
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let inWidth = max(0, width * CGFloat(income / scale))
                let outWidth = max(0, width * CGFloat(used / scale))
                let inWidths = Self.segmentWidths(for: inParts, totalWidth: inWidth, gap: 2)
                let outWidths = Self.segmentWidths(for: outParts, totalWidth: outWidth, gap: 2)
                let outBarY: CGFloat = hasTopBar ? (barHeight + barGap) : 0
                let tailGap: CGFloat = used > 0.5 ? 4 : 0
                let tailX = outWidth + tailGap
                let tailWidth = left > 0.5 ? max(0, inWidth - tailX) : 0

                let guideX: (BarGuide) -> CGFloat = { guide in
                    if guide.onPaySeam, let firstW = inWidths.first, inParts.count > 1 {
                        return min(width, firstW + 1)
                    }
                    return min(width, width * CGFloat(guide.amount / scale))
                }
                let primaryX = primaryGuide.map(guideX)
                let overflowX = overflowGuide.map(guideX)
                let showOverflowLabel: Bool = {
                    guard let p = primaryX, let o = overflowX else { return overflowX != nil }
                    return abs(o - p) >= 104
                }()

                ZStack(alignment: .topLeading) {
                    // Subtle full-track backing beneath each bar so shorter bars read against the shared span.
                    if hasTopBar {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                            .frame(width: width, height: barHeight)
                    }
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                        .frame(width: width, height: barHeight)
                        .offset(y: outBarY)

                    // Bar 1: Came in / Earned pay.
                    if hasTopBar {
                        HStack(spacing: 2) {
                            ForEach(Array(inParts.enumerated()), id: \.element.id) { idx, part in
                                let w = idx < inWidths.count ? inWidths[idx] : 0
                                segmentBlock(part: part, width: w, height: barHeight, denominator: income)
                            }
                        }
                        .frame(width: inWidth, height: barHeight, alignment: .leading)
                    }

                    // Bar 2 fills: Went out / Spending (drawn beneath the guide line; labels sit above the line).
                    if !outParts.isEmpty {
                        HStack(spacing: 2) {
                            ForEach(Array(outParts.enumerated()), id: \.element.id) { idx, part in
                                let w = idx < outWidths.count ? outWidths[idx] : 0
                                segmentBlock(part: part, width: w, height: barHeight, denominator: max(income, used), showLabel: false)
                            }
                        }
                        .frame(width: outWidth, height: barHeight, alignment: .leading)
                        .offset(y: outBarY)
                    }

                    // Surplus tail: outlined gold headroom still inside Came in.
                    if left > 0.5, tailWidth >= 4 {
                        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                        shape
                            .fill(Theme.goldDeep.opacity(0.15))
                            .overlay(shape.strokeBorder(Theme.goldDeep.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [4, 2.5])))
                            .overlay {
                                if tailWidth >= 96 {
                                    Text("+\(Self.compact(left)) left")
                                        .font(.caption2.weight(.bold)).monospacedDigit()
                                        .foregroundStyle(Theme.goldDeep)
                                        .lineLimit(1)
                                } else if tailWidth >= 50 {
                                    Text("+\(Self.compact(left))")
                                        .font(.caption2.weight(.bold)).monospacedDigit()
                                        .foregroundStyle(Theme.goldDeep)
                                        .lineLimit(1)
                                }
                            }
                            .frame(width: tailWidth, height: barHeight)
                            .offset(x: tailX, y: outBarY)
                            .help("\(leftLabel): \(Money.format(left, cents: false)) (\(Self.percent(left / max(income, 1))))")
                    }

                    // Dashed vertical guide line(s) dropping straight from Bar 1 across Bar 2.
                    if hasMarker {
                        Canvas { ctx, _ in
                            let gapTop = barHeight + 1
                            let bar2Top = outBarY
                            let bar2Bottom = outBarY + barHeight
                            let lineBottom = bar2Bottom + 4
                            var guides: [(CGFloat, Bool)] = []
                            if let o = overflowX, let g = overflowGuide { guides.append((o, g.emphasized)) }
                            if let p = primaryX, let g = primaryGuide { guides.append((p, g.emphasized)) }
                            for (x, emphasized) in guides {
                                // Gap above Bar 2 and tick below Bar 2: crisp ink dash.
                                var outer = Path()
                                outer.move(to: CGPoint(x: x, y: gapTop))
                                outer.addLine(to: CGPoint(x: x, y: bar2Top))
                                outer.move(to: CGPoint(x: x, y: bar2Bottom))
                                outer.addLine(to: CGPoint(x: x, y: lineBottom))
                                ctx.stroke(outer, with: .color(Color.primary.opacity(emphasized ? 0.65 : 0.38)),
                                           style: StrokeStyle(lineWidth: 1.5, lineCap: .butt, dash: [3, 2]))

                                // Across Bar 2: clean light dash over the bar fill (sits behind segment text).
                                var inner = Path()
                                inner.move(to: CGPoint(x: x, y: bar2Top + 1))
                                inner.addLine(to: CGPoint(x: x, y: bar2Bottom - 1))
                                ctx.stroke(inner, with: .color(Color.white.opacity(emphasized ? 0.8 : 0.5)),
                                           style: StrokeStyle(lineWidth: 1.5, lineCap: .butt, dash: [3, 2.5]))
                            }
                        }
                        .frame(width: width, height: trackHeight)
                        .allowsHitTesting(false)
                    }

                    // Bar 2 labels: drawn above the dashed guide so segment text stays 100% crisp.
                    if !outParts.isEmpty {
                        HStack(spacing: 2) {
                            ForEach(Array(outParts.enumerated()), id: \.element.id) { idx, part in
                                let w = idx < outWidths.count ? outWidths[idx] : 0
                                segmentLabel(part: part, width: w, height: barHeight)
                            }
                        }
                        .frame(width: outWidth, height: barHeight, alignment: .leading)
                        .offset(y: outBarY)
                        .allowsHitTesting(false)
                    }

                    if hasMarker {
                        if let p = primaryX, let g = primaryGuide {
                            guideCallout(label: g.label, x: p, trackWidth: width, y: outBarY + barHeight + 4, emphasized: true)
                        }
                        if showOverflowLabel, let o = overflowX, let g = overflowGuide {
                            guideCallout(label: g.label, x: o, trackWidth: width, y: outBarY + barHeight + 4, emphasized: false)
                        }
                    }
                }
            }
            .frame(height: trackHeight)

            // Right column: totals stacked cleanly like a receipt so In vs. Out compares vertically.
            VStack(alignment: .trailing, spacing: 0) {
                if hasTopBar {
                    Text(Money.format(income, cents: false))
                        .font(.callout.weight(.semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(height: barHeight, alignment: .trailing)
                    Spacer().frame(height: barGap)
                }
                Text(Money.format(used, cents: false))
                    .font(.callout.weight(.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(height: barHeight, alignment: .trailing)
                if hasMarker { Spacer().frame(height: markerHeight) }
            }
            .frame(width: 92, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func segmentBlock(part: Part, width: CGFloat, height: CGFloat, denominator: Double, showLabel: Bool = true) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let pct = denominator > 0.5 ? " (\(Self.percent(part.amount / denominator)))" : ""
        let tip = "\(part.name): \(Money.format(part.amount, cents: false))\(pct)" + (part.onTap != nil ? " · click to open" : "")
        let block = shape
            .fill(part.color.gradient)
            .overlay {
                if showLabel { segmentLabel(part: part, width: width, height: height) }
            }
            .frame(width: max(0, width), height: height)
        if let onTap = part.onTap {
            Button(action: onTap) { block.contentShape(shape) }
                .buttonStyle(.plain)
                .help(tip)
        } else {
            block.help(tip)
        }
    }

    @ViewBuilder
    private func segmentLabel(part: Part, width: CGFloat, height: CGFloat) -> some View {
        Group {
            if width >= 106 {
                Text("\(part.shortName) \(Self.compact(part.amount))")
                    .font(.caption2.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.96))
                    .shadow(color: .black.opacity(0.32), radius: 1.5, y: 0.5)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
            } else if width >= 50 {
                Text(Self.compact(part.amount))
                    .font(.caption2.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.96))
                    .shadow(color: .black.opacity(0.32), radius: 1.5, y: 0.5)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
            }
        }
        .frame(width: max(0, width), height: height)
    }

    /// Tiny pointer tick + label anchored cleanly under a dashed drop-line, clamped so it never clips at either edge.
    @ViewBuilder
    private func guideCallout(label: String, x: CGFloat, trackWidth: CGFloat, y: CGFloat, emphasized: Bool) -> some View {
        let clampedX = min(max(x, 4), max(trackWidth - 4, 4))
        let nearLeft = clampedX < 62
        let nearRight = clampedX > trackWidth - 62
        ZStack(alignment: .topLeading) {
            Image(systemName: "arrowtriangle.up.fill")
                .font(.system(size: 5.5))
                .foregroundStyle(Color.primary.opacity(emphasized ? 0.72 : 0.45))
                .position(x: clampedX, y: 3)

            let text = Text(label)
                .font(.caption2.weight(emphasized ? .semibold : .medium)).monospacedDigit()
                .foregroundStyle(emphasized ? .primary : .secondary)
                .lineLimit(1)
                .fixedSize()

            if nearLeft {
                text
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, max(0, clampedX - 6))
                    .offset(y: 7)
            } else if nearRight {
                text
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, max(0, trackWidth - clampedX - 6))
                    .offset(y: 7)
            } else {
                text
                    .position(x: clampedX, y: 12)
            }
        }
        .frame(width: trackWidth, height: 18, alignment: .topLeading)
        .offset(y: y)
        .allowsHitTesting(false)
    }

    /// Proportional segment widths that guarantee every non-zero segment stays visible while summing to `totalWidth` exactly.
    private static func segmentWidths(for parts: [Part], totalWidth: CGFloat, gap: CGFloat) -> [CGFloat] {
        guard !parts.isEmpty, totalWidth > 0 else { return [] }
        let gaps = CGFloat(max(parts.count - 1, 0)) * gap
        let usable = max(0, totalWidth - gaps)
        guard usable > 0 else { return Array(repeating: 0, count: parts.count) }
        let sum = max(parts.reduce(0) { $0 + $1.amount }, 1)
        let minSeg = min(4.0, usable / CGFloat(parts.count))
        var widths = parts.map { max(minSeg, usable * CGFloat($0.amount / sum)) }
        let excess = widths.reduce(0, +) - usable
        if excess > 0.001 {
            let slack = widths.reduce(0) { $0 + max(0, $1 - minSeg) }
            if slack > 0.001 {
                widths = widths.map { w in
                    let room = max(0, w - minSeg)
                    return w - excess * (room / slack)
                }
            }
        }
        return widths
    }

    @ViewBuilder
    private func legendRows(
        inParts: [Part],
        outParts: [Part],
        income: Double,
        used: Double,
        left: Double,
        over: Double,
        basis: BudgetStore.IncomeBasis
    ) -> some View {
        let pctBase = income > 0.5 ? income : used
        let leftTitle: String = switch basis {
        case .cashComp: "Left from cash comp"
        case .payOnly: "Kept from pay"
        case .withInvestments: "Left to keep"
        }
        let overTitle: String = switch basis {
        case .cashComp: "Over cash comp"
        case .payOnly: "Over pay"
        case .withInvestments: "Over income"
        }
        VStack(alignment: .leading, spacing: 8) {
            if inParts.count > 1 {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("IN")
                        .font(Theme.mono(9, .bold)).tracking(1.0).foregroundStyle(.tertiary)
                        .frame(width: 28, alignment: .leading)
                    FlowLayout(spacing: 14) {
                        ForEach(inParts) { part in
                            legendItem(name: part.name, amount: part.amount, color: part.color,
                                       share: income > 0.5 ? part.amount / income : nil, onTap: part.onTap)
                        }
                    }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if inParts.count > 1 {
                    Text("OUT")
                        .font(Theme.mono(9, .bold)).tracking(1.0).foregroundStyle(.tertiary)
                        .frame(width: 28, alignment: .leading)
                }
                FlowLayout(spacing: 14) {
                    ForEach(outParts) { part in
                        legendItem(name: part.name, amount: part.amount, color: part.color,
                                   share: pctBase > 0.5 ? part.amount / pctBase : nil, onTap: part.onTap)
                    }
                    if left > 0.5 {
                        legendItem(name: leftTitle,
                                   amount: left, color: Theme.goldDeep, outlined: true,
                                   share: income > 0.5 ? left / income : nil)
                    } else if income > 0.5, over > 0.5 {
                        HStack(spacing: 4) {
                            Text(overTitle)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Theme.spent)
                            Text(Money.format(over, cents: false))
                                .font(.caption.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(Theme.spent)
                            Text("· \(Self.percent(over / income))")
                                .font(.caption2.weight(.medium)).monospacedDigit()
                                .foregroundStyle(Theme.spent.opacity(0.8))
                        }
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Theme.spent.opacity(0.11), in: .capsule)
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func legendItem(
        name: String,
        amount: Double,
        color: Color,
        outlined: Bool = false,
        share: Double? = nil,
        onTap: (() -> Void)? = nil
    ) -> some View {
        let content = HStack(spacing: 5) {
            if outlined {
                Circle().strokeBorder(color, lineWidth: 1.8).background(Circle().fill(color.opacity(0.18)))
                    .frame(width: 8, height: 8)
            } else {
                Circle().fill(color).frame(width: 8, height: 8)
            }
            Text(name)
                .font(.caption)
                .foregroundStyle(onTap != nil ? Theme.accent : .secondary)
                .lineLimit(1)
            Text(Money.format(amount, cents: false))
                .font(.caption.weight(.semibold)).monospacedDigit()
                .lineLimit(1)
            if let share {
                Text(Self.percent(share))
                    .font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                    .lineLimit(1)
            }
        }
        if let onTap {
            Button(action: onTap) { content.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("Open \(name)")
        } else {
            content
        }
    }

    /// Quiet single-line summary tying the dashed `Pay` guide line back to Pay Only mode, without a second mismatched bar.
    @ViewBuilder
    private var payAloneCallout: some View {
        let pay = data.income, lived = data.spending
        if pay > 0.5, lived > 0.5 {
            let kept = pay - lived
            let chosen = min(lived, data.optionalSpending)
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(kept >= 0 ? Theme.good : Theme.spent)
                    .frame(width: 7, height: 7)
                Text(kept >= 0
                     ? "On pay alone: \(Money.format(pay, cents: false)) covered all \(Money.format(lived, cents: false)) lived on, leaving \(Money.format(kept, cents: false)) (\(Self.percent(kept / pay)))."
                     : "On pay alone: \(Money.format(pay, cents: false)) covered \(Self.percent(pay / lived)) of \(Money.format(lived, cents: false)) lived on — \(Money.format(-kept, cents: false)) (\(Self.percent(-kept / pay)) over pay) came from investments or savings."
                       + (chosen > 0.5 ? " \(Money.format(chosen, cents: false)) was chosen." : ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if showBasisSwitcher {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { store.overviewIncomeBasis = .payOnly }
                    } label: {
                        HStack(spacing: 3) {
                            Text("Pay Only")
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("Zoom into earned pay vs. everyday spending without investment income")
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(Color.primary.opacity(0.035), in: .rect(cornerRadius: 8, style: .continuous))
        }
    }

    static func percent(_ fraction: Double) -> String { fraction.formatted(.percent.precision(.fractionLength(0))) }

    private static func compact(_ v: Double) -> String {
        let a = abs(v)
        let s = a >= 1_000_000 ? String(format: "$%.2fM", a / 1_000_000)
            : a >= 10_000 ? String(format: "$%.0fK", a / 1000)
            : a >= 1_000 ? String(format: "$%.1fK", a / 1000)
            : String(format: "$%.0f", a)
        return v < 0 ? "−" + s : s
    }

}

/// One quiet card on the Overview: a figure, a line about it, a small picture, and a way in.
struct SummaryCard<Visual: View>: View {
    let title: String
    let symbol: String
    let color: Color
    let figure: String
    var note: String?
    var noteColor: Color = .secondary
    let action: () -> Void
    @ViewBuilder var visual: Visual
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: symbol).font(.callout.weight(.semibold)).foregroundStyle(color)
                        Text(title).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            .foregroundStyle(hovered ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                    }
                    Text(figure)
                        .font(.system(size: 32, weight: .bold, design: .rounded)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.55)
                    Text(note ?? " ").font(.callout).foregroundStyle(noteColor).lineLimit(1)
                    visual.frame(height: 58).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// A handful of bars with one of them lit: the run of months a figure sits in.
struct MiniBars: View {
    let values: [Double]
    let labels: [String]
    var lit: Int?
    let color: Color

    var body: some View {
        let top = max(values.max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(lit == nil || lit == index ? AnyShapeStyle(color.gradient) : AnyShapeStyle(color.opacity(0.28)))
                        .frame(height: max(2, 42 * max(value, 0) / top))
                        .frame(maxHeight: 42, alignment: .bottom)
                    Text(labels.indices.contains(index) ? labels[index] : "")
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(.tertiary).lineLimit(1).fixedSize()
                }
                .frame(maxWidth: 30)
                .help(labels.indices.contains(index) ? "\(labels[index]): \(Money.format(value, cents: false))" : "")
            }
        }
    }
}

/// A small ring of where spending went, with its three biggest slices named beside it.
struct MiniRing: View {
    let slices: [(category: Category, total: Double)]

    var body: some View {
        let sum = max(slices.reduce(0) { $0 + $1.total }, 1)
        HStack(spacing: 14) {
            Canvas { context, size in
                let radius = min(size.width, size.height) / 2 - 4
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                var start = -90.0
                for slice in slices where slice.total / sum > 0.004 {
                    let sweep = slice.total / sum * 360
                    var path = Path()
                    // The gap between slices shrinks with the slice: an end before its start would draw the long way round.
                    let gap = min(1, sweep / 4)
                    path.addArc(center: center, radius: radius, startAngle: .degrees(start + gap), endAngle: .degrees(start + sweep - gap), clockwise: false)
                    context.stroke(path, with: .color(slice.category.color), style: StrokeStyle(lineWidth: 8, lineCap: .butt))
                    start += sweep
                }
            }
            .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(slices.prefix(3).enumerated()), id: \.offset) { _, slice in
                    HStack(spacing: 6) {
                        Circle().fill(slice.category.color).frame(width: 7, height: 7)
                        Text(slice.category.displayName).font(.caption).lineLimit(1)
                        Spacer(minLength: 4)
                        Text((slice.total / sum).formatted(.percent.precision(.fractionLength(0))))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
    }
}
