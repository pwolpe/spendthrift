import SwiftUI

/// Precomputed per-story totals and category strip, cached per library revision.
private struct StorySummary {
    let total: Double
    let count: Int
    let parts: [(color: Color, amount: Double)]
    let dates: String
}

private extension BudgetStore {
    func storySummaries() -> [UUID: StorySummary] {
        cached("story-summaries") {
            var out: [UUID: StorySummary] = [:]
            for story in stories {
                let txns = transactions(in: story)
                let total = txns.reduce(0) { $0 + $1.amount }
                let byCategory = Dictionary(grouping: txns, by: \.category)
                    .map { (category: $0.key, total: $0.value.reduce(0) { $0 + $1.amount }) }
                    .filter { $0.total > 0 }
                    .sorted { $0.total > $1.total }
                out[story.id] = StorySummary(total: total, count: txns.count,
                                             parts: byCategory.map { ($0.category.color, $0.total) },
                                             dates: StoryCard.dates(story))
            }
            return out
        }
    }
}

/// Trips and events the app noticed without being told: a flight, a week of charges somewhere
/// else, a flight home. Which charges belong is the model's call; every total is added up here.
struct StoriesView: View {
    @Environment(BudgetStore.self) private var store
    /// False when rendered for a test snapshot (ImageRenderer can't draw scroll views).
    var scrolls = true

    var body: some View {
        if scrolls {
            ScrollView { content }.navigationTitle("Trips & Events")
        } else {
            content
        }
    }

    private var content: some View {
        let stories = store.stories
        let summaries = store.storySummaries()
        return VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .center, spacing: 16) {
                Vignette(name: "notrips", size: 80)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Trips & Events")
                        .font(.system(size: 30, weight: .bold, design: .serif))
                    Text(subtitle(stories, summaries: summaries))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if store.isFindingStories {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Looking for trips and events…").foregroundStyle(.secondary)
                    }
                }
            }
            if stories.isEmpty {
                if store.isFindingStories {
                    EmptyState(title: "Reading between the lines…", message: "I'm looking through your spending for trips and events. This takes a minute the first time.", art: "nothing")
                } else if !CloudAI.isEnabled {
                    EmptyState(title: "This one needs your key", message: "With an OpenRouter key entered in Settings, I can spot trips and events in your spending and tell you what each one cost.", art: "notrips")
                } else {
                    EmptyState(title: "No trips yet", message: "When your statements show a trip or a big event, it will appear here with what it cost.", art: "notrips")
                }
            } else {
                // A year at a time, newest first: with several years of statements there can be dozens.
                let byYear = Dictionary(grouping: stories) { String($0.start.prefix(4)) }
                ForEach(byYear.keys.sorted(by: >), id: \.self) { year in
                    let list = (byYear[year] ?? []).sorted { $0.start > $1.start }
                    let total = list.reduce(0.0) { $0 + (summaries[$1.id]?.total ?? 0) }
                    HStack(alignment: .firstTextBaseline) {
                        Text(year).font(.system(size: 22, weight: .bold, design: .serif))
                        Text("\(Self.tally(list)) · \(Money.format(total, cents: false))")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.top, 6)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 18, alignment: .top)], alignment: .leading, spacing: 18) {
                        ForEach(list) { StoryCard(story: $0) }
                    }
                }
                Text("Click a trip to see its charges. If one isn't a trip at all, right-click it.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(28)
        .frame(maxWidth: 1100)
        .frame(maxWidth: .infinity)
    }

    private func subtitle(_ stories: [Story], summaries: [UUID: StorySummary]) -> String {
        guard !stories.isEmpty else { return "The trips and events in your spending, noticed for you." }
        let total = stories.reduce(0.0) { $0 + (summaries[$1.id]?.total ?? 0) }
        return Self.tally(stories) + ", \(Money.format(total, cents: false)) in all."
    }

    /// "2 trips and 1 event".
    private static func tally(_ stories: [Story]) -> String {
        let trips = stories.filter { $0.kind == .trip }.count, events = stories.count - trips
        var parts: [String] = []
        if trips > 0 { parts.append(trips == 1 ? "1 trip" : "\(trips) trips") }
        if events > 0 { parts.append(events == 1 ? "1 event" : "\(events) events") }
        return parts.joined(separator: " and ")
    }
}

