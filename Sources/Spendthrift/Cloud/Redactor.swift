import Foundation

// MARK: - Blanking personal details

enum Redactor {
    private static let emailRE = try! NSRegularExpression(pattern: #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, options: .caseInsensitive)
    private static let phoneRE = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9-])(?:\+?1[ .-]?)?(?:\(\d{3}\)[ .-]?|\b\d{3}[ .-])\d{3}[ .-]\d{4}\b"#)
    private static let streetRE = try! NSRegularExpression(
        pattern: #"^\s*\d{1,6}\s+[A-Za-z0-9 .'-]*\b(ST|STREET|AVE|AVENUE|RD|ROAD|BLVD|BOULEVARD|DR|DRIVE|LN|LANE|WAY|PL|PLACE|CT|COURT|TER|TERRACE|PKWY|HWY|SQ|CIR)\b.*$"#,
        options: .caseInsensitive)
    private static let endsWithMoneyRE = try! NSRegularExpression(pattern: #"(?:^|\s)[-+$€£]?\s*\d{1,3}(?:,\d{3})*\.\d{2}\s*[-+]?(?:\s*(?:CR|DR))?\s*$"#, options: .caseInsensitive)
    private static let startsWithDateRE = try! NSRegularExpression(pattern: #"^\s*(?:\d{1,2}/\d{1,2}(?:/\d{2,4})?|\d{1,2}\s+(?:JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEP|SEPT|OCT|NOV|DEC)\b)"#, options: .caseInsensitive)
    private static let poBoxRE = try! NSRegularExpression(pattern: #"^\s*P\.?\s?O\.?\s+BOX\b"#, options: .caseInsensitive)
    private static let cityZipRE = try! NSRegularExpression(pattern: #"^\s*[A-Za-z .'-]+,?\s+[A-Z]{2}\s+\d{5}(-\d{4})?\s*$"#)
    private static let holderLabelRE = try! NSRegularExpression(pattern: #"\b(?i:account holder|customer name|card ?member name|prepared for|passenger name):\s*([A-Z][A-Za-z.'-]+(?: [A-Z][A-Za-z.'-]+){1,3})"#)
    private static let aptRE = try! NSRegularExpression(pattern: #"^\s*(APT|UNIT|SUITE|STE|#)\s*\w+\s*$"#, options: .caseInsensitive)
    private static let surnameSlashRE = try! NSRegularExpression(pattern: #"\[name\]\s*/\s*[A-Za-z]+"#)
    private static let maskedCardRE = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9*•])(?:[Xx*•]{2,}(?:-[Xx*•]{2,})*[ -]?|\.{3,})\d{4,5}\b"#)
    private static let inlineCityZipRE = try! NSRegularExpression(pattern: #"\b[A-Z][A-Za-z.'-]+(?: [A-Z][A-Za-z.'-]+){0,2},? [A-Z]{2} \d{5}(?:-\d{4})?\b"#)
    private static let acctLabelRE = try! NSRegularExpression(pattern: #"(?i)\b(ending(?: in)?|account(?: number| no\.?| #)?|acct\.?|card(?: number| no\.?)?)[:#\s]+[x*•.\d -]*\d{4,5}\b"#)
    private static let card16RE = try! NSRegularExpression(pattern: #"\b\d{4}[ -]\d{4}[ -]\d{4}[ -]\d{1,4}\b"#)
    private static let spacedAcctRE = try! NSRegularExpression(pattern: #"\b\d{3,4}[ -]\d{3,4}[ -]\d{4,6}\b"#)
    private static let amex15RE = try! NSRegularExpression(pattern: #"\b\d{4}[ -]\d{6}[ -]\d{5}\b"#)
    private static let longIdRE = try! NSRegularExpression(pattern: #"\b[A-Za-z]*\d[A-Za-z0-9]{7,}\b"#)
    private static let amexShortRE = try! NSRegularExpression(pattern: #"\b\d-\d{5}\b"#)
    private static let ssnRE = try! NSRegularExpression(pattern: #"\b\d{3}-\d{2}-\d{4}\b"#)
    private static let einRE = try! NSRegularExpression(pattern: #"\b\d{2}-\d{7}\b"#)
    private static let nameSuffixes: Set<String> = ["JR", "JR.", "SR", "SR.", "II", "III", "IV", "MD", "PHD", "ESQ"]
    private static let shortStopwords: Set<String> = ["THE", "AND", "FOR", "INC", "LLC", "LTD", "USA", "NYC", "NET", "COM", "ORG", "PAY", "TAX", "FEE", "DUE", "NEW", "OLD", "ALL", "ONE", "TWO", "DAY", "PER", "VIA", "BOX", "APT", "STE", "POS", "ATM", "ACH"]

    /// True when a line looks like a street address and NOT a check/transaction line ending in an amount or starting with a date.
    static func isStreetAddress(_ line: String) -> Bool {
        matches(streetRE, line) && !matches(endsWithMoneyRE, line) && !matches(startsWithDateRE, line)
    }

    /// True when a line looks like any postal address component (street, P.O. Box, city/state/ZIP, or unit).
    static func isAddressLine(_ line: String) -> Bool {
        isStreetAddress(line) || matches(poBoxRE, line) || matches(cityZipRE, line) || matches(aptRE, line) || matches(inlineCityZipRE, line)
    }

    private static func replace(_ text: String, _ re: NSRegularExpression, _ with: String) -> String {
        re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: with)
    }

    private static func replace(_ text: String, _ pattern: String, _ with: String, options: NSRegularExpression.Options = []) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        return replace(text, re, with)
    }

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// For a merchant line or sample cell: reference numbers, card/account numbers, SSNs, phone numbers and emails are removed.
    /// Never falls back to returning unredacted PII when stripping leaves fewer than 3 letters.
    static func scrub(_ description: String) -> String {
        var s = description
        var removedPII = false
        for re in [emailRE, phoneRE, ssnRE, einRE, card16RE, amex15RE, spacedAcctRE, maskedCardRE, inlineCityZipRE] {
            let next = replace(s, re, "")
            if next != s { removedPII = true; s = next }
        }
        let nextAcct = replace(s, acctLabelRE, "$1")
        if nextAcct != s { removedPII = true; s = nextAcct }
        // Long IDs like 000652456372 or IN1620135574041: words that are mostly digits. (A merchant
        // name with a few digits in it, like "7ELEVEN 34567" or "AMZN MKTP US*2K4AB1", keeps its words.)
        var words: [String] = []
        for piece in s.split(whereSeparator: { $0.isWhitespace }) {
            let word = String(piece)
            let digits = word.filter { $0.isNumber }.count
            if digits >= 6 && digits * 2 >= word.count { removedPII = true; continue }
            words.append(word)
        }
        let kept = words.joined(separator: " ")
        if !kept.isEmpty { return kept }
        return removedPII ? "[redacted]" : description.split(whereSeparator: \.isWhitespace).map(String.init).joined(separator: " ")
    }

    /// An account's name for a model: the kind of account, never its digits ("Chase ••4090" is "Chase").
    static func accountLabel(_ name: String) -> String {
        let kept = name.unicodeScalars.filter { !CharacterSet.decimalDigits.contains($0) && $0 != "•" && $0 != "*" }
        return String(String.UnicodeScalarView(kept)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The account holder's name as printed on a statement: it sits on the line above the street
    /// address. Other text can share that line ("JANE DOE  We accept operator relay calls"), so
    /// only the leading capitalized words are taken.
    static func holderNames(in statement: String) -> Set<String> {
        let lines = statement.components(separatedBy: .newlines)
        // Words that appear in capitals on statements but are never part of a person's name.
        let notNames: Set<String> = ["PAYMENT", "BALANCE", "DUE", "DATE", "STATEMENT", "ACCOUNT", "NEW", "MINIMUM", "TOTAL", "AMOUNT",
                                     "ENCLOSED", "SUMMARY", "CARD", "CARDS", "CASH", "CREDIT", "CREDITS", "DEBIT", "DEBITS", "PAGE", "PERIOD",
                                     "BANK", "BOX", "PO", "MEMBER", "SINCE", "CUSTOMER", "SERVICE", "PLATINUM", "CHECKING", "SAVINGS",
                                     "PLEASE", "YOUR", "THE", "ADDRESS", "MAIL", "SEND", "REMIT", "CENTER", "DEPARTMENT", "BILLING",
                                     "OFFICE", "PAYMENTS", "INQUIRIES", "CHECKS", "CHECK", "PAID", "DEPOSITS", "WITHDRAWALS", "TRANSACTIONS",
                                     "PURCHASES", "CHARGES", "ACTIVITY", "FEES", "INTEREST"]
        func extractNames(from rawLine: String, requireWholeLine: Bool) -> [String] {
            // Handle joint holders ("JANE SMITH & JOHN DOE", "JANE SMITH AND JOHN DOE", "JANE SMITH / JOHN DOE").
            let segments = rawLine
                .replacingOccurrences(of: " & ", with: "\n")
                .replacingOccurrences(of: " AND ", with: "\n")
                .replacingOccurrences(of: " / ", with: "\n")
                .components(separatedBy: "\n")
            var out: [String] = []
            for seg in segments {
                let trimmed = seg.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                // "WOLPE, PAUL" → "WOLPE PAUL" and "PAUL WOLPE"
                let all = trimmed.split(whereSeparator: \.isWhitespace)
                var words: [String] = []
                for rawWord in all {
                    let word = String(rawWord).trimmingCharacters(in: CharacterSet(charactersIn: ","))
                    let letters = word.filter(\.isLetter)
                    guard !letters.isEmpty, word.allSatisfy({ $0.isLetter || $0 == "." || $0 == "'" || $0 == "-" }),
                          word == word.uppercased(), !notNames.contains(word), words.count < 4 else { break }
                    words.append(word)
                }
                let wholeLine = words.count == all.count
                if words.count >= 2, words.contains(where: { $0.count >= 3 }), !requireWholeLine || wholeLine {
                    if trimmed.contains(","), words.count == 2 {
                        out.append(trimmed.trimmingCharacters(in: .whitespaces))
                        out.append("\(words[1]) \(words[0])")
                    } else {
                        out.append(words.joined(separator: " "))
                    }
                    continue
                }
                if !requireWholeLine, let name = titleCaseName(trimmed, notNames: notNames) {
                    out.append(name)
                }
            }
            return out
        }
        var names: Set<String> = []
        for i in lines.indices {
            let line = lines[i]
            guard (isStreetAddress(line) || matches(poBoxRE, line)) else { continue }
            // Usually the line directly above; page layout can slip another row in between. Further up,
            // only accept a line that is nothing but a name, so ordinary capitalized text isn't taken.
            for above in stride(from: i - 1, through: max(0, i - 3), by: -1) where above >= 0 {
                let found = extractNames(from: lines[above], requireWholeLine: above != i - 1)
                if !found.isEmpty {
                    names.formUnion(found)
                    break
                }
            }
        }
        return names
    }

    /// A line that is only two to four Capitalized words ("Jane Q Public", "Mary-Ann O'Neil Jr."), or nil.
    private static func titleCaseName(_ line: String, notNames: Set<String>) -> String? {
        let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (2...4).contains(words.count) else { return nil }
        for word in words {
            let letters = word.filter(\.isLetter)
            guard let first = letters.first, first.isUppercase, word.allSatisfy({ $0.isLetter || $0 == "." || $0 == "'" || $0 == "-" }),
                  !notNames.contains(word.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))) else { return nil }
            // "Jane", "Q" or "Q.": one capital, then lower case. Not "USA" or "NYC" (those are not names).
            if letters.count > 1, !letters.dropFirst().allSatisfy(\.isLowercase) { return nil }
        }
        return words.contains(where: { $0.filter(\.isLetter).count >= 3 }) ? words.joined(separator: " ") : nil
    }

    /// For a whole statement: the holder's name, street address, city/ZIP, email, phone and
    /// account or card numbers are replaced before the text leaves the Mac.
    static func blank(_ statement: String) -> String {
        var lines = statement.components(separatedBy: .newlines)
        var names = holderNames(in: statement)
        // Statements also print "Account holder: Jane Q. Public"-style labels.
        // The label may be in any case, but the name itself must be capitalized words after a colon
        // (otherwise "cardmember you have…" would turn "have" into a name).
        for m in holderLabelRE.matches(in: statement, range: NSRange(statement.startIndex..., in: statement)) {
            if let r = Range(m.range(at: 1), in: statement) { names.insert(String(statement[r])) }
        }
        for i in lines.indices {
            if isStreetAddress(lines[i]) || matches(poBoxRE, lines[i]) { lines[i] = "[address]" }
            else if matches(cityZipRE, lines[i]) { lines[i] = "[city, state, zip]" }
            else if matches(aptRE, lines[i]) { lines[i] = "[address]" }
        }
        var text = lines.joined(separator: "\n")
        for name in names.sorted(by: { $0.count > $1.count }) {
            // Match even if the statement inserted extra spaces between words ("JANE  LEE").
            let parts = name.split(whereSeparator: \.isWhitespace).map(String.init)
            if parts.count >= 2 {
                let flexible = parts.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: #"\s+"#)
                text = replace(text, flexible, "[name]", options: .caseInsensitive)
            } else {
                text = text.replacingOccurrences(of: name, with: "[name]", options: .caseInsensitive)
            }
            // Drop name suffixes ("JR", "III") so "JOHN SMITH JR" redacts "SMITH", not "JR".
            let cleanParts = parts.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",")) }.filter { !nameSuffixes.contains($0.uppercased()) }
            // "DOE /WI-FI" style mentions of the surname alone (including 2-3 letter surnames like LEE, KIM, WU).
            if let last = cleanParts.last, last.count >= 2, !shortStopwords.contains(last.uppercased()) {
                text = replace(text, "\\b" + NSRegularExpression.escapedPattern(for: last) + "\\b", "[name]", options: .caseInsensitive)
            }
            // "Jane Marie [name]", "JANE M [name]": the first name with middle names or initials.
            if let first = cleanParts.first, first.count >= 3 {
                text = replace(text, "\\b" + NSRegularExpression.escapedPattern(for: first) + #"(?:\s+[A-Za-z]+\.?){0,2}\s+\[name\]"#,
                               "[name]", options: .caseInsensitive)
            }
        }
        text = replace(text, surnameSlashRE, "[name]")         // airline style "SURNAME/FIRST"
        text = replace(text, maskedCardRE, "[number]")         // the bank's own masking, "Xxxx1234", "••4090", "••••12345"
        text = replace(text, emailRE, "[email]")
        // A city, state and ZIP anywhere in a line, and "ending in 1234"-style card or account digits.
        text = replace(text, inlineCityZipRE, "[city, state, zip]")
        text = replace(text, acctLabelRE, "$1 [number]")
        text = replace(text, card16RE, "[number]")
        text = replace(text, amex15RE, "[number]")
        text = replace(text, spacedAcctRE, "[number]")
        text = replace(text, longIdRE, "[number]")
        text = replace(text, amexShortRE, "[number]")          // Amex "0-44003"
        text = replace(text, ssnRE, "[number]")                // a Social Security number
        text = replace(text, einRE, "[number]")                // an employer ID number
        text = replace(text, phoneRE, "[phone]")               // a US phone number
        return text
    }
}
