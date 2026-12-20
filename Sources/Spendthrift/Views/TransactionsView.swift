import SwiftUI
import Charts

struct TransactionsView: View {
    @Environment(BudgetStore.self) private var store
    @State private var selection = Set<Transaction.ID>()
    @State private var sortOrder = [KeyPathComparator(\Transaction.date, order: .reverse)]
    @State private var showInspector = true

    private var rows: [Transaction] {
        store.sortedTransactions(store.transactionFilter, search: store.transactionSearch, by: sortOrder)
    }

    private var selected: Transaction? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return store.transactions(withIDs: [id]).first
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            FilterBar(rows: rows)
            Divider()
            if rows.isEmpty {
                EmptyState(title: "Nothing matches", message: "Try a different search, or clear the filters above.", art: "nothing") {
                    Button("Show Everything") { store.transactionFilter = TransactionFilter(); store.transactionSearch = "" }
                }
                .frame(maxHeight: .infinity)
            } else {
                table(rows)
            }
        }
        // Clicking a charge means "show me this one": its receipt takes the right-hand pane, and the
        // question pane steps aside (the Ask button brings it back).
        .onChange(of: selection) {
            if !selection.isEmpty, store.showsAsk { withAnimation(.snappy(duration: 0.25)) { store.showsAsk = false } }
            if !selection.isEmpty { showInspector = true }
        }
        .searchable(text: Bindable(store).transactionSearch, prompt: "Search payees or categories")
        .navigationTitle("Transactions")
        .navigationSubtitle(rows.count == 1 ? "1 charge" : "\(rows.count) charges")
        // One pane on the right at a time: while the question pane is open, the details pane stays
        // closed (double-click a charge for its place instead).
        .inspector(isPresented: Binding(get: { showInspector && !store.showsAsk }, set: { showInspector = $0 })) {
            Group {
                if let selected {
                    TransactionInspector(transaction: selected)
                } else {
                    ContentUnavailableView(selection.isEmpty ? "No Charge Chosen" : "\(selection.count) Selected",
                                           systemImage: "receipt",
                                           description: Text(selection.isEmpty ? "Click a charge to see its receipt, change its category or find it in the statement."
                                                                               : "Right-click to change the category for all of them."))
                }
            }
            .inspectorColumnWidth(min: 260, ideal: 300, max: 360)
        }
        .toolbar {
            ToolbarItem {
                Button {
                    if showInspector && !store.showsAsk {
                        showInspector = false
                    } else {
                        if store.showsAsk { withAnimation(.snappy(duration: 0.25)) { store.showsAsk = false } }
                        showInspector = true
                    }
                } label: { Label("Details", systemImage: "sidebar.trailing") }
                    .help("Show or hide details")
            }
        }
    }

    private func table(_ rows: [Transaction]) -> some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Date", value: \.date) { t in
                Text(t.date, format: .dateTime.month(.abbreviated).day().year())
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 105, max: 125)

            TableColumn("Payee", value: \.merchant) { t in
                HStack(spacing: 10) {
                    MerchantIcon(name: t.merchant, category: t.category, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.merchant).font(.body.weight(.medium)).lineLimit(1)
                        Text(t.description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(.vertical, 3)
            }
            .width(min: 180, ideal: 280)

            TableColumn("Category", value: \.categorySortKey) { t in
                CategoryPill(category: t.isUnknown ? nil : t.category, sparkle: t.needsCheck && !t.isUnknown) { c in
                    store.setCategory(c, for: [t.id], wholePlace: true)
                }
                .help(t.needsCheck ? "The AI's best guess. Click to change." : "Click to change the category for \(t.merchant)")
            }
            .width(min: 150, ideal: 190)

            TableColumn("Account", value: \.account) { t in
                Text(t.account).foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 80, ideal: 130)

            TableColumn("Amount", value: \.amount) { t in
                AmountText(transaction: t)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 80, ideal: 100)
        }
        .contextMenu(forSelectionType: Transaction.ID.self) { ids in
            let chosen = store.transactions(withIDs: ids)
            if let first = chosen.first {
                let places = Set(chosen.map(\.merchantKey))
                Menu(places.count == 1 ? "Change Category for \(first.merchant)" : "Change Category for \(places.count) Payees") {
                    CategoryChoices { store.setCategory($0, for: ids, wholePlace: true) }
                }
                Menu(chosen.count == 1 ? "Change Only This Charge" : "Change Only These \(chosen.count) Charges") {
                    CategoryChoices { store.setCategory($0, for: ids, wholePlace: false) }
                }
                if !store.stories.isEmpty {
                    Divider()
                    Menu("Trip or Event") { StoryChoices(ids: ids) }
                }
                if places.count == 1 {
                    Divider()
                    Button("Open \(first.merchant)") { store.showPlace(first.merchant) }
                }
                if chosen.count == 1 {
                    Button("Show in Statement", systemImage: "doc.text.magnifyingglass") { store.showOriginal(of: first.id) }
                }
            }
        } primaryAction: { ids in
            // Double-click a charge: everything ever spent at that place.
            if let t = store.transactions(withIDs: ids).first { store.showPlace(t.merchant) }
        }
        // Space bar, as in Finder: a quick look at the charge in its original statement.
        .onKeyPress(.space) {
            guard selection.count == 1, let id = selection.first else { return .ignored }
            store.showOriginal(of: id)
            return .handled
        }
    }
}

