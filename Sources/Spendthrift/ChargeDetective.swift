import Foundation

/// Pure-Swift local detective for mystery charges.
/// Scans the transaction library (and trips / Amazon orders) completely offline to find
/// equal-and-opposite transfer pairs, refunds, exact-amount echoes, and trip context.
enum ChargeDetective {
    enum Kind: String, Equatable {
        case transferPair       // equal & opposite on a DIFFERENT account within ±10 days
        case refundPair         // equal & opposite on the SAME account within ±30 days
        case amazonOrder        // exact amount match in Amazon order history within ±7 days
        case sameAmountEcho     // exact same dollar amount from a confirmed payee (possible recurring/re-billed)
        case tripContext        // happened during a detected Trip or Event
    }

    struct Clue: Identifiable, Equatable {
        let id: String
        let kind: Kind
        let title: String
        let detail: String
        let sourceChargeID: UUID
        let matchedTransaction: Transaction?
        let suggestedCategory: Category?
        /// Higher priority clues appear first.
        let priority: Int
    }

    /// Finds concrete local clues for a single transaction.
    static func clues(
        for target: Transaction,
        in transactions: [Transaction],
        stories: [Story] = [],
        orders: [BudgetStore.OrderRow] = []
    ) -> [Clue] {
        let absAmount = abs(target.amount)
        guard absAmount > 0.005 else { return [] }
        let cal = Calendar.current
        var out: [Clue] = []

        // 1. Equal-and-opposite on a DIFFERENT account within ±10 days → likely Transfer / Card Payment.
        var bestTransfer: (tx: Transaction, days: Int)?
        // 2. Equal-and-opposite on the SAME account within ±30 days → likely Refund / Statement Credit / Reversal.
        var bestRefund: (tx: Transaction, days: Int)?
        // 3. Exact same dollar amount (same sign) on a CONFIRMED payee → possible same vendor/subscription.
        var bestEcho: (tx: Transaction, days: Int)?

        for other in transactions where other.id != target.id {
            let otherAbs = abs(other.amount)
            guard abs(otherAbs - absAmount) < 0.015 else { continue }
            let days = abs(cal.dateComponents([.day], from: other.date, to: target.date).day ?? 999)
            let oppositeSign = (target.amount > 0 && other.amount < 0) || (target.amount < 0 && other.amount > 0)

            if oppositeSign {
                if other.accountID != target.accountID, days <= 10 {
                    if bestTransfer == nil || days < bestTransfer!.days {
                        bestTransfer = (other, days)
                    }
                } else if other.accountID == target.accountID, days <= 30 {
                    if bestRefund == nil || days < bestRefund!.days {
                        bestRefund = (other, days)
                    }
                }
            } else if !other.needsCheck, other.merchantKey != target.merchantKey,
                      other.category != .unsorted, other.category != .transfer,
                      days <= 400 {
                if bestEcho == nil || days < bestEcho!.days {
                    bestEcho = (other, days)
                }
            }
        }

        if let match = bestTransfer {
            let timing = dayDeltaText(from: target.date, to: match.tx.date)
            let dir = match.tx.amount < 0 ? "deposit" : "debit"
            out.append(Clue(
                id: "transfer:\(target.id.uuidString):\(match.tx.id.uuidString)",
                kind: .transferPair,
                title: "Matches \(Money.format(abs(match.tx.amount))) \(dir) on \(match.tx.account)",
                detail: "\(match.tx.merchant) · \(timing) (\(match.tx.date.formatted(.dateTime.month(.abbreviated).day().year()))). Looks like two sides of a transfer or payment.",
                sourceChargeID: target.id,
                matchedTransaction: match.tx,
                suggestedCategory: .transfer,
                priority: 100 - match.days
            ))
        }

        if let match = bestRefund {
            let timing = dayDeltaText(from: target.date, to: match.tx.date)
            let cat = (match.tx.category.isSpending && !match.tx.isUnknown) ? match.tx.category : nil
            out.append(Clue(
                id: "refund:\(target.id.uuidString):\(match.tx.id.uuidString)",
                kind: .refundPair,
                title: "Matches \(Money.format(abs(match.tx.amount))) at \(match.tx.merchant) on the same account",
                detail: "\(timing) (\(match.tx.date.formatted(.dateTime.month(.abbreviated).day().year()))). Looks like a refund, reversal, or statement credit.",
                sourceChargeID: target.id,
                matchedTransaction: match.tx,
                suggestedCategory: cat,
                priority: 90 - match.days
            ))
        }

        // 4. Exact-amount match in Amazon order history within ±7 days.
        if target.amount > 0, !orders.isEmpty {
            let targetCents = Int((absAmount * 100).rounded())
            if let hit = orders.first(where: { row in
                abs(row.net - targetCents) <= 2
                    && abs(cal.dateComponents([.day], from: row.date, to: target.date).day ?? 99) <= 7
            }) {
                out.append(Clue(
                    id: "amazon:\(target.id.uuidString):\(hit.id)",
                    kind: .amazonOrder,
                    title: "Matches Amazon order: \(hit.name)",
                    detail: "\(hit.kind) · ordered \(hit.date.formatted(.dateTime.month(.abbreviated).day().year()))",
                    sourceChargeID: target.id,
                    matchedTransaction: nil,
                    suggestedCategory: .shopping,
                    priority: 82
                ))
            }
        }

        // 5. Same exact amount previously confirmed under another payee.
        if let echo = bestEcho {
            out.append(Clue(
                id: "echo:\(target.id.uuidString):\(echo.tx.id.uuidString)",
                kind: .sameAmountEcho,
                title: "Same exact amount as \(echo.tx.merchant) (\(echo.tx.category.displayName))",
                detail: "\(echo.tx.date.formatted(.dateTime.month(.abbreviated).day().year())) on \(echo.tx.account)",
                sourceChargeID: target.id,
                matchedTransaction: echo.tx,
                suggestedCategory: echo.tx.category,
                priority: 60
            ))
        }

        // 6. Active Trip / Event context.
        let iso = DateParsing.iso.string(from: target.date)
        if let trip = stories.first(where: { $0.start <= iso && iso <= $0.end }) {
            out.append(Clue(
                id: "trip:\(target.id.uuidString):\(trip.id.uuidString)",
                kind: .tripContext,
                title: "During your \(trip.name) trip",
                detail: "\(trip.start) to \(trip.end)",
                sourceChargeID: target.id,
                matchedTransaction: nil,
                suggestedCategory: .travel,
                priority: 45
            ))
        }

        return out.sorted { $0.priority > $1.priority }
    }