/// A thin bar split in proportion, one colored piece per category.
struct CategoryStrip: View {
    let parts: [(color: Color, amount: Double)]

    var body: some View {
        let sum = max(parts.reduce(0.0) { $0 + $1.amount }, 1)
        GeometryReader { geo in
            let usable = geo.size.width - CGFloat(max(parts.count - 1, 0)) * 2
            HStack(spacing: 2) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    let width: CGFloat = max(3, usable * CGFloat(part.amount / sum))
                    RoundedRectangle(cornerRadius: 3).fill(part.color.gradient).frame(width: width)
                }
            }
        }
    }
}

struct StoryCard: View {
    private var store: BudgetStore { .shared }   // not from the environment: menus and sheets don't always pass it down
    let story: Story
    var compact = false
    @State private var hovering = false

    static func dates(_ story: Story) -> String {
        guard let start = DateParsing.parse(story.start, format: "yyyy-MM-dd"),
              let end = DateParsing.parse(story.end, format: "yyyy-MM-dd") else { return "" }
        let sameMonth = Calendar.current.isDate(start, equalTo: end, toGranularity: .month)
        if Calendar.current.isDate(start, inSameDayAs: end) { return start.formatted(.dateTime.month(.wide).day().year()) }
        if sameMonth {
            let day = Calendar.current.component(.day, from: end), year = Calendar.current.component(.year, from: end)
            return "\(start.formatted(.dateTime.month(.wide).day()))–\(day), \(String(year))"
        }
        return "\(start.formatted(.dateTime.month(.abbreviated).day())) – \(end.formatted(.dateTime.month(.abbreviated).day().year()))"
    }

    var body: some View {
        let summary = store.storySummaries()[story.id]
        let total = summary?.total ?? 0
        let count = summary?.count ?? 0
        let parts = summary?.parts ?? []
        let dates = summary?.dates ?? Self.dates(story)
        Card(padding: compact ? 16 : 20) {
            VStack(alignment: .leading, spacing: compact ? 10 : 14) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: story.kind == .trip ? "airplane.departure" : "party.popper.fill")
                        .font(.system(size: compact ? 15 : 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: compact ? 34 : 42, height: compact ? 34 : 42)
                        .background(Circle().fill(Theme.accent))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(story.name)
                                .font(.system(compact ? .headline : .title3, design: .serif).weight(.bold))
                                .lineLimit(1)
                            // The name is the app's guess; the pencil is for the person's own.
                            if hovering {
                                Button { rename() } label: { Image(systemName: "pencil").font(.caption.weight(.semibold)) }
                                    .buttonStyle(.borderless)
                                    .help("Rename this \(story.kind == .trip ? "trip" : "event")")
                                    .accessibilityLabel("Rename")
                            }
                        }
                        Text(dates)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(Money.format(total, cents: false))
                            .font(.system(size: compact ? 20 : 26, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text(count == 1 ? "1 charge" : "\(count) charges")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if !story.summary.isEmpty, !compact {
                    // Always two lines' worth of room, so every tile is the same height.
                    Text(story.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true)
                }
                if !parts.isEmpty, total > 0 {
                    CategoryStrip(parts: parts)
                        .frame(height: 8)
                }
            }
        }
        // The whole tile opens the trip. Saying "this isn't a trip" lives in the right-click menu,
        // where it is there when wanted and out of the way when not.
        .contentShape(Rectangle())
        .onTapGesture { open() }
        .accessibilityAddTraits(.isButton)
        .onHover { hovering = $0 }
        .scaleEffect(hovering ? 1.012 : 1)
        .animation(.snappy(duration: 0.18), value: hovering)
        .contextMenu {
            Button("Rename…", systemImage: "pencil") { rename() }
            Button(story.kind == .trip ? "This Isn't a Trip" : "This Isn't an Event", systemImage: "xmark.circle") {
                store.dismissStory(story)
            }
        }
        .help("Click to see the charges")
    }

    private func rename() {
        let alert = NSAlert()
        alert.messageText = "Rename “\(story.name)”"
        alert.informativeText = "Your name stays, even when new statements make the app look for trips again."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = story.name
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn { store.renameStory(story, to: field.stringValue) }
    }

    private func open() {
        // One plain page of the trip's charges; the full table stays out of the way.
        store.showCharges(TransactionFilter(storyID: story.id))
    }
}
