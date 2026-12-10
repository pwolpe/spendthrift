import Foundation

/// What the statements say about one credit card: what it charges to hold, what it has paid back as
/// statement credits, what it carries, and what is worth knowing about all that. Facts only: nothing
/// here comes from the issuer's terms or the web. A benefit is known because a credit for it once
/// landed on a statement, under the name the statement gave it; "usual" always means "as it has
/// come before on this card". Pure: transactions in, findings out.
enum CardEngine {
    enum Cadence: String { case monthly, quarterly, yearly
        var each: String { ["monthly": "a month", "quarterly": "a quarter", "yearly": "a year"][rawValue]! }
        var this: String { ["monthly": "this month", "quarterly": "this quarter", "yearly": "this year"][rawValue]! }
    }

    /// One month, quarter or calendar year of a benefit: what came, against what usually comes.
    struct Use: Identifiable, Hashable {
        var id: String { label }
        var label: String
        var start: Date
        /// The first day after it.
        var end: Date
        var received: Double
        var credits: [UUID]
        /// Still running on the day the facts were worked out.
        var isCurrent: Bool
        /// Bought at the shop this credit is for, in this stretch, on a different account.
        var elsewhere: [Transaction] = []
        /// Bought there on this card.
        var here: [Transaction] = []
    }

    /// A statement credit this card pays, as the statements name it.
    struct Benefit: Identifiable, Hashable {
        var id: String
        var name: String
        var cadence: Cadence
        /// What a full month, quarter or year of it has been on this card.
        var usual: Double
        /// A yearly figure the statement line itself prints ("TRAVEL CREDIT $300/YEAR").
        var printed: Double?
        var total: Double
        var first: Date
        var last: Date
        /// The payees the credits were for, when it is only one or two (a credit for one shop).
        var shops: [String]
        /// Not seen for over fifteen months: history, not something to watch.
        var ended: Bool
        /// Oldest first, ending with the stretch now running. Empty for one that has ended.
        var uses: [Use]
        var creditIDs: [UUID]

        var current: Use? { uses.last?.isCurrent == true ? uses.last : nil }
        /// Finished stretches in which less came than usually does.
        var missed: [Use] { uses.filter { !$0.isCurrent && $0.received < usual - 1 } }
    }

    struct Fee: Identifiable, Hashable {
        var id: UUID
        var date: Date
        var amount: Double
        /// The other cardholder it was for, when the line names one.
        var who: String?
    }

    struct Year: Identifiable, Hashable {
        var id: Int { year }
        var year: Int
        var spent = 0.0
        var charges = 0
        var fees = 0.0
        var credits = 0.0
        var interest = 0.0
    }

    /// Something worth knowing, said in a sentence built from the figures, with what it opens.
    struct Finding: Identifiable, Hashable {
        enum Kind: Hashable { case waiting, missed, wrongCard, quiet, feeDue, feeRose, interest, net, share }
        var id: String
        var kind: Kind
        var text: String
        var charges: Set<UUID> = []
        var chargesTitle: String = ""
        /// How much it matters, for ordering.
        var weight: Double
    }

    enum Verdict: Hashable { case noFee, paysItsWay, costs(Double) }

    struct Card: Identifiable, Hashable {
        var id: UUID
        var name: String
        var first: Date
        var last: Date
        var fees: [Fee]
        /// When the card's own yearly fee should next appear, and what it was last time.
        var nextFee: (date: Date, amount: Double)?
        var benefits: [Benefit]
        var years: [Year]
        // The last twelve months, to the day the facts were worked out.
        var spent = 0.0, charges = 0, feesPaid = 0.0, creditsBack = 0.0, interest = 0.0
        /// Its part of everything put on cards in those twelve months, 0 to 1.
        var share = 0.0
        var categories: [(category: Category, total: Double)]
        var payees: [(name: String, category: Category, total: Double, count: Int)]
        var purchaseIDs: Set<UUID>
        var interestIDs: Set<UUID>
        var findings: [Finding]

        var verdict: Verdict { feesPaid < 0.5 ? .noFee : creditsBack >= feesPaid ? .paysItsWay : .costs(feesPaid - creditsBack) }

