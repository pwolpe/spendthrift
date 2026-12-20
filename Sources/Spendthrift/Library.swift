import Foundation

/// Where everything lives. Nobody needs to open this folder by hand.
struct BudgetPaths {
    let root: URL

    init() {
        if let override = ProcessInfo.processInfo.environment["SPENDTHRIFT_HOME"] {
            root = URL(fileURLWithPath: override, isDirectory: true)   // for testing with sample data
        } else {
            root = Self.realRoot
        }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// A data folder of your choosing (a temporary one, for checks).
    init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// The real data folder. The first time it is asked for, data kept under the app's earlier
    /// name is brought along (unless there is already something under the new one).
    static let realRoot: URL = {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent("Spendthrift", isDirectory: true)
        let earlier = support.appendingPathComponent("Appauled", isDirectory: true)
        if fm.fileExists(atPath: earlier.path), ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty {
            try? fm.removeItem(at: root)
            try? fm.moveItem(at: earlier, to: root)
        }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }()

    var libraryFile: URL { root.appendingPathComponent("library.json") }
    /// What online order exports said was in each order (see `OrderBook`).
    var ordersFile: URL { root.appendingPathComponent("orders.json") }
    var backupFolder: URL { root.appendingPathComponent("Backups", isDirectory: true) }
    /// Every statement exactly as it was added, so a charge can be shown in its original.
    var statementsFolder: URL { root.appendingPathComponent("Statements", isDirectory: true) }
    func statementFile(_ source: SourceFile) -> URL { statementsFolder.appendingPathComponent("\(source.id).\(source.ext)") }

    /// Daily backups, newest first.
    func backups() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: backupFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("library-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}

/// Everything the app saves, in one file: accounts, every statement line, and what it has
/// learned about each place. Small enough (a few MB after years) to load and save in one go.
///
/// Reading is deliberately forgiving, so a newer or older version of the app can always open
/// the file: missing fields get defaults, unknown fields are ignored, and one damaged record
/// is skipped rather than losing everything.
struct Library: Codable {
    static let currentVersion = 2
    var version = Library.currentVersion
    var accounts: [Account] = []
    var entries: [LedgerEntry] = []
    var merchants: [String: MerchantInfo] = [:]
    var importedHashes: Set<String> = []
    var dismissedDownloads: Set<String> = []
    var dismissedInsights: Set<String> = []
    var customCategories: [CustomCategory]?
    /// Ways of writing a line that the person said are a payee of their own ("PARAMOUNT HOTEL NEW YORK NY"
    /// is not Paramount+): the spelling, to that payee's key. These win over every other way of telling.
    var spellings: [String: String]?
    /// What the app tidied by itself, and every pair of payees it has already asked a model about.
    var tidy: TidyBook?
    /// A few sentences a model wrote about a stretch, each kept with the figures it was written from
    /// ("basis<tab>text"), so it is written once and only again when those figures change.
    var reads: [String: String]?
    /// When each of `reads` was written, so the oldest are the ones let go.
    var readTimes: [String: Date]?
    /// How many changes have been made to the library, ever. Kept on disk so a fingerprint taken in
    /// one launch still means the same thing in the next (the in-memory rebuild count starts over).
    var edits: Int?
    /// Trips and events the app noticed, and which data they were worked out from.
    var stories: [Story]?
    var storiesBasis: String?
    /// The spending each calendar year's trips were worked out from, so only a year that changed is read again.
    var storyYears: [String: String]?
    var dismissedStories: Set<String>?
    /// Charges the person moved by hand: charge id to the trip it belongs to (a trip's fingerprint), or "" for none.
    /// These win over whatever the model decides, now and every time it looks again.
    var storyChoices: [String: String]?
    /// Names the person gave trips and events. The model finds trips afresh whenever statements
    /// change, with whatever name it thinks of; a name given by hand is put back onto the trip
    /// that covers the same days.
    var storyNames: [StoryName]?
    /// What the analyst noticed, and the data it was worked out from.
    var discoveries: [Discovery]?
    var discoveriesBasis: String?
    var dismissedDiscoveries: Set<String>?
    /// The same, for earlier calendar years, each worked out the first time that year is looked at.
    var discoveriesByYear: [String: YearFindings]?
    /// One-time adjustments this library has already had ("wine": bottle shops moved to Wine & Spirits).
    var adopted: Set<String>?
    /// The original statement files that were kept (see `BudgetPaths.statementsFolder`).
    var sources: [SourceFile]?
    /// Monthly amounts the person set for a category (its rawValue) in place of the one worked out. Missing: all automatic.
    var budgetOverrides: [String: Double]?
    /// Optional compensation, tax jurisdiction, and retirement-lens profile for after-tax Means framing.
    var compProfile: CompProfile?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func decodeLossyArray<T: Decodable>(_ key: CodingKeys) -> [T]? {
            if let fast = try? c.decodeIfPresent([T].self, forKey: key) { return fast }
            return (try? c.decodeIfPresent(Lossy<T>.self, forKey: key))?.values
        }
        func decodeLossyDict<T: Decodable>(_ key: CodingKeys) -> [String: T]? {
            if let fast = try? c.decodeIfPresent([String: T].self, forKey: key) { return fast }
            return (try? c.decodeIfPresent(LossyDictionary<T>.self, forKey: key))?.values
        }
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        accounts = decodeLossyArray(.accounts) ?? []
        entries = decodeLossyArray(.entries) ?? []
        merchants = decodeLossyDict(.merchants) ?? [:]
        importedHashes = (try? c.decodeIfPresent(Set<String>.self, forKey: .importedHashes)) ?? []
        dismissedDownloads = (try? c.decodeIfPresent(Set<String>.self, forKey: .dismissedDownloads)) ?? []
        dismissedInsights = (try? c.decodeIfPresent(Set<String>.self, forKey: .dismissedInsights)) ?? []
        customCategories = decodeLossyArray(.customCategories)
        spellings = try? c.decodeIfPresent([String: String].self, forKey: .spellings)
        tidy = try? c.decodeIfPresent(TidyBook.self, forKey: .tidy)
        reads = try? c.decodeIfPresent([String: String].self, forKey: .reads)
        readTimes = try? c.decodeIfPresent([String: Date].self, forKey: .readTimes)
        edits = try? c.decodeIfPresent(Int.self, forKey: .edits)
        stories = decodeLossyArray(.stories)
        storiesBasis = try? c.decodeIfPresent(String.self, forKey: .storiesBasis)
        storyYears = try? c.decodeIfPresent([String: String].self, forKey: .storyYears)
        dismissedStories = try? c.decodeIfPresent(Set<String>.self, forKey: .dismissedStories)
        storyChoices = try? c.decodeIfPresent([String: String].self, forKey: .storyChoices)
        storyNames = try? c.decodeIfPresent([StoryName].self, forKey: .storyNames)
        discoveries = decodeLossyArray(.discoveries)
        discoveriesBasis = try? c.decodeIfPresent(String.self, forKey: .discoveriesBasis)
        dismissedDiscoveries = try? c.decodeIfPresent(Set<String>.self, forKey: .dismissedDiscoveries)
        sources = decodeLossyArray(.sources)
        discoveriesByYear = try? c.decodeIfPresent([String: YearFindings].self, forKey: .discoveriesByYear)
        adopted = try? c.decodeIfPresent(Set<String>.self, forKey: .adopted)
        budgetOverrides = try? c.decodeIfPresent([String: Double].self, forKey: .budgetOverrides)
        compProfile = try? c.decodeIfPresent(CompProfile.self, forKey: .compProfile)
        // Two accounts with one id (a hand-merged or damaged file) would make every lookup by id trap.
        var seen: Set<UUID> = []
        accounts = accounts.filter { seen.insert($0.id).inserted }
        // Every line must belong to an account that still exists. A line whose account record was damaged
        // is kept, under an account of its own, rather than deleted by the next save.
        let known = Set(accounts.map(\.id))
        let orphans = entries.indices.filter { !known.contains(entries[$0].accountID) }
        if !orphans.isEmpty {
            let recovered = accounts.first { $0.signature == Library.recoveredSignature }
                ?? Account(name: Library.recoveredName, signature: Library.recoveredSignature)
            if !accounts.contains(where: { $0.id == recovered.id }) { accounts.append(recovered) }
            for i in orphans { entries[i].accountID = recovered.id }
            if let box = decoder.userInfo[Library.recoveredKey] as? RecoveredBox { box.count += orphans.count }
        }
    }

    private static let recoveredKey = CodingUserInfoKey(rawValue: "Spendthrift.recoveredCount")!
    private final class RecoveredBox: @unchecked Sendable { var count = 0 }

    static let recoveredName = "Recovered"
    static let recoveredSignature = "recovered"
    /// How many lines the last decode had to move into the "Recovered" account (for the notice at launch).
    nonisolated(unsafe) static var recoveredOnLoad = 0

    enum LoadResult {
        case fresh                       // no file yet
        case loaded
        /// The main file was damaged; this is the most recent backup. The damaged file was kept aside.
        case restoredFromBackup(Date?)
        /// Damaged and no usable backup. The damaged file was kept aside; starting empty.
        case unreadable
    }

    /// Reading the saved file is the longest single step of starting up, and needs nothing from the
    /// rest of the app: `preload` starts it on another thread the moment the process begins, so it
    /// runs while the Mac is setting the app up, and `load` picks up the result.
    nonisolated(unsafe) private static var early: (file: URL, result: (library: Library, recovered: Int)?, derived: BudgetStore.DerivedLibrary?)?
    private static let earlyDone = DispatchGroup()

    static func preload(paths: BudgetPaths = BudgetPaths()) {
        let file = paths.libraryFile
        earlyDone.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = read(file)
            var derived: BudgetStore.DerivedLibrary?
            if let lib = loaded?.library {
                CustomCategories.set(lib.customCategories ?? [])
                derived = BudgetStore.derive(from: lib)
            }
            early = (file, loaded, derived)
            earlyDone.leave()
        }
    }

    /// Runs `then` on the main thread once the early read has finished (at once if it already has).
    static func whenPreloaded(_ then: @escaping @MainActor () -> Void) {
        earlyDone.notify(queue: .main) { MainActor.assumeIsolated(then) }
    }

    static func load(paths: BudgetPaths) -> (Library, LoadResult, BudgetStore.DerivedLibrary?) {
        earlyDone.wait()
        if let ready = early, ready.file == paths.libraryFile, let res = ready.result {
            let prederived = ready.derived
            early = nil
            recoveredOnLoad = res.recovered
            return (res.library, .loaded, prederived)
        }
        early = nil
        recoveredOnLoad = 0
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.libraryFile.path) else { return (Library(), .fresh, nil) }
        if let res = read(paths.libraryFile) {
            recoveredOnLoad = res.recovered
            return (res.library, .loaded, nil)
        }
        // Never overwrite a file we couldn't read: set it aside first.
        let stamp = DateParsing.formatter("yyyy-MM-dd-HHmmss").string(from: .now)
        try? fm.moveItem(at: paths.libraryFile, to: paths.root.appendingPathComponent("library-damaged-\(stamp).json"))
        for backup in paths.backups() {
            if let res = read(backup) {
                let date = (try? backup.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                recoveredOnLoad = res.recovered
                return (res.library, .restoredFromBackup(date), nil)
            }
        }
        return (Library(), .unreadable, nil)
    }

    private static func read(_ url: URL) -> (library: Library, recovered: Int)? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let decoder = JSONDecoder()
        let box = RecoveredBox()
        decoder.userInfo[Library.recoveredKey] = box
        guard let library = try? decoder.decode(Library.self, from: data) else { return nil }
        return (library, box.count)
    }

