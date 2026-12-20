import SwiftUI

/// Changes made by hand: categories, payees, notes, and the person's own categories.
extension BudgetStore {
    // MARK: - Changing categories by hand

    /// - wholePlace: true changes every charge from that place, now and in future (the usual case).
    func setCategory(_ category: Category, for ids: Set<UUID>, wholePlace: Bool) {
        let chosen = transactions(withIDs: ids)
        guard !chosen.isEmpty else { return }
        if wholePlace {
            let chosenNames = Set(chosen.map(\.merchant))
            let keys = Set(chosen.map(\.merchantKey)).union(library.merchants.filter { chosenNames.contains($0.value.name) }.keys)
            let prevMerchants = Dictionary(uniqueKeysWithValues: keys.compactMap { k in library.merchants[k].map { (k, $0) } })
            var prevOverrides: [(UUID, Category?)] = []
            for key in keys {
                library.merchants[key]?.category = category
                library.merchants[key]?.source = .user
                library.merchants[key]?.confirmed = true
            }
            for i in library.entries.indices where keys.contains(library.entries[i].merchantKey) {
                if library.entries[i].override != nil {
                    prevOverrides.append((library.entries[i].id, library.entries[i].override))
                    library.entries[i].override = nil
                }
            }
            let name = chosenNames.count == 1 ? chosen[0].merchant : "\(chosenNames.count) payees"
            let overrideMap = Dictionary(uniqueKeysWithValues: prevOverrides)
            showToast("\(name) is now \(category.displayName), every time.", symbol: category.symbol) { [weak self] in
                guard let self else { return }
                for (k, info) in prevMerchants { self.library.merchants[k] = info }
                if !overrideMap.isEmpty {
                    for i in self.library.entries.indices where overrideMap[self.library.entries[i].id] != nil {
                        self.library.entries[i].override = overrideMap[self.library.entries[i].id] ?? nil
                    }
                }
                withAnimation(.snappy) { self.changed() }
            }
            learnFromCorrection()
        } else {
            var prevOverrides: [UUID: Category?] = [:]
            for i in library.entries.indices where ids.contains(library.entries[i].id) {
                prevOverrides[library.entries[i].id] = library.entries[i].override
                library.entries[i].override = category
            }
            showToast(ids.count == 1 ? "Just this one is now \(category.displayName)." : "\(ids.count) charges are now \(category.displayName).",
                      symbol: category.symbol) { [weak self] in
                guard let self else { return }
                for i in self.library.entries.indices where prevOverrides.keys.contains(self.library.entries[i].id) {
                    self.library.entries[i].override = prevOverrides[self.library.entries[i].id] ?? nil
                }
                withAnimation(.snappy) { self.changed() }
            }
        }
        withAnimation(.snappy) { changed() }
    }

    func setCategory(_ category: Category, forPlace key: String) {
        guard library.merchants[key] != nil else { return }
        library.merchants[key]?.category = category
        library.merchants[key]?.source = .user
        library.merchants[key]?.confirmed = true
        for i in library.entries.indices where library.entries[i].merchantKey == key { library.entries[i].override = nil }
        withAnimation(.snappy) { changed() }
        learnFromCorrection()
    }

