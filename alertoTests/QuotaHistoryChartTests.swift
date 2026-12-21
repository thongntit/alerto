import XCTest
@testable import Alerto

final class QuotaHistoryChartTests: XCTestCase {
    func testMarksOnlyAWeeklyWindowObservedAfterItsScheduledReset() {
        let oldReset = Date(timeIntervalSince1970: 1_000_000_000)
        let snapshots = [
            snapshot(at: oldReset.addingTimeInterval(-300), resetsAt: oldReset),
            snapshot(
                at: oldReset,
                resetsAt: oldReset.addingTimeInterval(7 * 24 * 60 * 60 + 4)
            )
        ]

        XCTAssertEqual(
            WeeklyResetMarkerDeriver.markers(
                in: snapshots,
                provider: .codex,
                endingAt: oldReset.addingTimeInterval(180)
            ),
            [oldReset]
        )
    }

    func testTreatsResetTimeJitterWithinSixtySecondsAsTheSameEvent() {
        let oldReset = Date(timeIntervalSince1970: 1_000_000_000)
        let snapshots = [
            snapshot(at: oldReset.addingTimeInterval(-300), resetsAt: oldReset),
            snapshot(
                at: oldReset.addingTimeInterval(1),
                resetsAt: oldReset.addingTimeInterval(6)
            )
        ]

        XCTAssertTrue(WeeklyResetMarkerDeriver.markers(
            in: snapshots,
            provider: .codex,
            endingAt: oldReset.addingTimeInterval(20)
        ).isEmpty)
    }

    func testStaleRowsDoNotConfirmAReset() {
        let oldReset = Date(timeIntervalSince1970: 1_000_000_000)
        let snapshots = [
            snapshot(at: oldReset.addingTimeInterval(-300), resetsAt: oldReset),
            snapshot(
                at: oldReset.addingTimeInterval(120),
                resetsAt: oldReset.addingTimeInterval(7 * 24 * 60 * 60),
                isStale: true
            )
        ]

        XCTAssertTrue(WeeklyResetMarkerDeriver.markers(
            in: snapshots,
            provider: .codex,
            endingAt: oldReset.addingTimeInterval(180)
        ).isEmpty)
    }

    func testValidObservationCanConfirmResetAcrossIgnoredStaleRow() {
        let oldReset = Date(timeIntervalSince1970: 1_000_000_000)
        let snapshots = [
            snapshot(at: oldReset.addingTimeInterval(-300), resetsAt: oldReset),
            snapshot(
                at: oldReset.addingTimeInterval(30),
                resetsAt: oldReset.addingTimeInterval(7 * 24 * 60 * 60),
                isStale: true
            ),
            snapshot(
                at: oldReset.addingTimeInterval(120),
                resetsAt: oldReset.addingTimeInterval(7 * 24 * 60 * 60 + 4)
            )
        ]

        XCTAssertEqual(WeeklyResetMarkerDeriver.markers(
            in: snapshots,
            provider: .codex,
            endingAt: oldReset.addingTimeInterval(180)
        ), [oldReset])
    }

    func testMissingResetObservationDoesNotEraseLastKnownWeeklyWindow() {
        let oldReset = Date(timeIntervalSince1970: 1_000_000_000)
        let snapshots = [
            snapshot(at: oldReset.addingTimeInterval(-300), resetsAt: oldReset),
            snapshot(at: oldReset.addingTimeInterval(30), resetsAt: nil),
            snapshot(
                at: oldReset.addingTimeInterval(120),
                resetsAt: oldReset.addingTimeInterval(7 * 24 * 60 * 60 + 4)
            )
        ]

        XCTAssertEqual(WeeklyResetMarkerDeriver.markers(
            in: snapshots,
            provider: .codex,
            endingAt: oldReset.addingTimeInterval(180)
        ), [oldReset])
    }

    func testMissingResetDatesAndNonWeeklyLimitsDoNotCreateMarkers() {
        let oldReset = Date(timeIntervalSince1970: 1_000_000_000)
        let afterReset = oldReset.addingTimeInterval(7 * 24 * 60 * 60)
        let snapshots = [
            snapshot(at: oldReset.addingTimeInterval(-300), resetsAt: nil),
            snapshot(at: afterReset, resetsAt: oldReset.addingTimeInterval(7 * 24 * 60 * 60)),
            snapshot(
                at: afterReset.addingTimeInterval(120),
                resetsAt: oldReset.addingTimeInterval(14 * 24 * 60 * 60),
                label: "Session"
            )
        ]

        XCTAssertTrue(WeeklyResetMarkerDeriver.markers(
            in: snapshots,
            provider: .codex,
            endingAt: afterReset.addingTimeInterval(300)
        ).isEmpty)
    }