    /// Saves atomically, keeping one backup per day for two weeks. False when the file could not be written
    /// (a full disk, a folder that can't be written to): the caller says so, so nobody thinks it is safe.
    @discardableResult
    func save(paths: BudgetPaths) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return false }
        let fm = FileManager.default
        let today = paths.backupFolder.appendingPathComponent("library-\(DateParsing.iso.string(from: .now)).json")
        if fm.fileExists(atPath: paths.libraryFile.path), !fm.fileExists(atPath: today.path) {
            try? fm.createDirectory(at: paths.backupFolder, withIntermediateDirectories: true)
            try? fm.copyItem(at: paths.libraryFile, to: today)
            for old in paths.backups().dropFirst(14) { try? fm.removeItem(at: old) }
        }
        return (try? data.write(to: paths.libraryFile, options: .atomic)) != nil
    }
}

/// An array that skips elements it can't read instead of failing altogether.
struct Lossy<T: Decodable>: Decodable {
    var values: [T] = []
    private struct Skip: Decodable { init(from decoder: Decoder) throws {} }
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        if let count = c.count { values.reserveCapacity(count) }
        while !c.isAtEnd {
            if (try? c.decodeNil()) == true { continue }
            if let v = try? c.decode(T.self) { values.append(v) } else { _ = try? c.decode(Skip.self) }
        }
    }
}

