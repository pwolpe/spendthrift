import Foundation
import Observation
import SwiftUI

/// What the model cost, request by request, added up by day and by job. OpenRouter reports the
/// price of each reply; this keeps the running total so it's plain where the money goes.
@MainActor @Observable
final class CloudSpend {
    static let shared = CloudSpend()

    struct Tally: Codable, Hashable {
        var requests = 0
        var input = 0
        var output = 0
        var cost = 0.0
    }

    enum Span: Int, CaseIterable, Identifiable {
        case today = 1
        case week = 7
        case month = 30
        case quarter = 90
        case year = 365
        case all = 0

        var id: Int { rawValue }
        var label: String {
            switch self {
            case .today: "Today"
            case .week: "7 Days"
            case .month: "30 Days"
            case .quarter: "90 Days"
            case .year: "12 Months"
            case .all: "All Time"
            }
        }
    }

    enum ActivityGroup: String, CaseIterable, Identifiable {
        case reading = "Reading statements & checks"
        case sorting = "Sorting & researching payees"
        case pictures = "Daily pictures"
        case ask = "Asking questions"
        case stories = "Trips & discoveries"
        case other = "Other tasks"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .reading: "doc.text.magnifyingglass"
            case .sorting: "tag.fill"
            case .pictures: "paintbrush.fill"
            case .ask: "bubble.left.and.text.bubble.right.fill"
            case .stories: "airplane.departure"
            case .other: "sparkles"
            }
        }

        var color: Color {
            switch self {
            case .reading: Theme.accent
            case .sorting: Category.income.color
            case .pictures: Theme.caution
            case .ask: Category.travel.color
            case .stories: Category.subscriptions.color
            case .other: .secondary
            }
        }

        /// Maps internal job names into plain-English buckets anyone can understand.
        nonisolated static func classify(job: String) -> ActivityGroup {
            let l = job.lowercased()
            if l.contains("picture") || l.contains("poster") { return .pictures }
            if l.contains("statement") || l.contains("check") && !l.contains("key") || l.contains("spreadsheet") || l.contains("second reading") { return .reading }
            if l.contains("question") || l.contains("ask") { return .ask }
            if l.contains("trip") || l.contains("noticed") || l.contains("caption") || l.contains("summar") { return .stories }
            if l.contains("sort") || l.contains("payee") || l.contains("guess") || l.contains("explain") || l.contains("research") || l.contains("logo") || l.contains("fil") || l.contains("tidy") || l.contains("same") || l.contains("optional") { return .sorting }
            return .other
        }
    }

    struct Line: Identifiable, Equatable {
        var id: String { job + "\t" + model }
        let job: String
        let model: String
        var tally: Tally
    }

    struct GroupSummary: Identifiable, Equatable {
        var id: ActivityGroup { group }
        let group: ActivityGroup
        var tally: Tally
    }

    struct ModelSummary: Identifiable, Equatable {
        var id: String { model }
        let model: String
        var tally: Tally

        var shortName: String { model.components(separatedBy: "/").last ?? model }
        var provider: String {
            let parts = model.components(separatedBy: "/")
            return parts.count > 1 ? parts[0] : ""
        }
        var avgCostPerRequest: Double { tally.requests > 0 ? tally.cost / Double(tally.requests) : 0 }
        var totalTokens: Int { tally.input + tally.output }
        var costPerMillionTokens: Double { totalTokens > 0 ? (tally.cost / Double(totalTokens)) * 1_000_000 : 0 }
    }

    struct SeriesPoint: Identifiable, Equatable {
        let id: String
        let date: Date
        let label: String
        let cost: Double
        let requests: Int
    }

    /// Day (yyyy-MM-dd) → "job\tmodel" → what it used.
    private(set) var days: [String: [String: Tally]] = [:]
    @ObservationIgnored private let file = BudgetPaths().root.appendingPathComponent("spend.json")
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private init() {
        days = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: [String: Tally]].self, from: $0) } ?? [:]
    }

    /// Called with the "usage" part of a reply.
    nonisolated static func note(job: String, model: String, usage: [String: Any]?) {
        guard let usage else { return }
        let number = { (key: String) -> Double in (usage[key] as? Double) ?? (usage[key] as? Int).map(Double.init) ?? 0 }
        let input = Int(number("prompt_tokens")), output = Int(number("completion_tokens")), cost = number("cost")
        ModelBench.Meter.current?.add(cost: cost)
        Task { @MainActor in shared.add(job: job, model: model, input: input, output: output, cost: cost) }
    }

    private func add(job: String, model: String, input: Int, output: Int, cost: Double) {
        let day = DateParsing.iso.string(from: .now)
        var tally = days[day]?["\(job)\t\(model)"] ?? Tally()
        tally.requests += 1; tally.input += input; tally.output += output; tally.cost += cost
        days[day, default: [:]]["\(job)\t\(model)"] = tally
        // Keep over a full year of daily AI cost history so users can track cost over time.
        if days.count > 400 { for old in days.keys.sorted().dropLast(400) { days[old] = nil } }
        if ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] != nil {
            print("DEBUG SPEND \(job) [\(model)] in \(input) out \(output) $\(String(format: "%.4f", cost))")
        }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    func saveNow() {
        if let data = try? JSONEncoder().encode(days) { try? data.write(to: file, options: .atomic) }
    }

    /// The last `span` days (1 = today, 0 = all time), one line per job and model, dearest first.
    func lines(days span: Int) -> [Line] {
        Self.lines(in: days, spanDays: span)
    }

    func lines(for span: Span) -> [Line] {
        Self.lines(in: days, spanDays: span.rawValue)
    }

    func total(for span: Span) -> Tally {
        Self.total(in: days, spanDays: span.rawValue)
    }

    func groups(for span: Span) -> [GroupSummary] {
        Self.groups(in: days, spanDays: span.rawValue)
    }

    func models(for span: Span) -> [ModelSummary] {
        Self.models(in: days, spanDays: span.rawValue)
    }

    func series(for span: Span) -> [SeriesPoint] {
        Self.series(in: days, span: span)
    }

    // MARK: - Pure Static Aggregations (testable offline without touching disk)

    nonisolated static func cutoffKey(spanDays: Int, now: Date = .now) -> String? {
        guard spanDays > 0 else { return nil }
        let start = Calendar.current.date(byAdding: .day, value: -(spanDays - 1), to: now) ?? now
        return DateParsing.iso.string(from: start)
    }

    nonisolated static func lines(in days: [String: [String: Tally]], spanDays: Int, now: Date = .now) -> [Line] {
        let from = cutoffKey(spanDays: spanDays, now: now)
        var sum: [String: Tally] = [:]
        for (day, jobs) in days where from == nil || day >= from! {
            for (key, t) in jobs {
                var s = sum[key] ?? Tally()
                s.requests += t.requests; s.input += t.input; s.output += t.output; s.cost += t.cost
                sum[key] = s
            }
        }
        return sum.map { key, tally in
            let parts = key.components(separatedBy: "\t")
            return Line(job: parts[0], model: parts.count > 1 ? parts[1] : "", tally: tally)
        }
        .sorted { ($0.tally.cost, $1.job) > ($1.tally.cost, $0.job) }
    }

    nonisolated static func total(in days: [String: [String: Tally]], spanDays: Int, now: Date = .now) -> Tally {
        var out = Tally()
        for line in lines(in: days, spanDays: spanDays, now: now) {
            out.requests += line.tally.requests
            out.input += line.tally.input
            out.output += line.tally.output
            out.cost += line.tally.cost
        }
        return out
    }

    nonisolated static func groups(in days: [String: [String: Tally]], spanDays: Int, now: Date = .now) -> [GroupSummary] {
        var map: [ActivityGroup: Tally] = [:]
        for line in lines(in: days, spanDays: spanDays, now: now) {
            let g = ActivityGroup.classify(job: line.job)
            var t = map[g] ?? Tally()
            t.requests += line.tally.requests
            t.input += line.tally.input
            t.output += line.tally.output
            t.cost += line.tally.cost
            map[g] = t
        }
        return map.map { GroupSummary(group: $0.key, tally: $0.value) }
            .sorted { ($0.tally.cost, $0.tally.requests) > ($1.tally.cost, $1.tally.requests) }
    }

    nonisolated static func models(in days: [String: [String: Tally]], spanDays: Int, now: Date = .now) -> [ModelSummary] {
        var map: [String: Tally] = [:]
        for line in lines(in: days, spanDays: spanDays, now: now) {
            let key = line.model.isEmpty ? "Unknown model" : line.model
            var t = map[key] ?? Tally()
            t.requests += line.tally.requests
            t.input += line.tally.input
            t.output += line.tally.output
            t.cost += line.tally.cost
            map[key] = t
        }
        return map.map { ModelSummary(model: $0.key, tally: $0.value) }
            .sorted { ($0.tally.cost, $0.tally.requests) > ($1.tally.cost, $1.tally.requests) }
    }

    /// Daily bars for 7d/30d (and today); monthly bars for 90d/Year/All Time.
    nonisolated static func series(in days: [String: [String: Tally]], span: Span, now: Date = .now) -> [SeriesPoint] {
        let cal = Calendar.current
        switch span {
        case .today, .week, .month:
            let count = span == .today ? 7 : span.rawValue
            var points: [SeriesPoint] = []
            for offset in stride(from: -(count - 1), through: 0, by: 1) {
                guard let d = cal.date(byAdding: .day, value: offset, to: now) else { continue }
                let key = DateParsing.iso.string(from: d)
                let entries = days[key] ?? [:]
                let cost = entries.values.reduce(0.0) { $0 + $1.cost }
                let reqs = entries.values.reduce(0) { $0 + $1.requests }
                points.append(SeriesPoint(id: key, date: d, label: d.formatted(.dateTime.month(.abbreviated).day()), cost: cost, requests: reqs))
            }
            return points
        case .quarter, .year, .all:
            let from = cutoffKey(spanDays: span.rawValue, now: now)
            var byMonth: [Month: (cost: Double, reqs: Int)] = [:]
            for (day, entries) in days where from == nil || day >= from! {
                guard let m = Month(isoDay: day) else { continue }
                let c = entries.values.reduce(0.0) { $0 + $1.cost }
                let r = entries.values.reduce(0) { $0 + $1.requests }
                var cur = byMonth[m] ?? (0, 0)
                cur.cost += c; cur.reqs += r
                byMonth[m] = cur
            }
            let endMonth = Month(date: now)
            let startMonth: Month = {
                switch span {
                case .quarter: return endMonth.adding(-2)
                case .year: return endMonth.adding(-11)
                case .all: return byMonth.keys.min() ?? endMonth
                default: return endMonth
                }
            }()
            var points: [SeriesPoint] = []
            var cursor = startMonth
            while cursor <= endMonth {
                let row = byMonth[cursor] ?? (0, 0)
                points.append(SeriesPoint(id: cursor.key, date: cursor.firstDay, label: "\(cursor.shortName) \(cursor.year)", cost: row.cost, requests: row.reqs))
                cursor = cursor.adding(1)
            }
            return points
        }
    }

    /// Friendly dollar formatting: shows 3 decimals for sub-dollar costs when detailed, or clean cents for pills.
    nonisolated static func format(_ cost: Double, precise: Bool = true) -> String {
        if cost < 0.0005 { return "$0.00" }
        if precise, cost < 1.0 { return String(format: "$%.3f", cost) }
        return String(format: "$%.2f", cost)
    }

    nonisolated static func formatTokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000) }
        return "\(n)"
    }
}
