import SwiftUI
import AppKit
import Observation

/// The app's single source of truth: the saved library, plus everything derived from it.
@MainActor @Observable
final class BudgetStore {
    static let shared = BudgetStore()

    // Saved
    var library: Library
    var accounts: [Account] { library.accounts }

    // Derived (rebuilt whenever the library changes)
    var transactions: [Transaction] = []
    /// Everything on accounts kept apart from the person's own totals, oldest first.
    var setApart: [Transaction] = []
    var months: [Month] = []
    var reviewItems: [ReviewItem] = []
    private(set) var cardCoverage: [CardCoverage] = []
    private(set) var missingStatements: [MissingStatements] = []
    var domainByName: [String: String] = [:]
    @ObservationIgnored private var spendingByMonth: [Month: [Transaction]] = [:]
    @ObservationIgnored private var transactionsByMonth: [Month: [Transaction]] = [:]
    @ObservationIgnored private var dateCache: [String: (date: Date, month: Month, dayInt: Int)] = [:]
    /// Sum of `transactions` amounts, kept from `rebuild()` so `glance` is O(1).
    @ObservationIgnored var transactionsAmountSum: Double = 0
    /// Where each transaction sits in `transactions`, built during `rebuild()`.
    @ObservationIgnored private var indexByID: [UUID: Int] = [:]
    /// O(1) lookup of an account's household owner (e.g. "Joint", "Paul", "Jessica").
    @ObservationIgnored var ownerByAccount: [UUID: String] = [:]
    /// Goes up by one every time the library changes and everything derived from it is rebuilt.
    /// Anything worked out from transactions can be kept alongside the revision it was made at.
    @ObservationIgnored private(set) var revision = 0
    @ObservationIgnored var storyCache: (stamp: [Int], stories: [Story])?
    @ObservationIgnored var storyOfEntry: [UUID: Int]?
    /// The charges an order history could explain, kept until the library next changes.
    @ObservationIgnored var orderChargeCache: [OrderMatcher.Charge]?

    func containsTransaction(_ id: UUID) -> Bool { indexByID[id] != nil }

    func transactions(inMonth month: Month) -> [Transaction] { transactionsByMonth[month] ?? [] }

    func transactions(inMonths list: [Month]) -> [Transaction] {
        if list.count == 1, let only = list.first { return transactionsByMonth[only] ?? [] }
        var out: [Transaction] = []
        for m in list { if let slice = transactionsByMonth[m] { out.append(contentsOf: slice) } }
        return out
    }

    var compProfile: CompProfile? { library.compProfile }
    var hasCompProfile: Bool { library.compProfile?.isConfigured == true }

    /// Saves or clears the optional Comp & Tax Profile without rebuilding transactions.
    func saveCompProfile(_ profile: CompProfile?) {
        let wasConfigured = hasCompProfile
        library.compProfile = profile
        if let profile, profile.isConfigured, profile.useForOverview, !wasConfigured {
            overviewIncomeBasis = .cashComp
        } else if (profile?.isConfigured != true), overviewIncomeBasis == .cashComp {
            overviewIncomeBasis = .payOnly
        }
        savedOnly()
    }

    /// Updates just the retirement/investment lens parameters on the profile (creating a minimal profile if needed).
    func updateMeansAssumptions(retirementTaxRate: Double? = nil, withdrawalRate: Double? = nil, investmentTaxRate: Double? = nil) {
        var profile = library.compProfile ?? CompProfile()
        if let r = retirementTaxRate { profile.retirementTaxRate = min(max(r, 0), 0.70) }
        if let w = withdrawalRate { profile.withdrawalRate = min(max(w, 0.01), 0.12) }
        if let i = investmentTaxRate { profile.investmentTaxRate = min(max(i, 0), 0.65) }
        library.compProfile = profile
        savedOnly()
    }

    /// Computes layered after-tax means and retirement burn figures for a `CashFlowData` stretch.
    func meansAnalysis(for data: CashFlowData) -> MeansAnalysis {
        MeansAnalysis.build(data: data, profile: library.compProfile)
    }

