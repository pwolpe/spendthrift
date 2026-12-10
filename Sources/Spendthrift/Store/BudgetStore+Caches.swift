import SwiftUI

/// Things worked out from every transaction, kept until the library next changes.
///
/// Pages ask for these from their bodies, and a body runs on every keystroke and every hover. Each
/// value is stored under a string and the store's `revision`; when the revision moves, everything
/// is thrown away at the next ask. Not observable: reading it never makes a page redraw.
@MainActor
final class DerivedCache {
    static let shared = DerivedCache()

    private var revision = -1
    private var owner: ObjectIdentifier?
    private var ordersStamp = 0
    private var seenOrders = 0
    private var values: [String: Any] = [:]
    private var orderValues: [String: Any] = [:]

    /// The order histories were laid out again (they change without the transactions changing).
    /// Only clears order-derived entries so transaction caches stay warm across order refreshes.
    func ordersChanged() { ordersStamp += 1 }

    private static func isOrderKey(_ key: String) -> Bool {
        key.hasPrefix("order") || key.hasPrefix("shelf|") || key.hasPrefix("bought") || key.hasPrefix("restock")
    }

    /// The value kept under `key`, made by `make` the first time it is asked for at this revision.
    func value<T>(_ key: String, for store: BudgetStore, make: () -> T) -> T {
        let current = store.revision, who = ObjectIdentifier(store)
        if current != revision || who != owner {
            values.removeAll(keepingCapacity: true)
            orderValues.removeAll(keepingCapacity: true)
            revision = current
            owner = who
            seenOrders = ordersStamp
        } else if seenOrders != ordersStamp {
            orderValues.removeAll(keepingCapacity: true)
            seenOrders = ordersStamp
        }
        if Self.isOrderKey(key) {
            if let raw = orderValues[key], let kept = raw as? T { return kept }
            let made = make()
            orderValues[key] = made
            return made
        }
        if let raw = values[key], let kept = raw as? T { return kept }
        let made = make()
        values[key] = made
        return made
    }

    /// Seeds a value computed off the main thread, provided the store is still at the same revision.
    func seed<T>(_ key: String, value: T, for store: BudgetStore, at expectedRevision: Int) {
        guard store.revision == expectedRevision else { return }
        let who = ObjectIdentifier(store)
        if expectedRevision != revision || who != owner {
            values.removeAll(keepingCapacity: true)
            orderValues.removeAll(keepingCapacity: true)
            revision = expectedRevision
            owner = who
            seenOrders = ordersStamp
        }
        if Self.isOrderKey(key) {
            if orderValues[key] == nil { orderValues[key] = value }
        } else if values[key] == nil {
            values[key] = value
        }
    }

    /// Drops every kept value (used by benchmarks to time a cold pass).
    func clear() {
        values.removeAll(keepingCapacity: true)
        orderValues.removeAll(keepingCapacity: true)
    }
}

/// What a page was showing when the person left it, for the pages whose state lives in a view.
/// Kept here because the store's stored properties are all in BudgetStore.swift.
@MainActor
final class PageMemory {
    static let shared = PageMemory()
    /// The Amazon page's expanded order or item.
    var ordersOpen: String?
    /// The Statements page: the account chosen, the statement chosen, and the search.
    var statementsAccount: StatementsView.AccountChoice?
    var statementsSelected: String?
    var statementsSearch = ""
}

extension TransactionFilter {
    /// A string that is the same for filters that select the same charges.
    var cacheKey: String {
        let ids = ids.map { "\($0.count):\($0.hashValue)" } ?? "-"
        return [category?.rawValue ?? "-", month?.key ?? "-", accountID?.uuidString ?? "-", owner ?? "-", merchantKey ?? "-", merchant ?? "-",
                needsCheck ? "1" : "0", storyID?.uuidString ?? "-", ids].joined(separator: "|")
    }
}

/// One account's figures, worked out in a single pass over the transactions.
struct AccountSummary {
    var count = 0
    var spent = 0.0
    var range: ClosedRange<Date>?
    var months: Set<Month> = []
}

extension BudgetStore {
    private var cache: DerivedCache { .shared }

    /// The value kept under `key` until the library next changes.
    func cached<T>(_ key: String, make: () -> T) -> T { cache.value(key, for: self, make: make) }

    // MARK: Transactions page

    /// The charges that match a filter and a search, in the order of `transactions`.
    func filteredTransactions(_ f: TransactionFilter, search: String) -> [Transaction] {
        cached("txn|\(f.cacheKey)|\(search)") {
            let storyIDs: Set<UUID>? = f.storyID.map { s in
                stories.first { $0.id == s }.map { Set($0.entryIDs) } ?? []
            }
            let base: [Transaction] = f.month.map { transactions(inMonth: $0) } ?? transactions
            return base.filter { t in
                if let c = f.category, t.category != c { return false }
                if let a = f.accountID, t.accountID != a { return false }
                if let o = f.owner, !matchesOwner(t.accountID, o) { return false }
                if let k = f.merchantKey, t.merchantKey != k { return false }
                if let name = f.merchant, t.merchant != name { return false }
                if let sids = storyIDs, !sids.contains(t.id) { return false }
                if let ids = f.ids, !ids.contains(t.id) { return false }
                if f.needsCheck, !t.needsCheck { return false }
                if !search.isEmpty {
                    let hit = t.merchant.range(of: search, options: .caseInsensitive) != nil
                        || t.description.range(of: search, options: .caseInsensitive) != nil
                        || t.category.displayName.range(of: search, options: .caseInsensitive) != nil
                        || (t.note?.range(of: search, options: .caseInsensitive) != nil)
                    if !hit { return false }
                }
                return true
            }
        }
    }