        static func == (a: Card, b: Card) -> Bool {
            a.id == b.id && a.name == b.name && a.first == b.first && a.last == b.last
                && a.findings == b.findings && a.spent == b.spent
                && a.creditsBack == b.creditsBack && a.feesPaid == b.feesPaid && a.interest == b.interest
                && a.charges == b.charges && a.share == b.share
                && a.fees == b.fees && a.benefits == b.benefits && a.years == b.years
                && a.nextFee?.date == b.nextFee?.date && a.nextFee?.amount == b.nextFee?.amount
                && a.purchaseIDs == b.purchaseIDs && a.interestIDs == b.interestIDs
                && a.categories.count == b.categories.count
                && zip(a.categories, b.categories).allSatisfy { $0.category == $1.category && $0.total == $1.total }
                && a.payees.count == b.payees.count
                && zip(a.payees, b.payees).allSatisfy { $0.name == $1.name && $0.category == $1.category && $0.total == $1.total && $0.count == $1.count }
        }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    private static let calendar = Calendar.current
    private static let printedAllowanceRE = try! NSRegularExpression(pattern: #"\$\s?[\d,]+(\.\d\d)?\s*/\s*(YEAR|YR)"#, options: .caseInsensitive)
    private static let annualFeeRE = try! NSRegularExpression(pattern: #"(ANNUAL (MEMBERSHIP )?FEE|MEMBERSHIP FEE)"#, options: .caseInsensitive)
    private static let nonFeeHolderWords: Set<String> = [
        "renewal", "additional", "card", "cardmember", "authorized", "plan", "annual", "membership", "fee",
        "american", "express", "amex", "chase", "citi", "capital", "platinum", "gold", "sapphire", "reserve",
        "preferred", "business", "personal", "account", "companion", "basic", "primary",
    ]

    // MARK: Reading a line

    /// The name of the benefit a credit line is for, or nil when the line is something else
    /// (a refund, a payment, a fraud reversal). "Platinum Lululemon Credit LULULEMON FLATIRON"
    /// gives "Platinum Lululemon Credit".
    static func benefitName(_ description: String) -> String? {
        guard description.range(of: "credit", options: .caseInsensitive) != nil else { return nil }
        let words = description.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let at = words.firstIndex(where: { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) == "credit" }), (1...4).contains(at) else { return nil }
        let lead = words[..<at]
        let not: Set<String> = ["fraud", "interest", "adjustment", "adjust", "dispute", "refund", "return", "reversal", "zelle", "ach", "payment", "branch",
                                "memo", "atm", "balance", "courtesy", "goodwill", "provisional", "temporary", "misc", "fee", "late", "finance", "statement"]
        guard !lead.contains(where: { not.contains($0.lowercased().trimmingCharacters(in: .punctuationCharacters)) }),
              lead.allSatisfy({ $0.contains(where: \.isLetter) && !$0.contains("*") && !$0.contains("#") }) else { return nil }
        return (lead + ["Credit"]).map { word in
            // Shouting is the statement's habit, not the benefit's name; a "+" or a mixed-case word is kept as written.
            word == word.uppercased() && word.count > 3 ? word.prefix(1) + word.dropFirst().lowercased() : word
        }.joined(separator: " ")
    }

    /// "$300/YEAR" in a credit line: the statement saying how much a year of it is.
    static func printedAllowance(_ description: String) -> Double? {
        guard description.contains("$"),
              let m = printedAllowanceRE.firstMatch(in: description, range: NSRange(description.startIndex..., in: description)),
              let match = Range(m.range, in: description) else { return nil }
        return Double(description[match].filter { $0.isNumber || $0 == "." })
    }

    /// A yearly fee for holding the card, and the other cardholder it names, if it names one.
    static func annualFee(_ description: String) -> (isFee: Bool, who: String?) {
        // (Nearly every line is not a fee: say so cheaply before the pattern is tried.)
        guard description.range(of: " fee", options: .caseInsensitive) != nil,
              let m = annualFeeRE.firstMatch(in: description, range: NSRange(description.startIndex..., in: description)),
              let match = Range(m.range, in: description) else { return (false, nil) }
        let before = description[..<match.lowerBound].trimmingCharacters(in: .whitespaces)
        let first = before.split(separator: " ").first.map(String.init)
        let who: String? = first.flatMap { word in
            let lower = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
            guard !lower.isEmpty, word.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" }),
                  !nonFeeHolderWords.contains(lower) else { return nil }
            return word.prefix(1).uppercased() + word.dropFirst().lowercased()
        }
        return (true, who)
    }

    // MARK: Stretches of time

    private static func start(of cadence: Cadence, containing date: Date) -> Date {
        let parts = calendar.dateComponents([.year, .month], from: date)
        let month: Int = switch cadence {
        case .monthly: parts.month ?? 1
        case .quarterly: ((parts.month ?? 1) - 1) / 3 * 3 + 1
        case .yearly: 1
        }
        return calendar.date(from: DateComponents(year: parts.year, month: month, day: 1)) ?? date
    }

    private static func next(_ cadence: Cadence, after start: Date) -> Date {
        calendar.date(byAdding: .month, value: cadence == .monthly ? 1 : cadence == .quarterly ? 3 : 12, to: start) ?? start
    }

    static func label(_ cadence: Cadence, _ start: Date) -> String {
        switch cadence {
        case .monthly: return start.formatted(.dateTime.month(.abbreviated).year())
        case .yearly: return start.formatted(.dateTime.year())
        case .quarterly:
            let last = calendar.date(byAdding: .month, value: 2, to: start) ?? start
            return "\(start.formatted(.dateTime.month(.abbreviated))) to \(last.formatted(.dateTime.month(.abbreviated).year()))"
        }
    }

    /// How often a credit comes, from when it has come: most months, most quarters, or some time each year.
    static func cadence(of days: [Date], printedYearly: Bool, asOf: Date) -> Cadence {
        if printedYearly { return .yearly }
        guard let first = days.min() else { return .yearly }
        // The rhythm of the last two years, which is the benefit as it is now.
        let from = max(first, calendar.date(byAdding: .month, value: -24, to: asOf) ?? first)
        func fraction(_ cadence: Cadence) -> (with: Int, share: Double) {
            var all = 0, with = 0, at = start(of: cadence, containing: from)
            let seen = Set(days.map { start(of: cadence, containing: $0) })
            while at <= asOf { all += 1; if seen.contains(at) { with += 1 }; at = next(cadence, after: at) }
            return (with, all > 0 ? Double(with) / Double(all) : 0)
        }
        let months = fraction(.monthly), quarters = fraction(.quarterly)
        if months.with >= 4, months.share >= 0.6 { return .monthly }
        if quarters.with >= 2, quarters.share >= 0.5 { return .quarterly }
        return .yearly
    }

    // MARK: A card

    /// Everything about each card. `cards` are the accounts that are credit cards; `all` is every
    /// transaction (the other accounts are where a purchase on the wrong card would be).
    nonisolated static func cards(_ cards: [(id: UUID, name: String)], in all: [Transaction], asOf: Date) -> [Card] {
        let yearAgo = calendar.date(byAdding: .year, value: -1, to: asOf) ?? asOf
        let byAccount = Dictionary(grouping: all, by: \.accountID)
        var byPayee: [String: [Transaction]] = [:]
        for t in all where t.amount > 0 && !t.isTransfer { byPayee[t.merchant, default: []].append(t) }
        let names = Dictionary(cards.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })

        var built = cards.compactMap { card -> Card? in
            guard let lines = byAccount[card.id], let first = lines.first?.date, let last = lines.last?.date else { return nil }
            var fees: [Fee] = [], feeReversals: [(date: Date, amount: Double)] = []
            var years: [Int: Year] = [:], credits: [String: [Transaction]] = [:]
            var purchases: [Transaction] = [], interest: [Transaction] = []
            for t in lines {
                let year = t.month.year
                if t.amount > 0 {
                    let fee = annualFee(t.description)
                    if fee.isFee {
                        fees.append(Fee(id: t.id, date: t.date, amount: t.amount, who: fee.who))
                        years[year, default: Year(year: year)].fees += t.amount
                    } else if t.category == .fees {
                        interest.append(t)
                        years[year, default: Year(year: year)].interest += t.amount
                    } else if !t.isTransfer {
                        purchases.append(t)
                        years[year, default: Year(year: year)].spent += t.amount
                        years[year, default: Year(year: year)].charges += 1
                    }
                } else if t.amount < 0, !t.isTransfer {
                    if annualFee(t.description).isFee {
                        feeReversals.append((t.date, -t.amount))
                        years[year, default: Year(year: year)].fees = max(0, years[year, default: Year(year: year)].fees + t.amount)
                    } else if let name = benefitName(t.description) {
                        credits[name.lowercased(), default: []].append(t)
                        years[year, default: Year(year: year)].credits += -t.amount
                    } else if t.category == .fees {
                        interest.append(t)
                        years[year, default: Year(year: year)].interest += t.amount
                    } else {
                        // Merchant refund or return: nets down card spending, categories, and payees.
                        purchases.append(t)
                        years[year, default: Year(year: year)].spent += t.amount
                    }
                }
            }
            // Cancel annual fees that were reversed/waived within ~90 days.
            for rev in feeReversals {
                if let idx = fees.lastIndex(where: { abs($0.amount - rev.amount) < 0.01 && abs(calendar.dateComponents([.day], from: $0.date, to: rev.date).day ?? 999) <= 95 }) {
                    fees.remove(at: idx)
                }
            }

            let benefits = credits.map { key, lines in benefit(key: key, lines: lines, card: card.id, byPayee: byPayee, asOf: asOf) }
                .sorted { ($0.ended ? 0 : 1, $0.total, $1.name) > ($1.ended ? 0 : 1, $1.total, $0.name) }

            // The card's own fee is the largest in its most recent renewal cycle (within 60 days of the latest fee),
            // so smaller authorized-user fees beside it are ignored without letting an older higher fee override a downgrade.
            let lately = fees.filter { $0.date > (calendar.date(byAdding: .month, value: -14, to: asOf) ?? asOf) }
            var nextFee: (date: Date, amount: Double)?
            if let latestFeeDate = lately.map(\.date).max() {
                let cycleCutoff = calendar.date(byAdding: .day, value: -60, to: latestFeeDate) ?? latestFeeDate
                let latestCycle = lately.filter { $0.date >= cycleCutoff }
                if let main = latestCycle.max(by: { ($0.amount, $0.date) < ($1.amount, $1.date) }),
                   let due = calendar.date(byAdding: .year, value: 1, to: main.date) { nextFee = (due, main.amount) }
            }

            let recent = purchases.filter { $0.date > yearAgo }
            let byCategory = Dictionary(grouping: recent, by: \.category)
                .map { (category: $0.key, total: $0.value.reduce(0) { $0 + $1.amount }) }
                .filter { $0.total > 0.005 }
                .sorted { ($0.total, $1.category.rawValue) > ($1.total, $0.category.rawValue) }
            let byPayeeGroups = Dictionary(grouping: recent, by: \.merchant)
            var payees: [(name: String, category: Category, total: Double, count: Int)] = []
            for (name, list) in byPayeeGroups {
                let total = list.reduce(0.0) { $0 + $1.amount }
                guard total > 0.005, let lastCat = list.last?.category else { continue }
                let count = list.reduce(0) { $0 + ($1.amount > 0 ? 1 : 0) }
                payees.append((name: name, category: lastCat, total: total, count: count))
            }
            payees.sort { ($0.total, $1.name) > ($1.total, $0.name) }

            var made = Card(id: card.id, name: card.name, first: first, last: last, fees: fees, nextFee: nextFee, benefits: benefits,
                            years: years.values.sorted { $0.year < $1.year }, categories: byCategory, payees: Array(payees.prefix(8)),
                            purchaseIDs: Set(recent.map(\.id)), interestIDs: Set(interest.filter { $0.date > yearAgo }.map(\.id)), findings: [])
            made.spent = recent.reduce(0) { $0 + $1.amount }
            made.charges = recent.filter { $0.amount > 0 }.count
            made.feesPaid = fees.filter { $0.date > yearAgo }.reduce(0) { $0 + $1.amount }
            made.creditsBack = credits.values.joined().filter { $0.date > yearAgo }.reduce(0) { $0 - $1.amount }
            made.interest = max(0, interest.filter { $0.date > yearAgo }.reduce(0) { $0 + $1.amount })
            return made
        }
        let everything = built.reduce(0) { $0 + max(0, $1.spent) }
        for i in built.indices {
            built[i].share = everything > 0 && built[i].spent > 0 ? built[i].spent / everything : 0
            built[i].findings = findings(for: built[i], among: built.count, names: names, asOf: asOf)
        }
        // The cards doing the most first.
        return built.sorted { ($0.spent, $1.name) > ($1.spent, $0.name) }
    }