    /// Effective verdict basis for `Overview` / `FlowHero`, falling back cleanly when no Comp Profile is set.
    func effectiveIncomeBasis(for data: CashFlowData) -> IncomeBasis {
        if overviewIncomeBasis == .cashComp {
            if hasCompProfile { return .cashComp }
            return (data.income <= 0.5 && data.fromInvestments > 0.5) ? .withInvestments : .payOnly
        }
        if overviewIncomeBasis == .payOnly, data.income <= 0.5, data.fromInvestments > 0.5 {
            return .withInvestments
        }
        return overviewIncomeBasis
    }

    /// Choices shown in `FlowHero`'s basis switcher: regular earners only see Pay Only / + Investments.
    func availableIncomeBases(for data: CashFlowData) -> [IncomeBasis] {
        var list: [IncomeBasis] = []
        if hasCompProfile { list.append(.cashComp) }
        if data.income > 0.5 || !hasCompProfile { list.append(.payOnly) }
        if data.fromInvestments > 0.5 || data.loanInterest > 0.5 || overviewIncomeBasis == .withInvestments {
            list.append(.withInvestments)
        }
        return list
    }

    /// The transactions with these ids, oldest first.
    func transactions(withIDs ids: some Sequence<UUID>) -> [Transaction] {
        Set(ids).compactMap { indexByID[$0] }.sorted().map { transactions[$0] }
    }

    // UI state
    /// The sidebar section. Set directly, it is a fresh start; links inside pages use `navigate`.
    var selection: SidebarItem? = .overview {
        didSet {
            if !isNavigating {
                route = []; overviewDetail = nil; history = []
                if selection == .orders { orderOnly = nil }
            }
        }
    }
    /// Pages opened over the section, the last one in front.
    var route: [Route] = []
    /// Where Back leads, most recent last.
    var history: [Location] = []
    @ObservationIgnored var isNavigating = false
    /// The month and the year the Overview is showing (nil: the latest). Kept here, not in the page,
    /// so stepping into a charge or a payee and back returns to the same stretch.
    var overviewMonth: Month?
    var overviewPeriod: ReportPeriod?
    /// Optional exact household owner filter on the Overview, Cards, and Statements pages (nil = Everyone).
    var overviewOwner: String?
    /// Independent time & owner scope for the dedicated Means tab (defaults to Last 12 Months so
    /// inspecting a single month on Overview never switches Means away from an annual view).
    var meansShowsYear = true
    var meansMonth: Month?
    var meansPeriod: ReportPeriod?
    var meansOwner: String?
    var cardsOwner: String?
    var statementsOwner: String?
    /// Which of the Overview's cards has been stepped into, if any. Nil is the summary itself.
    var overviewDetail: OverviewDetail?
    enum OverviewDetail: String { case flow, spending, income, investing, recurring, budgets }
    /// What is typed in the box on the Places page, and the stretch of time it looks at (kept while a place is open).
    var placeSearch = ""
    var placeSpan = PlacesView.Span.all
    /// True while the story of how the app came to be is open.
    var showsStory = false
    /// The monthly check-in: the statements ready to download, one bank at a time.
    var showsCheckIn = false
    /// Non-nil while a charge's original statement is open over the window.
    var originalPeek: OriginalPeek?
    /// Which file the Statements page shows, and the charge to point at in it.
    var statementFocus: StatementFocus?
    @ObservationIgnored var linkedByLastAdd = 0
    /// The question pane on the right, available from every page.
    var showsAsk = false
    /// The show that plays over the window during a big import: the work, then the premiere.
    enum Stage { case working, premiere }
    var stage: Stage? { didSet { if stage == nil { premiereMonth = nil } } }
    /// Set while the premiere on screen is the recap of one month, not of a first import.
    var premiereMonth: Month?

    /// The month that just ended, if there is anything in it to look back on.
    var lastFullMonth: Month? {
        let previous = Month(date: .now).adding(-1)
        if months.contains(previous) { return previous }
        // Statements run behind the calendar: otherwise, the newest month that isn't the newest of all.
        return months.dropLast().last
    }

