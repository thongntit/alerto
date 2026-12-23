import XCTest
@testable import Alerto

final class UsageHistoryStoreTests: XCTestCase {
    func testSnapshotsRoundTripAndAreCapped() throws {
        let defaults = try makeDefaults()
        let store = UsageHistoryStore(
            defaults: defaults,
            maxEntries: 2,
            enabledKey: "history-enabled",
            historyKey: "history"
        )

        _ = store.append(snapshot(at: 1_000, used: 10))
        _ = store.append(snapshot(at: 1_300, used: 20))
        let entries = store.append(snapshot(at: 1_600, used: 30))

        XCTAssertEqual(entries.map(\.generatedAt), [
            Date(timeIntervalSince1970: 1_300),
            Date(timeIntervalSince1970: 1_600)
        ])
        XCTAssertEqual(store.load(), entries)
    }

    func testLoadKeepsEightDaysAndIncludesTheCutoffSample() throws {
        let defaults = try makeDefaults()
        let store = UsageHistoryStore(
            defaults: defaults,
            enabledKey: "history-enabled",
            historyKey: "history"
        )
        let latest = Date(timeIntervalSince1970: 1_000_000_000)
        let cutoff = latest.addingTimeInterval(-8 * 24 * 60 * 60)
        let fineResolutionCutoff = latest.addingTimeInterval(-24 * 60 * 60)
        let snapshots = [
            snapshot(at: cutoff.timeIntervalSince1970 - 1, used: 1),
            snapshot(at: cutoff.timeIntervalSince1970, used: 2),
            snapshot(at: fineResolutionCutoff.timeIntervalSince1970 - 60, used: 3),
            snapshot(at: fineResolutionCutoff.timeIntervalSince1970, used: 4),
            snapshot(at: latest.timeIntervalSince1970, used: 5)
        ]
        defaults.set(try JSONEncoder().encode(snapshots), forKey: "history")

        XCTAssertEqual(store.load().map(\.generatedAt), Array(snapshots.dropFirst()).map(\.generatedAt))
    }

    func testOlderRowsCompactToLatestSamplePerFiveMinuteBucket() throws {
        let defaults = try makeDefaults()
        let store = UsageHistoryStore(
            defaults: defaults,
            enabledKey: "history-enabled",
            historyKey: "history"
        )
        let latest = 1_000_000_000.0
        let oldStart = floor((latest - 2 * 24 * 60 * 60) / 300) * 300
        let fineResolutionCutoff = latest - 24 * 60 * 60
        let snapshots = [
            snapshot(at: oldStart + 10, used: 10),
            snapshot(at: oldStart + 100, used: 20),
            snapshot(at: oldStart + 310, used: 30),
            snapshot(at: fineResolutionCutoff + 60, used: 40),
            snapshot(at: fineResolutionCutoff + 120, used: 50),
            snapshot(at: latest, used: 60)
        ]
        defaults.set(try JSONEncoder().encode(snapshots), forKey: "history")

        XCTAssertEqual(store.load().map(\.generatedAt), [
            Date(timeIntervalSince1970: oldStart + 100),
            Date(timeIntervalSince1970: oldStart + 310),
            Date(timeIntervalSince1970: fineResolutionCutoff + 60),
            Date(timeIntervalSince1970: fineResolutionCutoff + 120),
            Date(timeIntervalSince1970: latest)
        ])
    }

