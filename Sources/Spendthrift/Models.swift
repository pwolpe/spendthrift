import SwiftUI

// MARK: - Categories

/// A spending category: one of the built-in ones, or one the person made themselves.
/// `rawValue` is the name, and it's what gets saved.
struct Category: Hashable, Identifiable, Codable {
    let rawValue: String
    init(_ name: String) { rawValue = name }

    init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    static let groceries = Category("Groceries")
    static let dining = Category("Dining")
    /// Bottles bought to keep or take home: wine shops, liquor stores, wineries, distilleries, wine clubs.
    /// (A drink at a bar is Dining.) Apart from Groceries because for some people it is a real line of its own.
    static let wine = Category("Wine & Spirits")
    static let shopping = Category("Shopping")
    static let transportation = Category("Car & Transportation")
    static let bills = Category("Bills & Utilities")
    static let subscriptions = Category("Subscriptions")
    static let health = Category("Health & Fitness")
    static let home = Category("Home")
    static let travel = Category("Travel")
    static let entertainment = Category("Entertainment")
    static let personal = Category("Personal Care")
    static let gifts = Category("Gifts & Giving")
    static let fees = Category("Fees & Interest")
    static let other = Category("Other")
    static let transfer = Category("Payments & Transfers")
    static let income = Category("Income")
    static let unsorted = Category("Unknown")
    // Kept apart from everyday life:
    static let investmentIncome = Category("Investment Income")
    static let investing = Category("Investing & Capital Calls")
    static let investmentLoan = Category("Investment Loan")
    static let taxes = Category("Income Taxes")
    /// A payment to a credit card whose statements haven't been added: the only record of that spending.
    static let uncoveredCards = Category("Cards Not Added Yet")

    /// Colors from traditional Japanese dyes: distinct enough to tell apart in a chart, quiet enough
    /// to sit together. (The names are the dyes': wakatake is young bamboo, ai is indigo, and so on.)
    private static func dye(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
    private static let builtInLook: [(Category, symbol: String, color: Color)] = [
        (.groceries, "cart.fill", dye(0.41, 0.66, 0.50)),            // wakatake
        (.dining, "fork.knife", dye(0.86, 0.51, 0.29)),              // kaki
        (.wine, "wineglass.fill", dye(0.52, 0.23, 0.40)),            // ebi-zome, the dye named for wild grapes
        (.shopping, "bag.fill", dye(0.84, 0.50, 0.57)),              // kobai
        (.transportation, "car.fill", dye(0.24, 0.43, 0.63)),        // ai
        (.bills, "bolt.fill", dye(0.88, 0.70, 0.27)),                // yamabuki
        (.subscriptions, "play.rectangle.fill", dye(0.59, 0.51, 0.74)), // fuji
        (.health, "heart.fill", dye(0.75, 0.29, 0.31)),              // akane
        (.home, "house.fill", dye(0.56, 0.42, 0.31)),                // kuri
        (.travel, "airplane", dye(0.27, 0.62, 0.70)),                // asagi
        (.entertainment, "ticket.fill", dye(0.41, 0.41, 0.69)),      // kikyo
        (.personal, "scissors", dye(0.50, 0.70, 0.64)),              // seiji
        (.gifts, "gift.fill", dye(0.88, 0.52, 0.47)),                // sango
        (.fees, "building.columns.fill", dye(0.50, 0.54, 0.60)),     // nezumi
        (.other, "square.grid.2x2.fill", dye(0.55, 0.61, 0.56)),     // rikyu-nezumi
        (.transfer, "arrow.left.arrow.right", dye(0.62, 0.62, 0.60)),
        (.income, "dollarsign", dye(0.23, 0.53, 0.39)),              // tokiwa
        (.unsorted, "questionmark", Color(nsColor: .tertiaryLabelColor)),
        (.investmentIncome, "chart.line.uptrend.xyaxis", dye(0.20, 0.47, 0.42)), // chitose-midori
        (.investing, "building.columns.circle.fill", dye(0.22, 0.32, 0.52)),     // kon
        (.investmentLoan, "percent", dye(0.46, 0.37, 0.59)),                     // edo-murasaki
        (.taxes, "doc.text.fill", dye(0.57, 0.46, 0.33)),                        // kuchiba
        (.uncoveredCards, "creditcard.trianglebadge.exclamationmark", dye(0.84, 0.45, 0.20)),
    ]
    private static let look: [Category: (symbol: String, color: Color)] =
        Dictionary(uniqueKeysWithValues: builtInLook.map { ($0.0, ($0.symbol, $0.color)) })

    static let investmentCases: [Category] = [.investmentIncome, .investing, .investmentLoan]
    static let builtInSpending: [Category] = builtInLook.map(\.0).filter {
        $0.lane == .everyday && $0 != .income && $0 != .unsorted && $0 != .uncoveredCards
    }

    /// Which part of the person's money a category belongs to. Only `everyday` shows up in spending totals.
    enum Lane: String { case everyday, investments, taxes, transfers }
    var lane: Lane {
        if self == .transfer { return .transfers }
        if self == .taxes { return .taxes }
        if Self.investmentCases.contains(self) { return .investments }
        return .everyday
    }

    var id: String { rawValue }
    var displayName: String { self == .unsorted ? "Not Sorted Yet" : rawValue }
    var isBuiltIn: Bool { Self.look[self] != nil }
    var isSpending: Bool { lane == .everyday && self != .income }

    /// Their own categories sit right after the built-in spending ones.
    static var custom: [Category] { CustomCategories.all.map { Category($0.name) } }
    static var spendingCases: [Category] { builtInSpending + custom }
    /// Categories offered in pickers (everything except "Unknown").
    static var pickable: [Category] { spendingCases + [.transfer, .income] + investmentCases + [.taxes] }
    static var allCases: [Category] { pickable + [.uncoveredCards, .unsorted] }

    var symbol: String { Self.look[self]?.symbol ?? CustomCategories.find(rawValue)?.symbol ?? "tag.fill" }
    var color: Color { Self.look[self]?.color ?? CustomCategories.find(rawValue)?.swiftUIColor ?? .gray }
}

/// A category the person created: a name, an icon and a color.
struct CustomCategory: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var symbol: String
    var color: String

