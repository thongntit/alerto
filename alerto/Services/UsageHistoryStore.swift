import Foundation

/// Persists only provider-reported quota metadata for the local usage history view.
/// No credentials, prompts, responses, or request payloads are stored.
struct UsageHistoryStore {
    static let shared = UsageHistoryStore()

    static let enabledKey = "usageHistoryEnabled"
    static let historyKey = "usageHistory.v1"

    private static let retentionInterval: TimeInterval = 8 * 24 * 60 * 60
    private static let fineResolutionInterval: TimeInterval = 24 * 60 * 60
    private static let compactionBucketInterval: TimeInterval = 5 * 60

    private let defaults: UserDefaults
    private let maxEntries: Int
    private let enabledDefaultsKey: String
    private let historyDefaultsKey: String

    init(
        defaults: UserDefaults = .standard,
        maxEntries: Int = 3_600,
        enabledKey: String = UsageHistoryStore.enabledKey,
        historyKey: String = UsageHistoryStore.historyKey
    ) {
        self.defaults = defaults
        self.maxEntries = max(1, maxEntries)
        self.enabledDefaultsKey = enabledKey
        self.historyDefaultsKey = historyKey
    }

    var isEnabled: Bool {
        defaults.object(forKey: enabledDefaultsKey) as? Bool ?? true
    }

    func load() -> [UsageSnapshot] {
        guard isEnabled,
              let data = defaults.data(forKey: historyDefaultsKey),
              let snapshots = try? JSONDecoder().decode([UsageSnapshot].self, from: data)
        else {
            return []
        }
        return retainRecentHistory(snapshots)
    }

    @discardableResult
    func append(_ snapshot: UsageSnapshot) -> [UsageSnapshot] {
        guard isEnabled else { return [] }

        var snapshots = load()
        if let lastIndex = snapshots.indices.last,
           abs(snapshots[lastIndex].generatedAt.timeIntervalSince(snapshot.generatedAt)) < 60 {
            var replacingLast = snapshots
            replacingLast[lastIndex] = snapshot

            let now = Date()
            let existingBoundaries = weeklyBoundaryPairs(in: snapshots, endingAt: now)
            let replacementBoundaries = weeklyBoundaryPairs(in: replacingLast, endingAt: now)
            let appendedBoundaries = weeklyBoundaryPairs(in: snapshots + [snapshot], endingAt: now)
            let replacementWouldLoseProof = existingBoundaries.contains { existing in
                !replacementBoundaries.contains { existing.representsSameEvent(as: $0) }
            }
            let appendConfirmsNewBoundary = appendedBoundaries.contains { candidate in
                !existingBoundaries.contains { existing in existing.representsSameEvent(as: candidate) }
            }

            if replacementWouldLoseProof || appendConfirmsNewBoundary {
                snapshots.append(snapshot)
            } else {
                snapshots = replacingLast
            }
        } else {
            snapshots.append(snapshot)
        }

        snapshots = retainRecentHistory(snapshots)
        if let data = try? JSONEncoder().encode(snapshots) {
            defaults.set(data, forKey: historyDefaultsKey)
        }
        return snapshots
    }

    func clear() {
        defaults.removeObject(forKey: historyDefaultsKey)
    }

    private func retainRecentHistory(_ snapshots: [UsageSnapshot]) -> [UsageSnapshot] {
        guard !snapshots.isEmpty else { return [] }

        // Sort stably so rows with identical timestamps keep their original order.
        let ordered = snapshots.enumerated().sorted { lhs, rhs in
            if lhs.element.generatedAt == rhs.element.generatedAt {
                return lhs.offset < rhs.offset
            }
            return lhs.element.generatedAt < rhs.element.generatedAt
        }.map(\.element)

        guard let latestDate = ordered.last?.generatedAt else { return [] }
        let retentionCutoff = latestDate.addingTimeInterval(-Self.retentionInterval)
        let fineResolutionCutoff = latestDate.addingTimeInterval(-Self.fineResolutionInterval)
        let retained = ordered.filter { $0.generatedAt >= retentionCutoff }
        let protectedIndices = Set(weeklyBoundaryPairs(in: retained, endingAt: Date()).flatMap {
            [$0.beforeIndex, $0.afterIndex]
        })

        var latestByBucket: [Int64: (index: Int, snapshot: UsageSnapshot)] = [:]
        var preserved: [(index: Int, snapshot: UsageSnapshot)] = []
        for (index, snapshot) in retained.enumerated() {
            if snapshot.generatedAt >= fineResolutionCutoff || protectedIndices.contains(index) {
                preserved.append((index, snapshot))
                continue
            }

            let bucket = Int64(floor(snapshot.generatedAt.timeIntervalSince1970 / Self.compactionBucketInterval))
            latestByBucket[bucket] = (index, snapshot)
        }

        let retainedInOrder = (preserved + Array(latestByBucket.values)).sorted { lhs, rhs in
            if lhs.snapshot.generatedAt == rhs.snapshot.generatedAt { return lhs.index < rhs.index }
            return lhs.snapshot.generatedAt < rhs.snapshot.generatedAt
        }
        return Array(retainedInOrder.suffix(maxEntries).map(\.snapshot))
    }

    private func weeklyBoundaryPairs(
        in snapshots: [UsageSnapshot],
        endingAt now: Date
    ) -> [WeeklyBoundaryPair] {
        var pairs: [WeeklyBoundaryPair] = []
        for provider in UsageProvider.allCases {
            var previous: (index: Int, date: Date, resetsAt: Date)?
            for (index, snapshot) in snapshots.enumerated() {
                guard snapshot.generatedAt <= now,
                      let usage = snapshot.usage(for: provider),
                      !usage.isStale,
                      let limit = usage.limits.first(where: { $0.label == "Weekly" }),
                      let resetsAt = limit.resetsAt,
                      resetsAt > snapshot.generatedAt else {
                    continue
                }

                let current = (index: index, date: snapshot.generatedAt, resetsAt: resetsAt)
                if let previous {
                    guard current.date > previous.date else { continue }
                    if WeeklyResetWindowTransition.confirmsBoundary(
                        beforeSampleAt: previous.date,
                        beforeResetAt: previous.resetsAt,
                        afterSampleAt: current.date,
                        afterResetAt: current.resetsAt,
                        now: now
                    ) {
                        pairs.append(WeeklyBoundaryPair(
                            provider: provider,
                            beforeIndex: previous.index,
                            afterIndex: current.index,
                            resetAt: previous.resetsAt
                        ))
                    }
                }
                previous = current
            }
        }
        return pairs
    }

    private struct WeeklyBoundaryPair {
        let provider: UsageProvider
        let beforeIndex: Int
        let afterIndex: Int
        let resetAt: Date

        func representsSameEvent(as other: WeeklyBoundaryPair) -> Bool {
            provider == other.provider && abs(resetAt.timeIntervalSince(other.resetAt)) <= 60
        }
    }
}
