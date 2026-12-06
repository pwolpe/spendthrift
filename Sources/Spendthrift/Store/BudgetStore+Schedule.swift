import AppKit

/// Which statements are ready to download this month, and the check-in that walks through them.
extension BudgetStore {
    /// Every account with PDF statements, waiting ones first (see `StatementSchedule`).
    var statementsDue: [StatementSchedule.Due] {
        let waiting = Set(downloadCandidates.compactMap { downloadPreviews[$0]?.accountID })
        let today = Self.scheduleToday
        let waitingKey = waiting.map(\.uuidString).sorted().joined(separator: ",")
        let key = "statements-due|\(DateParsing.iso.string(from: today))|\(waitingKey)|\(library.sources?.count ?? 0)"
        return cached(key) {
            StatementSchedule.due(accounts: library.accounts.map { (id: $0.id, name: accountLabel($0.id)) },
                                  closings: StatementSchedule.closings(library.sources ?? []),
                                  inDownloads: waiting, today: today)
        }
    }

    /// Today, or for a snapshot, the day SPENDTHRIFT_TODAY (yyyy-MM-dd) names, so a picture can show statements waiting.
    static var scheduleToday: Date {
        let env = ProcessInfo.processInfo.environment
        guard env["SPENDTHRIFT_SNAPSHOT"] != nil, let day = env["SPENDTHRIFT_TODAY"] else { return .now }
        return DateParsing.parse(day, format: "yyyy-MM-dd") ?? .now
    }

    /// How many statements are ready and not here: the count on the sidebar.
    var statementsReadyCount: Int {
        statementsDue.filter { $0.state == .ready }.reduce(0) { $0 + $1.missing.count }
    }

    func statementsLink(_ accountID: UUID) -> URL? {
        guard let text = library.accounts.first(where: { $0.id == accountID })?.statementsLink else { return nil }
        return Self.webAddress(text)
    }

    /// "chase.com/statements" → https://chase.com/statements. Anything that isn't a web address is refused.
    static func webAddress(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        let full = trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: full), let host = url.host(), host.contains("."), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    /// Keeps where an account's statements are downloaded. An empty text forgets it.
    @discardableResult
    func setStatementsLink(_ accountID: UUID, _ text: String) -> Bool {
        guard let i = library.accounts.firstIndex(where: { $0.id == accountID }) else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { library.accounts[i].statementsLink = nil; savedOnly(); return true }
        guard let url = Self.webAddress(trimmed) else { return false }
        library.accounts[i].statementsLink = url.absoluteString
        savedOnly()
        return true
    }

    func openStatementsLink(_ accountID: UUID) {
        if let url = statementsLink(accountID) { NSWorkspace.shared.open(url) }
    }

    private static let checkInOfferedKey = "checkInOffered"

    /// Opens the check-in by itself once a month: when most accounts have a statement waiting and
    /// one became ready since it was last offered. Closing it doesn't bring it back until the next one is ready.
    func offerCheckInIfDue() {
        guard ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] == nil,
              ProcessInfo.processInfo.environment["SPENDTHRIFT_HOME"] == nil, !showsCheckIn, !accounts.isEmpty else { return }
        let last = UserDefaults.standard.object(forKey: Self.checkInOfferedKey) as? Date
        guard StatementSchedule.shouldOffer(statementsDue, lastOffered: last) else { return }
        UserDefaults.standard.set(Date.now, forKey: Self.checkInOfferedKey)
        showsCheckIn = true
    }
}
