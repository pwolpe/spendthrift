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
        let amount: Double
        let color: Color
        var onTap: (() -> Void)? = nil
    }

    static func verdict(for data: CashFlowData) -> Verdict {
        verdict(for: data, basis: .withInvestments, includeTaxes: true)
    }

    static func verdict(for data: CashFlowData, basis: BudgetStore.IncomeBasis, includeTaxes: Bool = false) -> Verdict {
        switch basis {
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

    /// Falls back to `+ Investments` only when there is no earned pay at all in the stretch but investments paid out.
    private var effectiveBasis: BudgetStore.IncomeBasis {
        if store.overviewIncomeBasis == .payOnly, data.income <= 0.5, data.fromInvestments > 0.5 {
            return .withInvestments
        }
        return store.overviewIncomeBasis
    }

    private var hasBasisChoice: Bool {
        data.income > 0.5 && (data.fromInvestments > 0.5 || data.loanInterest > 0.5)
    }

    var body: some View {
        @Bindable var store = store
        let basis = effectiveBasis
        let includeTaxes = store.payOnlyIncludesTaxes
        let isPayOnly = basis == .payOnly
        let income = isPayOnly ? data.income : data.totalIncome
        let verdict = Self.verdict(for: data, basis: basis, includeTaxes: includeTaxes)

        let parts: [Part] = isPayOnly
            ? [
                Part(name: "Needs", amount: data.neededSpending, color: Theme.spent.opacity(0.48)),
                Part(name: "Choices", amount: data.optionalNonStorySpending, color: Theme.spent,
                     onTap: { store.stepInto(.spending) }),
                Part(name: "Trips & Events", amount: data.storySpending, color: Theme.caution,
                     onTap: { store.go(to: .stories) }),
                Part(name: "Income taxes", amount: includeTaxes ? data.taxes : 0, color: Category.taxes.color),
            ].filter { $0.amount > 0.5 }
            : [
                Part(name: "Income taxes", amount: data.taxes, color: Category.taxes.color),
                Part(name: "Lived on", amount: data.spending, color: Theme.spent,
                     onTap: { store.stepInto(.spending) }),
                Part(name: "Loan interest", amount: data.loanInterest, color: Category.investmentLoan.color.opacity(0.7)),
            ].filter { $0.amount > 0.5 }

        let used = parts.reduce(0) { $0 + $1.amount }
        let gap = income - used
        let left = max(0, gap)
        let scale = max(income, used, 1)

        Card(padding: 22) {
            VStack(alignment: .leading, spacing: 16) {
                // Eyebrow: exact stretch dates, optional partial-month toggle, and Pay Only / + Investments switch.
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
                    if hasBasisChoice {
                        Picker("Income", selection: $store.overviewIncomeBasis) {
                            ForEach(BudgetStore.IncomeBasis.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                        .help("Compare spending against earned pay alone, or include dividends, interest and investment payouts")
                    }
                }

                // Headline, monthly pace, and verdict stamp.
                HStack(alignment: .center, spacing: 18) {
                    if verdict == .within || verdict == .over { SpotArt(name: verdict == .within ? "within" : "over", height: 92) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(headline(verdict, isPayOnly: isPayOnly, gap: gap))
                            .font(.system(size: 26, weight: .bold, design: .serif))
                            .fixedSize(horizontal: false, vertical: true)
                        if data.monthSpan > 1, income > 0.5, used > 0.5 {
                            paceLine(income: income, used: used, gap: gap, isPayOnly: isPayOnly)
                        }
                        // The read a model wrote from these same figures, when there is one; else the sum in plain words.
                        Text(written ?? sentence(verdict, isPayOnly: isPayOnly, gap: gap, income: income, includeTaxes: includeTaxes))
                            .font(.body).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                    }
                    Spacer(minLength: 0)
                    // The stamp lands a beat after the page is up (it animates in anyway); its place is kept.
                    ZStack {
                        AfterFirstFrame {
                            switch verdict {
                            case .within: Stamp(text: isPayOnly ? "UNDER PAY" : "WITHIN MEANS", color: Theme.good, size: 13)
                            case .even: Stamp(text: "ABOUT EVEN", color: Theme.caution, size: 13)
                            case .over: Stamp(text: isPayOnly ? "OVER PAY" : "OVER", color: Theme.spent, size: 13)
                            case .unknown: EmptyView()
                            }
                        }
                    }
                    .frame(width: verdict == .unknown ? 0 : 172, height: 44)
                    .padding(.trailing, 6)
                    if let action {
                        Button(action: action) {
                            Image(systemName: "chevron.right").font(.callout.weight(.semibold))
                                .foregroundStyle(hovered ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                                .padding(6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("See all the money in and out")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { action?() }

                if used > 0.5 || income > 0.5 {
                    GeometryReader { geo in
                        let width = geo.size.width
                        ZStack(alignment: .leading) {
                            HStack(spacing: 2) {
                                ForEach(parts) { part in
                                    Rectangle().fill(part.color.gradient)
                                        .frame(width: max(3, (width - CGFloat(parts.count) * 2) * part.amount / scale))
                                }
                                // What wasn't consumed: kept or put to work. Gold, because it is still yours.
                                if left > 0.5 { Rectangle().fill(Theme.goldDeep.gradient) }
                                Spacer(minLength: 0)
                            }
                            .clipShape(Capsule())
                            // Lived past what came in: mark where income ended.
                            if income > 0.5, used > income + 0.5 {
                                Rectangle().fill(Color.primary).frame(width: 2, height: 28).offset(x: width * income / scale - 1)
                            }
                        }
                    }
                    .frame(height: 18)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 14, alignment: .leading)], alignment: .leading, spacing: 10) {
                        figure(isPayOnly ? "Earned pay" : "Came in", income, nil)
                        ForEach(parts) { part in
                            figure(part.name, part.amount, part.color, onTap: part.onTap)
                        }
                        if left > 0.5 {
                            figure(isPayOnly ? "Kept from pay" : "Left to keep or invest", left, Theme.goldDeep)
                        } else if income > 0.5, gap < -0.5 {
                            figure(isPayOnly ? "Over pay" : "Over income", -gap, Theme.spent)
                        }
                    }

                    // Optional tax-bills pill in Pay Only mode, since checking-account tax bills often come from investment gains.
                    if isPayOnly, data.taxes > 0.5 {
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
                    } else if !isPayOnly {
                        payAlone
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

    private func paceLine(income: Double, used: Double, gap: Double, isPayOnly: Bool) -> some View {
        let months = Double(data.monthSpan)
        let perMonthSpent = Money.format(used / months, cents: false)
        let perMonthIn = Money.format(income / months, cents: false)
        let perMonthGap = Money.format(abs(gap) / months, cents: false)
        let share = Self.percent(abs(gap) / income)
        let label = isPayOnly ? "pay" : "income"
        return HStack(spacing: 6) {
            Text("\(perMonthSpent)/mo spent vs. \(perMonthIn)/mo \(label)")
                .font(.callout.weight(.medium)).monospacedDigit()
            Text("·").foregroundStyle(.tertiary)
            Text(gap >= 0 ? "+\(perMonthGap)/mo cushion (\(share) kept)" : "−\(perMonthGap)/mo over \(label) (\(share))")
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
                            store.go(to: .accounts)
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
                            store.go(to: .accounts)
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

    private func headline(_ verdict: Verdict, isPayOnly: Bool, gap: Double) -> String {
        if isPayOnly {
            switch verdict {
            case .within: return "You spent less than your pay"
            case .even: return "You lived on about what your pay brought in"
            case .over: return "You spent \(Money.format(-gap, cents: false)) more than your pay"
            case .unknown: return data.spending > 0.5 ? "\(Money.format(data.spending, cents: false)) spent so far" : "Nothing here yet"
            }
        }
        switch verdict {
        case .within: return "You lived within your income"
        case .even: return "You lived on about what you took home"
        case .over: return "You lived on \(Money.format(-data.surplus, cents: false)) more than you took home"
        case .unknown: return data.spending > 0.5 ? "\(Money.format(data.spending, cents: false)) spent so far" : "Nothing here yet"
        }
    }

    /// The sum, in words: what came in against what was lived on.
    private func sentence(_ verdict: Verdict, isPayOnly: Bool, gap: Double, income: Double, includeTaxes: Bool) -> String {
        let money = { (v: Double) in Money.format(v, cents: false) }
        guard verdict != .unknown else {
            return "No \(isPayOnly ? "earned pay" : "income") has shown up for \(data.period == .last12 ? "the last 12 months" : data.title) yet, so there is nothing to measure it against."
        }
        if isPayOnly {
            let taxNote = includeTaxes && data.taxes > 0.5 ? " and extra tax bills" : ""
            let base: String = switch verdict {
            case .within: "\(money(gap)) of your pay was left after everything you lived on\(taxNote)."
            case .even: "Your pay and what you lived on\(taxNote) were about even."
            default: "You lived on \(money(-gap)) more than your pay brought in\(taxNote)."
            }
            let trips = data.storySpending > 0.5 ? " Trips & events were \(money(data.storySpending))." : ""
            let invested = data.built > 0.5 ? " Money you invested is never counted as spending." : ""
            return base + trips + invested
        }
        // The conclusion only: every figure is printed just beneath.
        let text: String = switch verdict {
        case .within: "\(money(data.surplus)) was left after taxes and everything you lived on."
        case .even: "What came in and what went out were about even."
        default: "You lived on \(money(-data.surplus)) more than came in."
        }
        return text + (data.built > 0.5 ? " Money you invested is never counted as spending." : "")
    }

    /// The stricter question: never mind what investments paid out, did pay alone cover how you lived?
    /// Shown beneath `+ Investments` mode whenever there is pay to measure against.
    @ViewBuilder
    private var payAlone: some View {
        let pay = data.income, lived = data.spending
        if pay > 0.5, lived > 0.5 {
            let kept = pay - lived
            let share = lived / pay
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("ON YOUR PAY ALONE").font(Theme.mono(10, .bold)).tracking(1.2).foregroundStyle(.secondary)
                    Spacer()
                    Text(kept >= 0 ? "\(Self.percent(kept / pay)) of your pay kept" : "\(Self.percent(-kept / pay)) over your pay")
                        .font(.callout.weight(.semibold)).foregroundStyle(kept >= 0 ? Theme.good : Theme.spent)
                }
                // Pay is the track; what was needed fills it first, then what was chosen.
                let needed = max(0, lived - data.optionalSpending), chosen = min(lived, data.optionalSpending)
                GeometryReader { geo in
                    let width = geo.size.width, scale = max(pay, lived)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.good.opacity(0.18)).frame(width: width * pay / scale)
                        HStack(spacing: 2) {
                            Rectangle().fill(Theme.spent.opacity(0.55)).frame(width: max(2, width * needed / scale))
                            Rectangle().fill(Theme.spent.gradient).frame(width: max(2, width * chosen / scale))
                        }
                        .clipShape(Capsule())
                        if lived > pay { Rectangle().fill(Color.primary).frame(width: 2, height: 16).offset(x: width * pay / scale - 1) }
                    }
                }
                .frame(height: 8)
                Text((kept >= 0
                      ? "Your pay was \(Money.format(pay, cents: false)) and you lived on \(Money.format(lived, cents: false)), \(Self.percent(share)) of it. \(kept >= 0.5 ? "\(Money.format(kept, cents: false)) of your pay was left to save." : "None of your pay was left to save.")"
                      : "Your pay was \(Money.format(pay, cents: false)) and you lived on \(Money.format(lived, cents: false)). The other \(Money.format(-kept, cents: false)) came from what your investments paid out, or from savings.")
                     + (chosen > 0.5 ? " \(Money.format(chosen, cents: false)) of what you lived on was chosen, not needed: dinners out, trips, things bought for pleasure. That is \(Self.percent(chosen / pay)) of your pay." : ""))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func percent(_ fraction: Double) -> String { fraction.formatted(.percent.precision(.fractionLength(0))) }

    @ViewBuilder
    private func figure(_ name: String, _ amount: Double, _ color: Color?, onTap: (() -> Void)? = nil) -> some View {
        let content = VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                if let color { Circle().fill(color).frame(width: 7, height: 7) }
                Text(name).font(.caption).foregroundStyle(onTap != nil ? Theme.accent : .secondary).lineLimit(1)
            }
            Text(Money.format(amount, cents: false))
                .font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        if let onTap {
            Button(action: onTap) { content.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("Open \(name)")
        } else {
            content
        }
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