    static let palette: [(name: String, color: Color)] = [
        ("red", .red), ("orange", .orange), ("yellow", .yellow), ("green", .green), ("mint", .mint), ("teal", .teal),
        ("cyan", .cyan), ("blue", .blue), ("indigo", .indigo), ("purple", .purple), ("pink", .pink), ("brown", .brown),
    ]
    static let symbols = [
        "tag.fill", "star.fill", "pawprint.fill", "figure.and.child.holdinghands", "graduationcap.fill", "book.fill",
        "briefcase.fill", "hammer.fill", "leaf.fill", "sailboat.fill", "figure.golf", "figure.skiing.downhill",
        "tennis.racket", "dumbbell.fill", "bicycle", "tram.fill", "fuelpump.fill", "wineglass.fill", "cup.and.saucer.fill",
        "birthday.cake.fill", "music.note", "gamecontroller.fill", "camera.fill", "paintbrush.fill", "tshirt.fill",
        "stethoscope", "pills.fill", "cross.case.fill", "banknote.fill", "chart.line.uptrend.xyaxis", "building.2.fill",
        "key.fill", "wrench.and.screwdriver.fill", "phone.fill", "wifi", "desktopcomputer", "shippingbox.fill",
        "beach.umbrella.fill", "tent.fill", "heart.circle.fill", "person.2.fill", "theatermasks.fill",
    ]
    var swiftUIColor: Color { Self.palette.first { $0.name == color }?.color ?? .gray }

    init(id: UUID = UUID(), name: String, symbol: String, color: String) {
        self.id = id; self.name = name; self.symbol = symbol; self.color = color
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        symbol = (try? c.decodeIfPresent(String.self, forKey: .symbol)) ?? "tag.fill"
        color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? "blue"
    }
}

/// The current list of custom categories, readable from anywhere (colors and icons are looked up
/// while drawing, off the main actor too). `BudgetStore` keeps it in step with the saved library.
enum CustomCategories {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var list: [CustomCategory] = []

    static var all: [CustomCategory] {
        lock.lock(); defer { lock.unlock() }
        return list
    }
    static func set(_ new: [CustomCategory]) {
        lock.lock(); defer { lock.unlock() }
        list = new
    }
    static func find(_ name: String) -> CustomCategory? { all.first { $0.name == name } }
}

// MARK: - What's saved on disk

