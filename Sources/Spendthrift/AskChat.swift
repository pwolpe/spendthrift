import SwiftUI

/// Ask, as a conversation (needs the cloud model).
///
/// Three steps, so the model never does arithmetic:
///   1. it reads the question (and the conversation so far) and says which figures it needs,
///   2. the app computes those figures from the saved transactions,
///   3. it writes a short answer using only those figures. Any dollar amount in the answer
///      that the app didn't compute gets the answer thrown out in favour of a plain one.
enum ChatAnalyst {
    struct Turn {
        let question: String
        let plan: String
        let answer: String
    }

    struct ChartBar: Hashable {
        let label: String
        let value: Double
        let category: Category?
    }

    // MARK: Step 1: what to compute

    private struct Query {
        var name = "result"
        /// "charges" (statement lines) or "items" (what was inside orders, from an order history).
        var source = "charges"
        var item: String?
        var kinds: Set<String> = []
        var who: String?
        var lane = "everyday"
        var categories: Set<Category> = []
        var place: String?
        var account: String?
        var owner: String?
        var trip: String?
        var from: Date?
        var to: Date?
        var minAmount: Double?
        var maxAmount: Double?
        var direction = "any"
        var groupBy = "none"
        var measure = "total"
        var top = 12
        /// For `source == "means"`: optional calendar year (nil = last 12 months), bonus stress percent (e.g. 70 for -30%), and monthly spending delta.
        var meansYear: Int?
        var bonusPercent: Double?
        var monthlySpendDelta: Double?