struct AmountText: View {
    let transaction: Transaction

    var body: some View {
        let moneyIn = transaction.amount < 0
        Text(moneyIn ? "+" + Money.format(-transaction.amount) : Money.format(transaction.amount))
            .monospacedDigit()
            .foregroundStyle(moneyIn ? Theme.good : (transaction.countsAsSpending ? Color.primary : Color.secondary))
    }
}

// MARK: - Filters

private struct FilterBar: View {
    @Environment(BudgetStore.self) private var store
    let rows: [Transaction]

    var body: some View {
        @Bindable var store = store
        let spent = store.filteredSpent(store.transactionFilter, search: store.transactionSearch)
        HStack(spacing: 10) {
            Picker("Month", selection: $store.transactionFilter.month) {
                Text("All Months").tag(Month?.none)
                Divider()
                ForEach(store.months.reversed()) { Text($0.title).tag(Optional($0)) }
            }
            Picker("Category", selection: $store.transactionFilter.category) {
                Text("All Categories").tag(Category?.none)
                Divider()
                ForEach(Category.allCases) { c in Label(c.displayName, systemImage: c.symbol).tag(Optional(c)) }
            }
            if store.accounts.count > 1 {
                Picker("Account", selection: $store.transactionFilter.accountID) {
                    Text("All Accounts").tag(UUID?.none)
                    Divider()
                    ForEach(store.accounts) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            if !store.accountOwners.isEmpty {
                Picker("Owner", selection: $store.transactionFilter.owner) {
                    Text("Everyone").tag(String?.none)
                    Divider()
                    ForEach(store.accountOwners, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
            if let key = store.transactionFilter.merchantKey {
                chip(store.place(key)?.name ?? "One payee", symbol: "mappin.circle.fill") { store.transactionFilter.merchantKey = nil }
            }
            if let name = store.transactionFilter.merchant {
                chip(name, symbol: "mappin.circle.fill") { store.transactionFilter.merchant = nil }
            }
            if store.transactionFilter.needsCheck {
                chip("Best guesses", symbol: "sparkles") { store.transactionFilter.needsCheck = false }
            }
            if let id = store.transactionFilter.storyID {
                chip(store.stories.first { $0.id == id }?.name ?? "One trip", symbol: "airplane") { store.transactionFilter.storyID = nil }
            }
            if store.transactionFilter.ids != nil {
                chip(store.transactionFilter.title ?? "Selected charges", symbol: "line.3.horizontal.decrease.circle.fill") {
                    store.transactionFilter.ids = nil
                    store.transactionFilter.title = nil
                }
            }
            if store.transactionFilter != TransactionFilter() {
                Button("Clear") { store.transactionFilter = TransactionFilter() }
                    .buttonStyle(.borderless)
            }
            Spacer()
            Text("\(Money.format(spent)) spent")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .contentTransition(.numericText(value: spent))
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func chip(_ title: String, symbol: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(title).lineLimit(1)
            Button(action: remove) { Image(systemName: "xmark.circle.fill") }
                .help("Remove this filter").accessibilityLabel("Remove filter \(title)")
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Theme.accent.opacity(0.14)))
    }
}

// MARK: - Inspector

struct TransactionInspector: View {
    @Environment(BudgetStore.self) private var store
    let transaction: Transaction
    /// False when rendered for a test snapshot.
    var scrolls = true
    @State private var name = ""
    @State private var note = ""
    @State private var loadedID: UUID?
    @State private var mailProvider = MailSearch.provider
    @State private var separating = false

    private var sameplace: [Transaction] { store.charges(withKey: transaction.merchantKey) }

    private var reason: (text: String, symbol: String) {
        if transaction.isOverride { return ("You chose this for just this charge.", "hand.point.up.left.fill") }
        switch transaction.source {
        case .user: return ("You chose this.", "person.fill.checkmark")
        case .known: return ("A well-known business.", "building.2.fill")
        case .bank: return ("Your bank's own category.", "building.columns.fill")
        case .generic: return ("Guessed from the name.", "text.magnifyingglass")
        case .ai: return (transaction.isUnknown ? "Not sorted yet." : "Sorted by AI.", transaction.isUnknown ? "questionmark.circle" : "sparkles")
        case .cloud: return ("Sorted by AI.", "sparkles")
        case .cloudGuess: return ("The AI's best guess. Change it if it's wrong.", "sparkles")
        }
    }

    var body: some View {
        let t = transaction
        let place = sameplace
        MaybeScroll(scrolls: scrolls) {
            VStack(alignment: .leading, spacing: 18) {
                // The charge, printed as the receipt it once was.
                ReceiptPaper(padding: 16) {
                    VStack(spacing: 10) {
                        MerchantIcon(name: t.merchant, category: t.category, size: 44)
                        EditableName(text: $name, font: .system(size: 19, weight: .bold, design: .serif), centered: true,
                                     help: "Rename this payee",
                                     commit: { store.renamePlace(t.merchantKey, to: name) }, cancel: { name = t.merchant })
                        LinkText(text: t.date.formatted(date: .complete, time: .omitted), font: Theme.mono(11),
                                 help: "Open every charge in \(t.month.title)") {
                            store.showCharges(TransactionFilter(month: t.month))
                        }
                        ReceiptRule()
                        Text(t.description)
                            .font(Theme.mono(11))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity)
                            .help("The line exactly as your statement prints it")
                        VStack(spacing: 6) {
                            let acctName = store.accountLabel(t.accountID)
                            let acctDisplay = store.owner(of: t.accountID).map { "\(acctName) · \($0)" } ?? acctName
                            ReceiptLine(value: acctDisplay, truncation: .middle, help: "Open \(acctName)",
                                        action: { store.showAccount(t.accountID) }) { Text("Paid with").font(.callout) }
                            ReceiptLine(value: t.isUnknown ? "Not sorted" : t.category.displayName,
                                        help: "Open every charge filed under \(t.isUnknown ? "Not sorted" : t.category.displayName)",
                                        action: { store.showCharges(TransactionFilter(category: t.category)) }) { Text("Filed under").font(.callout) }
                        }
                        // What was in the box, when an order history says.
                        if let detail = store.orderDetail(for: t.id) {
                            ReceiptRule()
                            OrderItemsList(items: detail.items, kind: detail.kind, charged: t.amount)
                            Button { store.showOrder(of: t.id) } label: {
                                Label("See This Order in Amazon", systemImage: "shippingbox").frame(maxWidth: .infinity)
                            }
                            .help("Open the Amazon page at this order: every item, who ordered it, and a link to it at the shop")
                        }
                        ReceiptRule()
                        HStack(alignment: .firstTextBaseline) {
                            Text(t.amount < 0 ? "RECEIVED" : "TOTAL").font(Theme.mono(13, .bold))
                            Spacer()
                            Text(Money.format(abs(t.amount)))
                                .font(Theme.mono(24, .bold))
                                .foregroundStyle(t.amount < 0 ? Theme.good : .primary)
                        }
                        Button { store.showOriginal(of: t.id) } label: {
                            Label("Show in Statement", systemImage: "doc.text.magnifyingglass").frame(maxWidth: .infinity)
                        }
                        .controlSize(.large)
                        .help("Open the original statement at this line (or press Space)")
                    }
                }

                // The way on from one charge to everything about who was paid.
                Button { store.showPlace(t.merchant) } label: {
                    HStack(spacing: 10) {
                        MerchantIcon(name: t.merchant, category: t.category, size: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.merchant).font(.body.weight(.semibold)).lineLimit(1)
                            Text(place.count == 1 ? "The only charge here. See the payee" : "All \(place.count) charges, \(Money.format(place.reduce(0) { $0 + $1.amount }, cents: false)) in all")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.callout.weight(.semibold)).foregroundStyle(.tint)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(Theme.accent.opacity(0.08), in: .rect(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(t.merchant): every charge, by year, with notes and links (or double-click the row)")

                if let gap = store.orderGap(for: t) {
                    Label(gap, systemImage: "shippingbox")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                let txClues = store.clues(for: t)
                let txToken = t.id.uuidString
                let txFinding = store.investigations[txToken]
                let txResearching = store.investigating.contains(txToken)
                if !txClues.isEmpty || txFinding != nil || CloudAI.isEnabled {
                    group("Detective") {
                        if !txClues.isEmpty {
                            ChargeCluesStrip(clues: txClues, sourceCharges: [t], placeKey: place.count <= 1 ? t.merchantKey : nil)
                        }
                        if let txFinding {
                            InvestigationCard(finding: txFinding, currentName: t.merchant) {
                                store.applyInvestigation(txFinding, toCharge: t)
                            } onDismiss: {
                                store.investigations[txToken] = nil
                            }
                        }
                        if CloudAI.isEnabled {
                            Button {
                                Task { await store.investigate(charge: t) }
                            } label: {
                                if txResearching {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.mini)
                                        Text("Researching web & statements…")
                                    }
                                } else {
                                    Label(txFinding == nil ? "Research This Charge with AI" : "Research Again", systemImage: "sparkles")
                                }
                            }
                            .buttonStyle(.borderless)
                            .font(.callout)
                            .disabled(txResearching)
                            .help("Uses web search and redacted clues from your statements to figure out what this charge was")
                        }
                    }
                }

                group("Category") {
                    HStack {
                        CategoryPill(category: t.isUnknown ? nil : t.category) { store.setCategory($0, forPlace: t.merchantKey) }
                        Spacer()
                    }
                    Label(reason.text, systemImage: reason.symbol)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    // The distinction the whole app turns on: was this money consumed, or put away?
                    if t.amount > 0, t.lane == .everyday {
                        Button("This Was Saving or Investing, Not Spending", systemImage: "arrow.up.forward.circle") {
                            store.setCategory(.investing, forPlace: t.merchantKey)
                        }
                        .buttonStyle(.borderless)
                        .font(.callout)
                        .help("Money moved to a brokerage, a retirement account or another investment. It stops counting as spending.")
                        if t.countsAsSpending {
                            Toggle(isOn: Binding(get: { t.isOneOff }, set: { store.setOneOff(t.id, to: $0) })) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("One-off expense").font(.callout)
                                    Text("Excludes this from Steady Burn on Means (still counted in total spending).")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(.checkbox)
                            .padding(.top, 2)
                        }
                    } else if t.amount > 0, t.lane == .investments {
                        Label("Counted as investing, not spending", systemImage: "arrow.up.forward.circle.fill")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Theme.goldDeep)
                    }
                    Menu("Change only this charge") {
                        CategoryChoices { store.setCategory($0, for: [t.id], wholePlace: false) }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .font(.callout)
                    if place.count > 1 {
                        Button("This One Is a Different Payee…", systemImage: "pencil.line") { separating = true }
                            .buttonStyle(.borderless)
                            .font(.callout)
                            .help("Name just this charge, leaving the others at \(t.merchant) alone")
                            .popover(isPresented: $separating, arrowEdge: .leading) {
                                PayeeEditor(charges: [t]) { separating = false }
                            }
                    }
                }

                if !store.stories.isEmpty {
                    let trip = store.story(containing: t.id)
                    group("Trip or event") {
                        HStack(spacing: 12) {
                            Menu {
                                StoryChoices(ids: [t.id])
                            } label: {
                                Label(trip?.name ?? "Not part of one",
                                      systemImage: trip == nil ? "minus.circle" : "airplane.departure")
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            if let trip {
                                Spacer(minLength: 0)
                                Button("Open Trip", systemImage: "arrow.up.forward.circle") {
                                    store.showCharges(TransactionFilter(storyID: trip.id))
                                }
                                .buttonStyle(.borderless)
                                .font(.callout)
                                .help("Open \(trip.name): everything spent on it")
                            }
                        }
                        if trip == nil {
                            Text("If this belongs to a trip, choose it here and it will count toward that trip.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                group("Your note") {
                    TextField("What was this? (optional)", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { store.setNote(note, for: t.id) }
                    // The receipt is usually in the mail: one click runs the search for this amount around this day.
                    HStack(spacing: 6) {
                        Button { MailSearch.open(amount: t.amount, date: t.date) } label: {
                            Label("Find This in My Mail", systemImage: "envelope.badge")
                        }
                        .buttonStyle(.borderless).font(.callout)
                        .help(MailSearch.explanation(amount: t.amount, date: t.date, provider: mailProvider))
                        Spacer()
                        Menu {
                            ForEach(MailSearch.Provider.allCases) { p in
                                Button(p.rawValue) { MailSearch.provider = p; mailProvider = p; MailSearch.open(amount: t.amount, date: t.date) }
                            }
                        } label: { Image(systemName: "chevron.down").font(.caption) }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help("Choose where your mail is")
                        .accessibilityLabel("Choose where your mail is")
                    }
                    Text("Anything you remember helps: who it was for, what trip, why. I use it when sorting, finding trips and answering questions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if place.count > 1 {
                    group("All visits to \(t.merchant)") {
                        PlaceHistory(transactions: place)
                    }
                }
            }
            .padding(18)
        }
        .onAppear { loadedID = transaction.id; name = transaction.merchant; note = transaction.note ?? "" }
        // Leaving a charge saves what was typed about it, whether or not Return was pressed.
        // Track `loadedID` so an outer `.onChange(of: transaction.note)` never clobbers `note` before saving `old`.
        .onChange(of: transaction.id) { old, new in
            if loadedID == old { store.setNote(note, for: old) }
            loadedID = new
            separating = false
            name = transaction.merchant; note = transaction.note ?? ""
        }
        .onDisappear { if loadedID == transaction.id { store.setNote(note, for: transaction.id) } }
        .onChange(of: transaction.merchant) { if loadedID == transaction.id { name = transaction.merchant } }
        .onChange(of: transaction.note) { if loadedID == transaction.id { note = transaction.note ?? "" } }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PlaceHistory: View {
    @Environment(BudgetStore.self) private var store
    let transactions: [Transaction]

    var body: some View {
        let total = transactions.reduce(0) { $0 + $1.amount }
        let bars = Dictionary(grouping: transactions, by: \.month)
            .map { month, charges in
                let net = charges.reduce(0) { $0 + $1.amount }, spent = charges.filter { $0.amount > 0 }.reduce(0) { $0 + $1.amount }
                return total < 0 ? MonthBars.Bar(month: month, total: abs(net)) : MonthBars.Bar(month: month, total: spent, back: spent - net)
            }
            .sorted { $0.month < $1.month }
        let name = transactions.first?.merchant ?? ""
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                stat(total < 0 ? "Received" : "Total", Money.format(abs(total), cents: false))
                Spacer()
                stat("Visits", "\(transactions.count)")
                Spacer()
                stat("Usually", Money.format(abs(total) / Double(max(transactions.count, 1))))
            }
            if bars.count > 1 {
                MonthBars(bars: bars, height: 70, compact: true, help: "Click a month to see its charges at \(name)") { month in
                    store.showCharges(TransactionFilter(month: month, merchant: name))
                }
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.headline).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Every trip and event, for a menu that moves charges into one (or out of all of them).
struct StoryChoices: View {
    private var store: BudgetStore { .shared }
    let ids: Set<Transaction.ID>

    var body: some View {
        let current = ids.count == 1 ? ids.first.flatMap { store.story(containing: $0) } : nil
        ForEach(store.stories) { story in
            Button {
                store.move(ids, to: story)
            } label: {
                if current?.id == story.id { Label(story.name, systemImage: "checkmark") } else { Text(story.name) }
            }
        }
        Divider()
        Button("Not Part of a Trip or Event") { store.move(ids, to: nil) }
    }
}