    private static func benefit(key: String, lines: [Transaction], card: UUID, byPayee: [String: [Transaction]], asOf: Date) -> Benefit {
        let name = benefitName(lines[0].description) ?? key
        let printed = lines.compactMap { printedAllowance($0.description) }.last
        let days = lines.map(\.date)
        let first = days.min()!, last = days.max()!
        let rhythm = cadence(of: days, printedYearly: printed != nil, asOf: asOf)
        let ended = last < (calendar.date(byAdding: .month, value: -15, to: asOf) ?? asOf)
        // The shops, when the credit is for one or two of them (a restaurant credit that roams is for none in particular).
        let payees = Array(Set(lines.map(\.merchant))).sorted()
        let shops = payees.count <= 2 ? payees.filter { byPayee[$0] != nil } : []

        var uses: [Use] = []
        if !ended {
            // Monthly: a year of it. Quarterly: two years. Yearly: five.
            let back = rhythm == .monthly ? 11 : rhythm == .quarterly ? 7 : 4
            var at = start(of: rhythm, containing: asOf)
            for _ in 0..<back { at = calendar.date(byAdding: .month, value: rhythm == .monthly ? -1 : rhythm == .quarterly ? -3 : -12, to: at) ?? at }
            let from = start(of: rhythm, containing: first)
            while at <= asOf {
                let end = next(rhythm, after: at)
                if at >= from {
                    let got = lines.filter { $0.date >= at && $0.date < end }
                    var use = Use(label: label(rhythm, at), start: at, end: end, received: got.reduce(0) { $0 - $1.amount }, credits: got.map(\.id), isCurrent: end > asOf)
                    for shop in shops {
                        for t in byPayee[shop] ?? [] where t.date >= at && t.date < end {
                            if t.accountID == card { use.here.append(t) } else { use.elsewhere.append(t) }
                        }
                    }
                    uses.append(use)
                }
                at = end
            }
        }
        // A full stretch of it: the figure the statement prints, or what most finished stretches came to.
        var usual = printed ?? 0
        if printed == nil {
            let sums = Dictionary(grouping: (uses.isEmpty ? [lines.reduce(0) { $0 - $1.amount }] : uses.filter { $0.received > 0.5 }.map(\.received)).map { ($0 * 100).rounded() / 100 }, by: { $0 })
            usual = sums.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }?.key ?? 0
        }
        return Benefit(id: key, name: name, cadence: rhythm, usual: usual, printed: printed, total: lines.reduce(0) { $0 - $1.amount },
                       first: first, last: last, shops: shops, ended: ended, uses: uses, creditIDs: lines.map(\.id))
    }