        init(_ o: [String: Any]) {
            name = (o["name"] as? String) ?? name
            groupBy = ((o["group_by"] as? String) ?? groupBy).lowercased()
            measure = ((o["measure"] as? String) ?? measure).lowercased()
            top = min(max((o["top"] as? Int) ?? top, 1), 40)
            let f = (o["filters"] as? [String: Any]) ?? [:]
            lane = ((f["lane"] as? String) ?? lane).lowercased()
            for name in (f["categories"] as? [String]) ?? [] {
                if let c = Category.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame || $0.displayName.caseInsensitiveCompare(name) == .orderedSame }) {
                    categories.insert(c)
                }
            }
            func text(_ key: String) -> String? {
                guard let s = (f[key] as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty, s.lowercased() != "any" else { return nil }
                return s
            }
            place = text("place"); account = text("account"); owner = text("owner"); trip = text("trip")
            source = ((o["source"] as? String) ?? source).lowercased()
            item = text("item"); who = text("who")
            for name in (f["kinds"] as? [String]) ?? [] {
                if let kind = ItemSorter.kinds.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { kinds.insert(kind) }
            }
            from = text("from").flatMap { DateParsing.parse(String($0.prefix(10)), format: "yyyy-MM-dd") ?? DateParsing.parse($0 + "-01", format: "yyyy-MM-dd") }
            to = text("to").flatMap { s -> Date? in
                if let d = DateParsing.parse(String(s.prefix(10)), format: "yyyy-MM-dd") { return d }
                // "2026-10" means through the end of October.
                return Month(key: s).map { $0.adding(1).firstDay.addingTimeInterval(-1) }
            }
            minAmount = f["min_amount"] as? Double ?? (f["min_amount"] as? Int).map(Double.init)
            maxAmount = f["max_amount"] as? Double ?? (f["max_amount"] as? Int).map(Double.init)
            direction = ((f["direction"] as? String) ?? direction).lowercased()
            meansYear = (o["year"] as? Int) ?? (f["year"] as? Int)
            bonusPercent = (o["bonus_percent"] as? Double) ?? (o["bonus_percent"] as? Int).map(Double.init)
                ?? (f["bonus_percent"] as? Double) ?? (f["bonus_percent"] as? Int).map(Double.init)
            monthlySpendDelta = (o["monthly_spend_delta"] as? Double) ?? (o["monthly_spend_delta"] as? Int).map(Double.init)
                ?? (f["monthly_spend_delta"] as? Double) ?? (f["monthly_spend_delta"] as? Int).map(Double.init)
        }
    }

    /// What to say about order items, when an order history is on file: a second thing to ask about.
    @MainActor
    private static func itemsPrompt(store: BudgetStore) -> String {
        guard let first = store.orderRows.first?.date, let last = store.orderRows.last?.date else { return "" }
        let people = store.orderPeople
        return """


        There is also an ORDER HISTORY: every item in the person's Amazon, Whole Foods and Kindle orders from \
        \(first.formatted(.dateTime.month(.abbreviated).year())) to \(last.formatted(.dateTime.month(.abbreviated).day().year())), \
        each with a plain name, a kind of thing, a price and who ordered it\(people.isEmpty ? "" : " (" + people.joined(separator: " or ") + ")"). \
        To ask about it, give a query "source": "items" (the default is "charges", the statement lines above). \
        Use items whenever the question is about a particular thing or kind of thing that was bought ("coffee", \
        "the stroller", "baby stuff", "books", "what did we order in March"), when something was last bought, how \
        often, what it cost, or who ordered it. "How much do I spend at Amazon" is still charges, with place "amazon". \
        If a question could mean either, ask for both and say both.
        With source "items" the filters are: "item" (a word or two from the thing's name; leave empty for all), \
        "kinds" (any of: \(ItemSorter.kinds.joined(separator: "; "))), "who", "from", "to", "min_amount", "max_amount". \
        group_by is "none", "kind", "item" (the same thing bought again and again), "month", "year" or "who". \
        measure is "total", "count" or "list" (the items themselves, dearest first; with "item" set, newest first).
        Item totals are what was ordered, after refunds. They differ from card charges: points and gift balances pay for some.
        """
    }

    @MainActor
    private static func planPrompt(store: BudgetStore) -> String {
        let first = store.months.first?.key ?? "", last = store.months.last?.key ?? ""
        let trips = store.stories.prefix(30).map { "\($0.name) (\($0.start) to \($0.end))" }.joined(separator: "; ")
        let owners = store.accountOwners
        let accountsList = store.accounts.filter { $0.apart == nil }.map { a in
            let label = Redactor.accountLabel(a.name)
            return a.owner.map { "\(label) [owner: \($0)]" } ?? label
        }.joined(separator: "; ")
        let ownerHint = owners.isEmpty ? "" : "\n        - owner: filter to one account owner (\(owners.joined(separator: ", "))). Exact match: \"Joint\" is separate from individual owners. Leave empty for everyone."
        return """
        You help someone understand their own spending. You cannot see the transactions; instead you ask the app \
        to compute figures, and it will. Read the question (and the conversation so far, for follow-ups such as \
        "and last year?" or "what about dining?") and reply with the figures you need, as JSON only:

        {"queries": [{"name": "a short label", "filters": {"lane": "everyday", "categories": [], "place": "", "account": "", \
        "owner": "", "trip": "", "from": "YYYY-MM-DD", "to": "YYYY-MM-DD", "min_amount": null, "max_amount": null, "direction": "any"}, \
        "group_by": "none", "measure": "total", "top": 10}], "show": "the name of the query to display", "chart": "bar"}

        - lane: "everyday" (ordinary spending; the default), "income", "investments", "taxes", "transfers", or "all".
        - categories: any of \(Category.pickable.map(\.rawValue).joined(separator: "; ")). Leave empty for all.
        - place: part of a merchant's name ("whole foods", "uber"). account: part of an account's name.\(ownerHint)
        - trip: the name of one of the trips or events below, to look only at its charges.
        - from / to: dates (YYYY-MM-DD) or months (YYYY-MM). Omit for the whole history.
        - direction: "out", "in", or "any". min_amount / max_amount: per transaction.
        - group_by: "none", "category", "place", "month", "week", "day_of_week", "account", "owner", or "trip".
        - measure: "total", "count", "average" (per month over the range), or "list" (the individual transactions, largest first).
        - top: how many groups or transactions to return (1 to 40).
        - Ask for several queries when the question needs them. For "why was October so high?" ask for October by \
        category, the month before by category, and October's largest transactions. For a comparison ask for each side.
        - show: the single query whose rows are most useful to look at. chart: "bar", "line" (for months or weeks), or "none".

        Today is \(Date.now.formatted(.dateTime.year().month(.wide).day())). The data covers \(first) to \(last). \
        "This year" is \(Month(date: .now).year). Accounts: \(accountsList).
        Trips and events on record: \(trips.isEmpty ? "none" : trips).

        If the person is not asking anything but telling you to CHANGE how something is filed or named, reply with \
        an action instead of queries, as JSON only: {"action": {"type": "file", "payee": "...", "category": "..."}} to put a \
        payee in a category; {"action": {"type": "rename", "payee": "...", "name": "..."}} to rename a payee; \
        {"action": {"type": "combine", "payee": "...", "into": "..."}} when they say two payees are the same. Use the payee's \
        name as the person wrote it; the app finds the match. Only these three. Anything else is a question.
        """ + itemsPrompt(store: store) + meansPrompt(store: store) + screenPrompt(store: store)
    }

    /// Means & What-If query capability: lets Ask compute multi-year burn, bonus stress tests, and retirement targets in code.
    @MainActor
    private static func meansPrompt(store: BudgetStore) -> String {
        let compNote = store.hasCompProfile
            ? "The person has a Comp & Tax Profile configured (after-tax base, cash bonus, optional RSUs)."
            : "The person has not set a Comp & Tax Profile (measured bank pay is used)."
        return """


        There is also a MEANS ENGINE ("source": "means") for questions about living within means, ex-tax burn, \
        steady burn (excluding trips and one-offs), savings rate by year, retirement portfolio needed, investment \
        payout coverage, or bonus/spending what-if scenarios. \(compNote)
        With source "means":
        - measure: "summary" (last 12 months or a specific "year"), "by_year" (every calendar year's burn, means, and savings rate), \
        or "stress_test" (what-if with "bonus_percent" like 70 for a 30% bonus cut or 0 for base-only, and/or "monthly_spend_delta" like -1000 for cutting $1,000/mo).
        - year: optional 4-digit integer (omit for Last 12 Months).
        """
    }

    /// What the person has in front of them, so "here", "this year" and "these" mean something.
    /// A hint for reading the question, never a limit on where the answer may come from.
    @MainActor
    private static func screenPrompt(store: BudgetStore) -> String {
        guard let screen = store.screenContext else { return "" }
        return """


        Right now the person is looking at: \(screen). Use that only to read the question: if it says "here", \
        "this", "these", "on this page", or leaves out what or when it is about, it most likely means what is on \
        screen. A question that names its own subject or dates is answered as asked, from wherever the answer lies.
        """
    }

    // MARK: Step 2: computing

    private struct Computed {
        let name: String
        let total: Double
        let count: Int
        let groups: [(label: String, value: Double, count: Int, category: Category?)]
        let transactions: [Transaction]
        let isMoney: Bool
        /// For a question about order items: the items themselves.
        var items: [BudgetStore.OrderRow] = []
        var ofItems = false
        var flip = false
        var isAverage = false
        var details: [String: String] = [:]
    }

    /// Pure-Swift Means & What-If computation for `"source": "means"` queries.
    @MainActor
    private static func computeMeans(_ q: Query, store: BudgetStore) -> Computed {
        let money = { (v: Double) in Money.format(v) }
        let p = store.compProfile ?? CompProfile()

        if q.measure == "by_year" {
            let multi = MultiYearMeans.build(store: store, owner: q.owner)
            let groups = multi.rows.map { row in
                ("\(row.year)\(row.isPartial ? " (annualized)" : "")", row.annualizedSpending, row.months, Category?.none)
            }
            var details: [String: String] = [
                "average_annual_burn": money(multi.averageAnnualBurn),
                "average_steady_burn": money(multi.averageAnnualSteady),
            ]
            for row in multi.rows {
                let rate = row.means > 0.5 ? FlowHero.percent(row.savingsRate) : "n/a"
                details["year_\(row.year)"] = "burn \(money(row.annualizedSpending))/yr, means \(money(row.means)), surplus \(money(row.gap)), savings rate \(rate)"
            }
            return Computed(name: q.name, total: multi.averageAnnualBurn, count: multi.rows.count,
                            groups: groups, transactions: [], isMoney: true, details: details)
        }

        let period: ReportPeriod = q.meansYear.map(ReportPeriod.year) ?? .last12
        let data = CashFlowData(store: store, period: period, owner: q.owner)
        let m = store.meansAnalysis(for: data)

        if q.measure == "stress_test" || q.bonusPercent != nil || q.monthlySpendDelta != nil {
            let frac = (q.bonusPercent ?? 100.0) / 100.0
            let deltaAnnual = (q.monthlySpendDelta ?? 0) * 12.0
            let stressed = m.stressTest(bonusFraction: frac)
            let baseMeans = m.hasCompProfile ? stressed.afterTaxCashComp : data.income
            let adjustedPeriodSpend = max(0, m.periodSpending + deltaAnnual * m.scale)
            let adjustedAnnualBurn = max(0, m.annualizedSpending + deltaAnnual)
            let gap = baseMeans - adjustedPeriodSpend
            let rate = baseMeans > 0.5 ? gap / baseMeans : 0
            let newPortfolio = MeansAnalysis.capitalEquivalent(annualSpend: adjustedAnnualBurn, retirementTaxRate: p.retirementTaxRate, withdrawalRate: p.withdrawalRate)
            let oldPortfolio = m.portfolioNeeded(for: .all, retirementTaxRate: p.retirementTaxRate, withdrawalRate: p.withdrawalRate)
            let groups: [(String, Double, Int, Category?)] = [
                ("After-tax means", baseMeans, m.monthSpan, nil),
                ("Ex-tax spending", adjustedPeriodSpend, m.monthSpan, nil),
                (gap >= 0 ? "Surplus" : "Shortfall", abs(gap), m.monthSpan, nil),
            ]
            let details: [String: String] = [
                "stretch": data.title,
                "bonus_percent": "\(Int((frac * 100).rounded()))%",
                "effective_tax_rate": FlowHero.percent(stressed.effectiveTaxRate),
                "after_tax_means": money(baseMeans),
                "adjusted_ex_tax_spending": money(adjustedPeriodSpend),
                "surplus_or_shortfall": money(gap),
                "savings_rate": FlowHero.percent(rate),
                "retirement_portfolio_before": money(oldPortfolio),
                "retirement_portfolio_after": money(newPortfolio),
                "retirement_portfolio_delta": money(newPortfolio - oldPortfolio),
            ]
            return Computed(name: q.name, total: gap, count: m.monthSpan,
                            groups: groups, transactions: [], isMoney: true, details: details)
        }

        // Default: comprehensive summary for the stretch.
        let burnAll = m.annualBurn(for: .all)
        let burnSteady = m.annualBurn(for: .steady)
        let burnExTrips = m.annualBurn(for: .exTrips)
        let portAll = m.portfolioNeeded(for: .all, retirementTaxRate: p.retirementTaxRate, withdrawalRate: p.withdrawalRate)
        let portSteady = m.portfolioNeeded(for: .steady, retirementTaxRate: p.retirementTaxRate, withdrawalRate: p.withdrawalRate)
        let coverage = m.investmentCoverageRate(forBurn: burnAll)
        var groups: [(String, Double, Int, Category?)] = [
            ("Ex-tax living cost", m.periodSpending, m.monthSpan, nil),
            ("Steady burn (ex-trips & one-offs)", m.periodSteady, m.monthSpan, nil),
        ]
        if m.hasCompProfile {
            groups.insert(("After-tax cash comp", m.afterTaxCashComp, m.monthSpan, nil), at: 0)
            groups.append(("Cash comp surplus", m.cashCompGap, m.monthSpan, nil))
        } else if data.income > 0.5 {
            groups.insert(("Earned pay", data.income, m.monthSpan, nil), at: 0)
        }
        var details: [String: String] = [
            "stretch": data.title,
            "ex_tax_annual_burn": money(burnAll),
            "ex_tax_monthly_burn": money(burnAll / 12),
            "steady_annual_burn": money(burnSteady),
            "ex_trips_annual_burn": money(burnExTrips),
            "one_offs_in_stretch": money(m.periodOneOffs),
            "retirement_portfolio_all": money(portAll),
            "retirement_portfolio_steady": money(portSteady),
            "investment_payouts_after_tax_annual": money(m.annualizedAfterTaxInvestments),
            "investment_coverage_rate": FlowHero.percent(coverage),
        ]
        if m.hasCompProfile {
            details["after_tax_cash_comp"] = money(m.afterTaxCashComp)
            details["cash_comp_effective_tax_rate"] = FlowHero.percent(m.cashCompBreakdown.effectiveRate)
            details["cash_comp_surplus"] = money(m.cashCompGap)
            details["cash_comp_savings_rate"] = FlowHero.percent(m.cashCompSavingsRate)
            details["cash_available_to_invest"] = money(m.cashAvailableToInvestTotal)
            details["actually_invested"] = money(m.measuredInvested)
        }
        return Computed(name: q.name, total: m.hasCompProfile ? m.cashCompGap : m.periodSpending, count: m.monthSpan,
                        groups: groups, transactions: [], isMoney: true, details: details)
    }

    /// The same computing, over what was inside the orders.
    @MainActor
    private static func computeItems(_ q: Query, store: BudgetStore) -> Computed {
        let words = (q.item ?? "").lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { PlacesView.squeeze(String($0)) }.filter { $0.count >= 2 }
        let matches = store.orderRows.filter { row in
            guard row.item.cents > 0 else { return false }
            if let from = q.from, row.date < from { return false }
            if let to = q.to, row.date > to { return false }
            if !q.kinds.isEmpty, !q.kinds.contains(row.kind) { return false }
            if let who = q.who, !(row.item.who?.localizedCaseInsensitiveContains(who) ?? false) { return false }
            if let lo = q.minAmount, Double(row.net) / 100 < lo { return false }
            if let hi = q.maxAmount, Double(row.net) / 100 > hi { return false }
            // Every word asked for has to be somewhere in the name, the listing or the kind.
            return words.allSatisfy { row.haystack.contains($0) || ($0.hasSuffix("s") && row.haystack.contains(String($0.dropLast()))) }
        }
        let value = { (row: BudgetStore.OrderRow) in Double(row.net) / 100 }
        let total = matches.reduce(0) { $0 + value($1) }
        func key(_ row: BudgetStore.OrderRow) -> (sort: String, label: String)? {
            switch q.groupBy {
            case "kind", "category": return (row.kind, row.kind)
            case "item", "place": return (row.name.lowercased(), row.name)
            case "month": return (row.month.key, row.month.title)
            case "year": return (String(row.month.year), String(row.month.year))
            case "who", "account": return row.item.who.map { ($0, $0) }
            default: return nil
            }
        }
        var groups: [(sort: String, label: String, value: Double, count: Int)] = []
        var index: [String: Int] = [:]
        if q.groupBy != "none" {
            for row in matches {
                guard let k = key(row) else { continue }
                if let i = index[k.sort] { groups[i].value += value(row); groups[i].count += 1 }
                else { index[k.sort] = groups.count; groups.append((k.sort, k.label, value(row), 1)) }
            }
            let chronological = ["month", "year"].contains(q.groupBy)
            groups.sort { chronological ? $0.sort < $1.sort : (q.measure == "count" ? ($0.count, $0.value) > ($1.count, $1.value) : $0.value > $1.value) }
            groups = chronological ? Array(groups.suffix(40)) : Array(groups.prefix(q.top))
        }
        // Asked about one thing: when it was bought matters more than which time cost most.
        let listed = q.item != nil ? matches.sorted { $0.date > $1.date } : matches.sorted { $0.net > $1.net }
        return Computed(name: q.name, total: q.measure == "count" ? Double(matches.count) : total, count: matches.count,
                        groups: groups.map { ($0.label, q.measure == "count" ? Double($0.count) : $0.value, $0.count, nil) },
                        transactions: [], isMoney: q.measure != "count",
                        items: Array(listed.prefix(q.measure == "list" || q.groupBy == "none" ? q.top : 0)), ofItems: true)
    }

    @MainActor
    private static func compute(_ q: Query, store: BudgetStore) -> Computed {
        if q.source == "means" { return computeMeans(q, store: store) }
        if q.source == "items", !store.orderRows.isEmpty { return computeItems(q, store: store) }
        let tripIDs: Set<UUID>? = q.trip.flatMap { name in
            store.stories.first { $0.name.localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains($0.name) }
        }.map { Set($0.entryIDs) }
        let storyOf: [UUID: String] = q.groupBy == "trip"
            ? Dictionary(store.stories.flatMap { s in s.entryIDs.map { ($0, s.name) } }, uniquingKeysWith: { a, _ in a }) : [:]
        // Money coming in is stored as negative; show income, investment-income and "in" questions as positive amounts.
        let incomeCategories: Set<Category> = [.income, .investmentIncome]
        let onlyIncomeCategories = !q.categories.isEmpty && q.categories.allSatisfy(incomeCategories.contains)
        let flip = q.lane == "income" || q.direction == "in" || (onlyIncomeCategories && q.direction != "out")
        let matches = store.transactions.filter { t in
            if !q.categories.isEmpty { guard q.categories.contains(t.category) else { return false } }
            else {
                switch q.lane {
                case "income": guard t.isIncome else { return false }
                case "investments": guard t.lane == .investments else { return false }
                case "taxes": guard t.lane == .taxes else { return false }
                case "transfers": guard t.lane == .transfers else { return false }
                // Exclude internal transfers/card payments from "all" so credit card spending isn't double-counted.
                case "all": guard t.lane != .transfers else { return false }
                default: guard t.countsAsSpending else { return false }
                }
            }
            if let from = q.from, t.date < from { return false }
            if let to = q.to, t.date > to { return false }
            if let p = q.place, !(t.merchant.localizedCaseInsensitiveContains(p) || t.description.localizedCaseInsensitiveContains(p) || (t.note?.localizedCaseInsensitiveContains(p) ?? false)) { return false }
            if let a = q.account, !(t.account.localizedCaseInsensitiveContains(a) || Redactor.accountLabel(t.account).localizedCaseInsensitiveContains(a)) { return false }
            if let o = q.owner, !store.matchesOwner(t.accountID, o) { return false }
            if let ids = tripIDs, !ids.contains(t.id) { return false }
            if q.trip != nil, tripIDs == nil { return false }
            if q.direction == "out", t.amount <= 0 { return false }
            if q.direction == "in", t.amount >= 0 { return false }
            if let lo = q.minAmount, abs(t.amount) < lo { return false }
            if let hi = q.maxAmount, abs(t.amount) > hi { return false }
            return true
        }
        let value = { (t: Transaction) in flip ? -t.amount : t.amount }
        let total = matches.reduce(0) { $0 + value($1) }

        let calendar = Calendar.current
        let weekdays = calendar.weekdaySymbols
        func key(_ t: Transaction) -> (sort: String, label: String)? {
            switch q.groupBy {
            case "category": return (t.category.rawValue, t.category.displayName)
            case "place": return (t.merchant.lowercased(), t.merchant)
            case "month": return (t.month.key, t.month.title)
            case "week":
                let start = calendar.dateInterval(of: .weekOfYear, for: t.date)?.start ?? t.date
                return (DateParsing.iso.string(from: start), "Week of " + start.formatted(.dateTime.month(.abbreviated).day()))
            case "day_of_week":
                let d = calendar.component(.weekday, from: t.date)
                return (String(d), weekdays[d - 1])
            case "account": return (t.account, Redactor.accountLabel(t.account))
            case "owner":
                let who = store.owner(of: t.accountID) ?? "Unassigned"
                return (who.lowercased(), who)
            case "trip": return storyOf[t.id].map { ($0, $0) }
            default: return nil
            }
        }
        var groups: [(sort: String, label: String, value: Double, count: Int, category: Category?)] = []
        if q.groupBy != "none" {
            var index: [String: Int] = [:]
            for t in matches {
                guard let k = key(t) else { continue }
                if let i = index[k.sort] { groups[i].value += value(t); groups[i].count += 1 }
                else {
                    index[k.sort] = groups.count
                    groups.append((k.sort, k.label, value(t), 1, ["category", "place"].contains(q.groupBy) ? t.category : nil))
                }
            }
            let chronological = ["month", "week", "day_of_week"].contains(q.groupBy)
            groups.sort { chronological ? $0.sort < $1.sort : (q.measure == "count" ? $0.count > $1.count : $0.value > $1.value) }
            if !chronological { groups = Array(groups.prefix(q.top)) } else { groups = Array(groups.suffix(40)) }
        }
        let fromMonth = q.from.map(Month.init(date:))
        let toMonth = q.to.map(Month.init(date:))
        let coveredMonths = store.months.filter { m in
            (fromMonth.map { m >= $0 } ?? true) && (toMonth.map { m <= $0 } ?? true)
        }.count
        let monthsInRange = max(1, coveredMonths > 0 ? coveredMonths : Set(matches.map(\.month)).count)
        let isMoney = q.measure != "count"
        let isAverage = q.measure == "average"
        let averageGroups = isAverage && !["month", "week"].contains(q.groupBy)
        let shownTotal = isAverage ? total / Double(monthsInRange) : (q.measure == "count" ? Double(matches.count) : total)
        return Computed(name: q.name, total: shownTotal, count: matches.count,
                        groups: groups.map { ($0.label, q.measure == "count" ? Double($0.count) : (averageGroups ? $0.value / Double(monthsInRange) : $0.value), $0.count, $0.category) },
                        transactions: Array(matches.sorted { abs($0.amount) > abs($1.amount) }.prefix(q.measure == "list" || q.groupBy == "none" ? q.top : 0)),
                        isMoney: isMoney, flip: flip, isAverage: isAverage)
    }

    private static func describe(_ c: Computed) -> [String: Any] {
        let money = { (v: Double) in Money.format(v) }
        let totalKey = c.isMoney ? (c.isAverage ? "monthly_average" : "total") : "count"
        var out: [String: Any] = ["name": c.name, "transactions_matched": c.count,
                                  totalKey: c.isMoney ? money(c.total) : String(Int(c.total))]
        if !c.groups.isEmpty {
            out["groups"] = c.groups.map { ["label": $0.label, "value": c.isMoney ? money($0.value) : String(Int($0.value)), "charges": $0.count] as [String: Any] }
        }
        if !c.items.isEmpty {
            out["from"] = "the order history (items ordered, after refunds; not card charges)"
            out["items"] = c.items.prefix(15).map {
                ["date": $0.date.formatted(.dateTime.month(.wide).day().year()), "item": $0.name, "amount": money(Double($0.net) / 100),
                 "kind": $0.kind, "ordered_by": $0.item.who ?? ""] as [String: Any]
            }
        }
        if !c.transactions.isEmpty {
            out["largest_transactions"] = c.transactions.prefix(15).map {
                let signed = c.flip ? -$0.amount : $0.amount
                return ["date": $0.date.formatted(.dateTime.month(.wide).day().year()), "place": $0.merchant, "amount": money(signed),
                        "direction": $0.amount < 0 ? "in (refund/credit)" : "out", "category": $0.category.displayName] as [String: Any]
            }
        }
        if !c.details.isEmpty {
            out["details"] = c.details
        }
        return out
    }

    // MARK: The whole exchange

    @MainActor
    static func answer(_ question: String, history: [Turn], store: BudgetStore) async -> (Answer, Turn)? {
        guard CloudAI.isEnabled, let first = store.months.first, let last = store.months.last else { return nil }
        var conversation = ""
        for turn in history.suffix(4) {
            conversation += "Earlier question: \(turn.question)\nFigures you asked for: \(turn.plan)\nYour answer: \(turn.answer)\n\n"
        }
        let system = planPrompt(store: store)
        let ask = conversation + "Question: \(question)"
        let planReply = await Timeout.run(45) {
            try? await CloudAI.complete(job: "Answering questions", system: system, user: ask, json: true, maxTokens: 6_000, timeout: 40)
        }
        guard let planReply, let plan = CloudAI.object(from: planReply) else { return nil }
        // Not a question but an instruction ("file Blue Door under Dining"): say what would change and offer to do it.
        if let raw = plan["action"] as? [String: Any] {
            let action = ChatAction(raw, store: store)
            var answer = Answer(question: question, query: SpendingQuery(from: first, to: last),
                                headline: action?.proposal ?? "I couldn't work out which payee you meant. Try its name as it appears on the Payees page.", rows: [])
            answer.action = action
            return (answer, Turn(question: question, plan: String(planReply.prefix(600)), answer: answer.headline))
        }
        guard let wanted = plan["queries"] as? [[String: Any]], !wanted.isEmpty else { return nil }
        let queries = wanted.prefix(6).map(Query.init)
        let results = queries.map { compute($0, store: store) }
        let shownName = plan["show"] as? String
        let shown = results.first { $0.name == shownName } ?? results.first { !$0.groups.isEmpty } ?? results[0]

        // Step 3: the write-up, from these figures only.
        let facts = results.map { describe($0) }
        var payload: [String: Any] = ["figures": facts]
        if let meansPayload = meansSummary(store: store) {
            payload["means_summary"] = meansPayload
        }
        let factsText = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        // What the person has written about places and charges: context for the wording, never a source of amounts.
        let notes = store.allNotes(limit: 25)
        let notesText = notes.isEmpty ? "" : "\n\nNotes the person wrote (context only; take no dollar amounts from them):\n" + notes.joined(separator: "\n")
        let writer = """
        You are the voice of Spendthrift, a friendly personal spending app. Reply with JSON only: \
        {"answer": "...", "followups": ["...", "..."]}.
        answer: one to three plain sentences answering the question, like a sharp friend who has looked at the numbers. \
        Lead with the answer. Use ONLY the figures provided. Copy every dollar amount exactly as written, cents included; \
        never round, add, subtract or work out a percentage yourself. To compare two things, state both amounts. If the \
        figures show nothing matched, say so simply and suggest what to try. No lists, no headings, no emoji. \
        Figures marked as from the order history are things that were ordered: say "ordered" or "bought", not \
        "charged", and give the date when the question is about when.
        followups: two short, natural follow-up questions the person might want to ask next based on this answer \
        (each under 52 characters, no dollar amounts, no percentages).
        """
        let conversationText = conversation
        let rawWritten = await Timeout.run(45) {
            try? await CloudAI.complete(job: "Answering questions", system: writer, user: "\(conversationText)Question: \(question)\n\nFigures computed by the app:\n\(factsText)\(notesText)",
                                        json: true, maxTokens: 4_000, temperature: 0.3, timeout: 40)
        }?.trimmingCharacters(in: .whitespacesAndNewlines)

        var parsedAnswer: String?
        var followups: [String] = []
        if let rawWritten, let obj = CloudAI.object(from: rawWritten), let text = obj["answer"] as? String {
            parsedAnswer = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let list = obj["followups"] as? [String] {
                followups = list
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && $0.count <= 58 && Self.dollarAmounts(in: $0).isEmpty && Self.percentages(in: $0).isEmpty }
                    .prefix(2)
                    .map { $0 }
            }
        } else {
            parsedAnswer = rawWritten
        }

        // Every dollar amount and percentage in the answer must be one the app computed.
        var headline = parsedAnswer ?? ""
        if headline.isEmpty || !Self.numbersAreGrounded(headline, in: factsText) {
            headline = shown.count == 0 ? "I didn't find anything that matches."
                : (shown.isMoney ? "\(shown.name): \(Money.format(shown.total))\(shown.isAverage ? " a month" : "") across \(shown.count) \(shown.count == 1 ? "charge" : "charges")."
                                 : "\(shown.name): \(Int(shown.total)).")
        }

        var rows: [(label: String, detail: String, value: String, category: Category?)] = []
        var bars: [ChartBar] = []
        if !shown.groups.isEmpty {
            rows = shown.groups.prefix(12).map { g in
                (g.label, shown.ofItems ? (g.count == 1 ? "1 item" : "\(g.count) items") : (g.count == 1 ? "1 charge" : "\(g.count) charges"), shown.isMoney ? Money.format(g.value) : String(Int(g.value)), g.category)
            }
            if shown.groups.count >= 2, (plan["chart"] as? String) != "none" {
                bars = shown.groups.prefix(24).map { ChartBar(label: $0.label, value: $0.value, category: $0.category) }
            }
        } else if !shown.items.isEmpty {
            rows = shown.items.prefix(10).map {
                ($0.name, [$0.date.formatted(.dateTime.month(.abbreviated).day().year()), $0.item.who].compactMap { $0 }.joined(separator: " · "),
                 Money.format(Double($0.net) / 100), nil)
            }
        } else {
            rows = shown.transactions.prefix(10).map {
                ($0.merchant, $0.date.formatted(.dateTime.month(.abbreviated).day().year()), Money.format(shown.flip ? -$0.amount : $0.amount), $0.category)
            }
        }
        var answer = Answer(question: question, query: SpendingQuery(from: first, to: last), headline: headline, rows: rows)
        answer.chart = bars
        answer.chartIsLine = (plan["chart"] as? String) == "line"
        answer.understood = queries.map(\.name).joined(separator: " · ")
        answer.followups = followups
        return (answer, Turn(question: question, plan: String(planReply.prefix(1_500)), answer: headline))
    }

    /// Compact code-computed Means & Retirement summary (last 12 months) so Ask can answer
    /// living-within-means, after-tax cash comp, and retirement burn questions without doing math.
    @MainActor
    private static func meansSummary(store: BudgetStore) -> [String: Any]? {
        guard let period = ReportData.periods(for: store).first(where: { $0 == .last12 }) ?? ReportData.periods(for: store).first else { return nil }
        let data = CashFlowData(store: store, period: period)
        guard data.monthSpan > 0 else { return nil }
        let m = store.meansAnalysis(for: data)
        let p = store.compProfile ?? CompProfile()
        let money = { (v: Double) in Money.format(v) }
        var out: [String: Any] = [
            "stretch": data.title,
            "ex_tax_annual_living_cost": money(m.annualizedSpending),
            "ex_tax_monthly_living_cost": money(m.annualizedSpending / 12),
            "steady_annual_burn_ex_trips_and_one_offs": money(m.annualizedSteady),
            "one_offs_in_stretch": money(m.periodOneOffs),
            "retirement_pre_tax_income_needed": money(m.preTaxIncomeNeeded(for: .all, retirementTaxRate: p.retirementTaxRate)),
            "retirement_portfolio_needed": money(m.portfolioNeeded(for: .all, retirementTaxRate: p.retirementTaxRate, withdrawalRate: p.withdrawalRate)),
            "retirement_portfolio_steady": money(m.portfolioNeeded(for: .steady, retirementTaxRate: p.retirementTaxRate, withdrawalRate: p.withdrawalRate)),
            "investment_coverage_rate": FlowHero.percent(m.investmentCoverageRate(forBurn: m.annualizedSpending)),
            "retirement_tax_rate": FlowHero.percent(p.retirementTaxRate),
            "withdrawal_rate": String(format: "%.1f%%", p.withdrawalRate * 100),
        ]
        if m.hasCompProfile {
            out["after_tax_cash_comp"] = money(m.afterTaxCashComp)
            out["after_tax_base"] = money(m.afterTaxBase)
            out["after_tax_bonus"] = money(m.afterTaxBonus)
            out["cash_comp_effective_tax_rate"] = FlowHero.percent(m.cashCompBreakdown.effectiveRate)
            out["cash_comp_surplus"] = money(m.cashCompGap)
            out["cash_comp_savings_rate"] = FlowHero.percent(m.cashCompSavingsRate)
            out["estimated_cash_available_to_invest"] = money(m.cashAvailableToInvestTotal)
            if m.hasEquity {
                out["after_tax_total_comp_with_equity"] = money(m.afterTaxTotalComp)
            }
        }
        return out
    }

    private static let dollarRE = try! NSRegularExpression(
        pattern: #"(?:[-−]?(?:[\$£€¥₹]\s?|(?:USD|EUR|GBP|CAD|AUD|CHF)\s+)[\d,]*\d(?:\.\d+)?(?:\s?(?:[kKmMbB]\b|(?:thousand|million|billion)\b))?|\b[-−]?[\d,]*\d(?:\.\d+)?\s+(?:dollars|euros|pounds)\b)"#,
        options: .caseInsensitive)
    private static let percentRE = try! NSRegularExpression(pattern: #"\b\d+(?:\.\d+)?%"#)

    /// Currency amounts in a piece of text (including sign, decimals, non-USD symbols, and scale suffixes like "$500k").
    static func dollarAmounts(in text: String) -> [String] {
        dollarRE.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    /// Percentage tokens ("24%", "12.5%") in a piece of text.
    static func percentages(in text: String) -> [String] {
        percentRE.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    /// True when every dollar amount and every percentage in `text` appears verbatim in `facts`.
    static func numbersAreGrounded(_ text: String, in facts: String) -> Bool {
        let allowedDollars = Set(dollarAmounts(in: facts))
        guard dollarAmounts(in: text).allSatisfy(allowedDollars.contains) else { return false }
        let allowedPercents = Set(percentages(in: facts))
        return percentages(in: text).allSatisfy(allowedPercents.contains)
    }
}


/// A change the person asked for in words. The app says what it would do and waits for a yes:
/// nothing is altered by a sentence alone.
enum ChatAction: Hashable {
    case file(payee: String, category: Category, was: Category?)
    case rename(payee: String, to: String)
    case combine(payee: String, into: String)

    @MainActor
    init?(_ raw: [String: Any], store: BudgetStore) {
        func text(_ key: String) -> String? { (raw[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        guard let payee = text("payee").flatMap({ Self.payee(matching: $0, in: store) }) else { return nil }
        switch text("type") {
        case "file":
            guard let wanted = text("category"),
                  let category = Category.pickable.first(where: { $0.rawValue.caseInsensitiveCompare(wanted) == .orderedSame || $0.displayName.caseInsensitiveCompare(wanted) == .orderedSame })
                    ?? Category.pickable.first(where: { $0.rawValue.localizedCaseInsensitiveContains(wanted) }) else { return nil }
            self = .file(payee: payee, category: category, was: store.charges(at: payee).first?.category)
        case "rename":
            guard let name = text("name") else { return nil }
            self = .rename(payee: payee, to: name)
        case "combine":
            guard let into = text("into").flatMap({ Self.payee(matching: $0, in: store) }), into != payee else { return nil }
            self = .combine(payee: payee, into: into)
        default: return nil
        }
    }

    /// The payee the person most likely meant: the same letters, or the shortest name containing them.
    @MainActor
    static func payee(matching typed: String, in store: BudgetStore) -> String? {
        let wanted = PlacesView.squeeze(typed)
        guard wanted.count >= 3 else { return nil }
        let names = store.allPayeeNames
        if let exact = names.first(where: { PlacesView.squeeze($0) == wanted }) { return exact }
        return names.filter { PlacesView.squeeze($0).contains(wanted) }.min { ($0.count, $0) < ($1.count, $1) }
    }

    /// What would happen, said before it does.
    @MainActor
    var proposal: String {
        let store = BudgetStore.shared
        func charges(_ payee: String) -> String { let n = store.charges(at: payee).count; return n == 1 ? "its one charge" : "all \(n) of its charges" }
        switch self {
        case .file(let payee, let category, let was):
            return "File \(payee) under \(category.displayName)? That moves \(charges(payee))\(was.map { " from \($0.displayName)" } ?? "")."
        case .rename(let payee, let name): return "Rename \(payee) to \(name)? It keeps \(charges(payee))."
        case .combine(let payee, let into): return "Treat \(payee) and \(into) as one payee, called \(into)? \(payee) brings \(charges(payee))."
        }
    }

    /// What each payee record was before an action, so that Undo puts back exactly those records and nothing else.
    struct Snapshot {
        var records: [String: (name: String, category: Category?, source: MerchantInfo.Source, confirmed: Bool)] = [:]
        /// Charges that had a category of their own, and what it was.
        var overrides: [UUID: Category] = [:]
    }
    @MainActor private static var snapshots: [ChatAction: Snapshot] = [:]
    @MainActor private static var snapshotOrder: [ChatAction] = []

    @MainActor
    private static func storeSnapshot(_ snapshot: Snapshot, for action: ChatAction) {
        if snapshots[action] == nil { snapshotOrder.append(action) }
        snapshots[action] = snapshot
        while snapshotOrder.count > 20 {
            let oldest = snapshotOrder.removeFirst()
            snapshots[oldest] = nil
        }
    }

    @MainActor
    private static func removeSnapshot(for action: ChatAction) {
        snapshots[action] = nil
        snapshotOrder.removeAll { $0 == action }
    }

    /// Does it, and says what was done.
    @MainActor
    func perform() -> String {
        let store = BudgetStore.shared
        let keys = Set(store.charges(at: payee).map(\.merchantKey))
        // The payee may have been combined or renamed since the question was put: say so, and change nothing.
        guard !keys.isEmpty else { return "I can't find \(payee) any more (it may have been combined with another payee), so nothing was changed." }
        Self.removeSnapshot(for: self)
        var snapshot = Snapshot()
        for key in keys {
            if let info = store.library.merchants[key] { snapshot.records[key] = (info.name, info.category, info.source, info.confirmed) }
        }
        for entry in store.library.entries where keys.contains(entry.merchantKey) { if let own = entry.override { snapshot.overrides[entry.id] = own } }
        switch self {
        case .file(_, let category, _):
            Self.storeSnapshot(snapshot, for: self)
            for key in keys { store.setCategory(category, forPlace: key) }
            return "Done. \(payee) is filed under \(category.displayName)."
        case .rename(_, let name):
            Self.storeSnapshot(snapshot, for: self)
            for key in keys { store.renamePlace(key, to: name) }
            return "Done. \(payee) is now \(name)."
        case .combine(_, let into):
            guard !store.charges(at: into).isEmpty else { return "I can't find \(into) any more, so nothing was changed." }
            store.combinePlaces(payee, into: into)
            return "Done. \(payee) is part of \(into)."
        }
    }

    private var payee: String {
        switch self {
        case .file(let payee, _, _), .rename(let payee, _), .combine(let payee, _): payee
        }
    }

    /// Puts it back, where that is possible: the records the action changed, each as it was.
    @MainActor
    var undo: (() -> String)? {
        guard let snapshot = Self.snapshots[self] else { return nil }
        switch self {
        case .file:
            return {
                let store = BudgetStore.shared
                for (key, before) in snapshot.records where store.library.merchants[key] != nil {
                    store.library.merchants[key]?.category = before.category
                    store.library.merchants[key]?.source = before.source
                    store.library.merchants[key]?.confirmed = before.confirmed
                }
                for i in store.library.entries.indices { if let own = snapshot.overrides[store.library.entries[i].id] { store.library.entries[i].override = own } }
                store.changed()
                Self.removeSnapshot(for: self)
                return "Put back."
            }
        case .rename(let payee, _):
            return {
                let store = BudgetStore.shared
                // Only the records this renamed: another payee that happened to have the new name is left alone.
                for (key, before) in snapshot.records where store.library.merchants[key] != nil {
                    store.library.merchants[key]?.name = before.name
                    store.library.merchants[key]?.source = before.source
                    store.library.merchants[key]?.confirmed = before.confirmed
                }
                store.changed()
                Self.removeSnapshot(for: self)
                return "It is \(payee) again."
            }
        case .combine: return nil
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
