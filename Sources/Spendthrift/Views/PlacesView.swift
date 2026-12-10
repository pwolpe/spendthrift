import SwiftUI

/// Every payee money went to, with a box to find one by name: "barrys", "pastis".
/// Click a payee for everything ever spent there.
extension BudgetStore {
    /// Each payee in a few words ("Tuesdays, mostly"), for those the dates say something about.
    /// One pass over the charges, kept until the library changes.
    func payeeSketches() -> [String: String] {
        cached("payee-sketches") {
            guard let asOf = transactions.last?.date else { return [:] }
            var trip: [UUID: String] = [:]
            for story in stories { for id in story.entryIDs { trip[id] = story.name } }
            var days: [String: [Date]] = [:], trips: [String: [String?]] = [:]
            for t in transactions where t.amount > 0 && !t.isTransfer {
                days[t.merchant, default: []].append(t.date)
                trips[t.merchant, default: []].append(trip[t.id])
            }
            var out: [String: String] = [:]
            for (name, list) in days where list.count >= 2 {
                if let line = PayeeSketch.line(days: list, trips: trips[name] ?? [], asOf: asOf) { out[name] = line }
            }
            return out
        }
    }
}

struct PlacesView: View {
    @Environment(BudgetStore.self) private var store
    /// False when rendered for a test snapshot.
    var scrolls = true

    enum Span: String, CaseIterable, Identifiable {
        case all = "All Time", year = "This Year", last12 = "Last 12 Months"
        var id: String { rawValue }
    }

    struct Place: Identifiable {
        var id: String { name }
        let name: String
        let category: Category
        var total = 0.0
        var visits = 0
        var last = Date.distantPast
        var first = Date.distantFuture
        var squeezedName = ""
        /// The name and every way statements spell it, squeezed to letters and digits for matching.
        var haystack = ""
    }

    /// Letters and digits only, so "barrys" finds "Barry's" and "wholefoods" finds "Whole Foods".
    nonisolated static func squeeze(_ text: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count)
        for b in text.utf8 {
            if b >= 128 {
                return String(text.lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter || $0.isNumber })
            }
            if b >= 65 && b <= 90 { bytes.append(b + 32) }
            else if (b >= 97 && b <= 122) || (b >= 48 && b <= 57) { bytes.append(b) }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func allPlacesInSpan() -> [Place] {
        store.cached("places|\(store.placeSpan.rawValue)") {
            let latest = store.months.last ?? Month(date: .now)
            let from: Month? = switch store.placeSpan {
            case .all: nil
            case .year: Month(year: latest.year, month: 1)
            case .last12: latest.adding(-11)
            }
            var byName: [String: Place] = [:]
            var spellings: [String: Set<String>] = [:]
            for t in store.transactions where !t.isTransfer {
                if let from, t.month < from { continue }
                var place = byName[t.merchant] ?? Place(name: t.merchant, category: t.category)
                place.total += t.amount
                place.visits += 1
                place.last = max(place.last, t.date)
                place.first = min(place.first, t.date)
                byName[t.merchant] = place
                spellings[t.merchant, default: []].insert(t.description)
            }
            return byName.values.map { place -> Place in
                var p = place
                let squeezed = Self.squeeze(place.name)
                p.squeezedName = squeezed
                p.haystack = squeezed + " " + (spellings[place.name] ?? []).map(Self.squeeze).joined(separator: " ")
                return p
            }
            .sorted { abs($0.total) > abs($1.total) }
        }
    }

    private func places(query: String) -> [Place] {
        let base = allPlacesInSpan()
        guard !query.isEmpty else { return base }
        // A name that starts with what was typed comes first; then the most money.
        return base.filter { $0.haystack.contains(query) }.sorted { a, b in
            let (pa, pb) = (a.squeezedName.hasPrefix(query), b.squeezedName.hasPrefix(query))
            if pa != pb { return pa }
            return abs(a.total) > abs(b.total)
        }
    }

    private static func when(_ place: Place) -> String {
        let f = Date.FormatStyle.dateTime.month(.abbreviated).year()
        let (a, b) = (place.first.formatted(f), place.last.formatted(f))
        return a == b ? "last in \(b)" : "\(a) to \(b)"
    }

    private func rows(_ places: ArraySlice<Place>) -> some View {
        let sketches = store.payeeSketches()
        return Card(padding: 8) {
            LazyVStack(spacing: 0) {
                ForEach(Array(places.enumerated()), id: \.element.id) { index, p in
                    if index > 0 { Divider().padding(.leading, 56) }
                    // What kind of payee it is, in a few words, when the dates say; else simply when.
                    PayeeLine(name: p.name, category: p.category,
                              detail: "\(p.category.displayName) · \(p.visits == 1 ? "once" : "\(p.visits) times") · \(sketches[p.name] ?? Self.when(p))",
                              amount: abs(p.total), iconSize: 36,
                              amountFont: Theme.mono(14, .semibold), amountColor: p.total < 0 ? Theme.good : .primary,
                              help: "Open \(p.name): every charge, by month") { store.showPlace(p.name) }
                }
            }
        }
    }

    var body: some View {
        @Bindable var store = store
        let finding = !store.placeSearch.trimmingCharacters(in: .whitespaces).isEmpty
        let query = Self.squeeze(store.placeSearch)
        let list = places(query: query)
        // A name that matches is the answer. A payee found only by how a statement spells it
        // ("amzn.com/bill" for "bill") is listed after, and kept out of the sum.
        let named = finding ? list.filter { $0.squeezedName.contains(query) } : list
        let spelled = finding ? list.filter { !$0.squeezedName.contains(query) } : []
        let counted = named.isEmpty ? spelled : named
        MaybeScroll(scrolls: scrolls) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Payees").font(.system(size: 30, weight: .bold, design: .serif))
                    Text("Everyone and everything you paid. Type a name to see what you spent.")
                        .font(.title3).foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    SearchField(prompt: "Find a payee: Pastis, Barry's, Amazon…", text: $store.placeSearch, autofocus: true) {
                        if let first = counted.first { store.showPlace(first.name) }
                    }
                    Picker("When", selection: $store.placeSpan) {
                        ForEach(Span.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                if !finding { TidyCard() }
                if list.isEmpty {
                    EmptyState(title: "No payee by that name",
                             message: "Nothing matches “\(store.placeSearch)”\(store.placeSpan == .all ? "" : " in \(store.placeSpan.rawValue.lowercased())"). Try part of the name, or how it's spelled on your statement.",
                             art: "nothing")
                } else {
                    if finding {
                        let visits = counted.reduce(0) { $0 + $1.visits }
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(counted.count == 1 ? "1 payee" : "\(counted.count) payees") · \(visits == 1 ? "1 charge" : "\(visits) charges")")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(Money.format(abs(counted.reduce(0) { $0 + $1.total }))).font(Theme.mono(15, .bold))
                        }
                        .font(.callout)
                        .padding(.horizontal, 14)
                    }
                    rows(counted.prefix(300))
                    if !named.isEmpty, !spelled.isEmpty {
                        Text("Also found in how statements spell these").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.top, 6)
                        rows(spelled.prefix(100))
                    }
                    if list.count > 300, !finding {
                        Text("Showing the 300 biggest of \(list.count) payees. Type a name to find any of the rest.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Payees")
        .navigationSubtitle(list.count == 1 ? "1 payee" : "\(list.count) payees")
    }
}