struct LossyDictionary<T: Decodable>: Decodable {
    var values: [String: T] = [:]
    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        for key in c.allKeys {
            if let v = try? c.decode(T.self, forKey: key) { values[key.stringValue] = v }
        }
    }
}

// MARK: - Which place is this?

/// Turns a bank's text into a stable "place" and, when it can, an instant category.
/// Order of trust: well-known businesses, then the bank's own category, then generic words.
/// Anything left over goes to the model (see `BudgetStore.sortRemaining`).
enum MerchantResolver {
    /// A statement line with what changes from one charge to the next (long runs of digits, reference
    /// marks) taken out: the way a payee is written, as opposed to one charge of it.
    static func spelling(_ description: String) -> String {
        // Fast single-pass scan replacing runs of >= 3 characters in [0-9#*] without NSRegularExpression overhead.
        let scalars = Array(description.unicodeScalars)
        var cleaned: [UnicodeScalar] = []
        cleaned.reserveCapacity(scalars.count)
        let isMark: (UnicodeScalar) -> Bool = { ($0.value >= 48 && $0.value <= 57) || $0.value == 35 || $0.value == 42 }
        var i = 0
        while i < scalars.count {
            if isMark(scalars[i]) {
                let start = i
                while i < scalars.count && isMark(scalars[i]) { i += 1 }
                if i - start < 3 { cleaned.append(contentsOf: scalars[start..<i]) }
            } else {
                cleaned.append(scalars[i])
                i += 1
            }
        }
        return String(String.UnicodeScalarView(cleaned)).split(separator: " ").joined(separator: " ")
    }

