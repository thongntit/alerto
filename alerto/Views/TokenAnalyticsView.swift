import Charts
import SwiftUI

struct TokenAnalyticsView: View {
    @ObservedObject var usageManager: UsageManager
    @State private var preferredProvider: UsageProvider = .codex
    @State private var days = 7
    @State private var reloadID = 0
    @State private var report: TokenUsageReport?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var selectedDate: Date?

    private var selectedProvider: UsageProvider? {
        let enabled = usageManager.enabledProviders
        return enabled.contains(preferredProvider) ? preferredProvider : enabled.first
    }

    private var taskKey: String {
        "\(selectedProvider?.rawValue ?? "none")-\(days)-\(reloadID)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                controls
                Text("Tokens recorded in local sessions · Tokscale")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if usageManager.enabledProviders.isEmpty {
                    emptyState("Enable a provider in Settings > Integrations > Usage Reports.")
                } else if isLoading && report == nil {
                    ProgressView("Loading token usage…")
                        .frame(maxWidth: .infinity, minHeight: 150)
                } else if let errorMessage, report == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorMessage).font(.callout).foregroundStyle(.secondary)
                        Link("Tokscale installation instructions", destination: URL(string: "https://github.com/junhoyeo/tokscale#installation")!)
                            .font(.callout)
                        Button("Try Again") { reloadID += 1 }
                    }
                    .frame(maxWidth: .infinity, minHeight: 150, alignment: .center)
                } else if let report {
                    if report.totalTokens == 0 {
                        emptyState("No token usage found for the last \(days) days.")
                    } else {
                        summary(report)
                        dailyChart(report)
                        modelBreakdown(report)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Color(NSColor.windowBackgroundColor))
        .task(id: taskKey) { await load() }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Text("Token Usage").font(.title2.weight(.semibold))
            Spacer()
            if let selectedProvider {
                Picker("Provider", selection: Binding(
                    get: { selectedProvider },
                    set: { preferredProvider = $0 }
                )) {
                    ForEach(usageManager.enabledProviders) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
            Picker("Range", selection: $days) {
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 130)
            Button { reloadID += 1 } label: {
                if isLoading { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(.borderless)
            .disabled(isLoading || selectedProvider == nil)
            .help("Reload token usage")
        }
    }

    private func load() async {
        guard let provider = selectedProvider else {
            report = nil
            errorMessage = nil
            isLoading = false
            return
        }
        isLoading = true
        errorMessage = nil
        report = nil
        selectedDate = nil
        do {
            let loaded = try await TokenUsageService.load(provider: provider, days: days)
            try Task.checkCancellation()
            report = loaded
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func summary(_ report: TokenUsageReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(report.totalTokens.formatted()).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                Text("tokens in last \(days) days").font(.callout).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 125), alignment: .leading)], alignment: .leading, spacing: 10) {
                metric("Uncached input", report.tokens.input, color: .blue)
                metric("Output", report.tokens.output, color: .purple)
                metric("Cached input", report.tokens.cacheRead, color: .teal)
                metric("Reasoning", report.tokens.reasoning, color: .orange)
                if report.tokens.cacheWrite > 0 { metric("Cache writes", report.tokens.cacheWrite, color: .pink) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(NSColor.controlBackgroundColor)))
    }

    private func metric(_ label: String, _ value: Int64, color: Color) -> some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value.formatted()).font(.callout.weight(.medium)).monospacedDigit()
            }
        }
    }

    private func dailyChart(_ report: TokenUsageReport) -> some View {
        let segments = report.days.flatMap { day in
            TokenChartKind.allCases.compactMap { kind -> TokenChartSegment? in
                let value = kind.value(in: day.tokens)
                guard value > 0 else { return nil }
                return TokenChartSegment(date: day.date, kind: kind, value: value)
            }
        }
        let calendar = Calendar.autoupdatingCurrent
        let firstDate = report.days.first?.date ?? .now
        let lastDate = report.days.last?.date ?? firstDate
        let periodEnd = calendar.date(byAdding: .day, value: 1, to: lastDate) ?? lastDate
        let selectedDay = selectedDate.flatMap { selection in
            report.days.first { calendar.isDate($0.date, inSameDayAs: selection) }
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Daily tokens").font(.headline)
                Spacer()
                if let selectedDay {
                    Text("\(selectedDay.date.formatted(.dateTime.month(.abbreviated).day())) · \(selectedDay.totalTokens.formatted()) tokens")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Chart(segments) { segment in
                BarMark(
                    x: .value("Date", segment.date, unit: .day),
                    y: .value("Tokens", Double(segment.value)),
                    stacking: .standard
                )
                .foregroundStyle(by: .value("Token type", segment.kind.rawValue))
                .opacity(selectedDay == nil || selectedDay?.date == segment.date ? 1 : 0.35)
            }
            .chartXScale(domain: firstDate...periodEnd)
            .chartXSelection(value: $selectedDate)
            .chartForegroundStyleScale(domain: TokenChartKind.allCases.map(\.rawValue), range: TokenChartKind.allCases.map(\.color))
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text(Int64(number).compactTokenCount)
                        }
                    }
                }
            }
            .frame(height: 185)
        }
    }

    private func modelBreakdown(_ report: TokenUsageReport) -> some View {
        let models = report.models
        return VStack(alignment: .leading, spacing: 8) {
            Text("By model").font(.headline)
            if report.models.isEmpty {
                Text("No per-model token totals available.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(models) { model in
                    HStack {
                        Text(model.name).lineLimit(1)
                        Spacer(minLength: 12)
                        Text(model.totalTokens.formatted()).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    if model.id != models.last?.id { Divider() }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(NSColor.controlBackgroundColor)))
    }

    private func emptyState(_ message: String) -> some View {
        Text(message)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 150)
    }
}

private enum TokenChartKind: String, CaseIterable {
    case input = "Uncached input"
    case output = "Output"
    case cacheRead = "Cached input"
    case reasoning = "Reasoning"
    case cacheWrite = "Cache writes"

    var color: Color {
        switch self {
        case .input: .blue
        case .output: .purple
        case .cacheRead: .teal
        case .reasoning: .orange
        case .cacheWrite: .pink
        }
    }

    func value(in tokens: TokenUsageBreakdown) -> Int64 {
        switch self {
        case .input: tokens.input
        case .output: tokens.output
        case .cacheRead: tokens.cacheRead
        case .reasoning: tokens.reasoning
        case .cacheWrite: tokens.cacheWrite
        }
    }
}

private struct TokenChartSegment: Identifiable {
    let date: Date
    let kind: TokenChartKind
    let value: Int64
    var id: String { "\(date.timeIntervalSince1970)-\(kind.rawValue)" }
}

private extension Int64 {
    var compactTokenCount: String {
        let magnitude = Double(self)
        if magnitude >= 1_000_000 { return String(format: "%.1fM", magnitude / 1_000_000) }
        if magnitude >= 1_000 { return String(format: "%.0fK", magnitude / 1_000) }
        return formatted()
    }
}