    /// The person just taught the app something. A few seconds later (in case they are changing several),
    /// the model takes another look at its remaining guesses with his choices as fresh examples.
    private func learnFromCorrection() {
        guard CloudAI.isEnabled else { return }
        relearnTask?.cancel()
        relearnTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            let guesses = library.merchants.filter { !$0.value.confirmed && $0.value.source == .cloudGuess }.map(\.key)
            guard !guesses.isEmpty else { return }
            relearnKeys.formUnion(guesses)
            cloudAttempted.subtract(guesses)
            await sortRemaining()
        }
    }

    /// "Looks right": keeps the AI's guess and stops asking about it.
    func confirm(_ keys: [String], announce: Bool = false) {
        let changedKeys = keys.filter { library.merchants[$0]?.category != nil && library.merchants[$0]?.confirmed == false }
        guard !changedKeys.isEmpty else { return }
        for key in changedKeys { library.merchants[key]?.confirmed = true }
        withAnimation(.snappy) { changed() }
        if announce {
            showToast(changedKeys.count == 1 ? "Confirmed 1 payee." : "Confirmed \(changedKeys.count) payees.", symbol: "checkmark.seal.fill") { [weak self] in
                guard let self else { return }
                for key in changedKeys { self.library.merchants[key]?.confirmed = false }
                withAnimation(.snappy) { self.changed() }
            }
        }
    }

    /// What the person wrote about a place, if anything.
    func note(forPlace name: String) -> String {
        library.merchants.values.first { $0.name == name && !($0.note ?? "").isEmpty }?.note ?? ""
    }

    /// Saves a note about a place. If the place is still a guess, the note is the person saying
    /// what it is, so it is acted on; either way the estimate of what's coming is worked out again.
    func setNote(_ text: String, forPlace name: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard note(forPlace: name) != trimmed else { return }
        let keys = library.merchants.filter { $0.value.name == name }.map(\.key)
        for key in keys { library.merchants[key]?.note = trimmed.isEmpty ? nil : trimmed }
        changed()
        if !trimmed.isEmpty, CloudAI.isEnabled, let guess = keys.first(where: { library.merchants[$0]?.confirmed == false }) {
            Task { await explain(guess, said: trimmed) }
        }
    }

    /// Every note the person has written, about places and about single charges: what the model
    /// should know before it answers a question or estimates what's coming.
    func allNotes(limit: Int = 40) -> [String] {
        var lines: [String] = []
        var seen: Set<String> = []
        for info in library.merchants.values {
            if let note = info.note, !note.isEmpty, seen.insert(info.name).inserted { lines.append("\(info.name): \(Redactor.scrub(note))") }
        }
        for t in transactions.reversed() {
            if let note = t.note, !note.isEmpty {
                lines.append("\(t.merchant), \(DateParsing.iso.string(from: t.date)), \(Money.format(t.amount)): \(Redactor.scrub(note))")
            }
            if lines.count >= limit { break }
        }
        return Array(lines.prefix(limit))
    }


    /// "It was my accountant, for tax prep": in one step, files the place where that belongs (making
    /// a category if none fits), gives it a name that says what it is, and keeps the words as a note.
    /// Returns false if it couldn't be worked out, so the caller can fall back to the category menu.
    @discardableResult
    func explain(_ key: String, said text: String, stampAllCharges: Bool = true) async -> Bool {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty, let info = library.merchants[key], !explaining.contains(key) else { return false }
        let oldName = info.name
        // The words are kept either way (on the place note, and optionally on blank charges when called from a place explainer).
        if stampAllCharges {
            for i in library.entries.indices where library.entries[i].merchantKey == key && (library.entries[i].note ?? "").isEmpty {
                library.entries[i].note = said
            }
            changed()
        }
        guard CloudAI.isEnabled else { return false }
        explaining.insert(key)
        defer { explaining.remove(key) }
        let amounts = library.entries.filter { $0.merchantKey == key }.map(\.amount)
        let typical = amounts.isEmpty ? 0 : amounts.reduce(0, +) / Double(amounts.count)
        guard let verdict = await Explainer.decide(statementText: info.sample, currentName: info.name, amount: typical, said: said) else { return false }
        // Re-verify after awaiting: if the person manually edited, confirmed, or removed the payee while waiting, respect their edit.
        guard let current = library.merchants[key], !current.confirmed, current.source != .user else { return false }
        var category = Category.pickable.first { $0.rawValue.caseInsensitiveCompare(verdict.category) == .orderedSame }
        var made = false
        if category == nil {
            let symbol = verdict.symbol.flatMap { CustomCategory.symbols.contains($0) ? $0 : nil } ?? "tag.fill"
            let color = CustomCategory.palette[(customCategories.count * 5 + 3) % CustomCategory.palette.count].name
            category = saveCategory(CustomCategory(name: verdict.category, symbol: symbol, color: color))
            made = category != nil
        }
        guard let category else { return false }
        library.merchants[key]?.name = verdict.name
        library.merchants[key]?.category = category
        library.merchants[key]?.source = .user
        library.merchants[key]?.confirmed = true
        if oldName != verdict.name { placeRenamed(from: oldName, to: verdict.name) }
        withAnimation(.snappy) { changed() }
        learnFromCorrection()
        showToast(made ? "Filed \(verdict.name) under a new category, \(category.displayName)." : "Filed \(verdict.name) under \(category.displayName).",
                  symbol: "checkmark.circle.fill")
        return true
    }

    /// Returns places to the Double-Check list (used by the test pictures, which confirm everything briefly).
    func unconfirm(_ keys: [String]) {
        for key in keys where library.merchants[key]?.source != .user { library.merchants[key]?.confirmed = false }
        changed()
    }

    func renamePlace(_ key: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, library.merchants[key] != nil, library.merchants[key]?.name != trimmed else { return }
        library.merchants[key]?.name = trimmed
        // A name the person chose is theirs: nothing automatic renames, re-files or folds this payee afterwards.
        // (One with no category yet is left for the sorter, which only files what the person has not.)
        if library.merchants[key]?.category != nil { library.merchants[key]?.source = .user; library.merchants[key]?.confirmed = true }
        changed()
    }

    func place(_ key: String) -> MerchantInfo? { library.merchants[key] }

    /// One charge that isn't what the rest of its group is (a wire among wires, a check among checks):
    /// it becomes its own payee, with the name and category the person gives it. The others stay put.
    func setPayee(of id: Transaction.ID, name: String, category: Category?) {
        guard let info = moveToOwnPayee([id], name: name, category: category)?.info else { return }
        showToast("That one is now \(info.name)\(info.category.map { ", filed under \($0.displayName)" } ?? ""). The rest are unchanged.", symbol: "person.crop.circle.badge.checkmark")
    }

    /// One way a payee is written turns out to be someone else (a hotel gathered under a streaming
    /// service of the same name). Every charge written that way moves to its own payee, and so does
    /// any that arrives later. Charges on accounts kept apart count too: they are still read and named.
    func separate(spelling: String, from payee: String, as name: String, category: Category?) {
        let ids = Set((transactions + setApart).filter { $0.merchant == payee && MerchantResolver.spelling($0.description) == spelling }.map(\.id))
        guard let moved = moveToOwnPayee(ids, name: name, category: category) else { return }
        library.spellings = (library.spellings ?? [:]).merging([spelling.uppercased(): moved.key]) { _, new in new }
        changed()
        showToast("\(ids.count == 1 ? "1 charge is" : "\(ids.count) charges are") now \(moved.info.name). Lines written that way will go there from now on.", symbol: "arrow.triangle.branch")
    }

    /// Moves charges out of whatever payee they were gathered under into one of their own.
    /// A name that is already a payee joins that payee, and takes its category unless one is given.
    private func moveToOwnPayee(_ ids: Set<Transaction.ID>, name: String, category: Category?) -> (key: String, info: MerchantInfo)? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let indices = library.entries.indices.filter { ids.contains(library.entries[$0].id) }
        guard !trimmed.isEmpty, let first = indices.first else { return nil }
        let entry = library.entries[first]
        let old = library.merchants[entry.merchantKey]
        let existing = library.merchants.first { $0.value.name.caseInsensitiveCompare(trimmed) == .orderedSame && $0.key != entry.merchantKey }?.value
        let key = "own:" + UUID().uuidString
        let resolvedCategory = category ?? existing?.category ?? old?.category
        var info = MerchantInfo(name: existing?.name ?? trimmed, category: resolvedCategory,
                                source: resolvedCategory != nil ? .user : .generic, confirmed: resolvedCategory != nil, sample: entry.description)
        info.domain = existing?.domain
        library.merchants[key] = info
        for i in indices {
            library.entries[i].merchantKey = key
            library.entries[i].override = nil
        }
        pruneUnusedPlaces()
        withAnimation(.snappy) { changed() }
        return (key, info)
    }

    /// Saves what the person remembers about one charge. Only triggers place-wide explanation when
    /// this charge is the sole entry at an unconfirmed payee (never overwrites sibling charges' notes).
    func setNote(_ text: String, for id: Transaction.ID) {
        guard let i = library.entries.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (library.entries[i].note ?? "") != trimmed else { return }
        library.entries[i].note = trimmed.isEmpty ? nil : trimmed
        let key = library.entries[i].merchantKey
        changed()
        let entryCount = library.entries.reduce(0) { $0 + ($1.merchantKey == key ? 1 : 0) }
        if !trimmed.isEmpty, entryCount == 1, library.merchants[key]?.confirmed == false, CloudAI.isEnabled {
            Task { await explain(key, said: trimmed, stampAllCharges: false) }
        }
    }

    func transactions(matching f: TransactionFilter) -> [Transaction] {
        var list = transactions
        if let c = f.category { list = list.filter { $0.category == c } }
        if let m = f.month { list = list.filter { $0.month == m } }
        if let a = f.accountID { list = list.filter { $0.accountID == a } }
        if let o = f.owner { list = list.filter { matchesOwner($0.accountID, o) } }
        if let k = f.merchantKey { list = list.filter { $0.merchantKey == k } }
        if let name = f.merchant { list = list.filter { $0.merchant == name } }
        if let s = f.storyID {
            guard let story = stories.first(where: { $0.id == s }) else { return [] }
            let ids = Set(story.entryIDs)
            list = list.filter { ids.contains($0.id) }
        }
        if let ids = f.ids { list = list.filter { ids.contains($0.id) } }
        if f.needsCheck { list = list.filter(\.needsCheck) }
        return list
    }

    /// Opens the page for one place: everything ever spent there.
    /// A charge from this same day in an earlier year, worth being reminded of: the largest that
    /// wasn't a bill or a subscription.
    /// A payee that is only the bank's word for how money moved ("ACH Debit", "Wire Transfer", "Check 1042"):
    /// nothing anyone remembers, and nothing to draw a picture of.
    nonisolated static func isBankWords(_ payee: String) -> Bool {
        let words = Set(payee.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        let bank: Set<String> = ["ach", "debit", "credit", "transfer", "wire", "withdrawal", "deposit", "payment", "check", "atm", "fee", "unknown", "online", "electronic", "bank", "misc", "miscellaneous"]
        return !words.isEmpty && words.isSubset(of: bank)
    }

    func onThisDay(_ today: Date = .now) -> (years: Int, charge: Transaction)? {
        // Asked on every draw of the Overview: worked out once a day. (Kept as a list: the cache cannot keep a "none".)
        let kept: [Transaction] = cached("on-this-day|\(DateParsing.iso.string(from: today))") { remembered(today).map { [$0.charge] } ?? [] }
        return kept.first.map { (Calendar.current.component(.year, from: today) - Calendar.current.component(.year, from: $0.date), $0) }
    }

    private func remembered(_ today: Date) -> (years: Int, charge: Transaction)? {
        let cal = Calendar.current
        let now = cal.dateComponents([.year, .month, .day], from: today)
        guard let thisYear = now.year, let thisMonth = now.month, let thisDay = now.day else { return nil }
        let routine = Set(subscriptions().map(\.merchant))
        var best: (years: Int, charge: Transaction)?
        for m in months where m.month == thisMonth && m.year < thisYear {
            for t in spending(in: m) where t.amount >= 15 && ![Category.home, .bills, .fees].contains(t.category) {
                guard cal.component(.day, from: t.date) == thisDay,
                      !routine.contains(t.merchant), !Self.isBankWords(t.merchant) else { continue }
                if best == nil || t.amount > best!.charge.amount { best = (thisYear - m.year, t) }
            }
        }
        return best
    }

    /// Two names for one business: everything filed under `other` becomes part of `name` from now on.
    func combinePlaces(_ other: String, into name: String) {
        let target = library.merchants.values.first { $0.name == name }
        var moved = 0
        for (key, info) in library.merchants where info.name == other {
            library.merchants[key]?.name = name
            if let category = target?.category { library.merchants[key]?.category = category }
            library.merchants[key]?.domain = target?.domain ?? info.domain
            library.merchants[key]?.source = .user
            library.merchants[key]?.confirmed = true
            moved += 1
        }
        guard moved > 0 else { return }
        withAnimation(.snappy) { changed() }
        showToast("“\(other)” is now part of \(name).", symbol: "checkmark.circle.fill")
    }

    // MARK: - Your own categories

    var customCategories: [CustomCategory] { library.customCategories ?? [] }

    /// Opens the "New Category" sheet; `then` gets the new category (e.g. to apply it right away).
    func newCategory(then: @escaping (Category) -> Void = { _ in }) {
        categoryEditor = CategoryEditorRequest(editing: nil, then: then)
    }

    func isCategoryNameTaken(_ name: String, except id: UUID? = nil) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        if Category.allCases.contains(where: { $0.isBuiltIn && ($0.rawValue.lowercased() == n || $0.displayName.lowercased() == n) }) { return true }
        return customCategories.contains { $0.id != id && $0.name.lowercased() == n }
    }

    /// Creates a category, or updates one (renaming moves everything filed under the old name).
    @discardableResult
    func saveCategory(_ category: CustomCategory) -> Category? {
        var c = category
        c.name = c.name.trimmingCharacters(in: .whitespaces)
        guard !c.name.isEmpty, !isCategoryNameTaken(c.name, except: c.id) else { return nil }
        var list = customCategories
        if let i = list.firstIndex(where: { $0.id == c.id }) {
            let old = Category(list[i].name)
            list[i] = c
            if old.rawValue != c.name {
                refile(from: old, to: Category(c.name))
                if let amount = library.budgetOverrides?.removeValue(forKey: old.rawValue) {
                    library.budgetOverrides?[c.name] = amount
                }
                if transactionFilter.category == old { transactionFilter.category = Category(c.name) }
            }
        } else {
            list.append(c)
        }
        library.customCategories = list
        CustomCategories.set(list)
        cloudAttempted.removeAll()   // the model may now have a better home for unsorted places
        withAnimation(.snappy) { changed() }
        return Category(c.name)
    }

    /// Deletes a custom category; anything filed there goes to "Other".
    func deleteCategory(_ category: CustomCategory) {
        refile(from: Category(category.name), to: .other)
        library.budgetOverrides?.removeValue(forKey: category.name)
        if library.budgetOverrides?.isEmpty == true { library.budgetOverrides = nil }
        let list = customCategories.filter { $0.id != category.id }
        library.customCategories = list
        CustomCategories.set(list)
        if transactionFilter.category == Category(category.name) { transactionFilter.category = nil }
        withAnimation(.snappy) { changed() }
        showToast("Deleted \(category.name). Its charges moved to Other.", symbol: "trash.fill")
    }

    private func refile(from old: Category, to new: Category) {
        for key in library.merchants.keys where library.merchants[key]?.category == old { library.merchants[key]?.category = new }
        for i in library.entries.indices where library.entries[i].override == old { library.entries[i].override = new }
    }

    /// Marks or unmarks a single charge as a one-off expense (excluded from Steady Burn on Means, still counted in total spending).
    func setOneOff(_ id: UUID, to value: Bool) {
        guard let i = library.entries.firstIndex(where: { $0.id == id }) else { return }
        let previous = library.entries[i].oneOff == true
        guard previous != value else { return }
        library.entries[i].oneOff = value ? true : nil
        changed()
        showToast(value ? "Marked as one-off (excluded from Steady Burn)" : "Included in Steady Burn again",
                  symbol: value ? "sparkles" : "arrow.uturn.backward") { [weak self] in
            self?.setOneOff(id, to: previous)
        }
    }

    // MARK: - Charge Detective & Inline AI Research

    /// Local offline clues (equal-and-opposite transfers, refunds, Amazon orders, trips) for one transaction.
    func clues(for charge: Transaction) -> [ChargeDetective.Clue] {
        cached("clues-tx|\(charge.id.uuidString)") {
            ChargeDetective.clues(for: charge, in: transactions, stories: stories, orders: orderRows)
        }
    }

    /// Local offline clues aggregated across a payee's charges (for Double-Check rows).
    func clues(forKey key: String) -> [ChargeDetective.Clue] {
        cached("clues-key|\(key)") {
            ChargeDetective.clues(for: charges(withKey: key), in: transactions, stories: stories, orders: orderRows)
        }
    }

    /// Marks two matched equal-and-opposite transactions as `Payments & Transfers` in one click (with Undo).
    /// Uses a per-charge override when a payee has other unrelated charges, or files the whole payee when it's a single transfer payee.
    func markAsTransferPair(_ a: Transaction, _ b: Transaction) {
        let prevOverrides: [(UUID, Category?)] = [a.id, b.id].compactMap { id in
            library.entries.first(where: { $0.id == id }).map { (id, $0.override) }
        }
        let prevMerchants: [(String, Category?, MerchantInfo.Source, Bool)] = Set([a.merchantKey, b.merchantKey]).compactMap { k in
            library.merchants[k].map { (k, $0.category, $0.source, $0.confirmed) }
        }

        for t in [a, b] {
            let siblings = charges(withKey: t.merchantKey)
            if siblings.count <= 1 {
                library.merchants[t.merchantKey]?.category = .transfer
                library.merchants[t.merchantKey]?.source = .user
                library.merchants[t.merchantKey]?.confirmed = true
                if let idx = library.entries.firstIndex(where: { $0.id == t.id }) {
                    library.entries[idx].override = nil
                }
            } else if let idx = library.entries.firstIndex(where: { $0.id == t.id }) {
                library.entries[idx].override = .transfer
            }
        }
        withAnimation(.snappy) { changed() }
        showToast("Marked both sides (\(Money.format(abs(a.amount)))) as Payments & Transfers.", symbol: "arrow.left.arrow.right") { [weak self] in
            guard let self else { return }
            for (id, prev) in prevOverrides {
                if let idx = self.library.entries.firstIndex(where: { $0.id == id }) {
                    self.library.entries[idx].override = prev
                }
            }
            for (k, cat, src, conf) in prevMerchants {
                self.library.merchants[k]?.category = cat
                self.library.merchants[k]?.source = src
                self.library.merchants[k]?.confirmed = conf
            }
            withAnimation(.snappy) { self.changed() }
        }
    }

    /// Researches a Double-Check payee inline with web search + redacted local clues.
    @discardableResult
    func investigate(key: String) async -> Investigator.Finding? {
        guard CloudAI.isEnabled, let info = library.merchants[key], !investigating.contains(key) else { return nil }
        investigating.insert(key)
        defer { investigating.remove(key) }
        let list = charges(withKey: key)
        let localClues = ChargeDetective.promptClues(for: clues(forKey: key))
        let nearby = list.first.map { ChargeDetective.nearbyContext(for: $0, in: transactions) } ?? []
        let formatted = list.prefix(6).map { "\(DateParsing.iso.string(from: $0.date)) \(Money.format(abs($0.amount))) \($0.amount < 0 ? "in" : "out")" }
        guard let finding = await Investigator.research(
            name: info.name,
            statementText: info.sample,
            account: list.first?.account ?? "",
            charges: formatted,
            clues: localClues,
            nearby: nearby,
            notes: allNotes(limit: 15)
        ) else { return nil }
        investigations[key] = finding
        return finding
    }

    /// Researches a single transaction inline (from TransactionInspector) with web search + local clues.
    @discardableResult
    func investigate(charge: Transaction) async -> Investigator.Finding? {
        let token = charge.id.uuidString
        guard CloudAI.isEnabled, !investigating.contains(token) else { return nil }
        investigating.insert(token)
        defer { investigating.remove(token) }
        let localClues = ChargeDetective.promptClues(for: clues(for: charge))
        let nearby = ChargeDetective.nearbyContext(for: charge, in: transactions)
        let line = "\(DateParsing.iso.string(from: charge.date)) \(Money.format(abs(charge.amount))) \(charge.amount < 0 ? "in" : "out")"
        guard let finding = await Investigator.research(
            name: charge.merchant,
            statementText: charge.description,
            account: charge.account,
            charges: [line],
            clues: localClues,
            nearby: nearby,
            notes: allNotes(limit: 15)
        ) else { return nil }
        investigations[token] = finding
        return finding
    }

    /// Applies an AI Investigator finding to a whole payee (renaming if improved, filing category, confirming).
    func applyInvestigation(_ finding: Investigator.Finding, toKey key: String) {
        guard let info = library.merchants[key] else { return }
        let oldName = info.name
        if let newName = finding.suggestedName, !newName.isEmpty, newName != oldName {
            library.merchants[key]?.name = newName
            placeRenamed(from: oldName, to: newName)
        }
        if let cat = finding.suggestedCategory {
            library.merchants[key]?.category = cat
            library.merchants[key]?.source = .user
            library.merchants[key]?.confirmed = true
        }
        investigations[key] = nil
        withAnimation(.snappy) { changed() }
        learnFromCorrection()
        let finalName = library.merchants[key]?.name ?? oldName
        let finalCat = finding.suggestedCategory?.displayName ?? info.category?.displayName ?? "sorted"
        showToast("Filed \(finalName) under \(finalCat).", symbol: "checkmark.circle.fill")
    }

    /// Applies an AI Investigator finding to a single transaction (override if payee has other charges, or whole payee if solo).
    func applyInvestigation(_ finding: Investigator.Finding, toCharge charge: Transaction) {
        let siblings = charges(withKey: charge.merchantKey)
        if siblings.count <= 1 {
            applyInvestigation(finding, toKey: charge.merchantKey)
        } else if let cat = finding.suggestedCategory {
            setCategory(cat, for: [charge.id], wholePlace: false)
        }
        investigations[charge.id.uuidString] = nil
    }

    /// All-time totals per category, for the Categories screen.
    func categorySummary() -> [(category: Category, total: Double, count: Int)] {
        let groups = Dictionary(grouping: transactions, by: \.category)
        return Category.allCases.map { c in
            let list = groups[c] ?? []
            return (c, list.reduce(0) { $0 + abs($1.amount) * ($1.amount < 0 && c.isSpending ? -1 : 1) }, list.count)
        }
    }
}
