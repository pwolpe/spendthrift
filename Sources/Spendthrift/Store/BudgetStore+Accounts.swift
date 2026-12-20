import SwiftUI
import PDFKit

/// Accounts and the Downloads folder: what is on file, what is missing, and what is waiting to be added.
extension BudgetStore {
    // MARK: - Accounts

    func refreshOwnerIndex() {
        var map: [UUID: String] = [:]
        for a in library.accounts where a.apart == nil {
            if let o = a.owner?.trimmingCharacters(in: .whitespacesAndNewlines), !o.isEmpty { map[a.id] = o }
        }
        ownerByAccount = map
    }

    func owner(of accountID: UUID) -> String? { ownerByAccount[accountID] }

    func matchesOwner(_ accountID: UUID, _ owner: String?) -> Bool {
        guard let owner, !owner.isEmpty else { return true }
        return ownerByAccount[accountID]?.caseInsensitiveCompare(owner) == .orderedSame
    }

    /// Distinct household owners set on non-apart accounts, individuals alphabetically then "Joint" last.
    var accountOwners: [String] {
        let _ = readsChecked
        var seen: [String: String] = [:]
        for a in library.accounts where a.apart == nil {
            if let raw = a.owner?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                let key = raw.lowercased()
                if seen[key] == nil { seen[key] = raw }
            }
        }
        return seen.values.sorted { a, b in
            let aj = a.caseInsensitiveCompare("Joint") == .orderedSame
            let bj = b.caseInsensitiveCompare("Joint") == .orderedSame
            if aj != bj { return !aj }
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
    }

    /// Assigns (or clears) whose account this is ("Joint", "Paul", "Jessica", or any name).
    func setAccountOwner(_ id: UUID, owner raw: String?) {
        guard let i = library.accounts.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = (trimmed?.isEmpty ?? true) ? nil : trimmed
        library.accounts[i].owner = cleaned
        if cleaned != nil { library.accounts[i].suggestedOwner = nil }
        refreshOwnerIndex()
        let active = Set(accountOwners.map { $0.lowercased() })
        if let o = overviewOwner, !active.contains(o.lowercased()) { overviewOwner = nil }
        if let o = meansOwner, !active.contains(o.lowercased()) { meansOwner = nil }
        if let o = cardsOwner, !active.contains(o.lowercased()) { cardsOwner = nil }
        if let o = statementsOwner, !active.contains(o.lowercased()) { statementsOwner = nil }
        if let o = transactionFilter.owner, !active.contains(o.lowercased()) { transactionFilter.owner = nil }
        DerivedCache.shared.clear()
        readsChecked += 1
        savedOnly()
    }

    /// Dismisses a locally suggested owner for an account so it isn't offered again.
    func dismissSuggestedOwner(_ id: UUID) {
        guard let i = library.accounts.firstIndex(where: { $0.id == id }) else { return }
        library.accounts[i].suggestedOwner = ""
        readsChecked += 1
        savedOnly()
    }