    func testSnapshotWithinOneMinuteReplacesLastEntry() throws {
        let defaults = try makeDefaults()
        let store = UsageHistoryStore(
            defaults: defaults,
            enabledKey: "history-enabled",
            historyKey: "history"
        )

        _ = store.append(snapshot(at: 1_000, used: 10))
        let entries = store.append(snapshot(at: 1_030, used: 40))

        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].generatedAt, Date(timeIntervalSince1970: 1_030))
        XCTAssertEqual(entries[0].usage(for: .claude)?.limits.first?.usedPercent, 40)
    }

    func testWeeklyRolloverWithinOneMinutePreservesBoundaryAndLatestSample() throws {
        let defaults = try makeDefaults()
        let store = UsageHistoryStore(
            defaults: defaults,
            enabledKey: "history-enabled",
            historyKey: "history"
        )
        let now = Date()
        let oldReset = floor((now.timeIntervalSince1970 - 3 * 24 * 60 * 60) / 300) * 300 + 150
        let nextReset = oldReset + 7 * 24 * 60 * 60
        let before = oldReset - 30
        let firstAfter = oldReset + 10
        let latestAfter = oldReset + 35
        XCTAssertEqual(floor(before / 300), floor(latestAfter / 300))

        _ = store.append(weeklySnapshot(at: before, resetsAt: oldReset))
        let afterBoundary = store.append(weeklySnapshot(at: firstAfter, resetsAt: nextReset))
        XCTAssertEqual(afterBoundary.map(\.generatedAt), [
            Date(timeIntervalSince1970: before),
            Date(timeIntervalSince1970: firstAfter)
        ])

        let coalescedAfterBoundary = store.append(
            weeklySnapshot(at: latestAfter, resetsAt: nextReset + 6, usedPercent: 63)
        )
        XCTAssertEqual(coalescedAfterBoundary.map(\.generatedAt), [
            Date(timeIntervalSince1970: before),
            Date(timeIntervalSince1970: latestAfter)
        ])
        XCTAssertEqual(
            coalescedAfterBoundary.last?.usage(for: .codex)?.limits.first?.formattedRemaining,
            "37% left"
        )

        _ = store.append(weeklySnapshot(at: now.timeIntervalSince1970, resetsAt: now.addingTimeInterval(7 * 24 * 60 * 60).timeIntervalSince1970))
        let retained = store.load()
        XCTAssertTrue(retained.contains { $0.generatedAt == Date(timeIntervalSince1970: before) })
        XCTAssertTrue(retained.contains { $0.generatedAt == Date(timeIntervalSince1970: latestAfter) })
    }

    func testCompactionRetainsRolloverEvidenceAcrossAnExpiredObservation() throws {
        let defaults = try makeDefaults()
        let store = UsageHistoryStore(defaults: defaults, enabledKey: "history-enabled", historyKey: "history")
        let now = Date().timeIntervalSince1970
        let oldReset = floor((now - 3 * 24 * 60 * 60) / 300) * 300 + 150
        let nextReset = oldReset + 7 * 24 * 60 * 60
        let before = weeklySnapshot(at: oldReset - 15, resetsAt: oldReset)
        let expired = weeklySnapshot(at: oldReset + 8, resetsAt: oldReset)
        let after = weeklySnapshot(at: oldReset + 25, resetsAt: nextReset)
        let latest = weeklySnapshot(at: now, resetsAt: nextReset)
        defaults.set(try JSONEncoder().encode([before, expired, after, latest]), forKey: "history")

        let stored = store.load()
        XCTAssertTrue(stored.contains(before))
        XCTAssertTrue(stored.contains(after))
    }

    func testDisabledHistoryDoesNotPersist() throws {
        let defaults = try makeDefaults()
        defaults.set(false, forKey: "history-enabled")
        let store = UsageHistoryStore(
            defaults: defaults,
            enabledKey: "history-enabled",
            historyKey: "history"
        )

        XCTAssertTrue(store.append(snapshot(at: 1_000, used: 10)).isEmpty)
        XCTAssertTrue(store.load().isEmpty)
        XCTAssertNil(defaults.data(forKey: "history"))
    }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "UsageHistoryStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(true, forKey: "history-enabled")
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func snapshot(at timestamp: TimeInterval, used: Double) -> UsageSnapshot {
        UsageSnapshot(
            generatedAt: Date(timeIntervalSince1970: timestamp),
            providers: [
                ProviderUsage(
                    provider: .claude,
                    plan: nil,
                    isStale: false,
                    limits: [
                        UsageLimit(
                            label: "Session",
                            remainingPercent: 100 - used,
                            resetsAt: Date(timeIntervalSince1970: timestamp + 1_000)
                        )
                    ]
                )
            ]
        )
    }

    private func weeklySnapshot(
        at timestamp: TimeInterval,
        resetsAt: TimeInterval,
        usedPercent: Double = 10
    ) -> UsageSnapshot {
        UsageSnapshot(
            generatedAt: Date(timeIntervalSince1970: timestamp),
            providers: [
                ProviderUsage(
                    provider: .codex,
                    plan: "Plus",
                    isStale: false,
                    limits: [
                        UsageLimit(
                            label: "Weekly",
                            remainingPercent: 100 - usedPercent,
                            resetsAt: Date(timeIntervalSince1970: resetsAt)
                        )
                    ]
                )
            ]
        )
    }
}
