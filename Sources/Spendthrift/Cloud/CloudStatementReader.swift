import Foundation

// MARK: - Job 2: reading a statement the app couldn't

enum CloudStatementReader {
    struct Reading {
        var rows: [CanonicalRow]
        /// True when the rows add up to the section totals printed on the statement.
        var verified: Bool
        var removedAdjustments: Double = 0
    }

    private static let system = """
    You read bank and credit card statements. The text below was taken from a statement (possibly by OCR, so expect \
    small errors; personal details have been replaced with placeholders like [name] and [number]).

    List every individual transaction. Do NOT include balances, summaries, totals, interest-rate tables, rewards, \
    or the captions under pictures of paid checks. A section about points or rewards ("Shop with Points Activity", \
    "Points redeemed") lists purchases that were paid with points, not charged to the account: leave every line of \
    such a section out. Checks listed under a heading like "Checks Paid" are transactions: include each one.

    For each transaction give:
    - date: YYYY-MM-DD. Statements often print only month/day; use the statement period to work out the year.
    - description: the merchant or payee text as printed, on one line, without the date or amount.
    - amount: a positive number.
    - direction: "out" for purchases, fees, withdrawals, checks and payments made from a bank account; "in" for \
    deposits, refunds, credits, and payments received on a credit card. Horizontal spacing preserves the printed \
    columns (for example Deposits vs Withdrawals vs Balance): use column alignment when amounts have no minus sign.
    - section: the heading the transaction appears under, if any.

    Also list each section total the statement prints (for example "Total Deposits & Credits 1,234.56") as \
    {"section": "...", "amount": 1234.56}.

    Reply with JSON only: {"transactions": [{"date": "", "description": "", "amount": 0, "direction": "out", "section": ""}], \
    "totals": [{"section": "", "amount": 0}]}
    """

    /// The model asked for a second, independent reading when the first can't be checked against printed
    /// totals. Chosen because it errs differently from the main model, so the two agreeing means something.
    static let secondReader = Models.secondReader

    /// Lines one reading has and the other doesn't, matching on amount and allowing a few days
    /// between dates (one reading may give the purchase date, the other the posting date).
    static func differences(_ a: [CanonicalRow], _ b: [CanonicalRow]) -> [String] {
        func day(_ row: CanonicalRow) -> Int { OrderMatcher.dayNumber(row.date) }
        var rest = b, only: [(CanonicalRow, String)] = []
        for row in a {
            let near = rest.indices.filter { abs(rest[$0].amount - row.amount) < 0.005 && abs(day(rest[$0]) - day(row)) <= 5 }
            if let hit = near.min(by: { abs(day(rest[$0]) - day(row)) < abs(day(rest[$1]) - day(row)) }) { rest.remove(at: hit) }
            else { only.append((row, "only in the first reading")) }
        }
        only += rest.map { ($0, "only in the second reading") }
        return only.sorted { $0.0.date < $1.0.date }.map { row, which in
            "\(row.date) \(row.description.prefix(40)) \(Money.format(abs(row.amount)))\(row.amount < 0 ? " in" : "") (\(which))"
        }
    }

