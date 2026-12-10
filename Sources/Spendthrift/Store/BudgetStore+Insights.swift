import SwiftUI

/// The daily picture, on-this-day memories and the month's insights.
extension BudgetStore {
    // MARK: - daily picture, insights

    /// Recent purchases for the daily picture: one per place, from the last two weeks of data.
    func recentHighlights() -> [DailyPicture.Highlight] {
        guard let latest = transactions.last(where: { $0.countsAsSpending && $0.amount >= 3 && $0.category != .unsorted && !Self.isBankWords($0.merchant) })?.date else { return [] }
        let cutoff = latest.addingTimeInterval(-14 * 24 * 3600)
        var seen: Set<String> = []
        var out: [DailyPicture.Highlight] = []
        for t in transactions.reversed() {
            if t.date < cutoff { break }
            guard t.countsAsSpending, t.amount >= 3, t.category != .unsorted, !Self.isBankWords(t.merchant) else { continue }
            guard seen.insert(t.merchant).inserted else { continue }
            let visits = charges(at: t.merchant).filter { $0.amount > 0 }.count
            let item = orderDetail(for: t.id)?.items.max(by: { $0.cents < $1.cents })?.name
            out.append(DailyPicture.Highlight(merchant: t.merchant, category: t.category, amount: t.amount, date: t.date,
                                              entry: t.id, visitCount: max(1, visits), orderItem: item))
        }
        return out
    }

    /// What was bought on this day in an earlier year, and on tomorrow's: the subjects of the
    /// daily picture, today's first. Empty until there is more than a year of statements.
    func memoryHighlights(_ now: Date = .now) -> [DailyPicture.Highlight] {
        [now, now.addingTimeInterval(86_400)].compactMap { (day: Date) -> DailyPicture.Highlight? in
            guard let mem = onThisDay(day) else { return nil }
            let t = mem.charge
            let trip = story(containing: t.id).flatMap { $0.kind == .trip ? $0 : nil }
            let visits = charges(at: t.merchant).filter { $0.amount > 0 }.count
            let item = orderDetail(for: t.id)?.items.max(by: { $0.cents < $1.cents })?.name
            return DailyPicture.Highlight(merchant: t.merchant, category: t.category, amount: t.amount, date: t.date,
                                          trip: trip?.name, tripPlace: trip?.place, entry: t.id,
                                          visitCount: max(1, visits), yearsAgo: mem.years, orderItem: item)
        }
    }

    /// Charges from trips of the last two years that would make a good picture: for each trip, its
    /// larger charges at places with a name (not the airline or the card's foreign fee).
    func tripHighlights() -> [DailyPicture.Highlight] {
        guard let latest = transactions.last?.date else { return [] }
        let cutoff = latest.addingTimeInterval(-730 * 86_400)
        var out: [DailyPicture.Highlight] = []
        for story in stories where story.kind == .trip {
            let dull = ["withdrawal", "atm", "fee", "payment", "transfer", "unknown"]
            let charges = transactions(in: story).filter { t in
                t.countsAsSpending && t.amount >= 5 && t.date >= cutoff && t.category != .fees && !dull.contains { t.merchant.lowercased().contains($0) }
            }
            var seen: Set<String> = []
            for t in charges.sorted(by: { $0.amount > $1.amount }) where seen.insert(t.merchant).inserted {
                out.append(DailyPicture.Highlight(merchant: t.merchant, category: t.category, amount: t.amount, date: t.date,
                                                  trip: story.name, tripPlace: story.place, entry: t.id))
                if seen.count >= 4 { break }
            }
        }
        return out
    }

    /// Tells the person, once, about anything new worth knowing in the latest month: a price that
    /// went up, a new repeating charge, what looks like a double charge. Only while they're elsewhere
    /// (the notifier stays quiet when the app is in front), and never the same thing twice.
    func announceNewFindings() {
        guard let latest = months.last else { return }
        var told = Set(UserDefaults.standard.stringArray(forKey: "announcedFindings") ?? [])
        let worth: [Insight.Kind] = [.priceIncrease, .duplicate, .newSubscription, .unusual]
        let fresh = insights(for: latest).filter { worth.contains($0.kind) && !told.contains($0.id) }
        // The first time through (a library just imported), remember everything quietly: nobody
        // wants forty notifications about the past.
        let firstTime = UserDefaults.standard.object(forKey: "announcedFindings") == nil
        for insight in fresh.prefix(firstTime ? 0 : 2) {
            Notifier.post(title: insight.title, body: insight.detail)
        }
        told.formUnion(fresh.map(\.id))
        UserDefaults.standard.set(Array(told.suffix(500)), forKey: "announcedFindings")
    }

    func insights(for month: Month) -> [Insight] {
        let found: [Insight] = cached("insights|\(month.key)") { InsightEngine.insights(for: month, in: transactions) }
        return found.filter { !library.dismissedInsights.contains($0.id) }
    }

    /// The month's superlatives.
    func awards(for month: Month) -> [Award] {
        cached("awards|\(month.key)") { AwardEngine.awards(for: month, in: transactions) }
    }

    /// The year in review for one period.
    func report(for period: ReportPeriod) -> ReportData {
        let ttmFlag = period == .last12 && ttmIncludeCurrentMonth ? "|cur" : ""
        return cached("report|\(period.id)\(ttmFlag)") { ReportData(store: self, period: period) }
    }

    func dismissInsight(_ insight: Insight) {
        withAnimation { _ = library.dismissedInsights.insert(insight.id) }
        savedOnly()
    }

    /// Bills and subscriptions: what repeats, as of the latest charge. Kept until the library changes.
    /// What repeated as things stood on a past day: only the charges up to then are read, and
    /// "still coming" is judged from that day. Nil is the present.
    func recurring(asOf day: Date?) -> [RecurringEngine.Recurring] {
        guard let day else { return recurring() }
        return cached("recurring|\(Int(day.timeIntervalSinceReferenceDate))") {
            RecurringEngine.find(in: transactions.filter { $0.date <= day }, asOf: day)
        }
    }

    /// The last day of the stretch the Overview is showing, when that stretch is in the past: a year
    /// before this one, or a month before the latest. Nil when the Overview shows the present.
    /// Pages about "now" (bills, what is due) read this so they describe the stretch on screen.
    var overviewAsOf: Date? {
        guard let latest = transactions.last?.date else { return nil }
        let calendar = Calendar.current
        func endOfMonth(_ month: Month) -> Date? {
            calendar.date(from: DateComponents(year: month.year, month: month.month + 1, day: 1)).map { $0.addingTimeInterval(-1) }
        }
        if overviewShowsYear {
            guard case .year(let year)? = overviewPeriod, year < calendar.component(.year, from: latest) else { return nil }
            return endOfMonth(Month(year: year, month: 12))
        }
        guard let month = overviewMonth, month < Month(date: latest) else { return nil }
        return endOfMonth(month)
    }

    func recurring() -> [RecurringEngine.Recurring] {
        cached("recurring") {
            transactions.last.map { RecurringEngine.find(in: transactions, asOf: $0.date) } ?? []
        }
    }

    /// The charges that come around every month and are still coming.
    func subscriptions() -> [Subscription] {
        recurring().filter { $0.cadence == .monthly && $0.isActive }
            .map { Subscription(merchant: $0.merchant, category: $0.category, monthlyAmount: $0.amount, lastCharge: $0.last) }
            .sorted { $0.monthlyAmount > $1.monthlyAmount }
    }
}