/// One line from a statement, exactly as the bank wrote it.
struct LedgerEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var accountID: UUID
    var date: String            // yyyy-MM-dd
    var description: String
    /// Positive = money spent, negative = credit/refund/payment.
    var amount: Double
    /// The bank's own category for this line, when the export has one.
    var bankCategory: String?
    /// Which place this is (see `MerchantResolver`); all lines from one place share a key.
    var merchantKey: String
    /// Set when this one line was given a category different from its place.
    var override: Category?
    /// Anything the person remembers about this charge ("deposit for the Mongolia trip"). Optional; the AI reads it.
    var note: String?
    /// The statement file this line was read from (a `SourceFile` id), when the original was kept.
    var sourceID: String?
    /// True when the person marked this charge as a one-off expense (excluded from Steady Burn on Means, still counted in total spending).
    var oneOff: Bool?

    init(id: UUID = UUID(), accountID: UUID, date: String, description: String, amount: Double,
         bankCategory: String? = nil, merchantKey: String, override: Category? = nil) {
        self.id = id; self.accountID = accountID; self.date = date; self.description = description
        self.amount = amount; self.bankCategory = bankCategory; self.merchantKey = merchantKey; self.override = override
    }

    /// Forgiving: only the essentials are required, so files from other versions of the app still open.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        accountID = try c.decode(UUID.self, forKey: .accountID)
        date = try c.decode(String.self, forKey: .date)
        description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? "(no description)"
        amount = try c.decode(Double.self, forKey: .amount)
        bankCategory = try? c.decodeIfPresent(String.self, forKey: .bankCategory)
        merchantKey = (try? c.decodeIfPresent(String.self, forKey: .merchantKey))
            ?? MerchantResolver.key(for: description, amount: amount, existingKeys: [String]())
        override = try? c.decodeIfPresent(Category.self, forKey: .override)
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        sourceID = try? c.decodeIfPresent(String.self, forKey: .sourceID)
        oneOff = try? c.decodeIfPresent(Bool.self, forKey: .oneOff)
    }
}

/// A statement file exactly as it was dropped in, kept so any charge can be traced back to it.
struct SourceFile: Codable, Identifiable, Hashable {
    /// The file's fingerprint; the kept copy is named after it.
    var id: String
    /// The name the file had when it was added.
    var name: String
    var ext: String
    var accountID: UUID?
    var added: Date
    /// How many lines were read from it, and the days they span (yyyy-MM-dd).
    var rows: Int
    var firstDate: String?
    var lastDate: String?
    /// "verified" when its lines add up to the totals it prints, "mismatch", "scanned", or nil.
    var check: String?
    /// The billing period the statement itself prints (yyyy-MM-dd), when it prints one. "" = looked, none.
    var periodStart: String?
    var periodEnd: String?
    /// Why it's marked "mismatch", in a sentence: which totals didn't tie, or which lines two readings disagreed on.
    var checkNote: String?
    /// True once the pictures of paid checks in this statement have been read (or it has none).
    var checksRead: Bool?

    var isPDF: Bool { ext == "pdf" }
    var isPicture: Bool { Scans.imageExtensions.contains(ext) }
    /// "Oct 4 – Nov 3, 2026", from the first and last charge in the file.
    var period: String {
        guard let a = firstDate.flatMap({ DateParsing.parse($0, format: "yyyy-MM-dd") }),
              let b = lastDate.flatMap({ DateParsing.parse($0, format: "yyyy-MM-dd") }) else { return name }
        return Self.span(a, b)
    }
    static func span(_ a: Date, _ b: Date) -> String {
        let sameYear = Calendar.current.component(.year, from: a) == Calendar.current.component(.year, from: b)
        let start = a.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
        return "\(start) – \(b.formatted(.dateTime.month(.abbreviated).day().year()))"
    }
    var kind: String {
        switch ext {
        case "pdf": "PDF"
        case "csv", "tsv", "txt": "CSV"
        case "xlsx": "Excel"
        case "ofx", "qfx", "qbo": "Quicken"
        default: isPicture ? "Picture" : ext.uppercased()
        }
    }
}