    func playRecap(of month: Month) {
        premiereMonth = month
        withAnimation(.easeInOut(duration: 0.4)) { stage = .premiere }
    }

    /// The first time the app is opened in a new month, the month just ended gets its recap.
    func recapIfNewMonth() {
        let key = "recappedMonth"
        let previous = Month(date: .now).adding(-1)
        guard stage == nil, !isImporting else { return }
        // Someone who has no statements yet has nothing to look back on; start counting from here.
        guard !accounts.isEmpty, spending(in: previous).count >= 5 else {
            if accounts.isEmpty { UserDefaults.standard.set(previous.key, forKey: key) }
            return
        }
        guard UserDefaults.standard.string(forKey: key) != previous.key, ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] == nil else { return }
        UserDefaults.standard.set(previous.key, forKey: key)
        playRecap(of: previous)
    }
    var transactionFilter = TransactionFilter()
    /// What is typed in the box on the Transactions page (kept while a payee opened from it is on screen).
    var transactionSearch = ""
    /// Which income counts toward the Overview verdict: modeled after-tax cash comp (when configured),
    /// measured bank pay alone, or pay plus investment payouts.
    enum IncomeBasis: String, CaseIterable, Identifiable {
        case cashComp = "Cash Comp"
        case payOnly = "Pay Only"
        case withInvestments = "+ Investments"
        var id: String { rawValue }
    }
    /// The Overview looks at one month or at a whole year; the same page either way.
    /// The Overview opens on the long view (the last twelve months); a single month is one click away.
    var overviewShowsYear = ProcessInfo.processInfo.environment["SPENDTHRIFT_MONTH"] == nil
    var overviewIncomeBasis: IncomeBasis = {
        UserDefaults.standard.string(forKey: "overviewIncomeBasis").flatMap(IncomeBasis.init(rawValue:)) ?? .payOnly
    }() {
        didSet { UserDefaults.standard.set(overviewIncomeBasis.rawValue, forKey: "overviewIncomeBasis") }
    }
    var payOnlyIncludesTaxes: Bool = UserDefaults.standard.bool(forKey: "payOnlyIncludesTaxes") {
        didSet { UserDefaults.standard.set(payOnlyIncludesTaxes, forKey: "payOnlyIncludesTaxes") }
    }
    var ttmIncludeCurrentMonth: Bool = UserDefaults.standard.bool(forKey: "ttmIncludeCurrentMonth") {
        didSet { UserDefaults.standard.set(ttmIncludeCurrentMonth, forKey: "ttmIncludeCurrentMonth") }
    }
    var pendingImports: [PendingImport] = []
    /// Something the person must be told at launch (e.g. data restored from a backup).
    var startupNotice: String?
    /// A statement was offered before an OpenRouter key was entered.
    var needsKey = false
    /// Non-nil while the "New Category" sheet is up.
    var categoryEditor: CategoryEditorRequest?
    /// True while the Comp & Tax Profile sheet is open.
    var showsCompProfile = false
    /// Selected spending lens on the Means retirement burn card.
    var meansBurnLens: MeansAnalysis.BurnLens = .all
    var toast: Toast?
    var isSuggesting = false
    var isImporting = false
    var downloadCandidates: [URL] = []
    /// What each of those files turned out to be, once it has been read.
    var downloadPreviews: [URL: DownloadPreview] = [:]
    /// Files from the last import that couldn't be added.
    var importIssues: [ImportIssue] = []
    /// "Reading 5 of 18" while several statements are being read.
    var importProgress: (done: Int, total: Int)?
    let paths = BudgetPaths()
    @ObservationIgnored var saveTask: Task<Void, Never>?
    @ObservationIgnored private var saveFailureShown = false
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored var toastUndo: (() -> Void)?
    @ObservationIgnored var cloudAttempted: Set<String> = []
    @ObservationIgnored var autoAttempted: Set<URL> = []
    @ObservationIgnored var downloadPreviewing: Set<URL> = []
    @ObservationIgnored var downloadsWatcher: DispatchSourceFileSystemObject?
    @ObservationIgnored var downloadsDebounce: Task<Void, Never>?
    @ObservationIgnored var downloadsGeneration = 0
    @ObservationIgnored var importQueue: [(urls: [URL], automatic: Bool)] = []
    @ObservationIgnored private var cashflowWrite: Task<Void, Never>?
    @ObservationIgnored var relearnKeys: Set<String> = []
    @ObservationIgnored var relearnTask: Task<Void, Never>?
    @ObservationIgnored var lastImport: (entries: Set<UUID>, accounts: Set<UUID>, hashes: Set<String>)?

    // State the store's other files work on (stored properties have to live in the class itself).
    /// What order-history exports said was inside each order, and which charge paid for which.
    var orders = OrderBook()
    /// The order items laid out for the Orders page: dated, searchable, each knowing its charge.
    var orderRows: [OrderRow] = []
    var orderSearch = ""
    /// The stretch of order history on screen, whose orders, and (after a click on the ring) which category.
    var orderScope = OrderScope.all
    /// True once the Amazon page has been opened on its latest year (done once, when the orders are first laid out).
    @ObservationIgnored var orderScopeDefaulted = false
    var orderWho: String?
    /// The kind of thing clicked on the ring ("Baby & Kids"), when the page is narrowed to one.
    var orderKind: String?
    /// One order on show by itself (arrived at from a charge), until the person clears it.
    var orderOnly: String?
    var orderChargeList: [OrderCharge] = []
    /// The first names on the order histories that were added ("Ana", "Sam").
    var orderPeople: [String] = []
    /// True while the model is reading product listings.
    var isReadingOrders = false
    var orderCoverage = OrderCoverage()
    @ObservationIgnored var isFindingLogos = false
    var isFindingStories = false
    var isLookingUp = false
    /// True while payees are being compared for tidying.
    var isTidying = false
    /// A sort asked for while payees were being tidied waits for the tidy-up to end, then runs once.
    @ObservationIgnored var sortAfterTidy = false
    @ObservationIgnored var isLearningFacts = false
    /// What the statement just added brought in, shown as a receipt until it is put away.
    var importReveal: ImportReveal?
    /// The card facts worked out away from the main thread, and the state of the library they are for.
    @ObservationIgnored var cardFactsWarm: (revision: Int, cards: [CardEngine.Card])?
    /// True while new questions for the Ask pane are being written.
    var isWritingAskIdeas = false
    /// Goes up when a kept summary has been checked or rewritten, so the card showing it redraws.
    var readsChecked = 0
    /// True once "since you last looked" has been put away for this sitting.
    var sinceDismissed = false
    @ObservationIgnored var isGuessing = false
    var isFindingDiscoveries = false
    /// Calendar years being read right now.
    var readingYears: Set<Int> = []
    /// Places being worked out from what the person said about them.
    var explaining: Set<String> = []
    /// Places or charges currently being researched inline by `Investigator`.
    var investigating: Set<String> = []
    /// Cached inline AI research findings for this session (keyed by merchantKey or charge UUID string).
    var investigations: [String: Investigator.Finding] = [:]

    private init() {
        Launch.mark("store begins")
        _ = Self.launchedAt   // a static is only set when first read: read it now, so it is the moment of launch
        let (loaded, result, prederived) = Library.load(paths: paths)
        library = loaded
        Launch.mark("library read (\(loaded.entries.count) entries)")
        CustomCategories.set(library.customCategories ?? [])
        let wiresChanged = splitWiresByRecipient()
        Launch.mark("wires split")
        let accountsJoined = joinSplitBankAccounts()
        Launch.mark("accounts joined")
        if let prederived, !wiresChanged, !accountsJoined {
            applyDerived(prederived)
        } else {
            rebuild()
        }
        Launch.mark("rebuilt")
        // Pre-warm recurring charges off the main thread while the first frame draws so lower Overview cards arrive with zero pause.
        if let latest = transactions.last?.date {
            let all = transactions, at = revision
            Task.detached(priority: .userInitiated) {
                let rec = RecurringEngine.find(in: all, asOf: latest)
                await MainActor.run { DerivedCache.shared.seed("recurring", value: rec, for: BudgetStore.shared, at: at) }
            }
        }
        switch result {
        case .restoredFromBackup(let date):
            let when = date.map { " from \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""
            startupNotice = "Your saved data couldn't be opened, so I restored the backup\(when). Anything added after that needs to be dropped in again. The damaged file was kept."
        case .unreadable:
            startupNotice = "Your saved data couldn't be opened and there was no backup to restore, so this is a fresh start. The damaged file was kept in the data folder. Dropping your statements in again will rebuild everything."
        case .fresh, .loaded: break
        }
        if Library.recoveredOnLoad > 0, startupNotice == nil {
            let n = Library.recoveredOnLoad
            startupNotice = "\(n) \(n == 1 ? "line belonged" : "lines belonged") to an account that was damaged in the saved file. Nothing was deleted: \(n == 1 ? "it was" : "they were") put in an account called Recovered, where you can move or remove \(n == 1 ? "it" : "them")."
        }
        refreshDownloads()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BudgetStore.shared.saveNow(); BudgetStore.shared.saveOrdersNow(); CloudSpend.shared.saveNow(); BudgetStore.noteSeen() }
        }
        // Background startup work waits until after the first frame is on screen so launch feels instant.
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            await loadOrders()
            await notePeriodsIfNeeded()
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            await sortRemaining()
        }
        Launch.mark("store ready")
    }

    // MARK: - Persistence

    func changed() {
        library.edits = (library.edits ?? 0) + 1
        rebuild()
        scheduleSave()
    }

    /// For a change that alters nothing any page works out from the charges (a kept sentence, a
    /// note of what was asked): written to disk, but nothing is rebuilt.
    func savedOnly() { scheduleSave() }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            // Writing the file takes long enough to feel if it holds up the window, so a copy is
            // written from another thread. One queue, so two saves can never land out of order.
            let snapshot = library, paths = paths
            Self.saving.async {
                let saved = snapshot.save(paths: paths)
                Task { @MainActor in BudgetStore.shared.noteSave(succeeded: saved) }
            }
        }
    }

    /// One toast when saving fails (and again only after a save has worked in between), not one per change.
    func noteSave(succeeded: Bool) {
        if succeeded { saveFailureShown = false; return }
        guard !saveFailureShown else { return }
        saveFailureShown = true
        showToast("Your changes could not be saved to disk. Check that the disk has room. Quitting now would lose them.", symbol: "exclamationmark.triangle.fill")
    }

    nonisolated private static let saving = DispatchQueue(label: "spendthrift.save", qos: .utility)

    /// Writes everything to disk right now (before quitting to install an update).
    func saveForQuit() { saveNow() }

    /// Writes the library before returning, after any save already under way.
    func saveNow() {
        saveTask?.cancel()
        let snapshot = library, paths = paths
        let saved = Self.saving.sync { snapshot.save(paths: paths) }
        noteSave(succeeded: saved)
    }

    /// Writes the order history before returning, after any save already under way. Never writes an
    /// empty book: it may simply not have been read yet, and the file on disk is the only copy.
    func saveOrdersNow() {
        OrderBook.flushSaves()
        guard !orders.items.isEmpty else { return }
        orders.save(to: paths.ordersFile)
        OrderBook.flushSaves()
    }

    // MARK: - Deriving what the screens show

    /// Card issuers we can match between "paid from checking" and "statements added".
    nonisolated static let issuers: [(name: String, words: [String])] = [
        ("Chase", ["chase"]), ("American Express", ["american express", "amex"]), ("Citi", ["citi"]),
        ("Capital One", ["capital one"]), ("Coinbase", ["coinbase"]), ("Discover", ["discover"]),
        ("Apple Card", ["apple card"]), ("Barclays", ["barclays"]), ("Bank of America", ["bank of america"]),
        ("Wells Fargo", ["wells fargo"]), ("Synchrony", ["synchrony"]), ("U.S. Bank", ["u.s. bank", "us bank"]),
    ]
    /// Whole words only: "Citizens Bank" is not Citi, and a purchase is not a Chase.
    nonisolated private static let issuerTable = PhraseTable(issuers.flatMap { issuer in issuer.words.map { ($0, issuer.name) } })
    nonisolated static func issuer(in text: String) -> String? { issuerTable.firstMatch(in: text) }

    struct DerivedLibrary: @unchecked Sendable {
        let transactions: [Transaction]
        let setApart: [Transaction]
        let months: [Month]
        let reviewItems: [ReviewItem]
        let cardCoverage: [CardCoverage]
        let missingStatements: [MissingStatements]
        let domainByName: [String: String]
        let spendingByMonth: [Month: [Transaction]]
        let transactionsByMonth: [Month: [Transaction]]
        let indexByID: [UUID: Int]
        let transactionsAmountSum: Double
        let dateCache: [String: (date: Date, month: Month, dayInt: Int)]
    }

    nonisolated static func derive(from library: Library, seedDates: [String: (date: Date, month: Month, dayInt: Int)] = [:]) -> DerivedLibrary {
        var dateCache = seedDates
        let accountNames = Dictionary(library.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        func dayInfo(_ s: String) -> (date: Date, month: Month, dayInt: Int)? {
            if let cached = dateCache[s] { return cached }
            guard let parsed = DateParsing.parse(s, format: "yyyy-MM-dd") else { return nil }
            let info = (parsed, Month(isoDay: s) ?? Month(date: parsed), Int(parsed.timeIntervalSinceReferenceDate / 86_400))
            dateCache[s] = info
            return info
        }

        // Accounts kept apart (someone else's money looked after here) are built the same way but
        // never join the main list, so no total anywhere in the app can pick them up by accident.
        let apartAccounts = Set(library.accounts.filter { $0.apart != nil }.map(\.id))

        // Which days each card issuer's statements cover. A payment to a card counts as a plain
        // transfer only if that card's purchases are here too; otherwise the payment is the only
        // record of the spending, and has to count.
        var cardAccount: [UUID: String] = [:]
        for a in library.accounts where !apartAccounts.contains(a.id) {
            let lower = a.name.lowercased()
            if !lower.contains("checking"), !lower.contains("savings"), let issuer = Self.issuer(in: a.name) { cardAccount[a.id] = issuer }
        }
        var cardDays: [String: Set<Int>] = [:]
        var cardSpend: [String: Double] = [:]
        var entryInfo: [(date: Date, month: Month, dayInt: Int)?] = []
        entryInfo.reserveCapacity(library.entries.count)
        for e in library.entries {
            let info = dayInfo(e.date)
            entryInfo.append(info)
            guard let issuer = cardAccount[e.accountID], let info else { continue }
            cardDays[issuer, default: []].insert(info.dayInt)
            if e.amount > 0 { cardSpend[issuer, default: 0] += e.amount }
        }
        let tie = reconcileCards(in: library, cardAccount: cardAccount, cardDays: cardDays, excluding: apartAccounts, dayOf: { dayInfo($0)?.dayInt })
        var coverage = tie.cards

        var list: [Transaction] = []
        list.reserveCapacity(library.entries.count)
        var apartList: [Transaction] = []
        var monthSet: Set<Month> = []
        var spendingMap: [Month: [Transaction]] = [:]
        var monthMap: [Month: [Transaction]] = [:]
        var accountMonthCounts: [UUID: [Month: Int]] = [:]
        var reviewBuckets: [String: (count: Int, total: Double)] = [:]
        var idIndex: [UUID: Int] = [:]
        idIndex.reserveCapacity(library.entries.count)
        var amountSum = 0.0
        // Oldest first. Sorting where each line goes is far cheaper than sorting the finished lines.
        let order = library.entries.indices.filter { entryInfo[$0] != nil }.sorted { (entryInfo[$0]!.dayInt, $0) < (entryInfo[$1]!.dayInt, $1) }
        for index in order {
            let e = library.entries[index]
            guard let dInfo = entryInfo[index] else { continue }
            let info = library.merchants[e.merchantKey]
            let unchecked = info?.isUnconfirmedGuess ?? true
            var category = e.override ?? info?.category ?? .unsorted
            // A payment to a card is a plain transfer only when it ties to that card's statements;
            // otherwise the payment is the only record of the spending, and has to count.
            if tie.covered[e.id] == false { category = .uncoveredCards }
            let month = dInfo.month
            var txn = Transaction(
                id: e.id, date: dInfo.date, month: month, description: e.description, amount: e.amount,
                merchant: info?.name ?? KeywordExtractor.displayName(for: e.description), merchantKey: e.merchantKey,
                category: category,
                account: accountNames[e.accountID] ?? "", accountID: e.accountID,
                source: e.override != nil ? .user : (info?.source ?? .ai),
                needsCheck: e.override == nil && unchecked, isOverride: e.override != nil)
            if let note = e.note, !note.isEmpty { txn.note = note }
            if e.oneOff == true { txn.isOneOff = true }
            if apartAccounts.contains(e.accountID) {
                apartList.append(txn)
            } else {
                idIndex[txn.id] = list.count
                list.append(txn)
                amountSum += txn.amount
                monthSet.insert(month)
                monthMap[month, default: []].append(txn)
                if txn.countsAsSpending { spendingMap[month, default: []].append(txn) }
                accountMonthCounts[e.accountID, default: [:]][month, default: 0] += 1
                if txn.needsCheck {
                    var b = reviewBuckets[e.merchantKey] ?? (0, 0)
                    b.count += 1; b.total += e.amount
                    reviewBuckets[e.merchantKey] = b
                }
            }
        }
        for issuer in coverage.keys {
            coverage[issuer]?.statementSpend = cardSpend[issuer] ?? 0
            coverage[issuer]?.accounts = library.accounts.filter { cardAccount[$0.id] == issuer }.map(\.name)
        }
        let sortedCoverage = coverage.values.sorted { $0.paid > $1.paid }
        var domains: [String: String] = [:]
        for info in library.merchants.values { if let d = info.domain, !d.isEmpty { domains[info.name] = d } }
        let sortedMonths = monthSet.sorted()

        // Which months is each account missing? A hole in the middle of an account that's normally
        // busy, or an account that has fallen more than a month behind the others.
        var missing: [MissingStatements] = []
        for account in library.accounts {
            guard var counts = accountMonthCounts[account.id] else { continue }
            // A month a statement covers is not missing, even if nothing was bought in it.
            for key in account.statementMonths ?? [] { if let m = Month(key: key), counts[m] == nil { counts[m] = 0 } }
            let covered = counts.keys.sorted()
            guard covered.count >= 2, let first = covered.first, let last = covered.last else { continue }
            var gaps: [Month] = []
            let busy = counts.values.filter { $0 > 0 }.sorted()
            let typical = busy.isEmpty ? 0 : busy[busy.count / 2]
            // A busy account, or a quiet one that shows up nearly every month (a card with one
            // subscription on it): either way a hole in the middle is a statement that was skipped.
            let span = (last.year - first.year) * 12 + (last.month - first.month) + 1
            if typical >= 3 || (covered.count >= 6 && Double(covered.count) / Double(max(span, 1)) >= 0.8) {
                var m = first.adding(1)
                while m < last { if counts[m] == nil { gaps.append(m) }; m = m.adding(1) }
            }
            if let newest = sortedMonths.last {
                var m = last.adding(1)
                while m < newest, gaps.count < 12 { gaps.append(m); m = m.adding(1) }
            }
            if !gaps.isEmpty { missing.append(MissingStatements(accountID: account.id, account: account.name, months: gaps)) }
        }

        var items: [ReviewItem] = []
        for (key, bucket) in reviewBuckets {
            guard let info = library.merchants[key] else { continue }
            items.append(ReviewItem(key: key, info: info, count: bucket.count, total: bucket.total))
        }
        items.sort { abs($0.total) > abs($1.total) }
        return DerivedLibrary(transactions: list, setApart: apartList, months: sortedMonths, reviewItems: items,
                              cardCoverage: sortedCoverage, missingStatements: missing, domainByName: domains,
                              spendingByMonth: spendingMap, transactionsByMonth: monthMap, indexByID: idIndex,
                              transactionsAmountSum: amountSum, dateCache: dateCache)
    }

    private func applyDerived(_ d: DerivedLibrary) {
        dateCache = d.dateCache
        refreshOwnerIndex()
        setApart = d.setApart
        cardCoverage = d.cardCoverage
        domainByName = d.domainByName
        transactions = d.transactions
        transactionsAmountSum = d.transactionsAmountSum
        indexByID = d.indexByID
        storyCache = nil; storyOfEntry = nil
        revision += 1
        orderChargeCache = nil
        if !orders.items.isEmpty { refreshOrderRows() }
        months = d.months
        spendingByMonth = d.spendingByMonth
        transactionsByMonth = d.transactionsByMonth
        missingStatements = d.missingStatements
        reviewItems = d.reviewItems
        writeCashflow()
    }

    private func rebuild() {
        applyDerived(Self.derive(from: library, seedDates: dateCache))
    }

    /// Keeps `Exports/cashflow.json` in step with the library (see `CashflowExport`). Several rebuilds in
    /// a row write once, off the main thread.
    private func writeCashflow() {
        guard ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] == nil else { return }
        let list = transactions
        let accounts = library.accounts.map { (id: $0.id, name: $0.name) }
        var ends: [UUID: String] = [:]
        for s in library.sources ?? [] {
            guard let id = s.accountID, let end = s.periodEnd, !end.isEmpty else { continue }
            if end > ends[id, default: ""] { ends[id] = end }
        }
        let url = CashflowExport.url(in: paths)
        cashflowWrite?.cancel()
        cashflowWrite = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            try? CashflowExport.write(CashflowExport.build(list, accounts: accounts, periodEnds: ends), to: url)
        }
    }

    // MARK: - Toasts

    func showToast(_ message: String, symbol: String, offersUndo: Bool = false, undo: (() -> Void)? = nil) {
        toastTask?.cancel()
        toastUndo = undo
        let canUndo = offersUndo || undo != nil
        withAnimation(.spring(duration: 0.35)) { toast = Toast(message: message, symbol: symbol, offersUndo: canUndo) }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(canUndo ? 8 : 4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { toast = nil; toastUndo = nil }
        }
    }

    func performToastUndo() {
        if let action = toastUndo {
            toastUndo = nil
            toastTask?.cancel()
            withAnimation(.easeOut(duration: 0.25)) { toast = nil }
            action()
        } else {
            undoLastImport()
        }
    }

    // MARK: - Analytics

    func spending(in month: Month) -> [Transaction] { spendingByMonth[month] ?? [] }

    func totalSpent(in month: Month) -> Double {
        cached("spent|\(month.key)") { spending(in: month).reduce(0) { $0 + $1.amount } }
    }

    /// What came back in a month from places money is spent: refunds and credits, newest first. They
    /// are already taken off `totalSpent`; this is so a page can say that they were, and show them.
    func refunds(in month: Month) -> [Transaction] {
        spending(in: month).filter { $0.amount < 0 }.sorted { $0.date > $1.date }
    }

    func categoryTotals(in month: Month) -> [(category: Category, total: Double)] {
        cached("cat-totals|\(month.key)") {
            Dictionary(grouping: spending(in: month), by: \.category)
                .map { ($0.key, $0.value.reduce(0) { $0 + $1.amount }) }
                .filter { $0.1 > 0.005 }
                .sorted { $0.1 > $1.1 }
        }
    }

    func topMerchants(in month: Month, limit: Int = 5) -> [(key: String, name: String, category: Category, total: Double, count: Int)] {
        typealias Row = (key: String, name: String, category: Category, total: Double, count: Int)
        var rows: [Row] = []
        for (key, txns) in Dictionary(grouping: spending(in: month), by: \.merchantKey) {
            let total = txns.reduce(0.0) { $0 + $1.amount }
            if total > 0 { rows.append((key, txns[0].merchant, txns[0].category, total, txns.count)) }
        }
        rows.sort { $0.total > $1.total }
        return Array(rows.prefix(limit))
    }

}
