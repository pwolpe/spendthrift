import Foundation
import PDFKit

/// Local-only PDF reader for Form W-2 and year-end paystubs.
/// Extracts compensation, pre-tax deductions, tax jurisdiction, and taxes withheld strictly on-device.
enum PayDocReader {
    enum DocKind: String, Equatable {
        case w2 = "Form W-2"
        case paystub = "Paystub"
    }

    struct Result: Equatable {
        let kind: DocKind
        let taxYear: Int?
        let baseSalary: Double
        let cashBonus: Double
        let rsuVests: Double
        let rsuDividends: Double
        let preTaxDeductions: Double
        let federalTax: Double
        let ficaTax: Double
        let stateTax: Double
        let localTax: Double
        let jurisdiction: TaxJurisdiction?

        var totalGross: Double { baseSalary + cashBonus + rsuVests + rsuDividends }
        var totalTaxesWithheld: Double { federalTax + ficaTax + stateTax + localTax }
        var effectiveWithheldRate: Double? {
            guard totalGross > 0.5, totalTaxesWithheld > 0.5 else { return nil }
            let rate = totalTaxesWithheld / totalGross
            return (rate > 0.05 && rate < 0.70) ? rate : nil
        }
    }

    /// Reads a local W-2 or paystub PDF file completely offline.
    static func read(url: URL) -> Result? {
        guard let doc = PDFDocument(url: url) else { return nil }
        var pages: [String] = []
        for i in 0..<min(doc.pageCount, 6) {
            if let s = doc.page(at: i)?.string, !s.isEmpty { pages.append(s) }
        }
        let text = pages.joined(separator: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return parse(text: text)
    }

    /// Pure text parser (directly testable offline without a PDF file).
    static func parse(text: String) -> Result? {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lower = normalized.lowercased()
        let isW2 = lower.contains("wage and tax statement") || lower.contains("form w-2") || lower.contains("w-2 ")
            || (lower.contains("wages, tips, other") && lower.contains("federal income tax withheld"))
        if isW2 {
            return parseW2(normalized)
        }
        return parsePaystub(normalized)
    }

    // MARK: - W-2 Parsing

    private static func parseW2(_ text: String) -> Result? {
        let year = detectYear(in: text)
        let wages = firstMoney(in: text, patterns: [
            #"(?is)\b1\s+wages,\s*tips,\s*other\s+comp[^\n]*\n\s*\$?([\d,]+\.\d{2})"#,
            #"(?is)wages,\s*tips,\s*other\s+comp(?:ensation)?[^\d\n]{0,40}\$?([\d,]+\.\d{2})"#,
            #"(?is)\bbox\s*1\b[^\d\n]{0,30}\$?([\d,]+\.\d{2})"#,
        ]) ?? 0

        guard wages > 500 else { return nil }

        let fed = firstMoney(in: text, patterns: [
            #"(?is)\b2\s+federal\s+income\s+tax\s+withheld[^\n]*\n\s*\$?([\d,]+\.\d{2})"#,
            #"(?is)federal\s+income\s+tax\s+withheld[^\d\n]{0,40}\$?([\d,]+\.\d{2})"#,
            #"(?is)\bbox\s*2\b[^\d\n]{0,30}\$?([\d,]+\.\d{2})"#,
        ]) ?? 0

        let ss = firstMoney(in: text, patterns: [
            #"(?is)\b4\s+social\s+security\s+tax\s+withheld[^\n]*\n\s*\$?([\d,]+\.\d{2})"#,
            #"(?is)social\s+security\s+tax\s+withheld[^\d\n]{0,40}\$?([\d,]+\.\d{2})"#,
        ]) ?? 0

        let med = firstMoney(in: text, patterns: [
            #"(?is)\b6\s+medicare\s+tax\s+withheld[^\n]*\n\s*\$?([\d,]+\.\d{2})"#,
            #"(?is)medicare\s+tax\s+withheld[^\d\n]{0,40}\$?([\d,]+\.\d{2})"#,
        ]) ?? 0

        let state = firstMoney(in: text, patterns: [
            #"(?is)\b17\s+state\s+income\s+tax[^\n]*\n\s*\$?([\d,]+\.\d{2})"#,
            #"(?is)state\s+income\s+tax[^\d\n]{0,40}\$?([\d,]+\.\d{2})"#,
        ]) ?? 0

        let local = firstMoney(in: text, patterns: [
            #"(?is)\b19\s+local\s+income\s+tax[^\n]*\n\s*\$?([\d,]+\.\d{2})"#,
            #"(?is)local\s+income\s+tax[^\d\n]{0,40}\$?([\d,]+\.\d{2})"#,
        ]) ?? 0

        // Box 12 codes D (401k), E (403b), S (SIMPLE), W (HSA).
        let box12D = firstMoney(in: text, patterns: [#"(?im)\b12[a-d]?\s+D\s+\$?([\d,]+\.\d{2})"#, #"(?im)\bcode\s+D\b[^\d\n]{0,15}\$?([\d,]+\.\d{2})"#]) ?? 0
        let box12W = firstMoney(in: text, patterns: [#"(?im)\b12[a-d]?\s+W\s+\$?([\d,]+\.\d{2})"#, #"(?im)\bcode\s+W\b[^\d\n]{0,15}\$?([\d,]+\.\d{2})"#]) ?? 0
        let preTax = box12D + box12W

        // Box 14 optional RSU / Stock / Bonus callouts when employers print them.
        let rsu = firstMoney(in: text, patterns: [
            #"(?im)\b(?:RSU|RSU\s+VEST|STOCK\s+VEST|RESTRICTED\s+STOCK)\b[^\d\n]{0,25}\$?([\d,]+\.\d{2})"#,
        ]) ?? 0

        let jurisdiction = detectJurisdiction(in: text, localTax: local)
        // W-2 Box 1 already excludes pre-tax 401(k)/HSA; add back pre-tax to approximate gross wages if present, and split out Box 14 RSUs if found.
        let grossCash = max(0, wages + preTax - rsu)

        return Result(
            kind: .w2,
            taxYear: year,
            baseSalary: grossCash.rounded(),
            cashBonus: 0,
            rsuVests: rsu.rounded(),
            rsuDividends: 0,
            preTaxDeductions: preTax.rounded(),
            federalTax: fed,
            ficaTax: ss + med,
            stateTax: state,
            localTax: local,
            jurisdiction: jurisdiction
        )
    }

    // MARK: - Year-End Paystub Parsing

    private static func parsePaystub(_ text: String) -> Result? {
        let year = detectYear(in: text)
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }

        // On paystubs with Current + YTD columns, the last (or larger) dollar figure on a matching line is YTD.
        func ytdAmount(matching keywords: [String], excluding: [String] = []) -> Double {
            var best = 0.0
            for line in lines {
                let lower = line.lowercased()
                guard keywords.contains(where: { lower.contains($0) }) else { continue }
                if excluding.contains(where: { lower.contains($0) }) { continue }
                let nums = allMoney(in: line)
                if let last = nums.last, last > best { best = last }
            }
            return best
        }

        let regular = ytdAmount(matching: ["regular", "base salary", "salary", "reg pay"], excluding: ["bonus", "rsu", "stock", "dividend", "tax"])
        let bonus = ytdAmount(matching: ["bonus", "annual incentive", "cash incentive", "discretionary"], excluding: ["tax", "withhold"])
        let rsuDivs = ytdAmount(matching: ["rsu div", "dividend equiv", "div equiv", "unvested div"], excluding: ["tax"])
        let rsu = ytdAmount(matching: ["rsu", "restricted stock", "stock vest", "equity vest"], excluding: ["div", "tax"])
        let grossTotal = ytdAmount(matching: ["gross pay", "total gross", "ytd gross", "total earnings"], excluding: ["taxable", "fed", "state"])

        let base: Double
        if regular > 500 {
            base = regular
        } else if grossTotal > 500 {
            base = max(0, grossTotal - bonus - rsu - rsuDivs)
        } else {
            return nil
        }

        guard (base + bonus + rsu + rsuDivs) > 500 else { return nil }

        let k401 = ytdAmount(matching: ["401(k)", "401k", "pre-tax 401", "traditional 401"], excluding: ["match", "employer", "roth"])
        let hsa = ytdAmount(matching: ["hsa", "health savings"], excluding: ["employer", "match"])
        let fed = ytdAmount(matching: ["federal income tax", "fed withholding", "fed income tax", "federal tax", "fit "], excluding: ["taxable", "wages", "gross"])
        let ss = ytdAmount(matching: ["social security", "oasdi", "fica ss"], excluding: ["taxable", "wages", "employer"])
        let med = ytdAmount(matching: ["medicare"], excluding: ["taxable", "wages", "employer"])
        let state = ytdAmount(matching: ["state income tax", "ny state", "nys ", "ca state", "sit ", "state tax"], excluding: ["taxable", "wages", "local", "nyc", "city"])
        let local = ytdAmount(matching: ["nyc ", "new york city", "local income tax", "city tax", "local tax"], excluding: ["taxable", "wages"])

        let jurisdiction = detectJurisdiction(in: text, localTax: local)

        return Result(
            kind: .paystub,
            taxYear: year,
            baseSalary: base.rounded(),
            cashBonus: bonus.rounded(),
            rsuVests: rsu.rounded(),
            rsuDividends: rsuDivs.rounded(),
            preTaxDeductions: (k401 + hsa).rounded(),
            federalTax: fed,
            ficaTax: ss + med,
            stateTax: state,
            localTax: local,
            jurisdiction: jurisdiction
        )
    }

    // MARK: - Helpers

    private static func detectYear(in text: String) -> Int? {
        let re = try? NSRegularExpression(pattern: #"\b(202[0-9])\b"#)
        let ns = text as NSString
        let matches = re?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []
        var counts: [Int: Int] = [:]
        for m in matches {
            if let y = Int(ns.substring(with: m.range(at: 1))) { counts[y, default: 0] += 1 }
        }
        return counts.max(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key
    }

    private static func detectJurisdiction(in text: String, localTax: Double) -> TaxJurisdiction? {
        let upper = text.uppercased()
        let hasNY = upper.contains("NEW YORK") || upper.contains("NYS ") || upper.range(of: #"\bNY\b"#, options: .regularExpression) != nil
        let hasCA = upper.contains("CALIFORNIA") || upper.contains("CA SDI") || upper.contains("CA STATE") || upper.range(of: #"\bCA\b"#, options: .regularExpression) != nil
        if upper.contains("NYC") || upper.contains("NEW YORK CITY") || (localTax > 50 && hasNY) {
            return .nyc
        }
        if hasNY {
            return .nyState
        }
        if hasCA {
            return .california
        }
        let noTaxStates = ["TEXAS", "FLORIDA", "WASHINGTON", "NEVADA", "WYOMING", "TENNESSEE", "NEW HAMPSHIRE"]
        if noTaxStates.contains(where: { upper.contains($0) }) {
            return .noStateTax
        }
        return nil
    }

    private static func firstMoney(in text: String, patterns: [String]) -> Double? {
        let ns = text as NSString
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p),
                  let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges >= 2 else { continue }
            let raw = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: "")
            if let v = Double(raw), v > 0 { return v }
        }
        return nil
    }

    private static func allMoney(in line: String) -> [Double] {
        guard let re = try? NSRegularExpression(pattern: #"\$?([\d,]+\.\d{2})"#) else { return [] }
        let ns = line as NSString
        return re.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.numberOfRanges >= 2 else { return nil }
            let raw = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: "")
            return Double(raw)
        }
    }
}
