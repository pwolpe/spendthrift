import Foundation

/// A statement file, read and ready to add.
struct ParsedStatement {
    var rows: [CanonicalRow]
    /// Identifies the account this file belongs to (file shape plus card digits when known).
    var signature: String
    var suggestedName: String
    var check: StatementCheck = .none
    /// Months the statement covers by its own printed dates, when it prints them.
    var months: [String] = []
    /// Lines of the file that could not be read and were left out.
    var skipped = 0
}

/// Reads whatever a bank lets you download: CSV/TSV exports, PDF statements, and
/// Quicken/Money files (OFX, QFX, QBO).
enum StatementReader {
    static let extensions: Set<String> = Set(["csv", "txt", "tsv", "pdf", "ofx", "qfx", "qbo", "xlsx"]).union(Scans.imageExtensions)

    enum Outcome {
        case ready(ParsedStatement)
        /// Couldn't work out the columns: ask (rare).
        case needsMapping(CSVTable, signature: String, suggestedName: String)
    }

    enum ReadError: LocalizedError {
        case noTransactions, notAStatement
        var errorDescription: String? {
            switch self {
            case .noTransactions: "No transactions were found in this file."
            case .notAStatement: "This doesn't look like a statement: there's no list of dated transactions in it."
            }
        }
    }

    /// What to tell the person about a file type the app doesn't read.
    static func adviceForUnsupported(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "xls", "numbers", "xlsm":
            return "This is a spreadsheet the app can't open directly. On your bank's website, choose CSV or PDF when you download."
        case "zip":
            return "This zip couldn't be opened. Double-click it in Finder to unzip it, then drop in what's inside."
        case "doc", "docx", "pages", "rtf", "html", "htm":
            return "This is a document, not a statement download. Look for “Download” or “Export” on your bank's website and choose CSV or PDF."
        case "":
            return "This isn't a statement file. Look for “Download” or “Export” on your bank's website."
        default:
            return "The app doesn't read .\(url.pathExtension.lowercased()) files. Look for “Download” or “Export” on your bank's website and choose CSV or PDF."
        }
    }

    static func read(_ url: URL, data: Data, password: String? = nil) async throws -> Outcome {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf", _ where Scans.imageExtensions.contains(ext):
            let table = ext == "pdf" ? try await PDFStatement.table(from: url, password: password)
                                     : try await PDFStatement.table(fromImage: url)
            let rows = table.rows.isEmpty ? [] : Normalizer.rows(from: table, mapping: PDFStatement.mapping).rows
            // No lines is fine when the reader vouched for it: a statement for a month nothing happened in.
            guard !rows.isEmpty || (table.rows.isEmpty && table.check != .none) else { throw ReadError.noTransactions }
            return .ready(ParsedStatement(rows: rows, signature: table.signature,
                                          suggestedName: table.suggestedName ?? accountName(for: url), check: table.check, months: table.months))
        case "ofx", "qfx", "qbo":
            return .ready(try OFX.parse(data, fallbackName: accountName(for: url)))
        default:
            // Some banks hand out OFX with a .txt or .csv name.
            let head = String(decoding: data.prefix(400), as: UTF8.self).uppercased()
            if head.contains("OFXHEADER") || head.contains("<OFX>") {
                return .ready(try OFX.parse(data, fallbackName: accountName(for: url)))
            }
            let table = ext == "xlsx" ? try Spreadsheet.table(from: url) : try CSVTable(data: data)
            let digits = cardDigits(in: url)
            let signature = table.signature + (digits.map { "|#\($0)" } ?? "")
            let name = accountName(for: url)
            if let mapping = ColumnDetector.detect(table) {
                let (rows, skipped) = Normalizer.rows(from: table, mapping: mapping)
                if !rows.isEmpty { return .ready(ParsedStatement(rows: rows, signature: signature, suggestedName: name, skipped: skipped)) }
            }
            // Only offer "pick the columns" for something that is actually a table with dates in it.
            let hasDates = (0..<table.columnCount).contains { DateParsing.guessFormat(for: table.values($0)) != nil }
            guard hasDates, table.columnCount >= 2 else { throw ReadError.notAStatement }
            // Before asking the person to pick columns, let the powerful model work them out.
            if CloudAI.isEnabled, let mapping = await CloudColumnMapper.mapping(for: table) {
                let (rows, skipped) = Normalizer.rows(from: table, mapping: mapping)
                if !rows.isEmpty { return .ready(ParsedStatement(rows: rows, signature: signature, suggestedName: name, skipped: skipped)) }
            }
            return .needsMapping(table, signature: signature, suggestedName: name)
        }
    }

    /// "Chase1234_Activity_20261109.csv" → "1234". Banks often put the card's last digits in the name.
    static func cardDigits(in url: URL) -> String? {
        var stem = url.deletingPathExtension().lastPathComponent
        // A date in the name ("…_2026-10-12_Coinbase") is not a card number.
        stem = stem.replacingOccurrences(of: #"(?<![0-9])(19|20)[0-9]{2}[-_.][0-9]{2}[-_.][0-9]{2}(?![0-9])"#, with: " ", options: .regularExpression)
        // Four digits that are a year ("transactions_2026") are not a card, unless a word says it is one.
        var search = stem.startIndex..<stem.endIndex
        while let r = stem.range(of: #"(?<![0-9])[0-9]{4}(?![0-9])"#, options: .regularExpression, range: search) {
            let digits = String(stem[r])
            let year = (1990...2099).contains(Int(digits) ?? 0)
            let before = stem[..<r.lowerBound].lowercased()
            let trimmedBefore = before.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "-_.:")))
            let hasMarker = ["ending", "card", "acct", "account", "x", "xx", "•", "*", "#"].contains { marker in
                guard trimmedBefore.hasSuffix(marker) else { return false }
                guard marker.allSatisfy(\.isLetter) else { return true }
                // Require a word boundary before alphabetic markers so "Amex_2026" doesn't match "x".
                let prefix = trimmedBefore.dropLast(marker.count)
                return prefix.isEmpty || !(prefix.last?.isLetter ?? false)
            }
            if !year || hasMarker { return digits }
            search = r.upperBound..<stem.endIndex
        }
        // A whole account number in the name: its last four digits.
        if let r = stem.range(of: #"(?<![0-9])[0-9]{12,19}(?![0-9])"#, options: .regularExpression) { return String(stem[r].suffix(4)) }
        return nil
    }

    /// "Chase1234_Activity_20261109.csv" → "Chase ••1234".
    static func accountName(for url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        let noise: Set<String> = ["activity", "transactions", "transaction", "statement", "statements", "export", "download",
                                  "stmt", "csv", "since", "to", "and", "history", "account", "report", "data"]
        // A month is a word that is a month's name ("Mar", "March"), not one that merely starts like one ("Marcus").
        let months: Set<String> = ["jan", "january", "feb", "february", "mar", "march", "apr", "april", "may", "jun", "june", "jul", "july",
                                   "aug", "august", "sep", "sept", "september", "oct", "october", "nov", "november", "dec", "december"]
        let words = stem.split { !$0.isLetter }.map(String.init)
            .filter { $0.count > 1 && !noise.contains($0.lowercased()) && !months.contains($0.lowercased()) }
        let banks = ["bofa": "Bank of America", "boa": "Bank of America", "usaa": "USAA", "amex": "American Express", "wf": "Wells Fargo",
                     "citi": "Citi", "pnc": "PNC", "td": "TD Bank", "hsbc": "HSBC", "bmo": "BMO", "jpm": "J.P. Morgan", "cap": "Capital"]
        var name = words.prefix(2).map { banks[$0.lowercased()] ?? ($0.prefix(1).uppercased() + $0.dropFirst().lowercased()) }.joined(separator: " ")
        if name.isEmpty { name = "Account" }
        if let digits = cardDigits(in: url) { name += " ••\(digits)" }
        return name
    }
}