    // MARK: What is worth knowing

    private static func findings(for card: Card, among count: Int, names: [UUID: String], asOf: Date) -> [Finding] {
        let money = { (v: Double) in Money.format(v, cents: false) }
        var found: [Finding] = []
        let day = Date.FormatStyle.dateTime.month(.abbreviated).day()

        for benefit in card.benefits where !benefit.ended && benefit.usual > 0.5 {
            // The stretch now running, when nothing (or not all of it) has come yet. Yearly ones are
            // left alone: the statements cannot say which day an issuer's year begins.
            // Said only once this card's statements reach well into the stretch (a third of a quarter, most
            // of a month): a credit that has not come by the 2nd is not news.
            if benefit.cadence != .yearly, let now = benefit.current, now.received < benefit.usual - 1,
               card.last.timeIntervalSince(now.start) >= now.end.timeIntervalSince(now.start) * (benefit.cadence == .monthly ? 0.6 : 0.33) {
                let left = calendar.dateComponents([.day], from: asOf, to: now.end).day ?? 0
                let lastDay = calendar.date(byAdding: .day, value: -1, to: now.end) ?? now.end
                let got = now.received > 0.5 ? "\(money(now.received)) of the usual \(money(benefit.usual)) has come" : "Nothing has come yet"
                found.append(Finding(id: "waiting-\(benefit.id)", kind: .waiting,
                                     text: "\(benefit.name): \(got) \(benefit.cadence.this). It usually pays \(money(benefit.usual)) \(benefit.cadence.each), and \(benefit.cadence.this) ends \(lastDay.formatted(day)).",
                                     charges: Set(benefit.creditIDs), chargesTitle: benefit.name, weight: benefit.usual - now.received + (left < 21 ? 50 : 0)))
            }
            // Finished stretches of the last year where it did not come, and where the money went instead.
            let yearAgo = calendar.date(byAdding: .year, value: -1, to: asOf) ?? asOf
            let lately = benefit.missed.filter { $0.end > yearAgo && benefit.cadence != .yearly }
            let short = lately.reduce(0) { $0 + benefit.usual - $1.received }
            let astray = lately.flatMap(\.elsewhere)
            if !astray.isEmpty {
                let shopNames = Set(astray.map(\.merchant)).sorted()
                let shop = shopNames.isEmpty ? (benefit.shops.first ?? benefit.name) : shopNames.joined(separator: " and ")
                let where_ = Set(astray.compactMap { names[$0.accountID] ?? $0.account }).sorted().joined(separator: " and ")
                found.append(Finding(id: "wrong-\(benefit.id)", kind: .wrongCard,
                                     text: "\(money(astray.reduce(0) { $0 + $1.amount })) went to \(shop) on \(where_) in \(lately.filter { !$0.elsewhere.isEmpty }.map(\.label).joined(separator: " and ")), when the \(benefit.name) on this card did not come in full.",
                                     charges: Set(astray.map(\.id)), chargesTitle: "\(shop) on another card", weight: short + 100))
            } else if short > 1 {
                let which = lately.count <= 3 ? lately.map(\.label).joined(separator: ", ") : "\(lately.count) of the last \(benefit.uses.filter { !$0.isCurrent && $0.end > yearAgo }.count) \(benefit.cadence == .monthly ? "months" : "quarters")"
                let nothing = lately.allSatisfy { $0.received < 0.5 }
                found.append(Finding(id: "missed-\(benefit.id)", kind: .missed,
                                     text: nothing ? "\(benefit.name) usually pays \(money(benefit.usual)) \(benefit.cadence.each). Nothing came in \(which)."
                                                   : "\(benefit.name) usually pays \(money(benefit.usual)) \(benefit.cadence.each). In \(which) it came short, by \(money(short)) in all.",
                                     charges: Set(benefit.creditIDs), chargesTitle: benefit.name, weight: short))
            }
        }

        if let fee = card.nextFee {
            let days = calendar.dateComponents([.day], from: asOf, to: fee.date).day ?? 0
            if days <= 75 {
                found.append(Finding(id: "fee-due", kind: .feeDue,
                                     text: days < 0 ? "The \(money(fee.amount)) yearly fee was due around \(fee.date.formatted(day)) and is not on a statement yet."
                                                    : "The \(money(fee.amount)) yearly fee comes round about \(fee.date.formatted(day)): \(days) days from now.",
                                     charges: Set(card.fees.map(\.id)), chargesTitle: "Yearly fees on \(card.name)", weight: fee.amount / 4 + 60))
            }
        }
        // The card's own fee each year is the largest fee charged that year; when the latest is more than the one before, it rose.
        let own = Dictionary(grouping: card.fees, by: { calendar.component(.year, from: $0.date) }).compactMap { $0.value.max { $0.amount < $1.amount } }.sorted { $0.date < $1.date }
        if own.count >= 2, let latest = own.last, own[own.count - 2].amount < latest.amount - 1, latest.date > (calendar.date(byAdding: .month, value: -18, to: asOf) ?? asOf) {
            found.append(Finding(id: "fee-rose", kind: .feeRose,
                                 text: "The yearly fee went from \(money(own[own.count - 2].amount)) to \(money(latest.amount)) in \(latest.date.formatted(.dateTime.month(.wide).year())).",
                                 charges: Set(own.map(\.id)), chargesTitle: "Yearly fees on \(card.name)", weight: latest.amount - own[own.count - 2].amount))
        }
        if card.feesPaid > 0.5, card.charges < 12 {
            found.append(Finding(id: "quiet", kind: .quiet,
                                 text: card.charges == 0 ? "Nothing was bought on this card in the last twelve months, and it charged \(money(card.feesPaid)) in fees."
                                                         : "Only \(card.charges) \(card.charges == 1 ? "purchase" : "purchases") in the last twelve months, against \(money(card.feesPaid)) in fees.",
                                 charges: card.purchaseIDs, chargesTitle: "Bought on \(card.name), last 12 months", weight: card.feesPaid))
        }
        if card.interest > 1 {
            found.append(Finding(id: "interest", kind: .interest,
                                 text: "\(money(card.interest)) went on interest and other charges in the last twelve months, on top of any yearly fee.",
                                 charges: card.interestIDs, chargesTitle: "Interest and other charges on \(card.name)", weight: card.interest))
        }
        if card.feesPaid > 0.5 {
            let net = card.creditsBack - card.feesPaid
            found.append(Finding(id: "net", kind: .net,
                                 text: net >= 0 ? "Over the last twelve months it charged \(money(card.feesPaid)) in fees and paid \(money(card.creditsBack)) back in credits: \(money(net)) ahead."
                                                : "Over the last twelve months it charged \(money(card.feesPaid)) in fees and paid \(money(card.creditsBack)) back in credits: \(money(-net)) short of covering itself.",
                                 weight: 20))
        }
        if count > 1, card.spent > 0.5 {
            let top = card.categories.first.map { " Mostly \($0.category.displayName.lowercased()): \(Int(($0.total / card.spent * 100).rounded()))% of it." } ?? ""
            found.append(Finding(id: "share", kind: .share,
                                 text: "It carried \(card.share < 0.01 ? "less than 1" : String(Int((card.share * 100).rounded())))% of everything you put on cards in the last twelve months.\(top)",
                                 charges: card.purchaseIDs, chargesTitle: "Bought on \(card.name), last 12 months", weight: 10))
        }
        return found.sorted { ($0.weight, $1.id) > ($1.weight, $0.id) }
    }
}

