import Foundation

/// A few true things about one payee, worked out from its charges and everyone else's: how it
/// ranks, whether it is growing, when it tends to happen. Pure; each is a sentence built from sums.
enum PayeeFacts {
    static func lines(for charges: [Transaction], among all: [Transaction], asOf: Date) -> [String] {
        let spending = charges.filter { $0.countsAsSpending && $0.date <= asOf }
        let spent = spending.filter { $0.amount > 0 }
        guard spent.count >= 3 else { return [] }
        let category = spent.filter { !$0.isOverride }.max(by: { $0.date < $1.date })?.category
            ?? Dictionary(grouping: spent, by: \.category).max(by: { ($0.value.count, $1.key.rawValue) < ($1.value.count, $0.key.rawValue) })?.key
            ?? spent[0].category
        let money = { (v: Double) in Money.format(v, cents: false) }
        var out: [String] = []
        let name = spent[0].merchant

        // Where it stands among payees of its kind, over the last twelve months.
        let from = Calendar.current.date(byAdding: .month, value: -12, to: asOf) ?? asOf
        var totals: [String: Double] = [:]
        for t in all where t.category == category && t.countsAsSpending && t.date > from && t.date <= asOf { totals[t.merchant, default: 0] += t.amount }
        let ranked = totals.filter { $0.value > 0 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
        if ranked.count >= 5, let place = ranked.firstIndex(where: { $0.key == name }), place < 10 {
            let ordinal = ["largest", "second largest", "third largest", "fourth largest", "fifth largest", "sixth largest", "seventh largest", "eighth largest", "ninth largest", "tenth largest"][place]
            out.append("Your \(ordinal) \(category.displayName) payee of the last twelve months, at \(money(ranked[place].value)).")
        }

        // This twelve months against the twelve before (same net basis as above).
        let before = Calendar.current.date(byAdding: .month, value: -24, to: asOf) ?? asOf
        let recentLines = spending.filter { $0.date > from }
        let now = recentLines.reduce(0) { $0 + $1.amount }
        let then = spending.filter { $0.date > before && $0.date <= from }.reduce(0) { $0 + $1.amount }
        if then >= 100, now >= 100, abs(now - then) >= max(100, then * 0.25) {
            out.append(now > then ? "\(money(now)) in the last twelve months, up from \(money(then)) the twelve before."
                                  : "\(money(now)) in the last twelve months, down from \(money(then)) the twelve before.")
        } else if then >= 100, recentLines.isEmpty {
            out.append("Nothing in the last twelve months; \(money(then)) the twelve before.")
        }

        // What a visit costs now against what it used to.
        if spent.count >= 12 {
            let ordered = spent.sorted { $0.date < $1.date }
            let third = ordered.count / 3
            let early = median(ordered.prefix(third).map(\.amount)), late = median(ordered.suffix(third).map(\.amount))
            if early >= 5, late >= early * 1.2, late - early >= 3 {
                out.append("A typical charge is \(Money.format(late)) now. It used to be \(Money.format(early)).")
            }
        }

        // The day of the week it mostly happens.
        if spent.count >= 10 {
            var days = [Int](repeating: 0, count: 8)
            for t in spent { days[Calendar.current.component(.weekday, from: t.date)] += 1 }
            if let top = days.indices.max(by: { days[$0] < days[$1] }), days[top] * 5 >= spent.count * 2 {
                out.append("Mostly on \(Calendar.current.weekdaySymbols[top - 1])s: \(days[top]) of \(spent.count) charges.")
            }
        }
        return out
    }

    private static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}

/// A brief, grounded dossier about one payee: facts compiled purely from the app's sums,
/// a deterministic offline summary, and the system prompt for an optional AI write-up.
enum PayeeDossier {
    struct Payload: Hashable {
        let basis: String
        let facts: [String]
        let fallback: String
    }

    static let system = """
        You are the voice of Spendthrift, a personal money app. You are given exact facts the app worked out about \
        one payee in a household's spending history. Write a candid, perceptive two-sentence dossier (at most 45 words) \
        that captures the real story of this payee: habit vs occasional splurge, whether prices or frequency are rising, \
        refund habits, or how it fits into their trips or orders.
        Use ONLY the figures given. Copy every dollar amount and percentage verbatim; never round, add, subtract or invent \
        any number. Speak to the person as "you". Dry, warm, plain English. No lists, no headings, no exclamation marks.
        """

