import Charts
import SwiftUI

struct UsageHistoryView: View {
    @ObservedObject var usageManager: UsageManager
    @AppStorage(UsageHistoryStore.enabledKey) private var historyEnabled = true
    @State private var preferredProvider: UsageProvider = .claude
    @State private var selectedSection: UsageHistorySection = .tokens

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
            guard let usage = snapshot.usage(for: selectedProvider) else { return [] }
            return usage.limits.map { limit in
                UsageHistoryPoint(
                    date: snapshot.generatedAt,
                    window: limit.label,
                    usedPercent: limit.usedPercent
                )
            }
        }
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
                    if let date = points.last?.date {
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
                } else if points.isEmpty {
                    Text("Usage history will appear after the next successful refresh.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 36)
                } else {
                    Chart(points) { point in
                        LineMark(
                            x: .value("Refresh", point.date),
                            y: .value("Used", point.usedPercent)
                        )
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(by: .value("Window", point.window))

                        PointMark(
                            x: .value("Refresh", point.date),
                            y: .value("Used", point.usedPercent)
                        )
                        .foregroundStyle(by: .value("Window", point.window))
                    }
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
                    .chartForegroundStyleScale(domain: Array(Set(points.map(\.window))).sorted()) { window in
                        window == "Session" ? Color.blue : Color.purple
                    }
                    .chartLegend(position: .top, alignment: .leading)
                    .frame(height: 245)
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
}

private enum UsageHistorySection: String, CaseIterable, Identifiable {
    case tokens
    case quota

    var id: String { rawValue }
    var title: String { self == .tokens ? "Token Usage" : "Quota History" }
}

private struct UsageHistoryPoint: Identifiable {
    let date: Date
    let window: String
    let usedPercent: Double

    var id: String {
        "\(date.timeIntervalSince1970)-\(window)"
    }
}