/// Honest, grounded briefs for a single credit card or the whole wallet: every number computed in code,
/// complete offline fallback, and tight prompts for optional AI wording.
enum CardBrief {
    struct Payload: Hashable {
        let basis: String
        let facts: [String]
        let fallback: String
    }

    static let cardSystem = """
        You are the voice of Spendthrift, a personal money app. You are given exact twelve-month figures read from \
        one credit card's statements. Write a candid, plain two-sentence verdict (at most 45 words): whether the card \
        pays its way on statement credits alone, what it is actually used for, and the single most useful action \
        (a waiting credit, wrong-card purchase, rising fee, or quiet card) if the facts show one.
        Use ONLY the figures given. Copy every dollar amount and percentage verbatim; never round, add, subtract or \
        invent numbers. Do not guess points or lounge value. Speak to the person as "you". Dry, warm, plain English. \
        No lists, no headings, no exclamation marks.
        """

    static let walletSystem = """
        You are the voice of Spendthrift, a personal money app. You are given exact twelve-month totals across all \
        of a household's credit cards. Write a candid, plain two-sentence overview of the wallet (at most 48 words): \
        total fees against statement credits back, which card does the heavy lifting, and the single biggest card \
        worth a second look right now.
        Use ONLY the figures given. Copy every dollar amount and percentage verbatim; never round, add, subtract or \
        invent numbers. Speak to the person as "you". Dry, warm, plain English. No lists, no headings, no exclamation marks.
        """