// MARK: - OFX / QFX / QBO (Quicken, Microsoft Money, QuickBooks downloads)

/// OFX comes in two flavours (old SGML without closing tags, and XML). Both put each value
/// right after its tag, so reading "<TAG>value" up to the next "<" handles either.
enum OFX {
    /// Splits OFX transaction blocks case-insensitively (`<STMTTRN>` … `</STMTTRN>`).
    static func blocks(in text: String) -> [Substring] {
        var out: [Substring] = []
        var cursor = text.startIndex
        while let open = text.range(of: "<STMTTRN>", options: .caseInsensitive, range: cursor..<text.endIndex) {
            let bodyStart = open.upperBound
            let end = text.range(of: "</STMTTRN>", options: .caseInsensitive, range: bodyStart..<text.endIndex)?.lowerBound
                ?? text.range(of: "<STMTTRN>", options: .caseInsensitive, range: bodyStart..<text.endIndex)?.lowerBound
                ?? text.endIndex
            out.append(text[bodyStart..<end])
            cursor = end
        }
        return out
    }

    static func parse(_ data: Data, fallbackName: String) throws -> ParsedStatement {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw CSVTable.ReadError.unreadable
        }
        var rows: [CanonicalRow] = []
        for bodySub in blocks(in: text) {
            let body = String(bodySub)
            guard let rawDate = value("DTPOSTED", in: body) ?? value("DTUSER", in: body), rawDate.count >= 8,
                  let date = DateParsing.parse(String(rawDate.prefix(8)), format: "yyyyMMdd"),
                  let amount = value("TRNAMT", in: body).flatMap(MoneyParsing.parse) else { continue }
            let name = value("NAME", in: body) ?? ""
            let memo = value("MEMO", in: body) ?? ""
            var description = name.isEmpty ? memo : name
            // Banks split long names across NAME and MEMO.
            if !name.isEmpty, !memo.isEmpty, !memo.uppercased().contains(name.uppercased()), name.count >= 30 { description = name + memo }
            description = decode(description).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            // In OFX, money leaving the account is negative.
            rows.append(CanonicalRow(date: DateParsing.iso.string(from: date),
                                     description: description.isEmpty ? "(no description)" : description,
                                     amount: (-amount * 100).rounded() / 100, bankCategory: nil))
        }
        guard !rows.isEmpty else { throw StatementReader.ReadError.noTransactions }

        let org = value("ORG", in: text).map(decode)
        let digits = value("ACCTID", in: text).map { String($0.filter(\.isNumber).suffix(4)) }.flatMap { $0.isEmpty ? nil : $0 }
        let issuer = org.flatMap { PDFStatement.detectIssuer($0) } ?? org
        var name = [issuer, digits.map { "••\($0)" }].compactMap { $0 }.joined(separator: " ")
        if name.isEmpty { name = fallbackName }
        return ParsedStatement(rows: rows, signature: "ofx:\((org ?? "").lowercased()):\(digits ?? "")", suggestedName: name)
    }

    static func value(_ tag: String, in text: String) -> String? {
        guard let start = text.range(of: "<\(tag)>", options: .caseInsensitive) else { return nil }
        let rest = text[start.upperBound...]
        let end = rest.firstIndex(where: { $0 == "<" || $0.isNewline }) ?? rest.endIndex
        let v = rest[..<end].trimmingCharacters(in: .whitespaces)
        return v.isEmpty ? nil : v
    }

    static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }
}