    /// The spending total of a filtered transaction list, kept so row selection clicks don't re-sum.
    func filteredSpent(_ f: TransactionFilter, search: String) -> Double {
        cached("txn-spent|\(f.cacheKey)|\(search)") {
            filteredTransactions(f, search: search).reduce(0) { $1.countsAsSpending ? $0 + $1.amount : $0 }
        }
    }

    /// The same, sorted as the table asks. Kept for each sort, so a selection change sorts nothing.
    /// Fast-paths the default date sort (O(N) reverse instead of O(N log N) comparator sort).
    func sortedTransactions(_ f: TransactionFilter, search: String, by order: [KeyPathComparator<Transaction>]) -> [Transaction] {
        let how = order.map { "\($0.keyPath)\($0.order)" }.joined(separator: ",")
        return cached("txn-sorted|\(f.cacheKey)|\(search)|\(how)") {
            let rows = filteredTransactions(f, search: search)
            if order.count == 1, order[0].keyPath == \Transaction.date {
                return order[0].order == .reverse ? Array(rows.reversed()) : rows
            }
            return rows.sorted(using: order)
        }
    }

    // MARK: Payees

    /// Every payee's charges, newest first, by tidy name. (`transactions` is already oldest-first.)
    private var chargesByPayee: [String: [Transaction]] {
        cached("by-payee") {
            var out: [String: [Transaction]] = [:]
            for t in transactions.reversed() { out[t.merchant, default: []].append(t) }
            return out
        }
    }

    /// Every charge at one payee, newest first.
    func charges(at name: String) -> [Transaction] { chargesByPayee[name] ?? [] }

    /// Every charge sharing one payee key (however it is spelled), newest first.
    func charges(withKey key: String) -> [Transaction] {
        let index: [String: [Transaction]] = cached("by-key") {
            var out: [String: [Transaction]] = [:]
            for t in transactions.reversed() { out[t.merchantKey, default: []].append(t) }
            return out
        }
        return index[key] ?? []
    }

    /// The names of all payees.
    var allPayeeNames: Set<String> {
        cached("payee-names") { Set(chargesByPayee.keys) }
    }

    /// Every way each payee is written on statements, for finding a payee by what a statement calls it.
    private var spellingsByPayee: [String: [String]] {
        cached("payee-spellings") {
            chargesByPayee.mapValues { Set($0.map { MerchantResolver.spelling($0.description) }).sorted() }
        }
    }

    /// A payee another one could be folded into, and why it is offered.
    struct MergeChoice: Identifiable, Equatable {
        let name: String
        /// The statement spelling that matched the search, when the name itself did not.
        var writtenAs: String?
        var id: String { name }
    }

    /// The payees `name` could be the same as. With nothing typed: the ones whose names look alike
    /// (`likely`), then every other payee, those filed under the same category first. With a search:
    /// every payee whose name or statement spelling holds each word typed, the best matches first.
    func mergeChoices(for name: String, search: String) -> (likely: [MergeChoice], rest: [MergeChoice]) {
        let others = allPayeeNames.subtracting([name])
        let typed = search.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if typed.isEmpty {
            let likely = Set(payees(resembling: name))
            let category = charges(at: name).first?.category
            let rest = others.subtracting(likely).sorted {
                let a = charges(at: $0).first?.category == category, b = charges(at: $1).first?.category == category
                return a != b ? a : $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            return (likely.sorted().map { MergeChoice(name: $0) }, rest.map { MergeChoice(name: $0) })
        }
        var found: [(rank: Int, choice: MergeChoice)] = []
        for other in others {
            let lowered = other.lowercased()
            if typed.allSatisfy({ lowered.contains($0) }) {
                found.append((lowered.hasPrefix(typed[0]) ? 0 : 1, MergeChoice(name: other)))
            } else if let spelling = spellingsByPayee[other]?.first(where: { s in typed.allSatisfy { s.lowercased().contains($0) } }) {
                found.append((2, MergeChoice(name: other, writtenAs: spelling)))
            }
        }
        found.sort { ($0.rank, $0.choice.name.lowercased()) < ($1.rank, $1.choice.name.lowercased()) }
        return ([], found.map(\.choice))
    }

    /// What the model is told about a payee when asked which others it could be.
    private func guessable(_ name: String) -> SamePayeeGuesser.Payee {
        let all = charges(at: name)
        let amounts = all.map { abs($0.amount) }.sorted()
        let written = Dictionary(grouping: all) { MerchantResolver.spelling($0.description) }
            .sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.map(\.key)
        return .init(name: name, category: all.first?.category.displayName ?? "", spellings: written, count: all.count,
                     typical: amounts.isEmpty ? 0 : amounts[amounts.count / 2],
                     last: all.first.map { "\($0.month.year)-\(String(format: "%02d", $0.month.month))" } ?? "")
    }

    /// The model's picks for which other payees `name` most likely is, likeliest first: for names that
    /// share nothing (a person and their initials). Empty without a model. Only ever a suggestion.
    func likelySamePayees(as name: String) async -> [String] {
        let choices = mergeChoices(for: name, search: "")
        // Those that look alike or are filed alike go first, so they are the ones kept if the list must be cut.
        let others = (choices.likely + choices.rest).map { guessable($0.name) }
        let picks = await SamePayeeGuesser.guess(for: guessable(name), among: others)
        return picks.filter { allPayeeNames.contains($0) && $0 != name }
    }

    /// Other payees whose names look like this one: likely the same business under another spelling.
    private func payees(resembling name: String) -> [String] {
        func words(_ s: String) -> [String] {
            s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 }
        }
        let mine = words(name)
        guard let lead = mine.first else { return [] }
        return allPayeeNames.subtracting([name]).filter { other in
            let theirs = words(other)
            return theirs.first == lead || !Set(theirs).intersection(mine).isEmpty && (other.localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains(other))
        }.sorted().prefix(10).map { $0 }
    }