    static func card(_ card: CardEngine.Card, title: String) -> Payload {
        let money = { (v: Double) in Money.format(v, cents: false) }
        var facts: [String] = [
            "Card: \(title).",
            "Last 12 months: \(money(card.spent)) carried across \(card.charges) charges (\(Int((card.share * 100).rounded()))% of all card spending).",
            "Annual fees paid in the last 12 months: \(money(card.feesPaid)). Statement credits received: \(money(card.creditsBack))."
        ]
        if card.feesPaid > 0.5 {
            let net = card.creditsBack - card.feesPaid
            facts.append(net >= 0
                ? "Verdict on statement credits alone: pays its way, \(money(net)) ahead."
                : "Verdict on statement credits alone: \(money(-net)) short of covering its fee.")
        } else {
            facts.append("No annual fee charged in the last 12 months.")
        }
        if card.interest > 1 { facts.append("Interest and other fees paid: \(money(card.interest)).") }
        if let next = card.nextFee {
            facts.append("Next annual fee expected around \(next.date.formatted(.dateTime.month(.wide).year())) (\(money(next.amount))).")
        }
        let topCats = card.categories.prefix(3).map { "\($0.category.displayName) \(money($0.total))" }
        if !topCats.isEmpty { facts.append("Top categories: \(topCats.joined(separator: ", ")).") }
        let topPayees = card.payees.prefix(3).map { "\($0.name) \(money($0.total))" }
        if !topPayees.isEmpty { facts.append("Top payees: \(topPayees.joined(separator: ", ")).") }
        for finding in card.findings.prefix(3) {
            facts.append("Finding: \(finding.text)")
        }

        // Offline fallback: crisp, specific, zero fluff.
        var fallbackParts: [String] = []
        if card.feesPaid > 0.5 {
            let net = card.creditsBack - card.feesPaid
            fallbackParts.append(net >= 0
                ? "\(title) paid for itself in the last twelve months: \(money(card.creditsBack)) in credits against \(money(card.feesPaid)) in fees (\(money(net)) ahead)."
                : "\(title) charged \(money(card.feesPaid)) in fees against \(money(card.creditsBack)) in credits over the last twelve months (\(money(-net)) short on statement credits alone).")
        } else {
            fallbackParts.append("\(title) carried \(money(card.spent)) across \(card.charges) charges in the last twelve months with no annual fee.")
        }
        if let actionable = card.findings.first(where: { [.waiting, .wrongCard, .interest, .quiet, .feeDue].contains($0.kind) }) {
            fallbackParts.append(actionable.text)
        } else if let top = card.categories.first {
            fallbackParts.append("Most of its spending went to \(top.category.displayName.lowercased()) (\(money(top.total))).")
        }

        let basis = BudgetStore.basis(of: facts + ["card-brief:v1"])
        return Payload(basis: basis, facts: facts, fallback: fallbackParts.joined(separator: " "))
    }

