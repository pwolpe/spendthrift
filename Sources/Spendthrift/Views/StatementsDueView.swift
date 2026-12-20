import SwiftUI

// MARK: - Statements to download: what the banks have ready, and the way to each one

private extension Date {
    var shortDay: String { formatted(.dateTime.month(.abbreviated).day()) }
}

extension StatementSchedule.Due {
    /// "Closed Nov 25, ready to download", "Closes Jan 6, ready about Jan 8".
    var status: String {
        let about = estimated ? "about " : ""
        switch state {
        case .ready:
            if missing.count == 1, let one = missing.first { return "Closed \(about)\(one.shortDay), ready to download" }
            return "\(missing.count) statements ready: " + missing.map(\.shortDay).joined(separator: ", ")
        case .inDownloads: return "In your Downloads, waiting to be added"
        case .notYet: return "Closes \(about)\(upcoming.shortDay), ready about \(readyOn.shortDay)"
        case .quiet: return "Nothing since \(lastHere.formatted(.dateTime.month(.abbreviated).year()))"
        }
    }
}

/// One account: where its statement stands, and the button to the bank's page.
struct DueRow: View {
    @Environment(BudgetStore.self) private var store
    let due: StatementSchedule.Due
    /// Shown as added during this check-in (its newest statement arrived).
    var added = false
    /// Put off for this check-in.
    var later = false
    var onLater: (() -> Void)? = nil
    @State private var editing = false
    @State private var linkText = ""
    @State private var refused = false

    private var symbol: (name: String, color: Color) {
        if added { return ("checkmark.circle.fill", Theme.good) }
        switch due.state {
        case .ready: return later ? ("clock", .secondary) : ("arrow.down.circle", Theme.caution)
        case .inDownloads: return ("tray.and.arrow.down.fill", Theme.accent)
        case .notYet: return ("calendar", .secondary)
        case .quiet: return ("moon.zzz", .secondary)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol.name).font(.title3).foregroundStyle(symbol.color).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(due.account).font(.body.weight(.medium)).lineLimit(1)
                Text(added ? "Added" : later ? "Later: not posted yet" : due.status)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if due.state == .ready, !added, !later, let onLater {
                Button("Later", action: onLater).buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help("The bank hasn't posted it yet: skip it for this check-in")
            }
            if store.statementsLink(due.accountID) != nil {
                Button { store.openStatementsLink(due.accountID) } label: { Label("Go to Bank", systemImage: "arrow.up.forward.app") }
                    .buttonStyle(.bordered)
                    .help("Open the page where this account's statements are downloaded")
                    .contextMenu { Button("Change Link…") { startEditing() } }
            } else {
                Button("Add Link…") { startEditing() }.buttonStyle(.borderless)
                    .help("Where this account's statements are downloaded, so the next visit is one click")
            }
        }
        .padding(.vertical, 4)
        .opacity(due.state == .quiet || later ? 0.6 : 1)
        .popover(isPresented: $editing, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Where are \(due.account)'s statements?").font(.headline)
                Text("Paste the address of the bank page you download them from.").font(.caption).foregroundStyle(.secondary)
                TextField("chase.com/…", text: $linkText).textFieldStyle(.roundedBorder).frame(width: 320)
                    .onSubmit(save)
                if refused { Text("That doesn't look like a web address.").font(.caption).foregroundStyle(Theme.caution) }
                HStack {
                    if store.statementsLink(due.accountID) != nil {
                        Button("Forget Link", role: .destructive) { store.setStatementsLink(due.accountID, ""); editing = false }
                    }
                    Spacer()
                    Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("Save", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }
            }
            .padding(16)
        }
    }

    private func startEditing() {
        linkText = store.statementsLink(due.accountID)?.absoluteString ?? ""
        refused = false
        editing = true
    }

    private func save() {
        if store.setStatementsLink(due.accountID, linkText) { editing = false } else { refused = true }
    }
}

