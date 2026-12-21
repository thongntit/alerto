import Charts
import SwiftUI

struct UsageHistoryView: View {
    @ObservedObject var usageManager: UsageManager
    @AppStorage(UsageHistoryStore.enabledKey) private var historyEnabled = true
    @State private var preferredProvider: UsageProvider = .claude
    @State private var selectedSection: UsageHistorySection = .tokens
    @State private var selectedRange: QuotaHistoryRange = .sevenDays
    @State private var selectedChartDate: Date?

    private var selectedProvider: UsageProvider? {
        let providers = usageManager.enabledProviders
        return providers.contains(preferredProvider) ? preferredProvider : providers.first
    }

    private var selectedUsage: ProviderUsage? {
        selectedProvider.flatMap { usageManager.snapshot?.usage(for: $0) }
    }

    private var points: [UsageHistoryPoint] {
        guard let selectedProvider else { return [] }
        return usageManager.history.flatMap { snapshot -> [UsageHistoryPoint] in
            guard let usage = snapshot.usage(for: selectedProvider), !usage.isStale else { return [] }
            return usage.limits.map { limit in
                UsageHistoryPoint(
                    date: snapshot.generatedAt,
                    window: limit.label,
                    usedPercent: limit.usedPercent
                )
            }
        }
    }