/// What the app knows about a place: its tidy name and its category, and who decided.
struct MerchantInfo: Codable, Hashable {
    /// `cloud` = the powerful model was sure; `cloudGuess` = it said it was guessing.
    enum Source: String, Codable { case user, known, bank, generic, ai, cloud, cloudGuess }
    /// Guesses nobody has confirmed: these are what Double-Check lists.
    var isUnconfirmedGuess: Bool { !confirmed && (source == .ai || source == .cloudGuess || category == nil) }
    var name: String
    var category: Category?
    var source: Source
    /// True once the person has confirmed or changed it. AI guesses start unconfirmed.
    var confirmed = false
    /// An original bank description, shown so the person can recognize the place.
    var sample: String
    /// The business's website ("starbucks.com"), used to show its logo. Empty = looked for, none known.
    var domain: String?
    /// What the person wants remembered about this place ("only when the in-laws visit"). Optional; the AI reads it.
    var note: String?
    /// True once this place has been looked up on the web, found or not: it is only ever paid for once.
    var lookedUp: Bool?
    /// The model's best guess at what this was, in a few plain words ("rent, paid to a landlord by Zelle").
    /// Offered on Double-Check; "" means it was asked and had no idea.
    var hunch: String?
    /// Set once the category shown on Double-Check has been chosen to match that guess.
    var hunchSorted: Bool?
    /// How likely it is that money spent here was a choice rather than a necessity (0 to 1), as a
    /// decision model judged it. Nil until asked; the category's usual answer stands in meanwhile.
    var optional: Double?

    init(name: String, category: Category?, source: Source, confirmed: Bool = false, sample: String) {
        self.name = name; self.category = category; self.source = source; self.confirmed = confirmed; self.sample = sample
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Unnamed"
        category = try? c.decodeIfPresent(Category.self, forKey: .category)
        // A source this version doesn't know about is treated as a guess.
        source = (try? c.decodeIfPresent(String.self, forKey: .source)).flatMap(Source.init(rawValue:)) ?? .ai
        confirmed = (try? c.decodeIfPresent(Bool.self, forKey: .confirmed)) ?? false
        sample = (try? c.decodeIfPresent(String.self, forKey: .sample)) ?? name
        domain = try? c.decodeIfPresent(String.self, forKey: .domain)
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        lookedUp = try? c.decodeIfPresent(Bool.self, forKey: .lookedUp)
        hunch = try? c.decodeIfPresent(String.self, forKey: .hunch)
        hunchSorted = try? c.decodeIfPresent(Bool.self, forKey: .hunchSorted)
        optional = try? c.decodeIfPresent(Double.self, forKey: .optional)
    }
}

struct Account: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Identifies this account's file "shape" so future statements go to the right place.
    var signature: String
    var lastImport: Date?
    /// Set by "Amounts Look Backwards": this bank's files have purchases and payments swapped.
    var invertAmounts: Bool?
    /// Months some statement of this account says it covers, whether or not anything was bought then.
    var statementMonths: Set<String>?
    /// Earlier card numbers of this same account (a card that was reissued), so their statements still land here.
    var formerSignatures: [String]?
    /// Set when this account is someone else's money looked after here (a parent's account, a
    /// trust): what to call it ("Mom"). Its statements are kept and it can be followed on its own
    /// page, but nothing in it counts toward the person's own spending, income or investing.
    var apart: String?
    /// For a credit card: which card it is ("Chase Sapphire Reserve"), worked out from its statements
    /// or chosen by the person. "" = looked, could not tell.
    var product: String?
    /// True when the person chose it: never changed by the app again.
    var productByHand: Bool?
    /// How many statements this account had when the app last looked, so it looks again only when more arrive.
    var productLooked: Int?
    /// The bank's page where this account's statements are downloaded, as the person gave it.
    var statementsLink: String?
    /// Whose account this is inside the household (e.g. "Joint", "Paul", "Jessica"). Nil = unassigned.
    var owner: String?
    /// A locally inferred owner from the account's PDF statement headers, awaiting one-click confirmation. "" = dismissed or looked, none found.
    var suggestedOwner: String?

    init(name: String, signature: String) { self.name = name; self.signature = signature }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Account"
        signature = (try? c.decodeIfPresent(String.self, forKey: .signature)) ?? ""
        lastImport = try? c.decodeIfPresent(Date.self, forKey: .lastImport)
        invertAmounts = try? c.decodeIfPresent(Bool.self, forKey: .invertAmounts)
        statementMonths = try? c.decodeIfPresent(Set<String>.self, forKey: .statementMonths)
        formerSignatures = try? c.decodeIfPresent([String].self, forKey: .formerSignatures)
        apart = try? c.decodeIfPresent(String.self, forKey: .apart)
        product = try? c.decodeIfPresent(String.self, forKey: .product)
        productByHand = try? c.decodeIfPresent(Bool.self, forKey: .productByHand)
        productLooked = try? c.decodeIfPresent(Int.self, forKey: .productLooked)
        statementsLink = try? c.decodeIfPresent(String.self, forKey: .statementsLink)
        owner = try? c.decodeIfPresent(String.self, forKey: .owner)
        suggestedOwner = try? c.decodeIfPresent(String.self, forKey: .suggestedOwner)
    }
}