    static func build(name: String, charges: [Transaction], all: [Transaction],
                      trips: [(name: String, total: Double, during: Bool)],
                      recurring: RecurringEngine.Recurring?,
                      paidWith: [(label: String, share: Double)],
                      topItems: [(name: String, count: Int)],
                      note: String?, asOf: Date) -> Payload {
        let money = { (v: Double) in Money.format(v, cents: false) }
        let totalNet = charges.reduce(0) { $0 + $1.amount }
        let received = totalNet < 0
        let bought = charges.filter { $0.amount > 0 }
        let gross = bought.reduce(0) { $0 + $1.amount }
        let refunded = received ? 0 : max(0, gross - totalNet)
        let visits = refunded > 0.005 ? bought.count : charges.count
        let ordered = charges.sorted { $0.date < $1.date }
        let first = ordered.first?.date ?? asOf
        let last = ordered.last?.date ?? asOf
        let category = bought.last?.category ?? charges.last?.category ?? .other
        let df = Date.FormatStyle.dateTime.month(.abbreviated).year()

        var facts: [String] = [
            "Payee: \(name) (\(category.displayName)).",
            received
                ? "Received \(money(-totalNet)) across \(visits) deposits from \(first.formatted(df)) to \(last.formatted(df))."
                : "Spent \(money(totalNet)) net across \(visits) visits from \(first.formatted(df)) to \(last.formatted(df)), typical charge \(Money.format(gross / Double(max(visits, 1))))."
        ]
        if refunded > 0.5, gross > 0.5 {
            let pct = Int((refunded / gross * 100).rounded())
            facts.append("Refunds: \(money(refunded)) returned out of \(money(gross)) charged (\(pct)%).")
        }
        let factLines = PayeeFacts.lines(for: charges, among: all, asOf: asOf)
        facts.append(contentsOf: factLines)
        if !bought.isEmpty {
            let sketch = PayeeSketch.line(days: bought.map(\.date), trips: Array(repeating: nil, count: bought.count), asOf: asOf)
            if let sketch { facts.append("Rhythm: \(sketch).") }
        }
        if let recurring {
            var line = recurring.isActive
                ? "Repeats \(recurring.cadence.every) at \(Money.format(recurring.amount)) (\(money(recurring.yearly)) a year)."
                : "Used to repeat \(recurring.cadence.every) at \(Money.format(recurring.amount)) but stopped after \(recurring.last.formatted(df))."
            if recurring.creep > 0 {
                line += " Price crept up \(Money.format(recurring.creep)) (\(money(recurring.extraPerYear)) more a year)."
            }
            facts.append(line)
        }
        if !paidWith.isEmpty {
            let split = paidWith.prefix(3).map { "\($0.label) \(Int(($0.share * 100).rounded()))%" }.joined(separator: ", ")
            facts.append("Paid with: \(split).")
        }
        if !trips.isEmpty {
            let names = trips.prefix(3).map { "\($0.name) (\(money($0.total)))" }.joined(separator: ", ")
            facts.append("Appeared on \(trips.count == 1 ? "1 trip" : "\(trips.count) trips"): \(names).")
        }
        if !topItems.isEmpty {
            let items = topItems.prefix(4).map { $0.count > 1 ? "\($0.name) (\($0.count)x)" : $0.name }.joined(separator: ", ")
            facts.append("Most ordered items here: \(items).")
        }
        if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            facts.append("Note the person wrote (context only, take no dollar amounts from this): \(Redactor.scrub(String(note.prefix(160)))).")
        }

        // Deterministic offline fallback built strictly from the exact figures above.
        var fallbackParts: [String] = []
        if let firstFact = factLines.first {
            fallbackParts.append(firstFact)
        } else if received {
            fallbackParts.append("\(name) has paid you \(money(-totalNet)) across \(visits) deposits since \(first.formatted(df)).")
        } else {
            fallbackParts.append("\(money(totalNet)) across \(visits) \(visits == 1 ? "visit" : "visits") since \(first.formatted(df)), averaging \(Money.format(gross / Double(max(visits, 1)))) a visit.")
        }
        if let recurring, recurring.isActive {
            if recurring.creep > 0 {
                fallbackParts.append("It repeats \(recurring.cadence.every) and has crept up by \(Money.format(recurring.creep)) (\(money(recurring.extraPerYear)) more a year).")
            } else {
                fallbackParts.append("It repeats \(recurring.cadence.every) at \(Money.format(recurring.amount)), about \(money(recurring.yearly)) a year.")
            }
        } else if refunded > 0.5, gross > 0.5, Int((refunded / gross * 100).rounded()) >= 15 {
            let pct = Int((refunded / gross * 100).rounded())
            fallbackParts.append("About \(pct)% of what you charged here (\(money(refunded))) came back as refunds.")
        } else if factLines.count >= 2 {
            fallbackParts.append(factLines[1])
        } else if !trips.isEmpty {
            fallbackParts.append("It showed up on \(trips.count == 1 ? trips[0].name : "\(trips.count) trips").")
        }

        let basis = BudgetStore.basis(of: facts + ["dossier:v1"])
        return Payload(basis: basis, facts: facts, fallback: fallbackParts.joined(separator: " "))
    }
}
