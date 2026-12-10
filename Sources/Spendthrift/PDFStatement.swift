import Foundation
import PDFKit

/// Turns a bank/credit card PDF statement into the same table shape as a CSV.
/// Pattern matching handles most statements; the cloud reader takes the rest.
enum PDFStatement {
    enum PDFError: LocalizedError {
        case unreadable, locked, lockedAndSkipped, noTransactions
        var errorDescription: String? {
            switch self {
            case .unreadable: "This file couldn't be opened. It may be damaged, or not a statement at all."
            case .locked: "This PDF is locked with a password that didn't open it."
            case .lockedAndSkipped: "This PDF is locked with a password, so it was skipped. Drop it in again when you have the password."
            case .noTransactions: "No transactions were found in this PDF. If your bank offers a CSV download, try that instead."
            }
        }
    }

    /// Rows are produced as: ISO date, description, amount (positive = spent).
    static let mapping = ColumnMapping(dateColumn: 0, dateFormat: "yyyy-MM-dd", descriptionColumn: 1,
                                       amountColumn: 2, debitColumn: nil, creditColumn: nil, purchasesAreNegative: false)

    /// True when PDFKit extracted garbled/broken-CMap text (replacement chars, Private Use Area glyphs,
    /// or dense punctuation noise) rather than readable English words.
    static func pageTextLooksGarbled(_ text: String) -> Bool {
        let nonSpace = text.unicodeScalars.filter { !$0.properties.isWhitespace }
        guard nonSpace.count >= 25 else { return false }
        var suspicious = 0
        for s in nonSpace {
            let v = s.value
            if v == 0xFFFD || (v >= 0xE000 && v <= 0xF8FF) || (v < 0x20) || (v >= 0x7F && v <= 0x9F) {
                suspicious += 1
            }
        }
        return suspicious * 100 >= nonSpace.count * 12
    }

    static func table(from url: URL, password: String? = nil) async throws -> CSVTable {
        guard let doc = PDFDocument(url: url) else { throw PDFError.unreadable }
        if doc.isLocked, !(password.map { doc.unlock(withPassword: $0) } ?? false) { throw PDFError.locked }
        let pdfPages = (0..<min(doc.pageCount, 200)).compactMap { doc.page(at: $0) }
        var rawPages: [String] = []
        var posPages: [String] = []
        var layoutPages: [String] = []
        var ocrCount = 0
        var ocrUsed = 0
        for page in pdfPages {
            let raw = page.string ?? ""
            let letters = raw.filter(\.isLetter).count
            let garbled = pageTextLooksGarbled(raw)
            let looksScanned = (letters < 30 || garbled)
            if looksScanned && ocrCount < 40 {
                let scanned = Scans.text(inPage: page)
                ocrCount += 1
                if scanned.filter(\.isLetter).count > letters || garbled {
                    rawPages.append(scanned)
                    posPages.append(scanned)
                    layoutPages.append(scanned)
                    ocrUsed += 1
                    continue
                }
            }
            rawPages.append(raw)
            posPages.append(positionalText(page))
            layoutPages.append(layoutText(page))
        }
        let text = rawPages.joined(separator: "\n")
        let allScanned = !pdfPages.isEmpty && ocrUsed == pdfPages.count
        return try await table(fromText: text, pages: rawPages,
                               positional: allScanned ? nil : posPages.joined(separator: "\n"),
                               layout: allScanned ? nil : layoutPages.joined(separator: "\n"),
                               url: url)
    }

    /// A photo or screenshot of a statement.
    static func table(fromImage url: URL) async throws -> CSVTable {
        guard let text = Scans.text(inImageAt: url) else { throw PDFError.unreadable }
        return try await table(fromText: text, pages: [text], positional: nil, layout: nil, url: url)
    }

