import SwiftUI
import Charts
import AppKit

// MARK: - Toolbar Pill & Quick Popover

/// Quiet live AI cost indicator in the window toolbar (trailing 30 days).
/// One click opens a friendly receipt popover; "Full Details" opens Setup → AI Usage.
struct ToolbarSpendPill: View {
    @Environment(BudgetStore.self) private var store
    @State private var spend = CloudSpend.shared
    @State private var showPopover = false

    var body: some View {
        let monthCost = spend.total(for: .month).cost
        let label = monthCost < 0.01 && monthCost > 0.0004
            ? CloudSpend.format(monthCost, precise: true)
            : CloudSpend.format(monthCost, precise: false)
        Button { showPopover.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                Text(label)
                    .font(Theme.mono(12, .medium))
                    .monospacedDigit()
            }
            .padding(.horizontal, 4)
        }
        .help("AI cost over the last 30 days (click for breakdown)")
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            AIUsagePopover(dismiss: { showPopover = false })
                .environment(store)
        }
    }
}

/// Quick, plain-English "AI Receipt" popover opened from the toolbar pill.
private struct AIUsagePopover: View {
    @Environment(BudgetStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @State private var spend = CloudSpend.shared
    @State private var span: CloudSpend.Span = .month
    let dismiss: () -> Void

    var body: some View {
        let total = spend.total(for: span)
        let today = spend.total(for: .today)
        let allTime = spend.total(for: .all)
        let groups = spend.groups(for: span)
        let series = spend.series(for: span)

        VStack(alignment: .leading, spacing: 14) {
            // Header + compact span picker
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI COST")
                        .font(Theme.mono(9.5, .bold)).tracking(1.2).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(CloudSpend.format(total.cost, precise: total.cost < 1))
                            .font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(span.label.lowercased())
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Picker("Span", selection: $span) {
                    Text("30d").tag(CloudSpend.Span.month)
                    Text("90d").tag(CloudSpend.Span.quarter)
                    Text("12m").tag(CloudSpend.Span.year)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }

            // Quick context pills: Today · All Time · Requests
            HStack(spacing: 10) {
                statChip("Today", CloudSpend.format(today.cost, precise: today.cost < 1))
                statChip("All time", CloudSpend.format(allTime.cost, precise: allTime.cost < 1))
                statChip("Calls", "\(total.requests.formatted())")
            }

            // Mini Cost Over Time chart
            if series.contains(where: { $0.cost > 0 }) {
                let maxCost = max(series.map(\.cost).max() ?? 0.001, 0.001)
                VStack(alignment: .leading, spacing: 5) {
                    Text(span == .month ? "DAILY SPEND (LAST 30 DAYS)" : "MONTHLY SPEND")
                        .font(Theme.mono(8.5, .bold)).tracking(1.0).foregroundStyle(.tertiary)
                    HStack(alignment: .bottom, spacing: span == .month ? 2 : 5) {
                        ForEach(series) { pt in
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(pt.cost > 0 ? Theme.accent.gradient : Color.primary.opacity(0.08).gradient)
                                .frame(height: pt.cost > 0 ? max(3, 38 * pt.cost / maxCost) : 2)
                                .frame(maxWidth: .infinity, maxHeight: 38, alignment: .bottom)
                                .help("\(pt.label): \(CloudSpend.format(pt.cost)) (\(pt.requests) \(pt.requests == 1 ? "call" : "calls"))")
                        }
                    }
                    .frame(height: 38)
                }
            }

            ReceiptRule()

            // Plain-English activity breakdown
            if groups.isEmpty {
                Text("No AI requests in this stretch. Costs appear here automatically as you import statements, sort payees, or use Ask.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let sum = max(total.cost, 0.0001)
                VStack(alignment: .leading, spacing: 8) {
                    Text("WHERE IT WENT")
                        .font(Theme.mono(9, .bold)).tracking(1.1).foregroundStyle(.secondary)
                    ForEach(groups.prefix(5)) { item in
                        HStack(spacing: 8) {
                            Image(systemName: item.group.symbol)
                                .font(.caption).foregroundStyle(item.group.color).frame(width: 16)
                            Text(item.group.rawValue)
                                .font(.callout).lineLimit(1)
                            Spacer(minLength: 6)
                            Text(CloudSpend.format(item.tally.cost, precise: item.tally.cost < 1))
                                .font(Theme.mono(12, .semibold)).monospacedDigit()
                            Text(FlowHero.percent(item.tally.cost / sum))
                                .font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                                .frame(width: 30, alignment: .trailing)
                        }
                    }
                }
            }

            Divider()

            // Footer actions
            HStack {
                Button("Settings…") {
                    dismiss()
                    openSettings()
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
                Spacer()
                Button {
                    dismiss()
                    store.go(to: .aiUsage)
                } label: {
                    HStack(spacing: 4) {
                        Text("Full Breakdown & Models")
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    }
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .frame(width: 390)
        .background(Theme.paper)
    }

    private func statChip(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title.uppercased()).font(Theme.mono(8, .bold)).foregroundStyle(.tertiary)
            Text(value).font(.callout.weight(.semibold)).monospacedDigit()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Full-Page AI Usage Screen (Setup → AI Usage)

/// Full-width AI cost overview for both everyday users (cost over time + plain-English buckets)
/// and technical users (model-by-model tokens, $/call, $/1M tokens, and itemized job receipt).
struct AIUsageView: View {
    @Environment(\.openSettings) private var openSettings
    @State private var spend = CloudSpend.shared
    @AppStorage("aiUsageSpan") private var rawSpan = CloudSpend.Span.month.rawValue
    @State private var hoveredPointID: String?

    private var span: CloudSpend.Span {
        CloudSpend.Span(rawValue: rawSpan) ?? .month
    }

    var body: some View {
        let total = spend.total(for: span)
        let groups = spend.groups(for: span)
        let models = spend.models(for: span)
        let lines = spend.lines(for: span)
        let series = spend.series(for: span)
        let avgPerCall = total.requests > 0 ? total.cost / Double(total.requests) : 0

        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Header
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AI Costs")
                            .font(.system(size: 30, weight: .bold, design: .serif))
                        Text("Every call Spendthrift makes through your OpenRouter key, priced to the fraction of a cent.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 10)
                    HStack(spacing: 8) {
                        Button {
                            if let url = URL(string: "https://openrouter.ai/activity") {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Label("OpenRouter Activity", systemImage: "arrow.up.forward.app")
                        }
                        .buttonStyle(.bordered)
                        .help("Open your OpenRouter account activity & credit balance in your browser")
                        Button("Settings…") { openSettings() }
                            .buttonStyle(.bordered)
                    }
                }

                // Time Span Picker
                HStack {
                    Picker("Span", selection: Binding(get: { span }, set: { rawSpan = $0.rawValue; hoveredPointID = nil })) {
                        ForEach(CloudSpend.Span.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .controlSize(.large)
                    Spacer()
                }

                // 4-Metric Summary Strip
                Card(padding: 18) {
                    HStack(spacing: 0) {
                        kpiTile(
                            title: "TOTAL COST (\(span.label.uppercased()))",
                            value: CloudSpend.format(total.cost, precise: total.cost < 1),
                            note: plainEnglishBenchmark(cost: total.cost, span: span),
                            color: Theme.accent
                        )
                        Divider().frame(height: 54).padding(.horizontal, 16)
                        kpiTile(
                            title: "AI REQUESTS",
                            value: total.requests.formatted(),
                            note: total.requests == 0 ? "Nothing asked yet" : "Avg \(CloudSpend.format(avgPerCall, precise: true)) / call",
                            color: .primary
                        )
                        Divider().frame(height: 54).padding(.horizontal, 16)
                        kpiTile(
                            title: "TOKENS PROCESSED",
                            value: CloudSpend.formatTokens(total.input + total.output),
                            note: "\(CloudSpend.formatTokens(total.input)) in · \(CloudSpend.formatTokens(total.output)) out",
                            color: .primary
                        )
                        Divider().frame(height: 54).padding(.horizontal, 16)
                        let allTime = spend.total(for: .all)
                        kpiTile(
                            title: "ALL TIME ON THIS MAC",
                            value: CloudSpend.format(allTime.cost, precise: allTime.cost < 1),
                            note: "\(allTime.requests.formatted()) total requests",
                            color: Theme.good
                        )
                    }
                }

                // Cost Over Time Chart
                if !series.isEmpty {
                    costOverTimeCard(series: series)
                }

                if lines.isEmpty {
                    EmptyState(
                        title: "No AI costs in this stretch",
                        message: "When Spendthrift reads a tricky PDF, sorts payees, draws a daily picture, or answers a question, the exact OpenRouter price shows up here.",
                        art: "nothing"
                    )
                } else {
                    // Two-column: Everyday View (left) beside Technical Model Breakdown (right)
                    HStack(alignment: .top, spacing: 20) {
                        plainEnglishCard(groups: groups, totalCost: total.cost)
                            .frame(maxWidth: .infinity)
                        modelsCard(models: models, totalCost: total.cost)
                            .frame(maxWidth: .infinity)
                    }

                    // Full Job × Model Receipt for deep inspection
                    itemizedReceiptCard(lines: lines, total: total)
                }
            }
            .padding(28)
            .frame(maxWidth: 1080)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("AI Costs")
    }

    // MARK: - Sub-cards

    private func kpiTile(title: String, value: String, note: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.mono(9, .bold)).tracking(1.0).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func costOverTimeCard(series: [CloudSpend.SeriesPoint]) -> some View {
        let focused = hoveredPointID.flatMap { id in series.first { $0.id == id } }
        let isMonthly = span == .quarter || span == .year || span == .all
        // Swift Charts draws every tick on a String axis unless we supply explicit sparse tick values.
        let axisLabels: [String] = {
            let n = series.count
            guard n > 8 else { return series.map(\.label) }
            let step = max(1, Int((Double(n - 1) / 5.0).rounded()))
            var picked: [Int] = []
            var i = 0
            while i < n { picked.append(i); i += step }
            if let last = picked.last, last != n - 1 {
                if (n - 1) - last < max(2, step / 2) { picked[picked.count - 1] = n - 1 }
                else { picked.append(n - 1) }
            }
            return picked.map { series[$0].label }
        }()
        return Card(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    SectionHeader(
                        title: isMonthly ? "Monthly AI Cost" : "Daily AI Cost",
                        subtitle: isMonthly
                            ? "Initial statement imports usually spike; steady monthly upkeep is typically pennies."
                            : "Hover any bar to inspect that day's cost and request count."
                    )
                    Spacer()
                    if let focused {
                        HStack(spacing: 8) {
                            Text(focused.label).font(Theme.mono(11, .semibold)).foregroundStyle(.secondary)
                            Text(CloudSpend.format(focused.cost, precise: focused.cost < 1))
                                .font(.callout.weight(.bold)).monospacedDigit().foregroundStyle(Theme.accent)
                            Text("(\(focused.requests) \(focused.requests == 1 ? "call" : "calls"))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Theme.accent.opacity(0.08), in: .capsule)
                    }
                }
                Chart(series) { pt in
                    BarMark(
                        x: .value("Period", pt.label),
                        y: .value("Cost", pt.cost),
                        width: .ratio(series.count > 20 ? 0.72 : 0.56)
                    )
                    .cornerRadius(4)
                    .foregroundStyle(hoveredPointID == nil || hoveredPointID == pt.id ? Theme.accent.gradient : Theme.accent.opacity(0.32).gradient)
                }
                .chartXAxis {
                    AxisMarks(values: axisLabels) { value in
                        AxisValueLabel {
                            if let s = value.as(String.self) {
                                Text(s).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(CloudSpend.format(v, precise: v < 1))
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    Color.clear.barPointer(proxy, hover: { label in
                        hoveredPointID = label.flatMap { lbl in series.first { $0.label == lbl }?.id }
                    }) { _ in }
                }
                .frame(height: 180)
            }
        }
    }

    private func plainEnglishCard(groups: [CloudSpend.GroupSummary], totalCost: Double) -> some View {
        let denom = max(totalCost, 0.0001)
        return Card(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: "What the AI Did", subtitle: "Plain-English breakdown of where your dollars went")
                VStack(spacing: 12) {
                    ForEach(groups) { item in
                        let share = item.tally.cost / denom
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                Image(systemName: item.group.symbol)
                                    .font(.callout).foregroundStyle(item.group.color).frame(width: 20)
                                Text(item.group.rawValue).font(.body.weight(.medium))
                                Spacer()
                                Text(CloudSpend.format(item.tally.cost, precise: item.tally.cost < 1))
                                    .font(.body.weight(.semibold)).monospacedDigit()
                                Text(FlowHero.percent(share))
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                    .frame(width: 34, alignment: .trailing)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.06))
                                    Capsule().fill(item.group.color.gradient)
                                        .frame(width: max(4, geo.size.width * CGFloat(share)))
                                }
                            }
                            .frame(height: 6)
                            Text("\(item.tally.requests.formatted()) \(item.tally.requests == 1 ? "request" : "requests") · \(CloudSpend.formatTokens(item.tally.input + item.tally.output)) tokens")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    private func modelsCard(models: [CloudSpend.ModelSummary], totalCost: Double) -> some View {
        let denom = max(totalCost, 0.0001)
        return Card(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: "By Model (Technical)", subtitle: "Exact models, token volume, and unit economics")
                VStack(spacing: 10) {
                    ForEach(Array(models.enumerated()), id: \.element.id) { idx, m in
                        if idx > 0 { Divider() }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(m.shortName)
                                        .font(Theme.mono(12.5, .semibold))
                                        .lineLimit(1)
                                    if !m.provider.isEmpty {
                                        Text(m.provider)
                                            .font(.caption2).foregroundStyle(.tertiary)
                                    }
                                }
                                Spacer(minLength: 8)
                                Text(CloudSpend.format(m.tally.cost, precise: m.tally.cost < 1))
                                    .font(Theme.mono(13, .bold)).monospacedDigit()
                                Text(FlowHero.percent(m.tally.cost / denom))
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                    .frame(width: 34, alignment: .trailing)
                            }
                            HStack(spacing: 10) {
                                Text("\(m.tally.requests) \(m.tally.requests == 1 ? "call" : "calls")")
                                Text("·").foregroundStyle(.tertiary)
                                Text("\(CloudSpend.formatTokens(m.tally.input)) in / \(CloudSpend.formatTokens(m.tally.output)) out")
                                Text("·").foregroundStyle(.tertiary)
                                Text("\(CloudSpend.format(m.avgCostPerRequest, precise: true))/call")
                                if m.totalTokens > 0 {
                                    Text("·").foregroundStyle(.tertiary)
                                    Text(String(format: "$%.2f/1M tok", m.costPerMillionTokens))
                                }
                            }
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private func itemizedReceiptCard(lines: [CloudSpend.Line], total: CloudSpend.Tally) -> some View {
        Card(padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Itemized Job Receipt", subtitle: "Every job and model pair, dearest first")
                VStack(spacing: 8) {
                    ForEach(lines) { line in
                        ReceiptLine(value: CloudSpend.format(line.tally.cost, precise: true)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(line.job).font(.callout.weight(.medium))
                                Text("\(line.model) · \(line.tally.requests) \(line.tally.requests == 1 ? "call" : "calls") · \(CloudSpend.formatTokens(line.tally.input)) in, \(CloudSpend.formatTokens(line.tally.output)) out")
                                    .font(Theme.mono(10.5)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    ReceiptRule().padding(.vertical, 2)
                    ReceiptLine(value: CloudSpend.format(total.cost, precise: true), bold: true) {
                        Text("TOTAL (\(total.requests.formatted()) CALLS)").font(Theme.mono(12, .bold))
                    }
                }
            }
        }
    }

    private func plainEnglishBenchmark(cost: Double, span: CloudSpend.Span) -> String {
        if cost < 0.005 { return "Essentially free" }
        if cost < 0.25 { return "Less than a quarter" }
        if cost < 1.50 { return "Less than a cup of coffee" }
        if cost < 6.00 { return "About the price of a latte" }
        return "Tracked locally from OpenRouter"
    }
}