    private static let blockMoneyRE = try! NSRegularExpression(pattern: #"\d+\.\d{2}\b"#)
    private static let blockDateRE = try! NSRegularExpression(pattern: #"\b(?:\d{1,2}[/-]\d{1,2}|\d{4}-\d{2}-\d{2}|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+\d{1,2})\b"#, options: .caseInsensitive)

    /// Drops pure legal/disclosure blocks (no money amounts and no dates) so long statements don't blow the chunk budget.
    static func stripBoilerplate(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        guard lines.count > 80 else { return text }
        var kept: [String] = []
        var i = 0
        while i < lines.count {
            let end = min(lines.count, i + 30)
            let block = lines[i..<end].joined(separator: "\n")
            let ns = NSRange(block.startIndex..., in: block)
            if blockMoneyRE.firstMatch(in: block, range: ns) != nil || blockDateRE.firstMatch(in: block, range: ns) != nil {
                kept.append(block)
            }
            i = end
        }
        return kept.isEmpty ? text : kept.joined(separator: "\n")
    }

    static func read(text: String, closing: Date, job: String = "Reading statements") async -> Reading? {
        // Send it in pieces of a few pages; statements run to tens of pages, much of it legal text.
        let cleanedText = stripBoilerplate(Redactor.blank(text))
        var chunks: [String] = [], current = ""
        for line in cleanedText.components(separatedBy: .newlines) {
            if current.count + line.count > 24_000, !current.isEmpty { chunks.append(current); current = "" }
            current += line.prefix(2_000) + "\n"
        }
        if chunks.isEmpty || current.filter(\.isNumber).count >= 4 { chunks.append(current) }
        guard !chunks.isEmpty, chunks.count <= 24 else { return nil }

        let period = "Statement closing date: \(DateParsing.iso.string(from: closing)).\n\n"
        struct ChunkPiece: Sendable {
            var rows: [CanonicalRow]
            var sums: [String: Double]
            var totals: [(String, Double)]
        }
        var pieces = [ChunkPiece?](repeating: nil, count: chunks.count)
        let failed = await withTaskGroup(of: (Int, ChunkPiece?).self) { group -> Bool in
            var next = 0
            func startNext() {
                guard next < chunks.count else { return }
                let idx = next, chunk = chunks[next]
                next += 1
                group.addTask {
                    let reply = await Timeout.run(180) {
                        try? await CloudAI.complete(job: job, system: system, user: period + chunk, json: true, maxTokens: 40_000, timeout: 170)
                    }
                    guard let reply, let object = CloudAI.object(from: reply) else { return (idx, nil) }
                    var chunkRows: [CanonicalRow] = []
                    var chunkSums: [String: Double] = [:]
                    var chunkTotals: [(String, Double)] = []
                    for t in (object["transactions"] as? [[String: Any]]) ?? [] {
                        guard let dateText = t["date"] as? String, DateParsing.parse(dateText, format: "yyyy-MM-dd") != nil,
                              let amount = (t["amount"] as? Double) ?? (t["amount"] as? String).flatMap(MoneyParsing.parse), amount != 0,
                              let rawDesc = (t["description"] as? String)?.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                              !rawDesc.isEmpty else { continue }
                        let section = (t["section"] as? String)?.lowercased() ?? ""
                        let isNumericCheck = (section.contains("check") || rawDesc.hasPrefix("#")) && rawDesc.contains(where: \.isNumber)
                        let description = isNumericCheck && rawDesc.filter(\.isLetter).isEmpty ? "Check #\(rawDesc.filter(\.isNumber))" : rawDesc
                        guard description.filter(\.isLetter).count >= 2 || description.filter(\.isNumber).count >= 2 else { continue }
                        let out = ((t["direction"] as? String) ?? "out").lowercased() != "in"
                        let signed = ((out ? abs(amount) : -abs(amount)) * 100).rounded() / 100
                        chunkRows.append(CanonicalRow(date: String(DateParsing.clean(dateText).prefix(10)), description: description, amount: signed))
                        if !section.isEmpty { chunkSums[section, default: 0] += signed }
                    }
                    for total in (object["totals"] as? [[String: Any]]) ?? [] {
                        guard let section = (total["section"] as? String)?.lowercased(),
                              let amount = (total["amount"] as? Double) ?? (total["amount"] as? String).flatMap(MoneyParsing.parse) else { continue }
                        chunkTotals.append((section.replacingOccurrences(of: "total ", with: ""), abs(amount)))
                    }
                    return (idx, ChunkPiece(rows: chunkRows, sums: chunkSums, totals: chunkTotals))
                }
            }
            for _ in 0..<min(4, chunks.count) { startNext() }
            for await (idx, piece) in group {
                guard let piece else { group.cancelAll(); return true }
                pieces[idx] = piece
                startNext()
            }
            return false
        }
        guard !failed else { return nil }
        var rows: [CanonicalRow] = []
        var sums: [String: Double] = [:], totals: [String: Double] = [:]
        var chunkMatched = 0, chunkMismatched = 0
        for piece in pieces.compactMap({ $0 }) {
            rows.append(contentsOf: piece.rows)
            for (k, v) in piece.sums { sums[k, default: 0] += v }
            for (k, v) in piece.totals {
                // If a chunk carries both its own subtotal and rows that tie to it (e.g. per-cardholder "new charges"),
                // sum the subtotals across chunks instead of overwriting earlier chunks' totals.
                if let existing = totals[k], abs(abs(piece.sums[k] ?? 0) - v) < 0.005 {
                    totals[k] = existing + v
                } else {
                    totals[k] = v
                }
            }
        }
        guard !rows.isEmpty else { return nil }
        // Verified = at least one printed total matched and none disagreed (including printed totals with no parsed rows).
        let sortedSumKeys = sums.keys.sorted()
        for (section, printed) in totals {
            let sum = sums[section] ?? sortedSumKeys.first(where: { $0.contains(section) || section.contains($0) }).flatMap { sums[$0] }
            guard let sum else {
                if printed > 0.005 { chunkMismatched += 1 }
                continue
            }
            if abs(abs(sum) - printed) < 0.005 { chunkMatched += 1 } else { chunkMismatched += 1 }
        }
        let cleaned = PDFStatement.removeInternalAdjustmentsWithTotal(rows)
        return Reading(rows: cleaned.rows, verified: chunkMatched > 0 && chunkMismatched == 0, removedAdjustments: cleaned.removed)
    }
}