    /// Aggregates and deduplicates the strongest clues across a payee's charges (for Double-Check rows).
    static func clues(
        for charges: [Transaction],
        in transactions: [Transaction],
        stories: [Story] = [],
        orders: [BudgetStore.OrderRow] = []
    ) -> [Clue] {
        var collected: [Clue] = []
        var seenKinds: Set<String> = []
        for c in charges.prefix(6) {
            for clue in clues(for: c, in: transactions, stories: stories, orders: orders) {
                let dedupeKey = "\(clue.kind.rawValue):\(clue.matchedTransaction?.id.uuidString ?? clue.title)"
                if seenKinds.insert(dedupeKey).inserted {
                    collected.append(clue)
                }
            }
        }
        return Array(collected.sorted { $0.priority > $1.priority }.prefix(3))
    }

    /// Redacted nearby transactions (±2 days) to give the AI Investigator helpful surrounding context.
    static func nearbyContext(for target: Transaction, in transactions: [Transaction], limit: Int = 6) -> [String] {
        let cal = Calendar.current
        let nearby = transactions.filter { other in
            guard other.id != target.id else { return false }
            let days = abs(cal.dateComponents([.day], from: other.date, to: target.date).day ?? 99)
            return days <= 2
        }
        .sorted { abs($0.amount) > abs($1.amount) }
        .prefix(limit)
        return nearby.map { t in
            let dir = t.amount < 0 ? "in" : "out"
            return "\(DateParsing.iso.string(from: t.date)) | \(Redactor.accountLabel(t.account)) | \(t.merchant) (\(t.category.displayName)) | \(Money.format(abs(t.amount))) \(dir)"
        }
    }

    /// Plain-language summary lines for feeding local clues to `Huncher` or `Investigator`.
    static func promptClues(for clues: [Clue]) -> [String] {
        clues.map { c in
            let acctRedacted = c.matchedTransaction.map { " on \(Redactor.accountLabel($0.account))" } ?? ""
            switch c.kind {
            case .transferPair:
                return "Equal-and-opposite \(c.matchedTransaction.map { Money.format(abs($0.amount)) } ?? "")\(acctRedacted) (\(c.detail))"
            case .refundPair:
                return "Equal-and-opposite on same account: \(c.title) (\(c.detail))"
            default:
                return "\(c.title) (\(c.detail))"
            }
        }
    }

    private static func dayDeltaText(from target: Date, to other: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: target, to: other).day ?? 0
        if days == 0 { return "same day" }
        if days == -1 { return "1 day earlier" }
        if days == 1 { return "1 day later" }
        return days < 0 ? "\(-days) days earlier" : "\(days) days later"
    }
}