    /// The payee names a sentence can link to, longest first so "Westside Market NYC" beats "Westside Market".
    var linkablePayeeNames: [String] {
        cached("linker-names") {
            allPayeeNames.filter { $0.count >= 4 }.sorted { ($0.count, $1) > ($1.count, $0) }
        }
    }

    // MARK: Accounts

    /// Count, spending and dates for every account (including accounts kept apart, for Setup metadata).
    var accountSummaries: [UUID: AccountSummary] {
        cached("account-summaries") {
            var out: [UUID: AccountSummary] = [:]
            for list in [transactions, setApart] {
                for t in list {
                    var s = out[t.accountID] ?? AccountSummary()
                    s.count += 1
                    if t.countsAsSpending { s.spent += t.amount }
                    s.range = s.range.map { min($0.lowerBound, t.date)...max($0.upperBound, t.date) } ?? t.date...t.date
                    s.months.insert(t.month)
                    out[t.accountID] = s
                }
            }
            return out
        }
    }

    func summary(of account: Account) -> AccountSummary { accountSummaries[account.id] ?? AccountSummary() }

    // MARK: Statements

    /// Every original kept, newest first.
    var sourceFilesSorted: [SourceFile] {
        cached("source-files|\(library.sources?.count ?? 0)") {
            (library.sources ?? []).sorted { ($0.lastDate ?? "", $0.name) > ($1.lastDate ?? "", $1.name) }
        }
    }

    /// All entries grouped by source statement id, built once per revision.
    private var entriesBySource: [String: [LedgerEntry]] {
        cached("entries-by-source|\(library.entries.count)") {
            var out: [String: [LedgerEntry]] = [:]
            for e in library.entries {
                if let id = e.sourceID { out[id, default: []].append(e) }
            }
            return out
        }
    }

    /// The charges read from one statement.
    func cachedEntries(in source: SourceFile) -> [LedgerEntry] {
        entriesBySource[source.id] ?? []
    }

    // MARK: The Amazon page

    /// Whether a month falls inside the stretch the Amazon page is showing.
    func orderInStretch(_ month: Month) -> Bool {
        switch orderScope {
        case .all: true
        case .year(let year): month.year == year
        case .month(let m): month == m
        }
    }

    /// The order items on show: the stretch, the person, the search and (unless `ignoringCategory`) the kind clicked.
    func shownOrderRows(ignoringCategory: Bool = false) -> [OrderRow] {
        let key = "order-rows|\(orderOnly ?? "-")|\(orderSearch)|\(orderScope)|\(orderWho ?? "-")|\(ignoringCategory ? "-" : orderKind ?? "-")"
        return cached(key) {
            if let only = orderOnly { return orderRows.filter { $0.item.orderID == only && $0.item.cents > 0 } }
            let query = PlacesView.squeeze(orderSearch)
            return orderRows.filter { row in
                guard row.item.cents > 0, orderInStretch(row.month) else { return false }
                if let who = orderWho, row.item.who != who { return false }
                if !ignoringCategory, let kind = orderKind, row.kind != kind { return false }
                return query.isEmpty || row.haystack.contains(query)
            }
        }
    }

    /// The card charges an order history could explain that fall in the stretch on show.
    func orderChargesInStretch() -> [OrderCharge] {
        cached("order-charges|\(orderScope)") {
            orderChargeList.filter { charge in
                guard let month = Month(isoDay: charge.date) else { return false }
                return orderInStretch(month)
            }
        }
    }
}