    static func wallet(_ cards: [CardEngine.Card], titles: [UUID: String]) -> Payload {
        let money = { (v: Double) in Money.format(v, cents: false) }
        let fees = cards.reduce(0) { $0 + $1.feesPaid }
        let back = cards.reduce(0) { $0 + $1.creditsBack }
        let spent = cards.reduce(0) { $0 + $1.spent }
        let interest = cards.reduce(0) { $0 + $1.interest }
        var facts: [String] = [
            "Wallet: \(cards.count) credit cards.",
            "Last 12 months combined: \(money(spent)) put on cards, \(money(fees)) in annual fees, \(money(back)) back in statement credits.",
            back >= fees
                ? "Across all cards, statement credits beat annual fees by \(money(back - fees))."
                : "Across all cards, annual fees exceed statement credits by \(money(fees - back))."
        ]
        if interest > 1 { facts.append("Total card interest and other fees: \(money(interest)).") }
        let sortedBySpend = cards.sorted { $0.spent > $1.spent }
        if let workhorse = sortedBySpend.first, workhorse.spent > 0.5 {
            let name = titles[workhorse.id] ?? workhorse.name
            facts.append("Heaviest card: \(name) carried \(money(workhorse.spent)) (\(Int((workhorse.share * 100).rounded()))% of card spend).")
        }
        for c in cards {
            let name = titles[c.id] ?? c.name
            let verdict: String = switch c.verdict {
            case .noFee: "no fee"
            case .paysItsWay: "ahead by \(money(c.creditsBack - c.feesPaid))"
            case .costs(let gap): "short by \(money(gap))"
            }
            facts.append("\(name): \(money(c.spent)) spent, \(money(c.feesPaid)) fees, \(money(c.creditsBack)) credits (\(verdict)).")
        }
        let urgent = cards.flatMap { c in
            c.findings.filter { [.waiting, .wrongCard, .interest, .quiet].contains($0.kind) }.map { (card: c, finding: $0) }
        }.sorted { $0.finding.weight > $1.finding.weight }
        if let top = urgent.first {
            let name = titles[top.card.id] ?? top.card.name
            facts.append("Most urgent item: \(name) — \(top.finding.text)")
        }

        // Offline fallback
        var fallbackParts: [String] = []
        if fees > 0.5 {
            fallbackParts.append(back >= fees
                ? "Across \(cards.count) cards, statement credits (\(money(back))) covered all \(money(fees)) in annual fees with \(money(back - fees)) to spare."
                : "Across \(cards.count) cards, annual fees came to \(money(fees)) with \(money(back)) back in statement credits (\(money(fees - back)) short).")
        } else {
            fallbackParts.append("You put \(money(spent)) across \(cards.count) cards in the last twelve months with no annual fees.")
        }
        if let top = urgent.first {
            let name = titles[top.card.id] ?? top.card.name
            fallbackParts.append("\(name): \(top.finding.text)")
        } else if let workhorse = sortedBySpend.first, workhorse.spent > 0.5 {
            let name = titles[workhorse.id] ?? workhorse.name
            fallbackParts.append("\(name) carried \(Int((workhorse.share * 100).rounded()))% of all card spending (\(money(workhorse.spent))).")
        }

        let basis = BudgetStore.basis(of: facts + ["wallet-brief:v1"])
        return Payload(basis: basis, facts: facts, fallback: fallbackParts.joined(separator: " "))
    }
}