    /// - seen: the words already on the lines of a payee, by its key. A line only joins a payee on
    ///   evidence that payee's own lines give (see `joins`); with nothing to go on it stays apart, and
    ///   the model that sorts payees looks at it for itself.
    static func key(for description: String, amount: Double, existingKeys: some Collection<String>, spellings: [String: String] = [:],
                    seen: (String) -> Set<String> = { _ in [] }) -> String {
        if let own = spellings[spelling(description).uppercased()] { return own }
        if let known = KnownMerchants.match(description, amount: amount, generic: false) { return "known:" + known.name }
        // A wire is whoever it was sent to, not the words every wire begins with.
        if let recipient = KeywordExtractor.wireRecipient(description) { return "WIRE " + recipient }
        let keyword = KeywordExtractor.keyword(for: description)
        // The closest payee this line can be shown to belong to: the one that accounts for most of it.
        let closest = existingKeys.filter { keyword.hasPrefix($0) && joins(keyword, to: $0, seen: seen($0)) }
        return closest.max { ($0.count, $1) < ($1.count, $0) } ?? keyword
    }

    /// Whether a line belongs with a payee whose key its own keyword begins with.
    ///
    /// Beginning with the same letters is not enough: "UNITEDHEALTHCARE PREMIUM" begins with "UNITED",
    /// and "CHELSEA WINE COUNTRY" with the "CHELSEA" of a gym. Being wrong here files one business's
    /// money under another's name without anyone being asked, so a line joins only when
    /// - the bank cut the payee's name short and this line merely finishes the word
    ///   ("BLUE BOTTLE COF" and "BLUE BOTTLE COFFEE"). One word cut short is too little to go on; and
    /// - every further word is one already seen on that payee's lines ("LA BERGAMOTE NEW" when its
    ///   lines read "LA BERGAMOTE 0000 NEW YORK NY"): a place or a form of the name, not somebody new.
    static func joins(_ keyword: String, to key: String, seen: Set<String>) -> Bool {
        guard key.count >= 6, key != keyword, keyword.hasPrefix(key), !key.hasPrefix("known:") else { return false }
        var rest = keyword.dropFirst(key.count)
        if let last = key.last, let next = rest.first, inWord(last), inWord(next) {
            guard key.contains(" ") else { return false }
            rest = rest.drop(while: inWord)
        }
        return words(String(rest)).isSubset(of: seen)
    }

    /// The words of a statement line, upper case: runs of letters and digits, an apostrophe kept inside its word.
    static func words(_ text: String) -> Set<String> {
        Set(text.uppercased().split(whereSeparator: { !inWord($0) }).map(String.init))
    }

    private static func inWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "'" }

    /// A category we can give immediately, without AI. Nil means "ask the AI".
    static func instant(description: String, amount: Double, bankCategory: String?) -> MerchantInfo {
        if let known = KnownMerchants.match(description, amount: amount, generic: false) {
            let tentative = KnownMerchants.tentativeNames.contains(known.name)
            return MerchantInfo(name: known.name, category: known.category, source: tentative ? .ai : .known, confirmed: false, sample: description)
        }
        if let recipient = KeywordExtractor.wireRecipient(description) {
            return MerchantInfo(name: "Wire to " + recipient.capitalized, category: nil, source: .ai, sample: description)
        }
        let name = KeywordExtractor.displayName(for: description)
        // Once the person has their own categories, a generic word ("CLINIC" on a vet's name) is no longer
        // good enough: let the AI weigh it against his categories.
        let generic = Category.custom.isEmpty ? KnownMerchants.match(description, generic: true) : nil
        if let bank = bankCategory.flatMap(BankCategory.map) {
            // Parking or a taxi the bank files under Travel is still getting around town.
            let siblings: Set<Category> = [.travel, .transportation]
            if let generic, generic.category == bank || (siblings.contains(generic.category) && siblings.contains(bank)) {
                return MerchantInfo(name: name, category: generic.category, source: .generic, sample: description)
            }
            // A card payment is never "Shopping", whatever the bank's column says: let the AI decide.
            if !(CategorySuggester.mightBeMoneyMovement(description) && amount < 0) {
                return MerchantInfo(name: name, category: bank, source: .bank, sample: description)
            }
        }
        if let generic {
            return MerchantInfo(name: name, category: generic.category, source: .generic, sample: description)
        }
        return MerchantInfo(name: name, category: nil, source: .ai, sample: description)
    }
}
