import SwiftUI

/// "What changed" and "Budget": worked out once and kept until the library changes.
extension BudgetStore {
    /// Why this month differs from usual; nil when there is too little history or the month is unfinished.
    func changes(in month: Month) -> ChangeEngine.Explanation? {
        cached("changes|\(month.key)") {
            ChangeEngine.explain(month: month, in: transactions, stories: stories, recurring: recurring())
        }
    }

    /// The same for the last twelve months (or one calendar year) against the twelve before.
    func changes(in period: ReportPeriod) -> ChangeEngine.Explanation? {
        cached("changes-period|\(period.id)|\(period == .last12 && ttmIncludeCurrentMonth ? 1 : 0)") {
            switch period {
            case .last12:
                // The same twelve months the verdict above it is about, so the page never gives two totals for one stretch.
                guard !months.isEmpty else { return nil }
                return ChangeEngine.explainYear(endingAt: ReportPeriod.ttmWindow(in: self).end, in: transactions, stories: stories)
            case .year(let year):
                return ChangeEngine.explainYear(endingAt: Month(year: year, month: 12), label: String(year), in: transactions, stories: stories)
            }
        }
    }

    /// Opens what a driver is about.
    func show(_ driver: ChangeEngine.Driver) {
        switch driver.target {
        case .story(let id, let name): showCharges(TransactionFilter(storyID: id, title: name))
        case .charges(let ids, let title): showCharges(TransactionFilter(ids: ids, title: title))
        case .place(let name): showPlace(name)
        case .category(let category, let month): showCharges(TransactionFilter(category: category, month: month))
        case .spending(let month): showSpending(in: month)
        }
    }

    func budget(for month: Month) -> BudgetEngine.Summary {
        cached("budget|\(month.key)") {
            BudgetEngine.summary(for: month, in: transactions, stories: stories, overrides: library.budgetOverrides ?? [:],
                                 asOf: transactions.last?.date ?? .now)
        }
    }

    /// A figure of the person's own for a category, or nil to have the app work it out again.
    func setBudget(_ category: Category, to amount: Double?) {
        var all = library.budgetOverrides ?? [:]
        if let amount, amount > 0 { all[category.rawValue] = (amount * 100).rounded() / 100 } else { all[category.rawValue] = nil }
        library.budgetOverrides = all.isEmpty ? nil : all
        changed()
    }

    /// Opens one category's charges in a budget month (trips and events are not part of a budget).
    func showBudgetCharges(_ line: BudgetEngine.Line, in month: Month) {
        showCharges(TransactionFilter(ids: line.chargeIDs, title: "\(line.category.displayName) in \(month.title)"))
    }
}