// MARK: - Transactions (what the screens show)

struct Transaction: Identifiable, Hashable {
    let id: UUID
    let date: Date
    let month: Month
    let description: String
    /// Positive = money spent, negative = credit/refund/payment.
    let amount: Double
    let merchant: String
    let merchantKey: String
    let category: Category
    let account: String
    let accountID: UUID
    let source: MerchantInfo.Source
    /// An AI guess (or no guess) that the person hasn't looked at yet.
    let needsCheck: Bool
    /// This line has its own category, different from the rest of the place.
    let isOverride: Bool
    /// What the person wrote about this charge, if anything.
    var note: String? = nil
    /// True when marked as a one-off expense (excluded from Steady Burn on Means, still in total spending).
    var isOneOff: Bool = false

    var isUnknown: Bool { category == .unsorted }
    var isTransfer: Bool { category == .transfer }
    var isIncome: Bool { category == .income }
    var lane: Category.Lane { category.lane }
    /// Everyday spending only: not salary, transfers, taxes or anything on the investment side.
    /// A deposit nobody has labelled yet is left out too: it's far more likely income or a transfer than a refund.
    var countsAsSpending: Bool { category.isSpending && !isUnsortedDeposit }
    var isUnsortedDeposit: Bool { isUnknown && amount < 0 }
    var categorySortKey: String { category.displayName }
}

/// A calendar month, e.g. "2026-10".
struct Month: Hashable, Comparable, Identifiable {
    let year: Int
    let month: Int

    init(year: Int, month: Int) { self.year = year; self.month = month }
    /// The month of a day written yyyy-MM-dd, read straight off the text.
    init?(isoDay: String) {
        let b = isoDay.utf8
        guard b.count >= 7, let year = Int(isoDay.prefix(4)), let month = Int(isoDay.dropFirst(5).prefix(2)), (1...12).contains(month) else { return nil }
        self.year = year; self.month = month
    }
    init(date: Date) {
        let c = Calendar.current.dateComponents([.year, .month], from: date)
        year = c.year ?? 2000
        month = c.month ?? 1
    }
    init?(key: String) {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let y = Int(parts[0]), let m = Int(parts[1]),
              (1...12).contains(m), (1900...2200).contains(y) else { return nil }
        year = y; month = m
    }

    private static let wideMonthNames: [String] = {
        let s = Calendar.current.monthSymbols
        return s.count == 12 ? s : ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    }()
    private static let shortMonthNames: [String] = {
        let s = Calendar.current.shortMonthSymbols
        return s.count == 12 ? s : ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    }()

    var id: String { key }
    var key: String { String(format: "%04d-%02d", year, month) }
    var firstDay: Date { Calendar.current.date(from: DateComponents(year: year, month: month, day: 1)) ?? .now }
    var name: String { (1...12).contains(month) ? Self.wideMonthNames[month - 1] : firstDay.formatted(.dateTime.month(.wide)) }
    var title: String { (1...12).contains(month) ? "\(Self.wideMonthNames[month - 1]) \(year)" : firstDay.formatted(.dateTime.month(.wide).year()) }
    var shortName: String { (1...12).contains(month) ? Self.shortMonthNames[month - 1] : firstDay.formatted(.dateTime.month(.abbreviated)) }

    func adding(_ months: Int) -> Month {
        let total = year * 12 + (month - 1) + months
        let y = total >= 0 ? total / 12 : (total - 11) / 12
        return Month(year: y, month: total - y * 12 + 1)
    }

    static func < (a: Month, b: Month) -> Bool { (a.year, a.month) < (b.year, b.month) }
}

// MARK: - Import mapping