    func testDoesNotCreateMarkersBeyondTheRequestedCurrentTime() {
        let oldReset = Date(timeIntervalSince1970: 1_000_000_000)
        let snapshots = [
            snapshot(at: oldReset.addingTimeInterval(-300), resetsAt: oldReset),
            snapshot(
                at: oldReset.addingTimeInterval(120),
                resetsAt: oldReset.addingTimeInterval(7 * 24 * 60 * 60)
            )
        ]

        XCTAssertTrue(WeeklyResetMarkerDeriver.markers(
            in: snapshots,
            provider: .codex,
            endingAt: oldReset.addingTimeInterval(60)
        ).isEmpty)
    }

    func testNearestRecordedSampleUsesOnlyFreshSamplesInsideRange() throws {
        let selectedDate = Date(timeIntervalSince1970: 1_000_000_050)
        let staleNearest = snapshot(
            at: selectedDate.addingTimeInterval(2),
            resetsAt: selectedDate.addingTimeInterval(10_000),
            isStale: true
        )
        let freshNearest = snapshot(
            at: selectedDate.addingTimeInterval(20),
            resetsAt: selectedDate.addingTimeInterval(10_000)
        )
        let outsideRange = snapshot(
            at: selectedDate.addingTimeInterval(-200),
            resetsAt: selectedDate.addingTimeInterval(10_000)
        )

        let selected = QuotaHistorySnapshotSelection.nearestSnapshot(
            to: selectedDate,
            in: [staleNearest, outsideRange, freshNearest],
            provider: .codex,
            within: selectedDate.addingTimeInterval(-60)...selectedDate.addingTimeInterval(60)
        )

        XCTAssertEqual(selected?.generatedAt, freshNearest.generatedAt)
        XCTAssertEqual(selected?.usage(for: .codex)?.limits.first?.formattedRemaining, "50% left")
    }

    func testNearestRecordedSampleIgnoresRowsWithoutAvailableLimits() {
        let selectedDate = Date(timeIntervalSince1970: 1_000_000_050)
        let missingLimits = UsageSnapshot(
            generatedAt: selectedDate,
            providers: [ProviderUsage(provider: .codex, plan: nil, isStale: false, limits: [])]
        )
        let fresh = snapshot(
            at: selectedDate.addingTimeInterval(30),
            resetsAt: selectedDate.addingTimeInterval(10_000)
        )

        let selected = QuotaHistorySnapshotSelection.nearestSnapshot(
            to: selectedDate,
            in: [missingLimits, fresh],
            provider: .codex,
            within: selectedDate.addingTimeInterval(-60)...selectedDate.addingTimeInterval(60)
        )

        XCTAssertEqual(selected?.generatedAt, fresh.generatedAt)
    }

    func testWeeklySeriesBreaksAtResetWhileOtherWindowsKeepTheirSeries() {
        let marker = Date(timeIntervalSince1970: 1_000_000_000)

        XCTAssertEqual(
            QuotaHistorySnapshotSelection.seriesKey(for: "Weekly", at: marker.addingTimeInterval(-1), resetMarkers: [marker]),
            "Weekly-0"
        )
        XCTAssertEqual(
            QuotaHistorySnapshotSelection.seriesKey(for: "Weekly", at: marker.addingTimeInterval(1), resetMarkers: [marker]),
            "Weekly-1"
        )
        XCTAssertEqual(
            QuotaHistorySnapshotSelection.seriesKey(for: "Session", at: marker.addingTimeInterval(1), resetMarkers: [marker]),
            "Session"
        )
    }

    func testExpiredResetDatesDoNotConfirmANewWindow() {
        let oldReset = Date(timeIntervalSince1970: 1_000_000_000)
        let laterExpiredWindow = oldReset.addingTimeInterval(7 * 24 * 60 * 60)
        let snapshots = [
            snapshot(at: oldReset.addingTimeInterval(-300), resetsAt: oldReset),
            snapshot(at: laterExpiredWindow.addingTimeInterval(60), resetsAt: laterExpiredWindow)
        ]

        XCTAssertTrue(WeeklyResetMarkerDeriver.markers(
            in: snapshots,
            provider: .codex,
            endingAt: laterExpiredWindow.addingTimeInterval(120)
        ).isEmpty)
    }

    private func snapshot(
        at date: Date,
        resetsAt: Date?,
        isStale: Bool = false,
        label: String = "Weekly"
    ) -> UsageSnapshot {
        UsageSnapshot(
            generatedAt: date,
            providers: [ProviderUsage(
                provider: .codex,
                plan: nil,
                isStale: isStale,
                limits: [UsageLimit(label: label, remainingPercent: 50, resetsAt: resetsAt)]
            )]
        )
    }
}