    private func points(in range: QuotaHistoryRange, endingAt now: Date) -> [UsageHistoryPoint] {
        let start = now.addingTimeInterval(-range.interval)
        return points.filter { $0.date >= start && $0.date <= now }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("History", selection: $selectedSection) {
                ForEach(UsageHistorySection.allCases) { section in
                    Text(section.title).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 300)
            .padding(.top, 12)
            .padding(.bottom, 8)

            if selectedSection == .tokens {
                TokenAnalyticsView(usageManager: usageManager)
            } else {
                quotaHistoryBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
        .onChange(of: selectedProvider) { _, _ in selectedChartDate = nil }
        .onChange(of: selectedRange) { _, _ in selectedChartDate = nil }
        .onChange(of: historyEnabled) { _, _ in selectedChartDate = nil }
    }

    private var quotaHistoryBody: some View {
        ScrollView {
            quotaHistoryContent
        }
    }

    private var quotaHistoryContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            header

            if let selectedUsage {
                currentUsageSummary(selectedUsage)
            } else if let selectedProvider {
                Text("No current usage data for \(selectedProvider.displayName). Refresh from the menu bar to start tracking.")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else {
                Text("Enable a provider in Settings > Integrations > Usage Reports.")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Usage trend")
                        .font(.headline)
                    Spacer()
                    Picker("Range", selection: $selectedRange) {
                        ForEach(QuotaHistoryRange.allCases) { range in
                            Text(range.title).tag(range)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 132)
                }

                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    let now = Date()
                    let rangePoints = points(in: selectedRange, endingAt: now)
                    let rangeStart = now.addingTimeInterval(-selectedRange.interval)
                    let resetMarkers = selectedProvider.map {
                        WeeklyResetMarkerDeriver.markers(
                            in: usageManager.history,
                            provider: $0,
                            endingAt: now
                        ).filter { $0 >= rangeStart && $0 <= now }
                    } ?? []
                    let selectedSnapshot = selectedChartDate.flatMap { selectedDate in
                        selectedProvider.flatMap { provider in
                            QuotaHistorySnapshotSelection.nearestSnapshot(
                                to: selectedDate,
                                in: usageManager.history,
                                provider: provider,
                                within: rangeStart...now
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        if let date = rangePoints.last?.date {
                            HStack {
                                Spacer()
                                Text("Updated \(date, style: .relative)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }

                        if selectedProvider == nil {
                            EmptyView()
                        } else if !historyEnabled {
                            Text("Local usage history is disabled. Enable it in Settings > Integrations to collect future snapshots.")
                                .font(.callout)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 36)
                        } else if rangePoints.isEmpty {
                            Text("No quota samples in the past \(selectedRange.title). Refresh from the menu bar to add a sample.")
                                .font(.callout)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 36)
                        } else {
                            Chart {
                                ForEach(rangePoints) { point in
                                    LineMark(
                                        x: .value("Refresh", point.date),
                                        y: .value("Used", point.usedPercent),
                                        series: .value(
                                            "Window segment",
                                            QuotaHistorySnapshotSelection.seriesKey(
                                                for: point.window,
                                                at: point.date,
                                                resetMarkers: resetMarkers
                                            )
                                        )
                                    )
                                    .interpolationMethod(.stepEnd)
                                    .foregroundStyle(by: .value("Window", point.window))

                                    if rangePoints.count <= 48 {
                                        PointMark(
                                            x: .value("Refresh", point.date),
                                            y: .value("Used", point.usedPercent)
                                        )
                                        .foregroundStyle(by: .value("Window", point.window))
                                    }
                                }
                                ForEach(resetMarkers, id: \.self) { date in
                                    RuleMark(x: .value("Weekly reset", date))
                                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                        .foregroundStyle(Color.secondary.opacity(0.55))
                                        .annotation(position: .top, alignment: .leading, spacing: 2) {
                                            Text("Weekly reset")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .accessibilityLabel("Weekly quota reset observed")
                                        }
                                }
                                if let selectedSnapshot {
                                    RuleMark(x: .value("Selected sample", selectedSnapshot.generatedAt))
                                        .foregroundStyle(Color.accentColor.opacity(0.65))
                                        .accessibilityHidden(true)
                                }
                            }
                            .chartXSelection(value: $selectedChartDate)
                            .chartXScale(domain: now.addingTimeInterval(-selectedRange.interval)...now)
                            .chartYScale(domain: 0...100)
                            .chartYAxis {
                                AxisMarks(values: [0, 25, 50, 75, 100]) { value in
                                    AxisGridLine()
                                    AxisValueLabel {
                                        if let percent = value.as(Int.self) {
                                            Text("\(percent)%")
                                        }
                                    }
                                }
                            }
                            .chartForegroundStyleScale(domain: Array(Set(rangePoints.map(\.window))).sorted()) { window in
                                window == "Session" ? Color.blue : Color.purple
                            }
                            .chartLegend(position: .top, alignment: .leading)
                            .frame(height: 245)

                            if let selectedSnapshot,
                               let provider = selectedProvider,
                               let usage = selectedSnapshot.usage(for: provider) {
                                sampleDetails(date: selectedSnapshot.generatedAt, limits: usage.limits)
                            }
                        }
                    }
                }
            }

            HStack {
                Text("Alerto stores only provider-reported percentages and reset times locally. It never stores prompts, responses, or credentials.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Clear History", role: .destructive) {
                    usageManager.clearUsageHistory()
                }
                .disabled(usageManager.history.isEmpty)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(NSColor.windowBackgroundColor))
        .toolbar {
            ToolbarItem(placement: .automatic) {
                if let selectedProvider {
                    Picker("Provider", selection: Binding(
                        get: { selectedProvider },
                        set: { preferredProvider = $0 }
                    )) {
                        ForEach(usageManager.enabledProviders) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Quota History")
                .font(.title2.weight(.semibold))
            Text("Quota utilization over the locally retained refresh history.")
                .font(.callout)
                .foregroundColor(.secondary)
        }
    }

    private func currentUsageSummary(_ usage: ProviderUsage) -> some View {
        HStack(spacing: 12) {
            ForEach(usage.limits) { limit in
                VStack(alignment: .leading, spacing: 4) {
                    Text(limit.label)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(limit.formattedUsed)
                        .font(.title3.weight(.semibold))
                    Text(limit.formattedRemaining)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if let resetsAt = limit.resetsAt {
                        Text("Resets \(resetsAt, style: .relative)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(NSColor.controlBackgroundColor))
                )
            }
        }
    }

    private func sampleDetails(date: Date, limits: [UsageLimit]) -> some View {
        HStack(spacing: 10) {
            Text("Recorded \(date.formatted(date: .abbreviated, time: .shortened))")
                .foregroundStyle(.secondary)
            ForEach(limits) { limit in
                Text("\(limit.label) \(limit.formattedRemaining)")
                    .monospacedDigit()
            }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color(NSColor.controlBackgroundColor))
        )
        .accessibilityElement(children: .combine)
    }
}

private enum UsageHistorySection: String, CaseIterable, Identifiable {
    case tokens
    case quota

    var id: String { rawValue }
    var title: String { self == .tokens ? "Token Usage" : "Quota History" }
}

private enum QuotaHistoryRange: String, CaseIterable, Identifiable {
    case oneDay
    case sevenDays

    var id: String { rawValue }
    var title: String { self == .oneDay ? "24h" : "7d" }
    var interval: TimeInterval { self == .oneDay ? 24 * 60 * 60 : 7 * 24 * 60 * 60 }
}

enum QuotaHistorySnapshotSelection {
    static func nearestSnapshot(
        to selectedDate: Date,
        in history: [UsageSnapshot],
        provider: UsageProvider,
        within range: ClosedRange<Date>
    ) -> UsageSnapshot? {
        history
            .filter { range.contains($0.generatedAt) }
            .filter { snapshot in
                guard let usage = snapshot.usage(for: provider) else { return false }
                return !usage.isStale && !usage.limits.isEmpty
            }
            .min {
                let leftDistance = abs($0.generatedAt.timeIntervalSince(selectedDate))
                let rightDistance = abs($1.generatedAt.timeIntervalSince(selectedDate))
                if leftDistance == rightDistance {
                    return $0.generatedAt > $1.generatedAt
                }
                return leftDistance < rightDistance
            }
    }

    static func seriesKey(for window: String, at date: Date, resetMarkers: [Date]) -> String {
        guard window == "Weekly" else { return window }
        let segment = resetMarkers.reduce(into: 0) { count, marker in
            if marker <= date { count += 1 }
        }
        return "Weekly-\(segment)"
    }
}

enum WeeklyResetMarkerDeriver {
    static func markers(
        in snapshots: [UsageSnapshot],
        provider: UsageProvider,
        endingAt now: Date
    ) -> [Date] {
        let observations = snapshots.enumerated().compactMap { index, snapshot -> Observation? in
            guard snapshot.generatedAt <= now,
                  let usage = snapshot.usage(for: provider),
                  !usage.isStale,
                  let weeklyLimit = usage.limits.first(where: { $0.label == "Weekly" }),
                  let resetsAt = weeklyLimit.resetsAt,
                  resetsAt > snapshot.generatedAt else {
                return nil
            }
            return Observation(date: snapshot.generatedAt, resetsAt: resetsAt, sourceIndex: index)
        }.sorted {
            if $0.date == $1.date { return $0.sourceIndex < $1.sourceIndex }
            return $0.date < $1.date
        }

        guard var previous = observations.first else { return [] }
        var markers: [Date] = []
        for current in observations.dropFirst() where current.date > previous.date {
            if WeeklyResetWindowTransition.confirmsBoundary(
                beforeSampleAt: previous.date,
                beforeResetAt: previous.resetsAt,
                afterSampleAt: current.date,
                afterResetAt: current.resetsAt,
                now: now
            ),
               !markers.contains(where: { abs($0.timeIntervalSince(previous.resetsAt)) <= 60 }) {
                markers.append(previous.resetsAt)
            }
            previous = current
        }
        return markers
    }

    private struct Observation {
        let date: Date
        let resetsAt: Date
        let sourceIndex: Int
    }
}

private struct UsageHistoryPoint: Identifiable {
    let date: Date
    let window: String
    let usedPercent: Double

    var id: String {
        "\(date.timeIntervalSince1970)-\(window)"
    }
}