struct ColumnMapping: Codable, Hashable {
    var dateColumn: Int
    var dateFormat: String
    var descriptionColumn: Int
    /// Single signed amount column. When nil, `debitColumn`/`creditColumn` are used.
    var amountColumn: Int?
    var debitColumn: Int?
    var creditColumn: Int?
    /// For a single amount column: true if purchases show up as negative numbers.
    var purchasesAreNegative: Bool
    /// A column of "Debit"/"Credit" words that gives the direction when amounts are all positive.
    var typeColumn: Int?
}

/// A place the person already sorted, given to the AI as an example of their habits.
struct MerchantRule: Hashable {
    var name: String
    var category: Category
}

struct Suggestion: Hashable {
    enum Source: Hashable { case knownMerchant, bank }
    var name: String
    var category: Category
    var source: Source
}

/// A file the app couldn't work out by itself (rare): needs columns picked or an account chosen.
struct PendingImport: Identifiable {
    let id = UUID()
    let fileURL: URL
    let fileHash: String
    let table: CSVTable
    var mapping: ColumnMapping?
    let candidates: [Account]
    let suggestedName: String
    let signature: String
}

/// One place waiting in Double-Check.
struct ReviewItem: Identifiable, Hashable {
    var id: String { key }
    let key: String
    let info: MerchantInfo
    let count: Int
    let total: Double
}

/// For one card issuer: what the bank account paid it, and how much of that the added statements explain.
struct CardCoverage: Identifiable, Hashable {
    var id: String { issuer }
    let issuer: String
    var paid = 0.0
    var payments = 0
    /// Payments that tie to nothing here: these count as spending, because what they bought can't be seen.
    var uncoveredPaid = 0.0
    var uncoveredPayments = 0
    var statementSpend = 0.0
    var accounts: [String] = []

    // The tie-out, payment by payment.
    /// Payments matched to a statement: by the "payment received" line on one, or by one's balance.
    var tied = 0
    /// Statements that must exist (a payment was made for them) and aren't here.
    var toFind: [StatementToFind] = []
    /// Payments older than the first statement here: they paid for something before the records begin.
    var early: [LoosePayment] = []
    /// Payments inside the records that match no statement.
    var unexplained: [LoosePayment] = []

    var isComplete: Bool { !accounts.isEmpty && toFind.isEmpty && unexplained.isEmpty }
}

/// A statement the tie-out shows is missing: the stretch it covers, and the payment that proves it existed.
struct StatementToFind: Hashable, Identifiable {
    var id: String { "\(account)|\(from)" }
    let account: String
    /// yyyy-MM-dd, the days no statement here covers.
    let from: String
    let to: String
    let paid: Double
    let paidOn: String
}

struct LoosePayment: Hashable, Identifiable {
    let id: UUID
    let date: String
    let amount: Double
}

/// Months an account has no statement for, though the months around them (or other accounts) do.
struct MissingStatements: Identifiable, Hashable {
    var id: UUID { accountID }
    let accountID: UUID
    let account: String
    let months: [Month]

    var summary: String {
        let names = months.prefix(4).map(\.name)
        let list = names.count <= 2 ? names.joined(separator: " and ")
            : names.dropLast().joined(separator: ", ") + " and " + (months.count > 4 ? "\(months.count - 3) more" : names.last!)
        return "\(account): nothing for \(list)"
    }
}

/// A file from the last import that couldn't be added, with a plain-English reason.
struct ImportIssue: Identifiable, Hashable {
    let id = UUID()
    let file: String
    let reason: String
}

/// A statement waiting in Downloads, read far enough to say what it is before anything is added.
struct DownloadPreview: Equatable {
    /// The account it would join, or the name a new one would be given.
    var account: String
    var isNew: Bool
    var lines: Int
    /// The account already here it would join.
    var accountID: UUID? = nil
    var firstDate: String?
    var lastDate: String?

    /// "48 transactions, Oct 4 – Nov 3, 2026"
    var summary: String {
        let count = "\(lines) \(lines == 1 ? "transaction" : "transactions")"
        guard let a = firstDate.flatMap({ DateParsing.parse($0, format: "yyyy-MM-dd") }),
              let b = lastDate.flatMap({ DateParsing.parse($0, format: "yyyy-MM-dd") }) else { return count }
        return "\(count), \(SourceFile.span(a, b))"
    }
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let symbol: String
    var offersUndo = false
}

/// What a statement just brought in: whose it was, and a few lines worth reading.
struct ImportReveal: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var lines: [ImportStory.Line]
}