/// At the top of the Statements page: what to download now, and when the rest will be ready.
struct StatementsDueCard: View {
    @Environment(BudgetStore.self) private var store
    @State private var showsLater = false

    var body: some View {
        let due = store.statementsDue
        let waiting = due.filter(\.isWaiting)
        let ready = waiting.filter { $0.state == .ready }
        let inDownloads = waiting.filter { $0.state == .inDownloads }
        let readyCount = ready.reduce(0) { $0 + $1.missing.count }
        let downloadCount = inDownloads.reduce(0) { $0 + $1.missing.count }
        let upcoming = due.filter { $0.state == .notYet }
        let quiet = due.filter { $0.state == .quiet }
        if !due.isEmpty {
            let headline: String = {
                if readyCount > 0 { return readyCount == 1 ? "One statement to download" : "\(readyCount) statements to download" }
                if downloadCount > 0 { return downloadCount == 1 ? "One statement waiting in Downloads" : "\(downloadCount) statements waiting in Downloads" }
                if upcoming.isEmpty, !quiet.isEmpty { return "No recent statements on file" }
                return "You're caught up"
            }()
            let subtitle: String = {
                if !waiting.isEmpty {
                    return "Each bank posts a statement a couple of days after it closes. Anything you save to Downloads is noticed here."
                }
                if let next = upcoming.first {
                    return "Next: \(next.account), ready about \(next.readyOn.shortDay)."
                }
                if !quiet.isEmpty {
                    return "None of these accounts have a recent statement, so none are being tracked for monthly check-in."
                }
                return "Every account's newest statement is here."
            }()
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(headline).font(.headline)
                            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !waiting.isEmpty {
                            Button("Start Check-In") { store.showsCheckIn = true }.buttonStyle(.borderedProminent)
                        }
                    }
                    ForEach(waiting) { d in
                        DueRow(due: d)
                        if d.id != waiting.last?.id || !upcoming.isEmpty || !quiet.isEmpty { Divider() }
                    }
                    if !upcoming.isEmpty {
                        DisclosureGroup(isExpanded: $showsLater) {
                            ForEach(upcoming) { DueRow(due: $0) }
                            if !quiet.isEmpty {
                                Text("No statement in a while, so not asked for: " + quiet.map(\.account).joined(separator: ", ") + ".")
                                    .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                            }
                        } label: {
                            Text(upcoming.count == 1 ? "1 more, not ready yet" : "\(upcoming.count) more, not ready yet")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    } else if !quiet.isEmpty {
                        Text("No statement in a while, so not asked for: " + quiet.map(\.account).joined(separator: ", ") + ".")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// On the Overview: statements are ready, and the way into the check-in.
struct StatementsDueBanner: View {
    @Environment(BudgetStore.self) private var store

    var body: some View {
        let waiting = store.statementsDue.filter(\.isWaiting)
        let readyCount = waiting.filter { $0.state == .ready }.reduce(0) { $0 + $1.missing.count }
        let downloadCount = waiting.filter { $0.state == .inDownloads }.reduce(0) { $0 + $1.missing.count }
        let title: String = {
            if readyCount > 0 { return readyCount == 1 ? "A statement is ready to download" : "\(readyCount) statements are ready to download" }
            return downloadCount == 1 ? "A statement is waiting in Downloads" : "\(downloadCount) statements are waiting in Downloads"
        }()
        Button { store.showsCheckIn = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.doc.fill").font(.title3).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                    Text(waiting.prefix(3).map(\.account).joined(separator: ", ") + (waiting.count > 3 ? ", and \(waiting.count - 3) more." : "."))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text("Check In").font(.callout.weight(.medium)).foregroundStyle(.tint)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.accent.opacity(0.08), in: .rect(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The monthly pass: each ready statement in turn, ticked off as its file lands in Downloads, then added together.
struct CheckInSheet: View {
    @Environment(BudgetStore.self) private var store
    /// The accounts that were waiting when the check-in opened: they stay on the list once added, ticked.
    @State private var started: [UUID]? = nil
    @State private var later: Set<UUID> = []

    var body: some View {
        let due = store.statementsDue
        let byID = Dictionary(uniqueKeysWithValues: due.map { ($0.accountID, $0) })
        let rows = (started ?? due.filter(\.isWaiting).map(\.accountID)).compactMap { byID[$0] }
        let added = Set(rows.filter { !$0.isWaiting }.map(\.accountID))
        let toFetch = rows.filter { $0.state == .ready && !later.contains($0.accountID) }
        let arrived = store.downloadCandidates.filter { store.downloadPreviews[$0]?.accountID != nil }
        let unlinked = toFetch.filter { store.statementsLink($0.accountID) == nil }.count
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Statements Check-In").font(.system(size: 24, weight: .bold, design: .serif))
                Text(toFetch.isEmpty && arrived.isEmpty
                     ? (rows.isEmpty ? "Nothing is waiting: every statement the banks have posted is here." : "That's everything for now.")
                     : "Download each one from its bank. Each row ticks itself when the file lands in Downloads.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            // One row an account: a handful, so the sheet simply grows to hold them.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { d in
                    DueRow(due: d, added: added.contains(d.accountID), later: later.contains(d.accountID)) { later.insert(d.accountID) }
                    if d.id != rows.last?.id { Divider() }
                }
            }
            // Once all ready statements are caught up, close the loop with how the latest full month landed.
            if toFetch.isEmpty, arrived.isEmpty, let month = store.lastFullMonth {
                monthLandedSummary(month)
            }
            HStack {
                if toFetch.count > 1, unlinked < toFetch.count {
                    Button("Open All Banks") { for d in toFetch { store.openStatementsLink(d.accountID) } }
                        .help("Open every bank's statements page, each in its own tab")
                }
                Spacer()
                Button("Done") { store.showsCheckIn = false }.keyboardShortcut(.cancelAction)
                if !arrived.isEmpty {
                    Button(arrived.count == 1 ? "Add 1 Statement" : "Add \(arrived.count) Statements") { store.importFiles(arrived) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(store.isImporting)
                }
            }
        }
        .padding(24)
        .frame(width: 600)
        .onAppear {
            started = due.filter(\.isWaiting).map(\.accountID)
            later = []
            store.refreshDownloads()
        }
    }

    @ViewBuilder
    private func monthLandedSummary(_ month: Month) -> some View {
        let cf = CashFlowData(store: store, month: month)
        let means = store.meansAnalysis(for: cf)
        let why = store.changes(in: month)
        let hasComp = means.hasCompProfile && means.afterTaxCashComp > 0.5
        let benchmark = hasComp ? means.afterTaxCashComp : cf.income
        let gap = benchmark - cf.spending
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("HOW \(month.name.uppercased()) LANDED")
                    .font(Theme.mono(9.5, .bold)).tracking(1.1).foregroundStyle(.secondary)
                Spacer()
                Text(Money.format(cf.spending, cents: false))
                    .font(.headline.weight(.bold)).monospacedDigit()
            }
            if let why {
                Text(why.headline)
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if benchmark > 0.5 {
                let label = hasComp ? "monthly after-tax cash comp" : "earned pay"
                Text(gap >= 0
                     ? "+\(Money.format(gap, cents: false)) under \(label) (\(FlowHero.percent(gap / benchmark)) kept)."
                     : "\(Money.format(-gap, cents: false)) over \(label) for the month.")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(gap >= 0 ? Theme.good : Theme.caution)
            }
            HStack(spacing: 10) {
                Button("Open Means") {
                    store.showsCheckIn = false
                    store.go(to: .means)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("Open \(month.name) Overview") {
                    store.showsCheckIn = false
                    store.overviewShowsYear = false
                    store.overviewMonth = month
                    store.go(to: .overview)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.good.opacity(0.07), in: .rect(cornerRadius: 10, style: .continuous))
    }
}
