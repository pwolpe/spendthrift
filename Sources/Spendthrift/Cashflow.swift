import Foundation

/// The months' money in and out, written to `Exports/cashflow.json` in the data folder after every
/// rebuild, for another program on this Mac to read. Only measured totals and the lines behind income
/// and large charges: nothing is estimated, nothing is sent anywhere, and accounts kept apart are not in it
/// (they never join `transactions`). Signs are the reader's: spending is money out, income money in.
enum CashflowExport {
    static let version = 1
    /// A charge at least this large is listed on its own.
    static let largeCharge = 2_500.0
    /// How far back income lines and large charges go.
    static let lineMonths = 36

    struct AccountLine: Codable, Equatable {
        let name: String
        let first_date: String
        let covered_through: String
    }
    struct MonthLine: Codable, Equatable {
        let month: String
        let spending: Double
        let spending_by_category: [String: Double]
        let taxes: Double
        let income: Double
        let investment_income: Double
    }
    struct IncomeLine: Codable, Equatable {
        let date: String
        let amount: Double
        let payee: String
    }
    struct LargeCharge: Codable, Equatable {
        let date: String
        let amount: Double
        let payee: String
        let category: String
    }
    struct File: Codable, Equatable {
        let version: Int
        let written_at: String
        let accounts: [AccountLine]
        let months: [MonthLine]
        let income_lines: [IncomeLine]
        let large_charges: [LargeCharge]
    }

    /// - accounts: every account's id and name; those with no lines in `transactions` (apart, or empty) are left out.
    /// - periodEnds: the last day (yyyy-MM-dd) each account's statements say they cover, where they say.
    static func build(_ transactions: [Transaction], accounts: [(id: UUID, name: String)],
                      periodEnds: [UUID: String], now: Date = .now) -> File {
        let day = { (d: Date) in DateParsing.iso.string(from: d) }
        let cents = { (x: Double) -> Double in
            let v = (x * 100).rounded() / 100
            return v == 0 ? 0 : v
        }

        let byAccount = Dictionary(grouping: transactions, by: \.accountID)
        let accountLines: [AccountLine] = accounts.compactMap { account in
            guard let lines = byAccount[account.id], let first = lines.map(\.date).min(), let last = lines.map(\.date).max() else { return nil }
            let lastDay = day(last)
            let covered = periodEnds[account.id].map { max($0, lastDay) } ?? lastDay
            return AccountLine(name: account.name, first_date: day(first), covered_through: covered)
        }

        var monthLines: [MonthLine] = []
        let byMonth = Dictionary(grouping: transactions, by: \.month)
        if let first = byMonth.keys.min(), let last = byMonth.keys.max() {
            var m = first
            while m <= last {
                let lines = byMonth[m] ?? []
                let spent = lines.filter(\.countsAsSpending)
                let byCategory = Dictionary(grouping: spent, by: \.category.displayName).mapValues { cents($0.reduce(0) { $0 + $1.amount }) }
                monthLines.append(MonthLine(
                    month: m.key,
                    spending: cents(spent.reduce(0) { $0 + $1.amount }),
                    spending_by_category: byCategory,
                    taxes: cents(lines.filter { $0.category == .taxes }.reduce(0) { $0 + $1.amount }),
                    income: cents(-lines.filter(\.isIncome).reduce(0) { $0 + $1.amount }),
                    investment_income: cents(-lines.filter { $0.category == .investmentIncome }.reduce(0) { $0 + $1.amount })))
                m = m.adding(1)
            }
        }

        let since = Calendar.current.date(byAdding: .month, value: -lineMonths, to: now) ?? .distantPast
        let recent = transactions.filter { $0.date >= since }
        let income = recent.filter { $0.isIncome && $0.amount < 0 }
            .map { IncomeLine(date: day($0.date), amount: cents(-$0.amount), payee: $0.merchant) }
        let large = recent.filter { $0.countsAsSpending && $0.amount >= largeCharge }
            .map { LargeCharge(date: day($0.date), amount: cents($0.amount), payee: $0.merchant, category: $0.category.displayName) }

        let stamp = ISO8601DateFormatter()
        stamp.timeZone = .current
        stamp.formatOptions = [.withInternetDateTime]
        return File(version: version, written_at: stamp.string(from: now), accounts: accountLines,
                    months: monthLines, income_lines: income, large_charges: large)
    }

    static func url(in paths: BudgetPaths) -> URL {
        paths.root.appendingPathComponent("Exports", isDirectory: true).appendingPathComponent("cashflow.json")
    }

    /// Writes the file whole or not at all, so a reader never sees half of one.
    static func write(_ file: File, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