enum SidebarItem: Hashable {
    case overview, means, stories, places, cards, orders, apart, transactions, statements, review, categories, accounts, aiUsage
}

/// A charge whose original statement is being shown.
struct OriginalPeek: Identifiable, Hashable {
    var entryID: UUID
    var id: UUID { entryID }
}

struct StatementFocus: Hashable {
    var sourceID: String
    var entryID: UUID?
}

/// "New Category…" was chosen somewhere; `then` receives the category once it's made.
struct CategoryEditorRequest: Identifiable {
    let id = UUID()
    var editing: CustomCategory?
    var then: (Category) -> Void = { _ in }
}

struct TransactionFilter: Equatable {
    var category: Category?
    var month: Month?
    var accountID: UUID?
    /// Exact household owner filter (e.g. "Joint", "Jessica"). Nil = everyone.
    var owner: String?
    var merchantKey: String?
    /// A place by its tidy name, however many ways it is spelled on statements.
    var merchant: String?
    var needsCheck = false
    /// Only the charges that belong to one trip or event.
    var storyID: UUID?
    /// A hand-picked set of charges (something the analyst noticed), and what to call it.
    var ids: Set<UUID>?
    var title: String?
}

/// What the analyst noticed in one calendar year, and the data it was worked out from.
struct YearFindings: Codable, Hashable {
    var basis: String
    var items: [Discovery]
}

/// The stretch of time "Things I noticed" is being asked about.
enum NoticedScope: Hashable {
    case month(Month), year(Int), last12

    var label: String {
        switch self {
        case .month(let m): "In \(m.title)"
        case .year(let y): "In \(y)"
        case .last12: "From reading every charge of the last year"
        }
    }
}

/// Something the model noticed reading every charge: a subscription paid twice, a habit that adds
/// up, a fee nobody would choose to pay. The model picks the charges; the app adds them up.
struct Discovery: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var detail: String
    var kind: String
    var entryIDs: [UUID]

    init(title: String, detail: String, kind: String, entryIDs: [UUID]) {
        self.title = title; self.detail = detail; self.kind = kind; self.entryIDs = entryIDs
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? ""
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "other"
        entryIDs = (try? c.decodeIfPresent([UUID].self, forKey: .entryIDs)) ?? []
    }

    var symbol: String {
        switch kind {
        case "subscription": "repeat.circle.fill"
        case "duplicate": "equal.circle.fill"
        case "increase": "arrow.up.circle.fill"
        case "fees": "building.columns.circle.fill"
        case "habit": "flame.circle.fill"
        case "mistake": "exclamationmark.circle.fill"
        case "tax": "doc.text.fill"
        default: "sparkle"
        }
    }
}

/// A trip or an event the app noticed in the spending: a run of charges that belong together.
/// Which charges belong is the model's call; every number shown is added up in code.
/// A name the person gave a trip or event, with the days it covered when they named it.
struct StoryName: Codable, Hashable {
    var name: String
    var kind: Story.Kind
    var start: String
    var end: String
}

struct Story: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case trip, event }
    var id = UUID()
    var kind: Kind
    var name: String
    var place: String?
    var start: String          // yyyy-MM-dd
    var end: String
    var summary: String
    var entryIDs: [UUID]

    /// Stable across re-detection, so a story the person dismissed stays dismissed.
    var fingerprint: String { "\(kind.rawValue)|\(name.lowercased())|\(start.prefix(7))" }

    init(kind: Kind, name: String, place: String?, start: String, end: String, summary: String, entryIDs: [UUID]) {
        self.kind = kind; self.name = name; self.place = place; self.start = start; self.end = end
        self.summary = summary; self.entryIDs = entryIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)).flatMap(Kind.init(rawValue:)) ?? .trip
        name = try c.decode(String.self, forKey: .name)
        place = try? c.decodeIfPresent(String.self, forKey: .place)
        start = try c.decode(String.self, forKey: .start)
        end = (try? c.decodeIfPresent(String.self, forKey: .end)) ?? start
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
        entryIDs = (try? c.decodeIfPresent([UUID].self, forKey: .entryIDs)) ?? []
    }
}

// MARK: - Formatting

enum Money {
    static let currencyCode = Locale.current.currency?.identifier ?? "USD"

    static func format(_ value: Double, cents: Bool = true) -> String {
        value.formatted(.currency(code: currencyCode).precision(.fractionLength(cents ? 2 : 0)))
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
