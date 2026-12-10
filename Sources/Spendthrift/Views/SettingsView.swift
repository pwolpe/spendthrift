import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Spendthrift → Settings…  The OpenRouter key, AI spend transparency, personal photos, and backups.
struct SettingsView: View {
    @Environment(BudgetStore.self) private var store
    @State private var status = CloudStatus.shared
    @State private var spend = CloudSpend.shared
    @State private var key = ""
    @State private var readsStatements = CloudAI.readsStatements
    @State private var looksUpPlaces = WebLookup.isOn
    @State private var addsAutomatically = BudgetStore.addsDownloadsAutomatically
    @State private var testing = false
    @State private var message: (text: String, good: Bool)?
    @State private var primaryName = DailyPicture.primaryName
    @State private var partnerName = DailyPicture.partnerName
    @State private var castRevision = 0

    var body: some View {
        let monthLines = spend.lines(days: 30)
        let monthCost = monthLines.reduce(0) { $0 + $1.tally.cost }
        let monthRequests = monthLines.reduce(0) { $0 + $1.tally.requests }
        let allCost = spend.lines(days: 100).reduce(0) { $0 + $1.tally.cost }
        let _ = castRevision

        ScrollView {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        Vignette(name: "v-settings", size: 68)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("The AI").font(.title2.weight(.bold))
                            Text("Spendthrift runs on AI models reached with your own OpenRouter key. They sort every payee, read statements in any layout, find your trips, answer questions and draw the pictures. Every figure is still added up on this Mac.")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                Section("OpenRouter key") {
                    if status.hasKey {
                        LabeledContent("Key") {
                            HStack {
                                Label("Saved on this Mac", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.good)
                                Spacer()
                                Button("Remove", role: .destructive) {
                                    CloudKey.delete(); status.refreshKey(); message = nil
                                }
                            }
                        }
                    } else {
                        SecureField("Paste the key here (it starts with sk-or-)", text: $key)
                            .onSubmit(save)
                        HStack {
                            Text("1. Open openrouter.ai/keys  ·  2. Add $5 credit  ·  3. Create key and paste here.")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Save", action: save)
                                .buttonStyle(.borderedProminent)
                                .disabled(key.trimmingCharacters(in: .whitespaces).count < 10 || testing)
                        }
                    }
                    if testing { ProgressView("Checking the key…").controlSize(.small) }
                    if let message {
                        Label(message.text, systemImage: message.good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(message.good ? Theme.good : Theme.caution)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if status.hasKey, let error = status.lastError {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.caution)
                    }
                }

                if status.hasKey {
                    Section("How it's used") {
                        Toggle("Read statements the app can't read by itself", isOn: $readsStatements)
                            .onChange(of: readsStatements) { CloudAI.readsStatements = readsStatements }
                        Toggle("Look up unfamiliar payees on the web", isOn: $looksUpPlaces)
                            .onChange(of: looksUpPlaces) { WebLookup.isOn = looksUpPlaces }
                            .help("Sends the statement text for payees the model couldn't identify to a web search. About 3 cents a payee, the biggest 40 per import.")
                        LabeledContent("AI cost, last 30 days") {
                            Text(monthRequests == 0 ? "$0.00" : "\(Money.format(monthCost)) (\(monthRequests.formatted()) \(monthRequests == 1 ? "request" : "requests"))")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        if allCost > monthCost + 0.005 {
                            LabeledContent("Last 100 days") {
                                Text(Money.format(allCost)).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        Button("Test Connection") { Task { await test(announce: true) } }
                            .disabled(testing)
                    }
                }

                Section("Daily pictures") {
                    Text("By default, daily daydreams star Tony and Paul. You can choose your own photo (and optionally a partner or friend) so new pictures star you instead.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        TextField("First person's name", text: $primaryName)
                            .onSubmit { DailyPicture.setCastNames(primary: primaryName, partner: partnerName) }
                        Button(DailyPicture.hasCustomPrimaryPhoto ? "Change Photo…" : "Choose Photo…") { pickPhoto(for: .primary) }
                        if DailyPicture.hasCustomPrimaryPhoto {
                            Button("Remove") { DailyPicture.clearCustomPhoto(for: .primary); castRevision += 1 }
                                .buttonStyle(.borderless).foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 10) {
                        TextField("Second person (optional)", text: $partnerName)
                            .onSubmit { DailyPicture.setCastNames(primary: primaryName, partner: partnerName) }
                        Button(DailyPicture.hasCustomPartnerPhoto ? "Change Photo…" : "Choose Photo…") { pickPhoto(for: .partner) }
                        if DailyPicture.hasCustomPartnerPhoto {
                            Button("Remove") { DailyPicture.clearCustomPhoto(for: .partner); castRevision += 1 }
                                .buttonStyle(.borderless).foregroundStyle(.secondary)
                        }
                    }
                    if DailyPicture.hasCustomCast || primaryName != "Tony" || partnerName != "Paul" {
                        Button("Reset to Tony & Paul") {
                            DailyPicture.resetCastToDefault()
                            primaryName = DailyPicture.primaryName
                            partnerName = DailyPicture.partnerName
                            castRevision += 1
                        }
                        .font(.callout)
                    }
                }
                .onDisappear { DailyPicture.setCastNames(primary: primaryName, partner: partnerName) }

                Section("Statements & backups") {
                    Toggle("Add statements for accounts already here without asking", isOn: $addsAutomatically)
                        .onChange(of: addsAutomatically) {
                            BudgetStore.addsDownloadsAutomatically = addsAutomatically
                            store.refreshDownloads()
                        }
                    Text("A statement you save from your bank's website waits on the Overview until you add it. With this on, one for an account you already have is added a few seconds later. Any statement can be removed later from the Statements page.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button("Save Backup to Desktop…") { store.backUpToDesktop() }
                        Button("Show Data in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.paths.libraryFile]) }
                    }
                }

                Section("What leaves this Mac") {
                    Text("• To sort a payee: the bank's text for it (like “TST*BLUE DOOR CAFE”), the typical amount, and how often it appears.\n• To read a statement: its text, with your name, address, email and account numbers blanked first.\n• To find trips and things worth noticing: your charges (payee, date, amount).\n• To answer a question or write a short note: the question, and the figures the app worked out for it.\n\nYour name, address, account numbers and the saved data file are never sent. The key is stored in a private file on this Mac, not in the app.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 580, height: 620)
        .tint(Theme.accent)
    }

    private func pickPhoto(for slot: DailyPicture.CastSlot) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Photo"
        panel.message = "Choose a clear front-facing photo."
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
        DailyPicture.setCastNames(primary: primaryName, partner: partnerName)
        if DailyPicture.saveCustomPhoto(image, for: slot) { castRevision += 1 }
    }

    private func save() {
        let entered = key
        guard entered.trimmingCharacters(in: .whitespaces).count >= 10 else { return }
        guard CloudKey.save(entered) else {
            message = ("The key couldn't be saved.", false)
            return
        }
        key = ""
        status.refreshKey()
        Task {
            if await test(announce: true) { store.cloudBecameAvailable() }
        }
    }

    @discardableResult
    private func test(announce: Bool) async -> Bool {
        testing = true
        defer { testing = false }
        let problem = await CloudAI.test()
        if announce {
            message = problem.map { ($0, false) } ?? ("Connected. I'll take it from here.", true)
        }
        return problem == nil
    }
}