    private static func table(fromText text: String, pages: [String], positional positionalText: String?, layout layoutText: String? = nil, url: URL) async throws -> CSVTable {

        let knownIssuer = detectIssuer(text)
        let last4 = accountDigits(inFileName: url.lastPathComponent) ?? detectLast4(text) ?? StatementReader.cardDigits(in: url)
        // A statement that prints no full date still says when it closes in its period or its file name. If
        // nothing does, today stands in, and the reading is marked as needing a look: the year of every
        // dated line is then a guess, and wrong dates must not be stored as if they were right.
        let printedClosing = closingDate(text: text, fileName: url.lastPathComponent)
        let closing = printedClosing ?? .now

        // PDFs store text in whatever order the bank's software wrote it. Usually that's reading
        // order; sometimes (Chase checking) amounts come out detached from their descriptions.
        // So read it both ways (as stored, and rebuilt row by row from positions on the page)
        // and keep whichever agrees with the statement's own printed totals.
        // Card statements print an account summary ("Purchases +$346.81, Payments/Credits -$1,818.04")
        // rather than section totals: that's just as good a check.
        // (The summary may only read correctly in one of the two text orders, so try both.)
        let summaryMatches = { (candidate: [CanonicalRow], removedAdjustments: Double) in
            matchesAccountSummary(text, rows: candidate, removedAdjustments: removedAdjustments)
                || (positionalText.map { matchesAccountSummary($0, rows: candidate, removedAdjustments: removedAdjustments) } ?? false)
        }
        let stored = parseLines(text, closing: closing)
        var best = stored
        if let positionalText {
            let positional = parseLines(positionalText, closing: closing)
            // The stored order can lose a heading ("PURCHASE") and file every charge as a credit; the
            // statement's own summary says which of the two readings is right.
            let storedTies = summaryMatches(stored.rows, stored.removedAdjustments)
            let positionalTies = summaryMatches(positional.rows, positional.removedAdjustments)
            if positionalTies != storedTies {
                if positionalTies { best = positional }
            } else if !storedTies, let printed = [parseLines(positionalText, closing: closing, signsAsPrinted: true),
                                                  parseLines(text, closing: closing, signsAsPrinted: true)].first(where: { summaryMatches($0.rows, $0.removedAdjustments) }) {
                // Neither ties, but taking every amount's sign as printed does: the headings were lost.
                best = printed
            } else if positional.score > stored.score || (positional.score == stored.score && positional.rows.count > stored.rows.count) {
                best = positional
            }
        }
        // Checking/savings statements with separate Deposits & Withdrawals columns (all positive numbers,
        // no separate section headers): use horizontal column positions from `layoutText` when present.
        if let layoutText, best.matched == 0, !summaryMatches(best.rows, best.removedAdjustments),
           let columnar = parseColumnarChecking(layoutText, closing: closing), !columnar.rows.isEmpty {
            let colTies = summaryMatches(columnar.rows, columnar.removedAdjustments)
            if colTies || columnar.matched > best.matched || (columnar.rows.count >= best.rows.count && columnar.rows.contains { $0.amount < 0 } && !best.rows.contains { $0.amount < 0 }) {
                best = columnar
            }
        }
        var rows = best.rows
        var cloudCheck: StatementCheck?
        if best.matched == 0, best.mismatched.isEmpty, summaryMatches(rows, best.removedAdjustments) { best.matched = 1 }
        // Unless our own reading already adds up to the statement's printed totals, let the powerful
        // model read it too (when this Mac has a key). It copes with layouts and scans the patterns
        // don't, and two independent readings that agree are as good as a printed total.
        let selfVerified = best.matched > 0 && best.mismatched.isEmpty
        // A month when nothing happened: the statement says so itself (it closes on the balance it
        // opened with). There is nothing to read, and it still proves the month is covered.
        let emptyCheck = rows.isEmpty ? (emptyStatement(text) ?? positionalText.flatMap(emptyStatement)) : nil
        let quiet = emptyCheck != nil
        // Send column-aligned layout text when available so the cloud reader sees Deposits vs Withdrawals columns.
        let cloudSource = layoutText ?? positionalText ?? text
        if !selfVerified, !quiet, CloudAI.canReadStatements,
           let cloud = await CloudStatementReader.read(text: cloudSource, closing: closing) {
            let total = { (list: [CanonicalRow]) in (list.reduce(0) { $0 + $1.amount } * 100).rounded() / 100 }
            let agree = cloud.rows.count == rows.count && total(cloud.rows) == total(rows)
            if cloud.verified || agree || summaryMatches(cloud.rows, cloud.removedAdjustments) {
                if !agree { rows = cloud.rows }
                cloudCheck = .verified
            } else if rows.isEmpty || !best.mismatched.isEmpty || positionalText == nil || cloud.rows.count >= rows.count {
                // Ours was empty, wrong, read off a picture, or less complete: take the model's.
                rows = cloud.rows
                cloudCheck = positionalText == nil ? .scanned : StatementCheck.none
            }
            // Nothing printed on the statement vouches for this reading. Have a different model read it
            // too: if the two agree line for line, that is as good as a total; if not, say which lines.
            if cloudCheck != .verified, !rows.isEmpty,
               let second = await CloudAI.$modelOverride.withValue(CloudStatementReader.secondReader, operation: {
                   await CloudStatementReader.read(text: cloudSource, closing: closing, job: "Reading statements: second opinion")
               }) {
                let differ = CloudStatementReader.differences(rows, second.rows)
                if differ.isEmpty {
                    cloudCheck = .verified
                } else if summaryMatches(second.rows, second.removedAdjustments) {
                    // They disagree, and the statement's own summary settles it in the second reading's favour.
                    rows = second.rows
                    cloudCheck = .verified
                } else {
                    cloudCheck = .mismatch("two readings of this statement disagree on \(differ.count == 1 ? "one line" : "\(differ.count) lines"): "
                                           + differ.prefix(8).joined(separator: "; ") + (differ.count > 8 ? "; and more" : ""))
                }
            }
        }
        // Whoever read it, a purchase paid with points is not a charge.
        rows = removePointsPaid(rows, text: positionalText ?? text)
        guard !rows.isEmpty || quiet else { throw PDFError.noTransactions }

        let head = String(text.prefix(1500))
        // A card statement mentions "savings" and "checking" in passing (rewards, payment instructions),
        // so only call it a bank account when it doesn't look like a card.
        let isCard = text.range(of: #"(?i)minimum payment due|credit (?:access )?line|credit limit|card ?member|pay over time"#, options: .regularExpression) != nil
        let kind: String? = isCard ? nil
            : text.range(of: #"(?i)checking account summary|checking summary"#, options: .regularExpression) != nil
            || head.range(of: #"(?i)\bchecking\b"#, options: .regularExpression) != nil ? "Checking"
            : text.range(of: #"(?i)savings account summary|savings summary"#, options: .regularExpression) != nil
            || head.range(of: #"(?i)\bsavings account\b"#, options: .regularExpression) != nil ? "Savings" : nil
        // A bank we've never heard of usually prints its name near the top.
        let issuer = knownIssuer ?? head.components(separatedBy: .newlines).prefix(12).map { $0.trimmingCharacters(in: .whitespaces) }.first { line in
            line.count >= 4 && line.count <= 50
                && line.range(of: #"(?i)\b(bank|credit union|fcu|financial|trust|savings & loan|federal)\b"#, options: .regularExpression) != nil
                && line.rangeOfCharacter(from: .decimalDigits) == nil
        }
        let signature = "pdf:\(issuer?.lowercased() ?? "statement"):\(last4 ?? "")"
        let name = [issuer, kind, last4.map { "••\($0)" }].compactMap { $0 }.joined(separator: " ")
        var table = CSVTable(header: ["Date", "Description", "Amount"],
                             rows: rows.map { [$0.date, $0.description, String(format: "%.2f", $0.amount)] },
                             signature: signature,
                             suggestedName: name.isEmpty ? nil : name)
        table.months = statementMonths(text)
        if let cloudCheck {
            table.check = cloudCheck
        } else if !best.mismatched.isEmpty {
            table.check = .mismatch(best.mismatched.joined(separator: ", "))
        } else if best.matched > 0 {
            table.check = .verified
        } else if positionalText == nil {
            table.check = .scanned
        }
        if let emptyCheck { table.check = emptyCheck }
        if printedClosing == nil, !rows.isEmpty {
            table.check = .mismatch("the statement prints no closing date, so the year of each date is a guess")
        }
        return table
    }

    private static let summaryMoneyRE = try! NSRegularExpression(pattern: #"[\d,]+\.\d{2}"#)
    private static let summaryLabelLock = NSLock()
    nonisolated(unsafe) private static var summaryLabelREs: [String: NSRegularExpression] = [:]
    private static func summaryLabelRE(_ label: String) -> NSRegularExpression? {
        summaryLabelLock.lock(); defer { summaryLabelLock.unlock() }
        if let cached = summaryLabelREs[label] { return cached }
        let pattern = "(?im)(?:^|\\s)(?:" + label + ")((?:\\s+[-+]?\\s?\\$?[\\d,]+\\.\\d{2}\\b)+)"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        summaryLabelREs[label] = re
        return re
    }

    /// Do the rows add up to the card's printed account summary? Money out must equal purchases plus
    /// cash advances, balance transfers, fees and interest; money in must equal payments and credits.
    static func matchesAccountSummary(_ text: String, rows: [CanonicalRow], removedAdjustments: Double = 0) -> Bool {
        // Every amount printed after a label, anywhere on a line. A statement can print several
        // summaries (Amex: Pay In Full, Pay Over Time, Account Total); any one that fits will do.
        // Every amount on the rest of the line counts: Amex prints three columns ("Total New Charges
        // $0.00 $2,384.41 $2,384.41": pay in full, pay over time, total), and the total is the last.
        let nsText = NSRange(text.startIndex..., in: text)
        func amounts(_ label: String) -> [Double] {
            guard let re = summaryLabelRE(label) else { return [] }
            var found: [Double] = []
            for m in re.matches(in: text, range: nsText) {
                guard let r = Range(m.range(at: 1), in: text) else { continue }
                let run = String(text[r])
                for token in summaryMoneyRE.matches(in: run, range: NSRange(run.startIndex..., in: run)) {
                    if let tr = Range(token.range, in: run), let value = MoneyParsing.parse(String(run[tr])) { found.append(value) }
                }
            }
            return found
        }
        let spent = rows.filter { $0.amount > 0 }.reduce(0) { $0 + $1.amount }
        let received = rows.filter { $0.amount < 0 }.reduce(0) { $0 - $1.amount }
        guard spent > 0 || received > 0 else { return false }
        // Fees and interest are printed in more than one place, sometimes as a column of zeros beside
        // the real figure; any printed combination that makes the sums agree is the statement agreeing.
        let other = (amounts("Cash Advances").first ?? 0) + (amounts("Balance Transfers").first ?? 0)
        let fees = Set(amounts("Fees(?: Charged)?").prefix(3) + amounts("Total Fees for this Period") + [0])
        let interest = Set(amounts("Interest(?: Charged)?").prefix(3) + amounts("Total Interest Charged for this Period") + [0])
        let extraOptions = Set(fees.flatMap { f in interest.map { other + f + $0 } })
        let purchases = amounts("Purchases") + amounts("New Charges") + amounts("Total New Charges") + amounts("Transactions")
            + amounts("Total new charges in this period")
        var credits = amounts("Payments?,? ?(?:and |& |/ ?)?(?:Other )?Credits") + amounts("Total Payments and Credits") + amounts("Total payments and credits in this period")
        if let payments = amounts("Payments").first { credits.append(payments + (amounts("Credits").first ?? 0)) }
        // A year-end summary prints "Total Charges" and "Total Credits" under each kind of spending
        // (Dining, Merchandise, …): together they must come to everything read.
        let groupCharges = amounts("Total Charges"), groupCredits = amounts("Total Credits")
        if groupCharges.count >= 2, abs(groupCharges.reduce(0, +) - spent) < 0.005, abs(groupCredits.reduce(0, +) - received) < 0.005 { return true }
        let outMatches = purchases.contains { p in abs(p - spent) < 0.005 || extraOptions.contains { abs(p + $0 - spent) < 0.005 } }
        let inMatches = credits.contains { abs($0 - received) < 0.005 }
        if outMatches && inMatches { return true }
        // Amex moves balances between "Pay In Full" and "Pay Over Time" with a matching charge and
        // credit that the reader leaves out, because they cancel. Only accept that tolerance when
        // internal adjustment pairs were actually removed (so missed equal charges/refunds never pass).
        if removedAdjustments > 0.005 {
            for p in purchases where p > 0 {
                for c in credits where c > 0 {
                    let moreIn = c - received
                    if abs(moreIn - removedAdjustments) < 0.005,
                       extraOptions.contains(where: { abs(p + $0 - spent - moreIn) < 0.005 }) { return true }
                }
            }
        }
        return false
    }

    struct PageFragment {
        let y: CGFloat
        let x: CGFloat
        let maxX: CGFloat
        let h: CGFloat
        let text: String
    }

    /// Detects a genuine 2-column vertical gutter (e.g. left summary sidebar beside right transaction list,
    /// or 2-column transactions) without splitting normal `Date | Description | Amount` tables.
    static func splitTwoColumns(_ fragments: [PageFragment], pageWidth: CGFloat) -> (left: [PageFragment], right: [PageFragment])? {
        guard pageWidth >= 300, fragments.count >= 16 else { return nil }
        let bins = Int(pageWidth) + 1
        var covered = [Int](repeating: 0, count: bins)
        for f in fragments {
            let lo = max(0, min(bins - 1, Int(f.x.rounded(.down))))
            let hi = max(lo, min(bins - 1, Int(f.maxX.rounded(.up))))
            for b in lo...hi { covered[b] += 1 }
        }
        let searchLo = Int(pageWidth * 0.34)
        let searchHi = Int(pageWidth * 0.66)
        guard searchLo < searchHi else { return nil }
        // Find widest near-empty band (at most 1 spanning header/footer fragment).
        var bestStart = -1, bestLen = 0, runStart = -1
        for x in searchLo...searchHi {
            if covered[x] <= 1 {
                if runStart == -1 { runStart = x }
                let len = x - runStart + 1
                if len > bestLen { bestLen = len; bestStart = runStart }
            } else {
                runStart = -1
            }
        }
        guard bestLen >= 22, bestStart >= 0 else { return nil }
        let splitX = CGFloat(bestStart) + CGFloat(bestLen) / 2
        let left = fragments.filter { $0.maxX <= splitX + 4 }
        let right = fragments.filter { $0.x >= splitX - 4 }
        // Both sides must look like substantial text columns (not just a right-hand money column).
        let rightProse = right.filter { $0.text.filter(\.isLetter).count >= 4 && $0.text.contains(" ") }
        let leftProse = left.filter { $0.text.filter(\.isLetter).count >= 4 }
        guard leftProse.count >= 6, rightProse.count >= 6 else { return nil }
        // Keep full-width banner lines with the left (top) pass so headers stay first.
        let spanning = fragments.filter { $0.x < splitX - 4 && $0.maxX > splitX + 4 }
        return (spanning + left, right)
    }

    private static func groupRows(_ fragments: [PageFragment], preserveSpacing: Bool, pageWidth: CGFloat) -> String {
        guard !fragments.isEmpty else { return "" }
        let heights = fragments.map(\.h).filter { $0 > 1 && $0 < 40 }.sorted()
        let medianH = heights.isEmpty ? 9.0 : heights[heights.count / 2]
        let yTol = max(2.5, min(6.0, medianH * 0.45))
        let sorted = fragments.sorted { $0.y > $1.y }
        var rows: [[PageFragment]] = []
        var lastY = CGFloat.infinity
        for f in sorted {
            if abs(f.y - lastY) > yTol { rows.append([]); lastY = f.y }
            rows[rows.count - 1].append(f)
        }
        let charW = max(3.5, pageWidth / 120.0)
        return rows.map { row -> String in
            let ordered = row.sorted { $0.x < $1.x }
            guard preserveSpacing else { return ordered.map(\.text).joined(separator: " ") }
            var line = ""
            var cursor = 0
            for f in ordered {
                let targetCol = max(cursor == 0 ? 0 : cursor + 1, Int((f.x / charW).rounded()))
                let pad = min(40, max(cursor == 0 ? 0 : 1, targetCol - cursor))
                if pad > 0 { line += String(repeating: " ", count: pad); cursor += pad }
                line += f.text
                cursor += f.text.count
            }
            return line
        }.joined(separator: "\n")
    }

    private static func pageFragments(_ page: PDFPage) -> (fragments: [PageFragment], width: CGFloat)? {
        let box = page.bounds(for: .mediaBox)
        guard let all = page.selection(for: box) else { return nil }
        var fragments: [PageFragment] = []
        for line in all.selectionsByLine() {
            let bounds = line.bounds(for: page)
            let text = (line.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { fragments.append(PageFragment(y: bounds.midY, x: bounds.minX, maxX: bounds.maxX, h: bounds.height, text: text)) }
        }
        return (fragments, box.width)
    }

    /// Rebuilds the visual rows of a page: text fragments at the same height are one row, read left to right,
    /// de-interleaving genuine 2-column layouts so unrelated columns don't merge.
    static func positionalText(_ page: PDFPage) -> String {
        guard let (fragments, width) = pageFragments(page), !fragments.isEmpty else { return page.string ?? "" }
        if let cols = splitTwoColumns(fragments, pageWidth: width) {
            return groupRows(cols.left, preserveSpacing: false, pageWidth: width) + "\n"
                + groupRows(cols.right, preserveSpacing: false, pageWidth: width)
        }
        return groupRows(fragments, preserveSpacing: false, pageWidth: width)
    }

    /// Column-aligned monospace text preserving horizontal gaps so separate Deposits/Withdrawals columns stay distinct.
    static func layoutText(_ page: PDFPage) -> String {
        guard let (fragments, width) = pageFragments(page), !fragments.isEmpty else { return page.string ?? "" }
        if let cols = splitTwoColumns(fragments, pageWidth: width) {
            return groupRows(cols.left, preserveSpacing: true, pageWidth: width) + "\n"
                + groupRows(cols.right, preserveSpacing: true, pageWidth: width)
        }
        return groupRows(fragments, preserveSpacing: true, pageWidth: width)
    }

    /// Parses checking/savings tables that put Deposits and Withdrawals in separate horizontal columns
    /// with all positive amounts and no separate section headers. Uses column character offsets from `layoutText`.
    static func parseColumnarChecking(_ layoutText: String, closing: Date) -> Parsed? {
        let lines = layoutText.components(separatedBy: .newlines)
        // Find a table header line naming both a credit/deposit column and a debit/withdrawal column.
        let depositWords = ["deposits", "additions", "credits", "deposit", "credit"]
        let withdrawalWords = ["withdrawals", "subtractions", "debits", "withdrawal", "debit", "checks"]
        let balanceWords = ["balance", "ending balance", "daily balance"]
        var depositCol: Int?, withdrawalCol: Int?, balanceCol: Int?
        var headerIndex: Int?
        for (idx, raw) in lines.enumerated() {
            let lower = raw.lowercased()
            guard lower.contains("date") || lower.contains("description") else { continue }
            let depPos = depositWords.compactMap { lower.range(of: $0).map { lower.distance(from: lower.startIndex, to: $0.lowerBound) } }.min()
            let wdPos = withdrawalWords.compactMap { lower.range(of: $0).map { lower.distance(from: lower.startIndex, to: $0.lowerBound) } }.min()
            guard let dep = depPos, let wd = wdPos, abs(dep - wd) >= 6 else { continue }
            depositCol = dep
            withdrawalCol = wd
            balanceCol = balanceWords.compactMap { lower.range(of: $0).map { lower.distance(from: lower.startIndex, to: $0.lowerBound) } }.first(where: { $0 > max(dep, wd) })
            headerIndex = idx
            break
        }
        guard let depCol = depositCol, let wdCol = withdrawalCol, let startIdx = headerIndex else { return nil }

        let cal = Calendar.current
        let closingYear = cal.component(.year, from: closing)
        let closingMonth = cal.component(.month, from: closing)
        let tokenRE = try! NSRegularExpression(pattern: #"\S+"#)
        var out = Parsed()

        for raw in lines[(startIdx + 1)...] {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("total ") || lower.hasPrefix("ending balance") || lower.hasPrefix("beginning balance") { continue }
            let ns = raw as NSString
            let matches = tokenRE.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            var tokens: [(col: Int, text: String)] = matches.map { ($0.range.location, ns.substring(with: $0.range)) }
            guard tokens.count >= 3 else { continue }
            let plainTokens = tokens.map(\.text)
            guard let (date, used) = leadingDate(plainTokens[...], cal: cal, closingYear: closingYear, closingMonth: closingMonth) else { continue }
            tokens.removeFirst(used)
            if let (_, used2) = leadingDate(tokens.map(\.text)[...], cal: cal, closingYear: closingYear, closingMonth: closingMonth) {
                tokens.removeFirst(used2)
            }
            // Locate money tokens and classify by closest column center (ignoring Balance column).
            let moneyTokens = tokens.enumerated().filter {
                moneyRE.firstMatch(in: $0.element.text, range: NSRange($0.element.text.startIndex..., in: $0.element.text)) != nil
            }
            guard !moneyTokens.isEmpty else { continue }
            var chosenAmount: Double?
            var descEndIdx = moneyTokens[0].offset
            for entry in moneyTokens {
                let col = entry.element.col + entry.element.text.count / 2
                if let bal = balanceCol, abs(col - bal) < min(abs(col - depCol), abs(col - wdCol)) { continue }
                guard let val = parseMoney(entry.element.text), val != 0 else { continue }
                let isDeposit = abs(col - depCol) < abs(col - wdCol)
                chosenAmount = isDeposit ? -abs(val) : abs(val)
                descEndIdx = min(descEndIdx, entry.offset)
                break
            }
            guard let amount = chosenAmount else { continue }
            let description = tokens[..<descEndIdx].map(\.text).joined(separator: " ")
            guard description.filter(\.isLetter).count >= 3, !isSummaryLine(description), !isProse(description) else { continue }
            out.rows.append(CanonicalRow(date: DateParsing.iso.string(from: date), description: description, amount: (amount * 100).rounded() / 100))
        }
        return out.rows.isEmpty ? nil : out
    }

    // MARK: Metadata

    /// Quick check of the first page for statement wording (for PDFs named only by date).
    nonisolated static func looksLikeStatement(_ url: URL) -> Bool {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size < 8_000_000, let doc = PDFDocument(url: url), !doc.isLocked,
              let first = doc.page(at: 0)?.string?.lowercased() else { return false }
        let phrases = ["closing date", "statement period", "new balance", "account ending", "statement closing",
                       "beginning balance", "ending balance", "payment due date", "minimum payment"]
        if first.contains("year-end summary"), first.contains("prepared for") || first.contains("member since") { return true }
        return phrases.filter(first.contains).count >= 2
    }

    private static let issuers = ["American Express", "Chase", "Citi", "Capital One", "Bank of America", "Wells Fargo",
                                  "Discover", "U.S. Bank", "Barclays", "Synchrony", "PNC", "TD Bank", "Fidelity",
                                  "Charles Schwab", "Ally", "USAA", "Navy Federal", "Apple Card", "Goldman Sachs", "Coinbase",
                                  // A bank missing from this list is named after whichever listed bank its statement
                                  // mentions first, often a card that was paid from the account.
                                  "First Republic", "Citizens", "HSBC", "SoFi", "Truist", "Regions", "KeyBank", "Santander",
                                  "M&T Bank", "Fifth Third", "Huntington", "BMO", "Marcus", "Morgan Stanley", "Merrill",
                                  "E*TRADE", "Vanguard", "Robinhood", "Wealthfront", "Betterment", "Silicon Valley Bank"]

    private static let issuerRegexes: [(name: String, re: NSRegularExpression)] = issuers.compactMap { name in
        (try? NSRegularExpression(pattern: "\\b" + NSRegularExpression.escapedPattern(for: name) + "\\b", options: .caseInsensitive)).map { (name, $0) }
    }
    private static let pointsPaidRE = try! NSRegularExpression(pattern: #"(?m)^(\d\d)/(\d\d) .{4,70}? (\d[\d,]*\.\d\d) ([\d,]+)\s*$"#)
    private static let detectLast4RE = try! NSRegularExpression(pattern: #"(?:ending in|account ending|acct ending|account number|account #|card number)[^0-9]{0,40}?(?:[x*•\d]{1,}[\s-]){0,3}(\d{4,5})\b"#, options: .caseInsensitive)
    private static let phoneSuffixRE = try! NSRegularExpression(pattern: #"(?:\b1[\s.-])?\(?\b\d{3}\)?[\s.-]\d{3}[\s.-]$"#)
    private static let namedPeriodRE = try! NSRegularExpression(pattern: #"\b([A-Za-z]{3})[a-zA-Z]*\.? (\d{1,2})(?:, (\d{4}))?\s*(?:[–—-]|through|to)?\s*([A-Za-z]{3})[a-zA-Z]*\.? (\d{1,2}), (\d{4})"#, options: .caseInsensitive)
    private static let dayFirstPeriodRE = try! NSRegularExpression(pattern: #"\b(\d{1,2}) ([A-Za-z]{3})[a-zA-Z]*\.?(?: (\d{4}))?\s*(?:[–—-]|through|to)\s*(\d{1,2}) ([A-Za-z]{3})[a-zA-Z]*\.? (\d{4})\b"#, options: .caseInsensitive)
    private static let slashedPeriodRE = try! NSRegularExpression(pattern: #"(\d{1,2}[/-]\d{1,2}[/-]\d{2,4}) ?(?:[–—-]|through|to) ?(\d{1,2}[/-]\d{1,2}[/-]\d{2,4})"#)
    private static let isoPeriodRE = try! NSRegularExpression(pattern: #"(\d{4}-\d{2}-\d{2})\s*(?:[–—-]|through|to)\s*(\d{4}-\d{2}-\d{2})"#)
    private static let numericDateRE = try! NSRegularExpression(pattern: #"\b(\d{1,2}/\d{1,2}/(?:\d{4}|\d{2})|\d{4}-\d{2}-\d{2})\b"#)
    private static let namedDateRE = try! NSRegularExpression(pattern: #"\b((?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.? \d{1,2}, \d{4}|\d{1,2} (?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.? \d{4})\b"#, options: .caseInsensitive)
    private static let fileFullDateRE = try! NSRegularExpression(pattern: #"(?<!\d)(20\d{2})[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])(?!\d)"#)
    private static let fileMonthRE = try! NSRegularExpression(pattern: #"(?<!\d)(20\d{2})[-_.](0[1-9]|1[0-2])(?!\d)"#)
    private static let fileYearRE = try! NSRegularExpression(pattern: #"(?<!\d)(20\d{2})(?!\d)"#)
    private static let moneyRE = try! NSRegularExpression(pattern: moneyToken)
    private static let ledgerStyleRE = try! NSRegularExpression(pattern: #"(?im)^.*total (?:withdrawals|checks)[^\n]*\d ?-(?: .*)?$"#)
    private static let ledgerHeadingRE = try! NSRegularExpression(pattern: #"(?im)^(?:\d+ )?total ([a-z][a-z &]+?) \$[\d,]+\.\d\d"#)
    private static let checkTripleRE = try! NSRegularExpression(pattern: #"(\d{2,7})\*? (\d{1,2}/\d{1,2}) \$?([\d,]+\.\d\d)"#)
    private static let yearLeadRE = try! NSRegularExpression(pattern: #"^(19|20)\d\d\b"#)

    static func detectIssuer(_ text: String) -> String? {
        let head = String(text.prefix(6000))
        // Web addresses are the most reliable clue ("americanexpress.com" on an Amex Platinum statement).
        let domains = [("americanexpress.com", "American Express"), ("chase.com", "Chase"), ("citi.com", "Citi"),
                       ("capitalone.com", "Capital One"), ("bankofamerica.com", "Bank of America"),
                       ("wellsfargo.com", "Wells Fargo"), ("discover.com", "Discover"), ("usbank.com", "U.S. Bank")]
        func matchKnown(in slice: String) -> String? {
            var best: (String, String.Index)?
            for (domain, name) in domains {
                if let r = slice.range(of: domain, options: .caseInsensitive), best == nil || r.lowerBound < best!.1 { best = (name, r.lowerBound) }
            }
            let ns = NSRange(slice.startIndex..., in: slice)
            for (name, re) in issuerRegexes {
                if let m = re.firstMatch(in: slice, range: ns), let r = Range(m.range, in: slice), best == nil || r.lowerBound < best!.1 {
                    best = (name, r.lowerBound)
                }
            }
            return best?.0
        }
        // Check header lines in order (stopping before transaction rows) so a regional bank or credit union
        // masthead at the top of page 1 wins over a big bank mentioned later in a transaction line ("CHASE AUTOPAY").
        let headerLines = head.components(separatedBy: .newlines).prefix(14)
        for raw in headerLines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // Stop scanning header once we reach dated/amount transaction lines.
            if line.range(of: #"^(?:\d{1,2}[/-]\d{1,2}|\d{4}-\d{2}-\d{2})\b"#, options: .regularExpression) != nil { break }
            if let known = matchKnown(in: line) { return known }
            if line.count >= 4 && line.count <= 50
                && line.range(of: #"(?i)\b(bank|credit union|fcu|financial|trust|savings & loan|federal)\b"#, options: .regularExpression) != nil
                && line.rangeOfCharacter(from: .decimalDigits) == nil {
                return nil
            }
        }
        return matchKnown(in: head)
    }

    /// Card statements list purchases that were paid with reward points in their own section
    /// ("Shop with Points Activity": date, shop, amount, points used). Those never reached the
    /// balance, so a reading that picked them up as charges has them taken out again. A line is
    /// only dropped when its amount appears nowhere else on the statement.
    static func removePointsPaid(_ rows: [CanonicalRow], text: String) -> [CanonicalRow] {
        guard let start = text.range(of: "shop with points activity", options: .caseInsensitive) else { return rows }
        let section = String(text[start.lowerBound...].prefix(3_000))
        var paid: [(day: String, amount: Double)] = []
        for m in pointsPaidRE.matches(in: section, range: NSRange(section.startIndex..., in: section)) {
            func group(_ i: Int) -> String { Range(m.range(at: i), in: section).map { String(section[$0]) } ?? "" }
            guard let amount = Double(group(3).replacingOccurrences(of: ",", with: "")),
                  let points = Double(group(4).replacingOccurrences(of: ",", with: "")), abs(points - amount * 100) <= 1 else { continue }
            // Printed anywhere else too? Then it is also a real charge, and stays.
            let printed = text.components(separatedBy: group(3)).count - 1
            if printed <= 1 { paid.append(("\(group(1))-\(group(2))", amount)) }
        }
        guard !paid.isEmpty else { return rows }
        var left = paid
        return rows.filter { row in
            guard row.amount > 0, let hit = left.firstIndex(where: { abs($0.amount - row.amount) < 0.005 && row.date.hasSuffix($0.day) }) else { return true }
            left.remove(at: hit)
            return false
        }
    }

    /// A statement that lists nothing: it prints a billing period and its opening and closing
    /// balances, and no lines. Usually a month when nothing happened (the balances match, so it is
    /// as good as verified). Rarely the bank printed a changed balance and no lines; that is kept
    /// too, marked as not adding up, because the month is still accounted for.
    static func emptyStatement(_ text: String) -> StatementCheck? {
        func amount(after label: String) -> Double? {
            guard let r = text.range(of: "(?i)\\b(?:\(label)) balance[^0-9$-]{0,40}(-?\\$?\\s?-?[0-9][0-9,]*\\.[0-9]{2})", options: .regularExpression) else { return nil }
            guard let num = text[r].range(of: #"-?\$?\s?-?[0-9][0-9,]*\.[0-9]{2}$"#, options: .regularExpression) else { return nil }
            return MoneyParsing.parse(String(text[r][num]))
        }
        guard !statementMonths(text).isEmpty, let opening = amount(after: "beginning|previous|opening"),
              let closing = amount(after: "ending|new|closing") else { return nil }
        return abs(opening - closing) < 0.005 ? .verified : .mismatch("the balance changed, but the statement lists no transactions")
    }

    /// Banks name downloads after the account as it is today ("20260125-statements-1234-.pdf",
    /// "1234 - Checking - Aug 21, 2026.pdf"), even when an older statement inside still prints a
    /// replaced card's number, or prints its number in a way that can't be read. Trust the file name there.
    static func accountDigits(inFileName name: String) -> String? {
        // Capital One's year-end summaries: "Smry_2021_1234.pdf".
        if let r = name.range(of: #"^Smry_\d{4}_\d{4}(?=\.pdf$)"#, options: [.regularExpression, .caseInsensitive]) { return String(name[r].suffix(4)) }
        return (name.range(of: #"statements-\d{4}-"#, options: .regularExpression)
            ?? name.range(of: #"^\d{4} - (?=[A-Za-z])"#, options: .regularExpression))
            .map { String(name[$0].filter(\.isNumber)) }
    }

    static func detectLast4(_ text: String) -> String? {
        // A label whose number isn't in the text ("Account Number:" with the digits drawn so they
        // can't be copied) can reach past it to the next figure, often the bank's phone number
        // ("Service Center: 1-800-935-9935"). Four digits that end a phone number are not an account.
        let found = detectLast4RE
            .matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range(at: 1), in: text) }
            .first { r in
                let start = text.index(r.lowerBound, offsetBy: -12, limitedBy: text.startIndex) ?? text.startIndex
                let prefix = String(text[start..<r.lowerBound])
                return phoneSuffixRE.firstMatch(in: prefix, range: NSRange(prefix.startIndex..., in: prefix)) == nil
            }
        guard let r = found else {
            // "Primary Account: 000012345678901" (Chase checking)
            if let r = text.range(of: #"(?i)primary account[:\s]+\d{6,}"#, options: .regularExpression) {
                return String(text[r].filter(\.isNumber).suffix(4))
            }
            return nil
        }
        return String(text[r].suffix(4))
    }

    /// The billing period a statement prints ("Sep 13 – Oct 12, 2026", "09/26/26 - 10/25/26"), as the
    /// months it touches. A month with a statement but no purchases is covered, not missing.
    static func statementMonths(_ text: String) -> [String] {
        guard let period = statementPeriod(text) else {
            // A year-end summary covers every month of its year.
            return yearEndSummaryYear(text).map { year in (1...12).map { String(format: "%04d-%02d", year, $0) } } ?? []
        }
        var m = Month(date: period.start), end = Month(date: period.end)
        var out: [String] = []
        while m <= end { out.append(m.key); m = m.adding(1) }
        return out
    }

    /// The first and last day of the billing period a statement prints.
    static func statementPeriod(_ text: String) -> (start: Date, end: Date)? {
        let head = String(text.prefix(8000))
        let cal = Calendar.current
        func validDate(year: Int, month: Int, day: Int) -> Date? {
            let dc = DateComponents(year: year, month: month, day: day)
            guard dc.isValidDate(in: cal) else { return nil }
            return cal.date(from: dc)
        }
        func result(_ start: Date, _ end: Date) -> (start: Date, end: Date)? {
            let days = cal.dateComponents([.day], from: start, to: end).day ?? 0
            return (20...40).contains(days) ? (start, end) : nil
        }
        let nsHead = NSRange(head.startIndex..., in: head)
        for m in namedPeriodRE.matches(in: head, range: nsHead) {
            func group(_ i: Int) -> String? { Range(m.range(at: i), in: head).map { String(head[$0]) } }
            guard let m1 = group(1).flatMap({ monthNames.firstIndex(of: $0.lowercased()) }), let d1 = group(2).flatMap(Int.init),
                  let m2 = group(4).flatMap({ monthNames.firstIndex(of: $0.lowercased()) }), let d2 = group(5).flatMap(Int.init),
                  let y2 = group(6).flatMap(Int.init) else { continue }
            let y1 = group(3).flatMap(Int.init) ?? (m1 > m2 ? y2 - 1 : y2)
            if let start = validDate(year: y1, month: m1 + 1, day: d1),
               let end = validDate(year: y2, month: m2 + 1, day: d2), let period = result(start, end) { return period }
        }
        for m in dayFirstPeriodRE.matches(in: head, range: nsHead) {
            func group(_ i: Int) -> String? { Range(m.range(at: i), in: head).map { String(head[$0]) } }
            guard let d1 = group(1).flatMap(Int.init), let m1 = group(2).flatMap({ monthNames.firstIndex(of: $0.lowercased()) }),
                  let d2 = group(4).flatMap(Int.init), let m2 = group(5).flatMap({ monthNames.firstIndex(of: $0.lowercased()) }),
                  let y2 = group(6).flatMap(Int.init) else { continue }
            let y1 = group(3).flatMap(Int.init) ?? (m1 > m2 ? y2 - 1 : y2)
            if let start = validDate(year: y1, month: m1 + 1, day: d1),
               let end = validDate(year: y2, month: m2 + 1, day: d2), let period = result(start, end) { return period }
        }
        for m in isoPeriodRE.matches(in: head, range: nsHead) {
            guard let a = Range(m.range(at: 1), in: head), let b = Range(m.range(at: 2), in: head),
                  let start = DateParsing.isoDay(String(head[a])), let end = DateParsing.isoDay(String(head[b])),
                  let period = result(start, end) else { continue }
            return period
        }
        for m in slashedPeriodRE.matches(in: head, range: nsHead) {
            guard let a = Range(m.range(at: 1), in: head), let b = Range(m.range(at: 2), in: head),
                  let start = slashDate(String(head[a]).replacingOccurrences(of: "-", with: "/")),
                  let end = slashDate(String(head[b]).replacingOccurrences(of: "-", with: "/")), let period = result(start, end) else { continue }
            return period
        }
        return nil
    }

    /// The billing period printed in a PDF statement file, as yyyy-MM-dd; nil when it prints none.
    nonisolated static func period(ofPDF data: Data, password: String? = nil) -> (start: String, end: String)? {
        guard let doc = PDFDocument(data: data) else { return nil }
        if doc.isLocked {
            guard let password, doc.unlock(withPassword: password) else { return nil }
        }
        let text = (0..<min(doc.pageCount, 3)).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
        guard let period = statementPeriod(text) else { return nil }
        return (DateParsing.iso.string(from: period.start), DateParsing.iso.string(from: period.end))
    }

    /// The year a year-end summary covers ("Year-End Summary 2024", Capital One): a whole year of
    /// charges grouped by kind of spending, dated without a year, with no billing period or balance.
    static func yearEndSummaryYear(_ text: String) -> Int? {
        guard let r = text.prefix(3000).range(of: #"(?i)year-end summary\s+(19|20)\d\d\b"#, options: .regularExpression) else { return nil }
        return Int(text.prefix(3000)[r].suffix(4))
    }

    /// Explicit closing or period-end date printed with a label.
    private static func explicitClosingDate(_ text: String) -> Date? {
        // A year-end summary closes on the last day of its year.
        if let year = yearEndSummaryYear(text) { return Calendar.current.date(from: DateComponents(year: year, month: 12, day: 31)) }
        // "Billing Period: 10/08/26-11/06/26" (Citi) or "Opening/Closing Date 10/04/26 - 11/03/26" (Chase): the end date.
        if let r = text.range(of: #"(?i)(billing period|statement period|opening/closing date)[:\s]+\d{1,2}/\d{1,2}/\d{2,4}\s*[-–]\s*(\d{1,2}/\d{1,2}/\d{2,4})"#,
                              options: .regularExpression) {
            let end = String(text[r]).split(whereSeparator: { $0 == "-" || $0 == "–" || $0.isWhitespace }).last.map(String.init) ?? ""
            if let d = slashDate(end), Calendar.current.component(.year, from: d) >= 2000 { return d }
        }
        // "For the Period 1/1/26 to 1/30/26" (Chase checking)
        if let r = text.range(of: #"(?i)for the period\s+\d{1,2}/\d{1,2}/\d{2,4}\s+to\s+(\d{1,2}/\d{1,2}/\d{2,4})"#, options: .regularExpression) {
            let end = String(text[r]).split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
            if let d = slashDate(end), Calendar.current.component(.year, from: d) >= 2000 { return d }
        }
        // Most statements say it outright (numeric or named dates like "Closing Date: March 31, 2024").
        if let r = text.range(of: #"(?i)(closing date|statement closing date|closing date of billing cycle|statement date)[:\s]+(\d{1,2}/\d{1,2}/\d{2,4})"#,
                              options: .regularExpression) {
            let s = String(text[r]).split(whereSeparator: { $0.isWhitespace || $0 == ":" }).last.map(String.init) ?? ""
            if let d = slashDate(s),
               Calendar.current.component(.year, from: d) >= 2000 { return d }
        }
        if let r = text.range(of: #"(?i)(closing date|statement closing date|closing date of billing cycle|statement date)[:\s]+((?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.? \d{1,2}, \d{4})"#,
                              options: .regularExpression) {
            let matched = String(text[r])
            if let dm = namedDateRE.firstMatch(in: matched, range: NSRange(matched.startIndex..., in: matched)),
               let dr = Range(dm.range(at: 1), in: matched) {
                let s = String(matched[dr]).replacingOccurrences(of: ".", with: "")
                for f in ["MMMM d, yyyy", "MMM d, yyyy"] {
                    if let d = DateParsing.parse(s, format: f), Calendar.current.component(.year, from: d) >= 2000 { return d }
                }
            }
        }
        return nil
    }

    /// The latest full date printed on the statement, used to fill in missing years.
    static func detectClosingDate(_ text: String) -> Date? {
        if let explicit = explicitClosingDate(text) { return explicit }
        if let end = statementPeriod(text)?.end { return end }
        var dates: [Date] = []
        let ns = NSRange(text.startIndex..., in: text)
        for m in numericDateRE.matches(in: text, range: ns) {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let s = String(text[r])
            if let d = DateParsing.isoDay(s) ?? slashDate(s) { dates.append(d) }
        }
        for m in namedDateRE.matches(in: text, range: ns) {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let s = String(text[r]).replacingOccurrences(of: ".", with: "")
            for f in ["MMMM d, yyyy", "MMM d, yyyy", "d MMMM yyyy", "d MMM yyyy"] {
                if let d = DateParsing.parse(s, format: f) { dates.append(d); break }
            }
        }
        let limit = Date.now.addingTimeInterval(45 * 24 * 3600)
        return dates.filter { $0 <= limit && Calendar.current.component(.year, from: $0) >= 2000 }.max()
    }

    /// When the statement closes: the date it prints, else the end of its period, else a date in its file name
    /// ("20260125-statements-1234-.pdf", "Statement_2026-01.pdf", "2026"). Nil when nothing says.
    static func closingDate(text: String, fileName: String) -> Date? {
        if let printed = detectClosingDate(text) { return printed }
        let limit = Date.now.addingTimeInterval(45 * 24 * 3600)
        func group(_ m: NSTextCheckingResult, _ i: Int) -> Int? { Range(m.range(at: i), in: fileName).flatMap { Int(fileName[$0]) } }
        let cal = Calendar.current
        let range = NSRange(fileName.startIndex..., in: fileName)
        var found: Date?
        if let m = fileFullDateRE.firstMatch(in: fileName, range: range), let y = group(m, 1), let mo = group(m, 2), let d = group(m, 3) {
            let dc = DateComponents(year: y, month: mo, day: d)
            if dc.isValidDate(in: cal) { found = cal.date(from: dc) }
        } else if let m = fileMonthRE.firstMatch(in: fileName, range: range), let y = group(m, 1), let mo = group(m, 2),
                  let first = cal.date(from: DateComponents(year: y, month: mo, day: 1)) {
            found = cal.date(byAdding: DateComponents(month: 1, day: -1), to: first)
        } else if let m = fileYearRE.firstMatch(in: fileName, range: range), let y = group(m, 1) {
            found = cal.date(from: DateComponents(year: y, month: 12, day: 31))
        }
        return found.flatMap { $0 <= limit ? $0 : nil }
    }

    /// "11/03/26" or "11/03/2026" (a plain "M/d/yyyy" parse would read "26" as the year 26).
    static func slashDate(_ s: String) -> Date? {
        guard let year = s.split(separator: "/").last else { return nil }
        return DateParsing.parse(s, format: year.count == 4 ? "M/d/yyyy" : "M/d/yy")
    }

    // MARK: Pattern matching

    /// "1,234.56", "$12.00", "(45.00)", "12.00CR", and amounts under a dollar written ".79" or "-.79".
    private static let moneyToken = #"^\(?-?\$?-?(?:[\d,]*\d)?\.\d{2}\)?(?:CR|DR)?-?$"#
    private static let monthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let skipWords = ["payment due", "credit limit", "available credit", "interest charged",
                                    "annual percentage", "page "]
    /// "New Balance" is a summary label, and also a shoe shop ("NEW BALANCE NYC", "New Balance Athletics"):
    /// only the label wording is skipped.
    private static let newBalanceLabel = try! NSRegularExpression(pattern: #"^new balance(?:$|\s*[:$(\d-]|\s+(?:as|on|of|is|due|total|this|for|summary)\b)"#, options: .caseInsensitive)
    /// "Total", "Balance", "Minimum" and "Previous" begin summary labels ("Total fees charged", "Previous balance") and
    /// also merchants (Total Wine, Balance Bar, Minimum Wage Cafe): only the label wording is skipped.
    private static let summaryLabel = try! NSRegularExpression(pattern: #"^(?:total|balance|minimum|previous)(?:$|\s+(?:(?:new|fees?|interest|purchases?|payments?|credits?|charges?|cash|balance|amount|activity|for|this|the|new|deposits?|withdrawals?|checks?|debits?|additions?|subtractions?|account|days?|rewards?|points|due|forward|summary|last|from|as|owed|ending|beginning|brought|at|on|previous|statement|transfers?|finance|monthly|annual|credit|limit|adjustments?|billing|period|year|ytd|\d|\$)\b))"#, options: .caseInsensitive)
    private static func isSummaryLine(_ description: String) -> Bool {
        let lower = description.lowercased()
        if skipWords.contains(where: lower.hasPrefix) { return true }
        let whole = NSRange(description.startIndex..., in: description)
        if newBalanceLabel.firstMatch(in: description, range: whole) != nil { return true }
        return summaryLabel.firstMatch(in: description, range: NSRange(description.startIndex..., in: description)) != nil
    }

    struct Parsed {
        var rows: [CanonicalRow] = []
        /// Sections whose rows add up to the "Total …" line the statement prints.
        var matched = 0
        var mismatched: [String] = []
        var removedAdjustments: Double = 0
        var score: Int { matched * 10 - mismatched.count * 10 }
    }

    /// Handles these layouts:
    ///   one line:    "10/14  BEST BUY 00012          1,249.99"
    ///   several:     "10/18/26 WYNN LAS VEGAS HOTEL/H LAS VEGAS NV" … detail lines … "$2,152.54 ⧫"   (Amex)
    ///   checks:      "178 02/23 180.00"   (under "Checks Paid")
    /// Text after a date that reads like a sentence or a summary label, not a merchant.
    /// (Lower case alone proves nothing: "eBay" and "iHerb" are merchants.)
    private static func isProse(_ description: String) -> Bool {
        let lower = description.lowercased()
        let first = lower.split(separator: " ").first.map(String.init) ?? ""
        if ["on", "to", "of", "in", "and", "or", "the", "by", "if", "for", "at", "is", "as", "when", "we", "you", "your"].contains(first),
           description.first?.isLowercase == true { return true }
        let label = lower.trimmingCharacters(in: CharacterSet(charactersIn: " -+:"))
        return ["payments", "purchases", "transactions", "other credits", "cash advances", "previous balance", "new balance"].contains(label)
    }

    /// - signsAsPrinted: ignore section headings and take each amount's direction from its own sign
    ///   (a card statement prints credits with a minus). For statements whose headings didn't
    ///   survive into the text, where "credits" would otherwise swallow every charge after it.
    static func parseLines(_ text: String, closing: Date, signsAsPrinted: Bool = false) -> Parsed {
        var out = Parsed()
        var sectionIsCredit = false
        var sectionTitle = ""
        var sectionSum = 0.0, sectionCount = 0
        let cal = Calendar.current
        let closingYear = cal.component(.year, from: closing)
        let closingMonth = cal.component(.month, from: closing)
        func leading(_ tokens: ArraySlice<String>) -> (Date, Int)? {
            leadingDate(tokens, cal: cal, closingYear: closingYear, closingMonth: closingMonth)
        }
        let isMoney: (String) -> Bool = { t in
            moneyRE.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
        }
        // Coinbase heads its purchases with the single word "Transactions". Other banks print that
        // word in passing (Chase, in the middle of a section), so only Coinbase's counts as a heading.
        let bareTransactionsHeading = text.contains("Coinbase One Card")
        // Some banks (First Republic) print a ledger: money out carries a trailing minus ("$87.37-"),
        // and who it went to is on the line underneath ("ACH DEBIT $87.37-" / "CITI AUTOPAY/PAYMENT").
        // There the section says the direction, and the line underneath belongs to the row above:
        // it is never a heading, even when it holds a word like "credit" or "payment".
        // (In a month with no withdrawals the telltale minus is on the checks total instead.)
        let nsText = NSRange(text.startIndex..., in: text)
        let ledgerStyle = ledgerStyleRE.firstMatch(in: text, range: nsText) != nil
        // Its sections are the things it prints totals for ("Total Deposits and Credits $…").
        var ledgerHeadings: Set<String> = []
        if ledgerStyle {
            for m in ledgerHeadingRE.matches(in: text, range: nsText) {
                if let r = Range(m.range(at: 1), in: text) { ledgerHeadings.insert(text[r].lowercased()) }
            }
        }
        /// The row a detail line would belong to (the one just read), and how many it has taken.
        var detailFor: Int?
        var detailsTaken = 0
        // A charge whose amount is on a later line.
        var pending: (date: Date, description: String, linesWaited: Int)?
        // The row just added from a bare amount with no "$": the next line may hold the real dollars.
        var foreignCandidate: Int?
        var foreignLinesLeft = 0

        // Statements with several cardholders print the holder's name in front of every merchant.
        let holders = Redactor.holderNames(in: text).map { $0.uppercased() + " " }
        func add(_ date: Date, _ fullDescription: String, _ rawAmount: Double) {
            var description = fullDescription
            if let name = holders.first(where: { description.uppercased().hasPrefix($0) }) {
                description = String(description.dropFirst(name.count)).trimmingCharacters(in: .whitespaces)
            }
            // (A ledger abbreviates: "CK# 104" is a whole description there.)
            guard description.filter(\.isLetter).count >= (ledgerStyle ? 2 : 3),
                  !isSummaryLine(description) else { return }
            // "February 11, 2026" in a sentence is a date, not a charge dated Feb 11 called "2026 …".
            if yearLeadRE.firstMatch(in: description, range: NSRange(description.startIndex..., in: description)) != nil { return }
            // A sentence that happens to begin with a date ("February 11, 2026 on the statement closing
            // date…") or a summary label beside one ("April 8, 2025 Payments - $42.45") is not a charge.
            if Self.isProse(description) { return }
            // The caption under a picture of a paid check ("03/11 Amount $16,550.00") repeats a check already listed.
            if description.caseInsensitiveCompare("amount") == .orderedSame { return }
            var amount = rawAmount
            if sectionIsCredit && amount > 0 && !signsAsPrinted { amount = -amount }
            if ledgerStyle { amount = sectionIsCredit ? -abs(rawAmount) : abs(rawAmount) }
            sectionSum += amount; sectionCount += 1
            out.rows.append(CanonicalRow(date: DateParsing.iso.string(from: date), description: description,
                                         amount: (amount * 100).rounded() / 100))
        }
        // Section headings tell us whether plain positive amounts are money in or out.
        // PDF text often glues a heading onto the first transaction line, so look a few words in.
        func updateSection(_ text: String) {
            let t = text.lowercased()
            let before = sectionIsCredit
            var recognized = true
            // On a bank account, "Payments & Transfers" is money going out (on a card it's money coming in).
            if t.contains("payments & transfers") || t.contains("payments and transfers") || t.contains("atm & debit") || t.contains("debit card") {
                sectionIsCredit = false
            } else if t.hasSuffix(": transactions") || (t == "transactions" && bareTransactionsHeading) {
                // Capital One heads each cardholder's purchases "NAME #1095: Transactions"; Coinbase, just "Transactions".
                sectionIsCredit = false
            } else if ["payments", "credits", "deposits", "additions", "refunds"].contains(where: t.contains) { sectionIsCredit = true }
            // "PURCHASE" (Chase cards print it in the singular), "CASH ADVANCES", "BALANCE TRANSFERS"…
            else if ["purchase", "withdrawals", "debits", "charges", "checks paid", "fees", "cash advance", "balance transfer", "interest charged"]
                .contains(where: t.contains) { sectionIsCredit = false }
            else { recognized = false }
            if recognized {
                let title = text.replacingOccurrences(of: "(continued)", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces)
                if title.caseInsensitiveCompare(sectionTitle) != .orderedSame || before != sectionIsCredit {
                    sectionTitle = title; sectionSum = 0; sectionCount = 0
                }
            }
        }
        /// "Total Deposits & Credits $124,416.93" or "2 Total Checks Paid $19,300.00": does it agree with the rows we just read?
        func isTotalLine(_ tokens: [String]) -> Bool {
            if tokens.first?.lowercased() == "total" { return true }
            return tokens.count >= 2 && tokens[0].allSatisfy(\.isNumber) && tokens[1].lowercased() == "total"
        }
        func reconcile(_ line: String, tokens: [String]) {
            let trimmed = tokens.first?.allSatisfy(\.isNumber) == true ? tokens.dropFirst().joined(separator: " ") : line
            guard sectionCount > 0, !sectionTitle.isEmpty, trimmed.lowercased().hasPrefix("total " + sectionTitle.lowercased()),
                  let last = tokens.last, isMoney(last), let printed = parseMoney(last) else { return }
            let expected = (sectionIsCredit || ledgerStyle) ? abs(sectionSum) : sectionSum
            let matchesAmount = abs(abs(printed) - abs(expected)) < 0.005
            let matchesSign = sectionIsCredit || ledgerStyle || (printed >= 0 ? sectionSum >= -0.005 : sectionSum <= 0.005)
            if matchesAmount && matchesSign {
                out.matched += 1
            } else {
                out.mismatched.append(sectionTitle)
            }
            sectionSum = 0; sectionCount = 0
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // Drop markers like Amex's "⧫" (Pay Over Time) so the amount is the last word.
            var tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
                .filter { $0.contains(where: { $0.isLetter || $0.isNumber || "$-().,/*&".contains($0) }) }
            // Normalize spaced "12.34 CR" / "12.34 DR" into "12.34CR" / "12.34DR".
            if tokens.count >= 2 {
                let tail = tokens[tokens.count - 1].uppercased()
                if (tail == "CR" || tail == "DR"), isMoney(tokens[tokens.count - 2]) {
                    tokens[tokens.count - 2] += tail
                    tokens.removeLast()
                }
            }
            // A ledger's minus can stand apart from the amount: "$12,543.00 -".
            if ledgerStyle, tokens.count >= 2, tokens.last == "-", isMoney(tokens[tokens.count - 2]) { tokens.removeLast() }
            let hasMoney = tokens.contains(where: isMoney)

            // A foreign charge lists the foreign amount, then the dollars on the next line
            // ("7,312.50" then "-$443.99"). The dollars are what was charged.
            // The currency's name can sit in between ("7,312.50", "South African", "Rands", "-$443.99").
            if let index = foreignCandidate {
                foreignLinesLeft -= 1
                if tokens.count == 1, isMoney(tokens[0]), tokens[0].contains("$"), let dollars = parseMoney(tokens[0]),
                   index == out.rows.count - 1 {
                    sectionSum += abs(dollars) - abs(out.rows[index].amount)
                    var amount = dollars
                    if sectionIsCredit && amount > 0 && !signsAsPrinted { amount = -amount }
                    if ledgerStyle { amount = sectionIsCredit ? -abs(dollars) : abs(dollars) }
                    out.rows[index].amount = (amount * 100).rounded() / 100
                    foreignCandidate = nil
                    continue
                }
                if foreignLinesLeft <= 0 || hasMoney || leading(tokens[...]) != nil { foreignCandidate = nil }
            }
            // An amount on a line of its own finishes the pending charge.
            if let p = pending {
                if tokens.count == 1, isMoney(tokens[0]), let amount = parseMoney(tokens[0]) {
                    let before = out.rows.count
                    add(p.date, p.description, amount)
                    if out.rows.count > before, !tokens[0].contains("$") { foreignCandidate = out.rows.count - 1; foreignLinesLeft = 4 }
                    pending = nil
                    continue
                }
                // Statement credits name the merchant on the next line ("…Entertainment Credit" / "NEW YORK TIMES").
                if p.linesWaited == 0, p.description.lowercased().contains("credit"), !hasMoney,
                   leading(tokens[...]) == nil, line.filter(\.isLetter).count >= 4 {
                    pending?.description += " " + line
                }
                pending?.linesWaited += 1
                if pending!.linesWaited > 10 { pending = nil }
            }

            if ledgerStyle, !hasMoney {
                let lower = line.lowercased()
                if let heading = ledgerHeadings.first(where: { lower.hasPrefix($0) }) {
                    updateSection(heading)
                    detailFor = nil
                } else if let row = detailFor, leading(tokens[...]) == nil {
                    // Up to two lines under a row say who it was ("PAYMENT TO: STEPHEN MITCHELL" / "ID: 123");
                    // a line of digits is a reference number, and the page's footer ends it.
                    let furniture = ["page ", "total", "www.", "account statement", "account activity", "date description", "24 hour"].contains(where: lower.hasPrefix)
                        || lower.contains("member fdic")
                    if furniture { detailFor = nil }
                    else if line.count < 70, line.filter(\.isLetter).count >= 3 {
                        out.rows[row].description += " " + line
                        detailsTaken += 1
                        if detailsTaken >= 2 { detailFor = nil }
                    }
                }
                continue
            }
            detailFor = nil
            // Checks are listed two to a line: "139 03/11 $16,550.00 141 03/28 $2,750.00".
            if ledgerStyle, sectionTitle.lowercased().hasPrefix("checks paid"), !isTotalLine(tokens) {
                for m in checkTripleRE.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    func group(_ i: Int) -> String { Range(m.range(at: i), in: line).map { String(line[$0]) } ?? "" }
                    if let (date, _) = leading([group(2)][...]), let amount = parseMoney(group(3)) {
                        add(date, "Check #\(group(1))", amount)
                    }
                }
                continue
            }
            if !hasMoney {
                // A date at the very start begins a charge whose amount comes later.
                if let (date, used) = leading(tokens[...]) {
                    var rest = tokens.dropFirst(used)
                    if let (_, used2) = leading(rest) { rest = rest.dropFirst(used2) }
                    let description = rest.joined(separator: " ")
                    // "10/15/26 10/18/26" (hotel arrival/departure) is detail, not a new charge.
                    // ("February 11, 2026 on the statement closing date" is a sentence, not a charge.)
                    // ("Feb 12, 2025 - Mar 14, 2025 31 days in Billing Cycle" is a date range, not a charge.)
                    if description.filter(\.isLetter).count >= 3, !Self.isProse(description),
                       description.first.map({ $0.isLetter || $0.isNumber }) == true,
                       yearLeadRE.firstMatch(in: description, range: NSRange(description.startIndex..., in: description)) == nil { pending = (date, description, 0) }
                } else if pending == nil, line.count < 70 {
                    updateSection(line)
                }
                continue
            }
            if isTotalLine(tokens) { reconcile(line, tokens: tokens); continue }
            // Captions under pictures of paid checks ("001234567890 FEB 23 #0000000178 $180.00") repeat the Checks Paid rows.
            // (Ten digits: a store number such as "DUNKIN #365296" is a real purchase.)
            if tokens.contains(where: { $0.hasPrefix("#") && $0.count >= 10 && $0.dropFirst().allSatisfy(\.isNumber) }) { continue }

            guard let start = (0..<min(tokens.count, 7)).first(where: { leading(tokens[$0...]) != nil }) else { continue }
            var checkNumber: String?
            if start > 0 {
                // "178 02/23 180.00" under Checks Paid.
                if start == 1, tokens[0].allSatisfy(\.isNumber), sectionTitle.lowercased().contains("check") {
                    checkNumber = tokens[0]
                } else {
                    updateSection(tokens[..<start].joined(separator: " "))
                }
                tokens.removeFirst(start)
            }
            guard let (date, used) = leading(tokens[...]) else { continue }
            tokens.removeFirst(used)
            // A second (posting) date often follows.
            if let (_, used2) = leading(tokens[...]) { tokens.removeFirst(used2) }

            var trailing: [String] = []
            while let last = tokens.last, isMoney(last), trailing.count < 3 { trailing.insert(tokens.removeLast(), at: 0) }
            // Two amounts at the end are usually "amount, running balance": take the first. But a
            // foreign charge prints the foreign amount and then the dollars ("7,312.50 -$443.99"):
            // when only the second carries a dollar sign, that's the one that was charged.
            // With three trailing amounts (e.g. Foreign | USD | Balance), pick the USD token if marked, else the first.
            var amountToken = trailing.first
            if trailing.count == 2, trailing[1].contains("$"), !trailing[0].contains("$") { amountToken = trailing[1] }
            else if trailing.count == 3, trailing[1].contains("$"), !trailing[0].contains("$") { amountToken = trailing[1] }
            guard let amountToken, var amount = parseMoney(amountToken) else { continue }
            // Capital One prints a payment as "AUTOPAY PYMT - $42.45": the minus stands apart from the "$".
            // Only treat a standalone "-" as a sign in credit/headless/signsAsPrinted contexts so a truncated
            // purchase name like "WOGIES BAR & GRILL - $42.45" inside Purchases is not inverted to a refund.
            if tokens.last == "-", amountToken.hasPrefix("$"), sectionIsCredit || signsAsPrinted || sectionTitle.isEmpty {
                tokens.removeLast()
                amount = -abs(amount)
            }
            pending = nil
            let before = out.rows.count
            add(date, checkNumber.map { "Check #\($0)" } ?? tokens.joined(separator: " "), amount)
            if ledgerStyle, out.rows.count > before { detailFor = out.rows.count - 1; detailsTaken = 0 }
        }
        let cleaned = removeInternalAdjustmentsWithTotal(out.rows)
        out.rows = cleaned.rows
        out.removedAdjustments = cleaned.removed
        return out
    }

    /// Amex moves balances between "Pay In Full" and "Pay Over Time" with a matching
    /// DEBIT ADJUSTMENT / CREDIT ADJUSTMENT pair. They cancel out and aren't real spending.
    static func removeInternalAdjustments(_ rows: [CanonicalRow]) -> [CanonicalRow] {
        removeInternalAdjustmentsWithTotal(rows).rows
    }

    static func removeInternalAdjustmentsWithTotal(_ rows: [CanonicalRow]) -> (rows: [CanonicalRow], removed: Double) {
        var out = rows
        var removed = 0.0
        let isAdjustment = { (r: CanonicalRow) in r.description.uppercased().contains("ADJUSTMENT") }
        var i = 0
        while i < out.count {
            if isAdjustment(out[i]),
               let j = out.indices.first(where: { $0 != i && isAdjustment(out[$0]) && out[$0].date == out[i].date
                                                  && abs(out[$0].amount + out[i].amount) < 0.005 }) {
                removed += abs(out[i].amount)
                out.remove(at: max(i, j)); out.remove(at: min(i, j))
                i = 0
                continue
            }
            i += 1
        }
        return (out, removed)
    }

    private static func parseMoney(_ token: String) -> Double? {
        var t = token
        var credit = false
        if t.hasSuffix("CR") { credit = true; t.removeLast(2) }
        if t.hasSuffix("DR") { t.removeLast(2) }
        guard var v = MoneyParsing.parse(t) else { return nil }
        if credit { v = -abs(v) }
        return v
    }

    /// Accepts "10/14", "10/14/26", "10/14/2026", "10-14", "10-14-2026", "2026-10-14", "Oct 14", "14 Oct", "14-Oct-2026".
    private static func leadingDate(_ tokens: ArraySlice<String>, cal: Calendar, closingYear: Int, closingMonth: Int) -> (Date, Int)? {
        guard var first = tokens.first else { return nil }
        // "11/03/26*" marks a posting date on Amex statements.
        while first.hasSuffix("*") { first.removeLast() }

        func validDate(year: Int, month: Int, day: Int) -> Date? {
            let dc = DateComponents(year: year, month: month, day: day)
            guard dc.isValidDate(in: cal) else { return nil }
            return cal.date(from: dc)
        }
        func withYear(month: Int, day: Int) -> Date? {
            guard (1...12).contains(month), (1...31).contains(day) else { return nil }
            let year = month > closingMonth ? closingYear - 1 : closingYear
            return validDate(year: year, month: month, day: day)
        }

        let fullMonths: [String: Int] = [
            "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3, "apr": 4, "april": 4,
            "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7, "aug": 8, "august": 8,
            "sep": 9, "sept": 9, "september": 9, "oct": 10, "october": 10, "nov": 11, "november": 11,
            "dec": 12, "december": 12,
        ]

        // ISO YYYY-MM-DD
        if first.count == 10, let iso = DateParsing.isoDay(first) { return (iso, 1) }

        // Slash or hyphen numeric dates: "10/14", "10/14/26", "10-14", "10-14-2026", or "14-Oct-2026".
        let sep: Character? = first.contains("/") ? "/" : (first.contains("-") ? "-" : nil)
        if let sep {
            let parts = first.split(separator: sep, omittingEmptySubsequences: false)
            if parts.count >= 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
                if parts.count == 3 {
                    let normalized = parts.joined(separator: "/")
                    if let d = slashDate(normalized) { return (d, 1) }
                    return nil
                }
                if parts.count == 2, let m = Int(parts[0]), let d = Int(parts[1]), let date = withYear(month: m, day: d) { return (date, 1) }
                return nil
            }
            // "14-Oct-2026" or "14-Oct-26"
            if parts.count == 3, let day = Int(parts[0]), (1...31).contains(day),
               let month = fullMonths[String(parts[1]).lowercased()],
               let rawYear = Int(parts[2]) {
                let year = parts[2].count == 2 ? 2000 + rawYear : rawYear
                if (1990...2100).contains(year), let exact = validDate(year: year, month: month, day: day) { return (exact, 1) }
            }
        }
        let i0 = tokens.startIndex
        let monthToken = first.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if tokens.count >= 2, let month = fullMonths[monthToken],
           let day = Int(tokens[tokens.index(after: i0)].trimmingCharacters(in: CharacterSet(charactersIn: ","))),
           (1...31).contains(day) {
            // "Sep 16, 2026 PAYPAL…" or "Feb 29, 2024 …": check an explicit year before validating leap days.
            if tokens.count >= 3 {
                let third = tokens[tokens.index(i0, offsetBy: 2)]
                if third.count == 4, let year = Int(third), (1990...2100).contains(year),
                   let exact = validDate(year: year, month: month, day: day) {
                    return (exact, 3)
                }
            }
            if let date = withYear(month: month, day: day) { return (date, 2) }
        }
        // Day-first named dates: "14 Oct", "14 Oct 2026"
        if tokens.count >= 2, let day = Int(first), (1...31).contains(day) {
            let second = tokens[tokens.index(after: i0)].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
            if let month = fullMonths[second] {
                if tokens.count >= 3 {
                    let third = tokens[tokens.index(i0, offsetBy: 2)].trimmingCharacters(in: CharacterSet(charactersIn: ","))
                    if third.count == 4, let year = Int(third), (1990...2100).contains(year),
                       let exact = validDate(year: year, month: month, day: day) {
                        return (exact, 3)
                    }
                }
                if let date = withYear(month: month, day: day) { return (date, 2) }
            }
        }
        return nil
    }


}
