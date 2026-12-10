import Foundation

/// What repeats: bills and subscriptions, found by looking at when and how much each payee charged.
/// Pure: transactions in, findings out, so it can be checked without a window.
enum RecurringEngine {
    enum Cadence: Int, CaseIterable, Hashable {
        case weekly, monthly, quarterly, yearly

        var perYear: Double { [52, 12, 4, 1][rawValue] }
        /// "every month"
        var every: String { ["every week", "every month", "every quarter", "every year"][rawValue] }
        var title: String { ["Weekly", "Monthly", "Quarterly", "Yearly"][rawValue] }

        /// The cadence a median gap of this many days belongs to, if any.
        static func of(medianGap days: Double) -> Cadence? {
            switch days {
            case 5...9: .weekly
            case 26...35: .monthly
            case 85...100: .quarterly
            case 350...380: .yearly
            default: nil
            }
        }
    }

    struct Charge: Hashable {
        let date: Date
        let amount: Double
    }

    struct Recurring: Identifiable, Hashable {
        var id: String { merchant }
        let merchant: String
        let merchantKey: String
        let category: Category
        let cadence: Cadence
        /// The latest charge.
        let amount: Double
        let yearly: Double
        let first: Date
        let last: Date
        /// When the next charge is due; nil once it has stopped.
        let next: Date?
        let history: [Charge]
        let chargeIDs: [UUID]
        let isActive: Bool
        /// How much more the latest charge is than the first, when it crept up steadily; else 0.
        let creep: Double
        var extraPerYear: Double { creep * cadence.perYear }
        /// Active, costly, long-running and the kind of thing people forget they pay for.
        let isForgotten: Bool
        var count: Int { history.count }
    }

    /// The gap, in whole days, between two dates.
    private static func days(from a: Date, to b: Date) -> Double { (b.timeIntervalSince(a) / 86_400).rounded() }

    private static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// Payees charged on a steady rhythm, for about the same amount.
    /// `minCharges` is how many charges a weekly, monthly or quarterly one needs (a yearly one needs two).
    static func find(in transactions: [Transaction], asOf: Date, minCharges: Int = 3) -> [Recurring] {
        let cal = Calendar.current
        var byPayee: [String: [Transaction]] = [:]
        for t in transactions where t.countsAsSpending && t.amount > 0 { byPayee[t.merchant, default: []].append(t) }
        var found: [Recurring] = []
        for (merchant, charges) in byPayee where charges.count >= 2 {
            let sorted = charges.sorted { $0.date < $1.date }
            // Same-day charges are one payment.
            var history: [Charge] = [], ids: [UUID] = []
            for t in sorted {
                ids.append(t.id)
                if let end = history.last, abs(t.date.timeIntervalSince(end.date)) < 43_200 {
                    history[history.count - 1] = Charge(date: end.date, amount: end.amount + t.amount)
                } else {
                    history.append(Charge(date: t.date, amount: t.amount))
                }
            }
            guard history.count >= 2 else { continue }
            let gaps = zip(history, history.dropFirst()).map { days(from: $0.date, to: $1.date) }
            let gap = median(gaps)
            guard let cadence = Cadence.of(medianGap: gap) else { continue }
            guard history.count >= (cadence == .yearly ? 2 : minCharges) else { continue }
            let steady = gaps.filter { abs($0 - gap) <= gap * 0.2 }.count
            guard Double(steady) >= Double(gaps.count) * 0.7 else { continue }

            let amounts = history.map(\.amount)
            let typical = median(amounts)
            let similar = amounts.allSatisfy { abs($0 - typical) <= typical * 0.25 }
            // A price that climbs step by step is still the same bill.
            let rising = zip(amounts, amounts.dropFirst()).allSatisfy { $1 >= $0 * 0.99 } && amounts.last! <= amounts.first! * 1.6
            guard similar || rising else { continue }
            if cadence == .yearly, history.count == 2, max(amounts[0], amounts[1]) > min(amounts[0], amounts[1]) * 1.25 { continue }

            let latest = sorted.last!
            let last = history.last!
            let active = last.date.addingTimeInterval(gap * 1.6 * 86_400) >= asOf
            var next: Date?
            if active {
                let step: (Date) -> Date = { from in
                    switch cadence {
                    case .weekly: cal.date(byAdding: .day, value: 7, to: from) ?? from.addingTimeInterval(7 * 86_400)
                    case .monthly: cal.date(byAdding: .month, value: 1, to: from) ?? from.addingTimeInterval(30 * 86_400)
                    case .quarterly: cal.date(byAdding: .month, value: 3, to: from) ?? from.addingTimeInterval(91 * 86_400)
                    case .yearly: cal.date(byAdding: .year, value: 1, to: from) ?? from.addingTimeInterval(365 * 86_400)
                    }
                }
                let today = cal.startOfDay(for: asOf)
                var due = step(last.date)
                for _ in 0..<60 where due < today { due = step(due) }
                next = due
            }

            let first = history[0]
            let ratio = first.amount > 0 ? last.amount / first.amount : 0
            let lastThree = amounts.suffix(3)
            let creep = (1.03...1.5).contains(ratio) && lastThree.allSatisfy({ $0 >= first.amount }) ? last.amount - first.amount : 0
            let yearly = last.amount * cadence.perYear
            let months = days(from: first.date, to: last.date) / 30.4
            let forgotten = active && yearly >= 60 && months >= 11.5 && (latest.category == .subscriptions || latest.category == .entertainment)

            found.append(Recurring(merchant: merchant, merchantKey: latest.merchantKey, category: latest.category, cadence: cadence,
                                   amount: last.amount, yearly: yearly, first: first.date, last: last.date, next: next,
                                   history: history, chargeIDs: ids, isActive: active, creep: creep, isForgotten: forgotten))
        }
        return found.sorted { $0.yearly != $1.yearly ? $0.yearly > $1.yearly : $0.merchant < $1.merchant }
    }
}