    /// Pure helper: turns holder names printed on a statement header into a clean first-name or "Joint" suggestion.
    nonisolated static func inferOwner(from holderNames: [String]) -> String? {
        let ignore: Set<String> = ["mr", "mrs", "ms", "miss", "dr", "prof", "jr", "sr", "ii", "iii", "iv", "md", "phd", "esq", "trust", "estate", "llc", "inc", "corp"]
        var firstNames: [String] = []
        var seen: Set<String> = []
        for raw in holderNames {
            // Split joint headers like "PAUL WOLPE & JESSICA WOLPE" or "PAUL AND JESSICA WOLPE"
            let normalized = raw.replacingOccurrences(of: " AND ", with: " & ", options: .caseInsensitive)
                .replacingOccurrences(of: " OR ", with: " & ", options: .caseInsensitive)
            for part in normalized.components(separatedBy: CharacterSet(charactersIn: "&/,")) {
                let words = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "-" })
                    .map(String.init)
                    .filter { $0.count >= 2 && !ignore.contains($0.lowercased()) }
                guard let first = words.first else { continue }
                let key = first.lowercased()
                if seen.insert(key).inserted {
                    firstNames.append(first.prefix(1).uppercased() + first.dropFirst().lowercased())
                }
            }
        }
        guard !firstNames.isEmpty else { return nil }
        if firstNames.count >= 2 { return "Joint" }
        return firstNames[0]
    }

    /// Quietly reads page 1 of kept PDF statements (off the main thread, nothing leaves the Mac)
    /// to suggest whose account each unlabelled account belongs to. Never overwrites a chosen owner.
    func learnAccountOwners() async {
        let sources = library.sources ?? []
        var jobs: [(id: UUID, files: [URL])] = []
        for account in library.accounts where account.apart == nil && account.owner == nil && account.suggestedOwner == nil {
            let pdfs = sources.filter { $0.accountID == account.id && $0.isPDF }
                .sorted { ($0.lastDate ?? "") > ($1.lastDate ?? "") }
                .prefix(2)
                .map { paths.statementFile($0) }
            if !pdfs.isEmpty { jobs.append((account.id, Array(pdfs))) }
        }
        guard !jobs.isEmpty else { return }
        let results: [(id: UUID, suggestion: String)] = await Task.detached(priority: .utility) {
            jobs.map { job in
                var holders: [String] = []
                for url in job.files {
                    guard let doc = PDFDocument(url: url), !doc.isLocked, let text = doc.page(at: 0)?.string else { continue }
                    holders.append(contentsOf: Redactor.holderNames(in: text))
                }
                return (job.id, Self.inferOwner(from: holders) ?? "")
            }
        }.value
        var updated = false
        for (id, suggestion) in results {
            guard let i = library.accounts.firstIndex(where: { $0.id == id }),
                  library.accounts[i].owner == nil, library.accounts[i].suggestedOwner == nil else { continue }
            library.accounts[i].suggestedOwner = suggestion
            updated = true
        }
        if updated {
            readsChecked += 1
            savedOnly()
        }
    }

    /// Keeps an account apart from the person's own totals under a name ("Mom"), or brings it back (nil).
    func keepApart(_ id: UUID, as label: String?) {
        guard let i = library.accounts.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = label?.trimmingCharacters(in: .whitespaces)
        library.accounts[i].apart = (trimmed?.isEmpty ?? true) ? nil : trimmed
        withAnimation(.snappy) { changed() }
        if !orders.items.isEmpty { Task { await rematchOrders() } }
        if let name = library.accounts[i].apart {
            showToast("\(library.accounts[i].name) is kept apart as “\(name)”. It no longer counts in your spending or income.", symbol: "tray.full.fill")
        } else {
            showToast("\(library.accounts[i].name) counts in your totals again.", symbol: "tray.and.arrow.down.fill")
        }
    }

    func renameAccount(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let i = library.accounts.firstIndex(where: { $0.id == id }), library.accounts[i].name != trimmed else { return }
        library.accounts[i].name = trimmed
        changed()
    }

    func removeAccount(_ id: UUID) {
        guard let account = accounts.first(where: { $0.id == id }) else { return }
        let removedEntries = Set(library.entries.filter { $0.accountID == id }.map(\.id))
        library.entries.removeAll { $0.accountID == id }
        library.accounts.removeAll { $0.id == id }
        // Its statements go too. They may be added again by hand as if never seen, but Downloads
        // doesn't offer them again: the account was taken out on purpose.
        let gone = Set((library.sources ?? []).filter { $0.accountID == id }.map(\.id))
        library.importedHashes.subtract(gone)
        library.dismissedDownloads.formUnion(gone)
        forgetSources { $0.accountID == id }
        if transactionFilter.accountID == id { transactionFilter.accountID = nil }
        if let focus = statementFocus, gone.contains(focus.sourceID) { statementFocus = nil }
        if let peek = originalPeek, removedEntries.contains(peek.entryID) { originalPeek = nil }
        if let last = lastImport, last.accounts.contains(id) || !last.hashes.isDisjoint(with: gone) { lastImport = nil }
        pruneUnusedPlaces()
        withAnimation(.snappy) { changed() }
        if !orders.items.isEmpty { Task { await rematchOrders() } }
        showToast("Removed \(account.name).", symbol: "trash.fill")
        refreshDownloads()
    }

    /// For the rare export where purchases and payments came in backwards.
    func flipAmounts(_ id: UUID) {
        guard let a = library.accounts.firstIndex(where: { $0.id == id }) else { return }
        library.accounts[a].invertAmounts = !(library.accounts[a].invertAmounts ?? false)   // future statements too
        for i in library.entries.indices where library.entries[i].accountID == id { library.entries[i].amount.negate() }
        withAnimation(.snappy) { changed() }
        if !orders.items.isEmpty { Task { await rematchOrders() } }
        showToast("Flipped. Purchases and payments are swapped for this account.", symbol: "arrow.up.arrow.down")
    }

    func transactionCount(for account: Account) -> Int {
        summary(of: account).count
    }

    func spent(in account: Account) -> Double {
        summary(of: account).spent
    }

    func dateRange(for account: Account) -> ClosedRange<Date>? {
        summary(of: account).range
    }

    // MARK: - Downloads folder

    /// Looks for new statements in Downloads, off the main thread (the first look may wait
    /// on macOS's "allow access to Downloads?" prompt, and reading files takes a moment).
    func refreshDownloads() {
        guard ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] == nil,
              ProcessInfo.processInfo.environment["SPENDTHRIFT_HOME"] == nil else { return }
        downloadsGeneration += 1
        let gen = downloadsGeneration
        let known = library.importedHashes.union(library.dismissedDownloads)
        let memory = paths.root.appendingPathComponent("downloads-seen.json")
        Task.detached(priority: .utility) {
            let found = Self.scanDownloads(excluding: known, memory: memory)
            await MainActor.run {
                guard self.downloadsGeneration == gen else { return }
                self.foundInDownloads(found)
            }
        }
    }

    /// New statements wait in the "New in your Downloads" banner until the person adds them. If he has
    /// asked for it, one that belongs to an account already here is added without asking (it can be
    /// undone); one for an account that isn't here always waits, and so does one that needs attention.
    private func foundInDownloads(_ found: [URL]) {
        guard Self.addsDownloadsAutomatically else { downloadCandidates = Array(found.prefix(Self.downloadsHeld)); describeDownloads(); return }
        let fresh = found.filter { !autoAttempted.contains($0) }
        downloadCandidates = Array(found.filter { autoAttempted.contains($0) }.prefix(Self.downloadsHeld))
        describeDownloads()
        guard !fresh.isEmpty, !isImporting else { return }
        autoAttempted.formUnion(fresh)
        Task { await importFilesAsync(fresh, automatic: true) }
    }

    /// Works out what each waiting file is (whose account, how many lines, which days), so the question
    /// can be answered without opening it. Read on this Mac only: a file that needs a model stays unnamed.
    private func describeDownloads() {
        downloadPreviews = downloadPreviews.filter { downloadCandidates.contains($0.key) }
        downloadPreviewing = downloadPreviewing.filter { downloadCandidates.contains($0) }
        for url in downloadCandidates where downloadPreviews[url] == nil && !downloadPreviewing.contains(url) {
            downloadPreviewing.insert(url)
            Task {
                defer { downloadPreviewing.remove(url) }
                let outcome = await Task.detached(priority: .utility) { () -> StatementReader.Outcome? in
                    guard let data = try? Data(contentsOf: url) else { return nil }
                    return try? await CloudAI.$offline.withValue(true) { try await StatementReader.read(url, data: data) }
                }.value
                guard case .ready(let statement)? = outcome, downloadCandidates.contains(url) else { return }
                let existing = existingAccount(for: statement.signature, name: statement.suggestedName)
                downloadPreviews[url] = DownloadPreview(
                    account: existing.flatMap { id in accounts.first { $0.id == id }?.name } ?? statement.suggestedName, isNew: existing == nil,
                    lines: statement.rows.count, accountID: existing,
                    firstDate: statement.rows.map(\.date).min(), lastDate: statement.rows.map(\.date).max())
            }
        }
    }

    /// Enough for a month of statements from every account, so the check-in can tick each one off.
    static let downloadsHeld = 20

    static var addsDownloadsAutomatically: Bool {
        get { UserDefaults.standard.object(forKey: "addsDownloadsAutomatically") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "addsDownloadsAutomatically") }
    }

    /// Watches the Downloads folder while the app is open, so a statement saved from the bank's
    /// website shows up in the app a few seconds later without anyone doing anything.
    func watchDownloads() {
        // (Never into a scratch data folder: a test or a demo must not pull in real statements.)
        guard downloadsWatcher == nil, ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] == nil,
              ProcessInfo.processInfo.environment["SPENDTHRIFT_HOME"] == nil,
              let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.downloadsDebounce?.cancel()
                self.downloadsDebounce = Task {
                    try? await Task.sleep(for: .seconds(4))      // let the browser finish writing the file
                    guard !Task.isCancelled else { return }
                    self.refreshDownloads()
                }
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        downloadsWatcher = source
    }

    /// What a file in Downloads turned out to be, so it is opened once and not at every launch:
    /// whether it reads as a statement, and the fingerprint of its contents. Good for as long as
    /// the file's size and date stay the same.
    private struct Seen: Codable {
        var stamp: String
        var isStatement: Bool
        var hash: String?
    }

    nonisolated private static func scanDownloads(excluding known: Set<String>, memory: URL) -> [URL] {
        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first,
              let items = try? FileManager.default.contentsOfDirectory(
                at: downloads, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles])
        else { return [] }
        let cutoff = Date.now.addingTimeInterval(-60 * 24 * 3600)
        let before = (try? Data(contentsOf: memory)).flatMap { try? JSONDecoder().decode([String: Seen].self, from: $0) } ?? [:]
        var after: [String: Seen] = [:]
        var found: [(URL, Date)] = []
        for url in items {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let date = values?.contentModificationDate ?? .distantPast
            guard date > cutoff else { continue }
            let kind = url.pathExtension.lowercased()
            guard ["csv", "ofx", "qfx", "qbo", "xlsx", "pdf"].contains(kind) else { continue }
            let stamp = "\(values?.fileSize ?? -1)|\(date.timeIntervalSince1970)"
            var seen = before[url.lastPathComponent].flatMap { $0.stamp == stamp ? $0 : nil }
            if seen == nil {
                // Judge PDFs by their first page, not their name: Amex calls them "2026-11-03.pdf",
                // and a "closing-statement.pdf" from a home purchase isn't a bank statement.
                let isStatement = kind == "pdf" ? PDFStatement.looksLikeStatement(url) : true
                seen = Seen(stamp: stamp, isStatement: isStatement, hash: isStatement ? (try? Data(contentsOf: url)).map(hash) : nil)
            }
            after[url.lastPathComponent] = seen
            if let seen, seen.isStatement, let hash = seen.hash, !known.contains(hash) { found.append((url, date)) }
        }
        if let data = try? JSONEncoder().encode(after) { try? data.write(to: memory, options: .atomic) }
        return found.sorted { $0.1 > $1.1 }.prefix(60).map(\.0)
    }

    func dismissDownload(_ url: URL) {
        withAnimation { downloadCandidates.removeAll { $0 == url } }
        downloadPreviews[url] = nil
        Task {
            let digest = await Task.detached(priority: .utility) { (try? Data(contentsOf: url)).map(Self.hash) }.value
            if let digest {
                library.dismissedDownloads.insert(digest)
                savedOnly()
            }
        }
    }

    func importAllDownloads() {
        importFiles(downloadCandidates)
    }
}