/// A grounded two-sentence audit of repeating bills & subscriptions: combined annual creep,
/// overlapping services in the same category, forgotten subscriptions, and recently cancelled savings.
enum RecurringBrief {
    struct Payload: Hashable {
        let basis: String
        let facts: [String]
        let fallback: String
    }

    static let system = """
        You are the voice of Spendthrift, a personal money app. You are given exact facts about a household's \
        repeating bills and subscriptions. Write a sharp, warm two-sentence audit (at most 45 words): point out \
        what is creeping up in price, any cluster of overlapping subscriptions in the same category, or long-running \
        ones worth a second look. Name specific payees from the facts so the person can click them.
        Use ONLY the figures given. Copy every dollar amount verbatim; never round, add, subtract or invent numbers. \
        Speak to the person as "you". Plain English, dry and warm. No lists, no headings, no exclamation marks.
        """

    static func build(active: [RecurringEngine.Recurring], ended: [RecurringEngine.Recurring], asOfLabel: String?) -> Payload {
        let money = { (v: Double) in Money.format(v, cents: false) }
        let total = active.reduce(0) { $0 + $1.yearly }
        let creeping = active.filter { $0.creep > 0 }.sorted { $0.extraPerYear > $1.extraPerYear }
        let creepTotal = creeping.reduce(0) { $0 + $1.extraPerYear }
        let forgotten = active.filter(\.isForgotten).sorted { $0.yearly > $1.yearly }
        let endedTotal = ended.reduce(0) { $0 + $1.yearly }

        // Overlapping categories (2+ active bills in Subscriptions, Entertainment, or Health & Fitness).
        let overlapCats: Set<Category> = [.subscriptions, .entertainment, .health]
        let clusters = Dictionary(grouping: active.filter { overlapCats.contains($0.category) }, by: \.category)
            .filter { $0.value.count >= 2 }
            .map { (category: $0.key, items: $0.value.sorted { $0.yearly > $1.yearly }, total: $0.value.reduce(0) { $0 + $1.yearly }) }
            .sorted { $0.total > $1.total }

        var facts: [String] = [
            (asOfLabel.map { "As of \($0): " } ?? "")
                + "\(active.count) active repeating charges totaling \(money(total)) a year (\(money(total / 12)) a month)."
        ]
        if let biggest = active.first {
            facts.append("Largest repeating bill: \(biggest.merchant) at \(money(biggest.yearly)) a year (\(Money.format(biggest.amount)) \(biggest.cadence.every)).")
        }
        if !creeping.isEmpty {
            let top = creeping.prefix(3).map { "\($0.merchant) (+\(money($0.extraPerYear))/yr)" }.joined(separator: ", ")
            facts.append("Price creep: \(creeping.count) \(creeping.count == 1 ? "bill rose" : "bills rose"), adding \(money(creepTotal)) a year: \(top).")
        }
        for cluster in clusters.prefix(2) {
            let names = cluster.items.prefix(4).map(\.merchant).joined(separator: ", ")
            facts.append("\(cluster.category.displayName) cluster: \(cluster.items.count) active (\(money(cluster.total)) a year): \(names).")
        }
        if !forgotten.isEmpty {
            let names = forgotten.prefix(3).map { "\($0.merchant) (\(money($0.yearly))/yr)" }.joined(separator: ", ")
            facts.append("Long-running subscriptions worth a look: \(names).")
        }
        if !ended.isEmpty {
            let topEnded = ended.sorted { $0.yearly > $1.yearly }.prefix(2).map(\.merchant).joined(separator: ", ")
            facts.append("Ended in the last 18 months: \(ended.count) (\(money(endedTotal)) a year no longer charging, including \(topEnded)).")
        }

        // Deterministic offline fallback
        var parts: [String] = []
        if !creeping.isEmpty {
            let names = creeping.prefix(2).map(\.merchant).joined(separator: " and ")
            parts.append("\(creeping.count) \(creeping.count == 1 ? "bill has" : "bills have") crept up in price, adding \(money(creepTotal)) a year, led by \(names).")
        } else if let biggest = active.first {
            parts.append("\(active.count) repeating bills add up to \(money(total)) a year, led by \(biggest.merchant) at \(money(biggest.yearly)).")
        }
        if let cluster = clusters.first {
            let names = cluster.items.prefix(3).map(\.merchant).joined(separator: ", ")
            parts.append("You have \(cluster.items.count) active \(cluster.category.displayName.lowercased()) charges totaling \(money(cluster.total)) a year (\(names)).")
        } else if !forgotten.isEmpty {
            let names = forgotten.prefix(2).map(\.merchant).joined(separator: " and ")
            parts.append("Long-running charges like \(names) may be worth a quick check.")
        } else if !ended.isEmpty {
            parts.append("\(ended.count) \(ended.count == 1 ? "bill" : "bills") worth \(money(endedTotal)) a year stopped charging in the last 18 months.")
        }

        let basis = BudgetStore.basis(of: facts + ["recurring-brief:v1"])
        return Payload(basis: basis, facts: facts, fallback: parts.joined(separator: " "))
    }
}
