import AppKit
import SwiftUI
import XCTest
@testable import Alerto

final class FocusSessionTrackerTests: XCTestCase {
    @MainActor
    func testUntimedCountsPersistAcrossRelaunchWithoutMessageData() throws {
        let defaults = try makeDefaults()
        let start = Date(timeIntervalSince1970: 1_000)
        let tracker = FocusSessionTracker(defaults: defaults)

        tracker.start(at: start)
        tracker.recordNotification(type: .complete, at: start.addingTimeInterval(60))
        tracker.recordNotification(type: .attention, at: start.addingTimeInterval(120))
        tracker.markInterruption(at: start.addingTimeInterval(150))
        tracker.end(at: start.addingTimeInterval(180))

        let reloadedTracker = FocusSessionTracker(defaults: defaults)
        XCTAssertEqual(reloadedTracker.notificationCountsByType, [.complete: 1, .attention: 1])
        XCTAssertEqual(reloadedTracker.manualInterruptionCount(), 1)

        let storedSession = try XCTUnwrap(defaults.data(forKey: "focusSession.latest.v1"))
        let storedText = try XCTUnwrap(String(data: storedSession, encoding: .utf8))
        XCTAssertFalse(storedText.contains("message"))
        XCTAssertFalse(storedText.contains("secret notification body"))
    }

    @MainActor
    func testStartIsInclusiveAndEndIsExclusive() throws {
        let defaults = try makeDefaults()
        let start = Date(timeIntervalSince1970: 2_000)
        let end = start.addingTimeInterval(60)
        let tracker = FocusSessionTracker(defaults: defaults)

        tracker.start(at: start)
        tracker.recordNotification(type: .complete, at: start)
        tracker.recordNotification(type: .attention, at: end)
        tracker.end(at: end)
        tracker.recordNotification(type: .error, at: end.addingTimeInterval(1))

        XCTAssertEqual(tracker.notificationCountsByType, [.complete: 1])
    }

    @MainActor
    func testFocusEndsAtPlannedDeadlineAndRecoveryWaitsForExplicitStart() throws {
        let start = Date(timeIntervalSince1970: 5_000)
        let tracker = FocusSessionTracker(defaults: try makeDefaults(), now: start)
        let focusDeadline = start.addingTimeInterval(25 * 60)
        tracker.startTimed(focusMinutes: 25, recoveryMinutes: 5, at: start)
        tracker.reconcile(at: focusDeadline.addingTimeInterval(-0.001))
        XCTAssertEqual(tracker.status, .running(.focus, deadline: focusDeadline))

        tracker.reconcile(at: focusDeadline)
        XCTAssertEqual(tracker.session?.endedAt, focusDeadline)
        XCTAssertEqual(tracker.status, .recoveryReady)
        XCTAssertFalse(tracker.canMarkInterruption)

        let recoveryStart = focusDeadline.addingTimeInterval(7_200)
        tracker.reconcile(at: recoveryStart)
        XCTAssertEqual(tracker.status, .recoveryReady)
        tracker.startRecovery(at: recoveryStart)
        let recoveryDeadline = recoveryStart.addingTimeInterval(300)
        XCTAssertEqual(tracker.status, .running(.recovery, deadline: recoveryDeadline))
        tracker.reconcile(at: recoveryDeadline.addingTimeInterval(-1))
        XCTAssertEqual(tracker.status, .running(.recovery, deadline: recoveryDeadline))
        tracker.reconcile(at: recoveryDeadline)
        XCTAssertEqual(tracker.status, .completed(recoveryEndedAt: recoveryDeadline))
    }

    @MainActor
    func testRelaunchReconcilesBothPhasesAtTheirSavedDeadlines() throws {
        let defaults = try makeDefaults()
        let start = Date(timeIntervalSince1970: 7_000)
        let focusDeadline = start.addingTimeInterval(600)
        let tracker = FocusSessionTracker(defaults: defaults, now: start)
        tracker.startTimed(focusMinutes: 10, recoveryMinutes: 2, at: start)

        let reopenedMidFocus = FocusSessionTracker(defaults: defaults, now: start.addingTimeInterval(300))
        XCTAssertEqual(reopenedMidFocus.status, .running(.focus, deadline: focusDeadline))

        let wakeTime = focusDeadline.addingTimeInterval(600)
        let reopenedAfterFocus = FocusSessionTracker(defaults: defaults, now: wakeTime)
        XCTAssertEqual(reopenedAfterFocus.status, .recoveryReady)
        XCTAssertEqual(reopenedAfterFocus.session?.endedAt, focusDeadline)
        XCTAssertEqual(reopenedAfterFocus.session?.id, tracker.session?.id)

        reopenedAfterFocus.startRecovery(at: wakeTime)
        let recoveryDeadline = wakeTime.addingTimeInterval(120)
        let reopenedAfterRecovery = FocusSessionTracker(defaults: defaults, now: wakeTime.addingTimeInterval(300))
        XCTAssertEqual(reopenedAfterRecovery.status, .completed(recoveryEndedAt: recoveryDeadline))
        XCTAssertEqual(reopenedAfterRecovery.session?.endedAt, focusDeadline)
    }

    @MainActor
    func testPauseFreezesFocusAndRecoveryAcrossRelaunch() throws {
        let defaults = try makeDefaults()
        let start = Date(timeIntervalSince1970: 9_000)
        let tracker = FocusSessionTracker(defaults: defaults, now: start)
        tracker.startTimed(focusMinutes: 2, recoveryMinutes: 1, at: start)
        tracker.pause(at: start.addingTimeInterval(20))

        let focusResumeTime = start.addingTimeInterval(600)
        let reopenedPausedFocus = FocusSessionTracker(defaults: defaults, now: focusResumeTime)
        XCTAssertEqual(reopenedPausedFocus.status, .paused(.focus, remaining: 100))
        reopenedPausedFocus.resume(at: focusResumeTime)
        reopenedPausedFocus.pause(at: focusResumeTime.addingTimeInterval(30))
        XCTAssertEqual(reopenedPausedFocus.status, .paused(.focus, remaining: 70))

        let secondFocusResumeTime = focusResumeTime.addingTimeInterval(600)
        reopenedPausedFocus.resume(at: secondFocusResumeTime)
        let focusDeadline = secondFocusResumeTime.addingTimeInterval(70)
        XCTAssertEqual(reopenedPausedFocus.status, .running(.focus, deadline: focusDeadline))
        reopenedPausedFocus.startRecovery(at: focusDeadline)
        reopenedPausedFocus.pause(at: focusDeadline.addingTimeInterval(10))

        let recoveryResumeTime = focusDeadline.addingTimeInterval(600)
        let reopenedPausedRecovery = FocusSessionTracker(defaults: defaults, now: recoveryResumeTime)
        XCTAssertEqual(reopenedPausedRecovery.status, .paused(.recovery, remaining: 50))
        reopenedPausedRecovery.resume(at: recoveryResumeTime)
        let recoveryDeadline = recoveryResumeTime.addingTimeInterval(50)
        XCTAssertEqual(reopenedPausedRecovery.status, .running(.recovery, deadline: recoveryDeadline))
        reopenedPausedRecovery.reconcile(at: recoveryDeadline.addingTimeInterval(600))
        XCTAssertEqual(reopenedPausedRecovery.status, .completed(recoveryEndedAt: recoveryDeadline))
    }

    @MainActor
    func testInterruptionCountsExcludePausesRecoveryAndExactEnd() throws {
        let start = Date(timeIntervalSince1970: 12_000)
        let pausedAt = start.addingTimeInterval(20)
        let resumedAt = start.addingTimeInterval(40)
        let deadline = start.addingTimeInterval(80)
        let tracker = FocusSessionTracker(defaults: try makeDefaults(), now: start)
        tracker.startTimed(focusMinutes: 1, recoveryMinutes: 1, at: start)
        tracker.recordNotification(type: .complete, at: start, receivedAt: start)
        tracker.markInterruption(at: start)
        tracker.recordNotification(type: .error, at: pausedAt, receivedAt: pausedAt)
        tracker.markInterruption(at: pausedAt)
        tracker.pause(at: pausedAt)
        XCTAssertFalse(tracker.canMarkInterruption)
        tracker.markInterruption(at: pausedAt.addingTimeInterval(5))
        tracker.resume(at: resumedAt)
        tracker.recordNotification(type: .error, at: pausedAt.addingTimeInterval(10), receivedAt: resumedAt)
        tracker.recordNotification(type: .attention, at: resumedAt, receivedAt: resumedAt)
        tracker.markInterruption(at: resumedAt)
        tracker.recordNotification(type: .error, at: deadline, receivedAt: deadline)
        tracker.markInterruption(at: deadline)
        tracker.startRecovery(at: deadline)
        tracker.recordNotification(type: .error, at: deadline.addingTimeInterval(1), receivedAt: deadline.addingTimeInterval(1))
        tracker.markInterruption(at: deadline.addingTimeInterval(1))

        XCTAssertEqual(tracker.notificationCountsByType, [.complete: 1, .attention: 1])
        XCTAssertEqual(tracker.manualInterruptionCount(through: deadline.addingTimeInterval(600)), 2)
    }

    @MainActor
    func testManualEndAndSkipNeverCompleteRecovery() throws {
        let start = Date(timeIntervalSince1970: 15_000)
        let tracker = FocusSessionTracker(defaults: try makeDefaults(), now: start)
        tracker.startTimed(focusMinutes: 1, recoveryMinutes: 1, at: start)
        let earlyEnd = start.addingTimeInterval(15)
        tracker.end(at: earlyEnd)
        tracker.startRecovery(at: earlyEnd)
        tracker.reconcile(at: start.addingTimeInterval(300))
        XCTAssertEqual(tracker.status, .stopped(.focusEndedEarly))
        XCTAssertEqual(tracker.session?.endedAt, earlyEnd)

        let secondStart = start.addingTimeInterval(600)
        tracker.startTimed(focusMinutes: 1, recoveryMinutes: 1, at: secondStart)
        let secondDeadline = secondStart.addingTimeInterval(60)
        tracker.end(at: secondDeadline)
        XCTAssertEqual(tracker.status, .recoveryReady)
        tracker.end(at: secondDeadline)
        XCTAssertEqual(tracker.status, .stopped(.recoverySkipped))
        XCTAssertEqual(tracker.session?.endedAt, secondDeadline)

        let thirdStart = start.addingTimeInterval(1_200)
        tracker.startTimed(focusMinutes: 1, recoveryMinutes: 1, at: thirdStart)
        let thirdDeadline = thirdStart.addingTimeInterval(60)
        tracker.startRecovery(at: thirdDeadline)
        tracker.pause(at: thirdDeadline.addingTimeInterval(20))
        tracker.end(at: thirdDeadline.addingTimeInterval(30))
        tracker.resume(at: thirdDeadline.addingTimeInterval(31))
        tracker.reconcile(at: thirdDeadline.addingTimeInterval(300))
        XCTAssertEqual(tracker.status, .stopped(.recoveryEndedEarly))
        XCTAssertEqual(tracker.session?.endedAt, thirdDeadline)
    }

    @MainActor
    func testInvalidDurationsAndDuplicateStartsDoNotOverwriteAnActivePlan() throws {
        let start = Date(timeIntervalSince1970: 17_000)
        let tracker = FocusSessionTracker(defaults: try makeDefaults(), now: start)
        tracker.startTimed(focusMinutes: 0, recoveryMinutes: 5, at: start)
        tracker.startTimed(focusMinutes: 25, recoveryMinutes: 61, at: start)
        XCTAssertNil(tracker.session)
        tracker.startTimed(focusMinutes: 25, recoveryMinutes: 5, at: start)
        let originalID = tracker.session?.id
        tracker.startTimed(focusMinutes: 15, recoveryMinutes: 2, at: start.addingTimeInterval(1))
        tracker.startRecovery(at: start.addingTimeInterval(1))
        XCTAssertEqual(tracker.status, .running(.focus, deadline: start.addingTimeInterval(25 * 60)))
        XCTAssertEqual(tracker.session?.id, originalID)
        XCTAssertEqual(tracker.session?.plan?.recoveryMinutes, 5)
    }

    @MainActor
    func testDeadlineObserverAdvancesFocusWithoutAView() async throws {
        let tracker = FocusSessionTracker(defaults: try makeDefaults())
        let start = Date.now.addingTimeInterval(-59.5)
        tracker.startTimed(focusMinutes: 1, recoveryMinutes: 1, at: start)
        tracker.observeClock()
        let timeout = Date.now.addingTimeInterval(5)
        while tracker.status != .recoveryReady && Date.now < timeout {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(tracker.status, .recoveryReady)
        XCTAssertEqual(tracker.session?.endedAt, start.addingTimeInterval(60))
    }

    @MainActor
    func testRenderNativeMenuTimerStates() throws {
        let start = Date.now
        let tracker = FocusSessionTracker(defaults: try makeDefaults(), now: start)
        try attachMenuTimer(tracker, name: "Focus timer setup")

        tracker.startTimed(focusMinutes: 25, recoveryMinutes: 5, at: start)
        try attachMenuTimer(tracker, name: "Focus countdown")

        tracker.pause(at: start.addingTimeInterval(300))
        try attachMenuTimer(tracker, name: "Focus paused")

        let recoveryStart = Date.now
        let recoveryTracker = FocusSessionTracker(defaults: try makeDefaults(), now: recoveryStart)
        let focusStart = recoveryStart.addingTimeInterval(-25 * 60)
        recoveryTracker.startTimed(focusMinutes: 25, recoveryMinutes: 5, at: focusStart)
        recoveryTracker.reconcile(at: recoveryStart)
        try attachMenuTimer(recoveryTracker, name: "Recovery ready")

        recoveryTracker.startRecovery(at: recoveryStart)
        try attachMenuTimer(recoveryTracker, name: "Recovery countdown")

        recoveryTracker.reconcile(at: recoveryStart.addingTimeInterval(300))
        try attachMenuTimer(recoveryTracker, name: "Recovery complete")
    }

    @MainActor
    private func attachMenuTimer(_ tracker: FocusSessionTracker, name: String) throws {
        let host = NSHostingView(rootView: FocusSessionView(tracker: tracker)
            .padding(12)
            .frame(width: 360)
            .background(Color(nsColor: .controlBackgroundColor)))
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, 360)
        XCTAssertGreaterThan(host.bounds.height, 50)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "FocusSessionTrackerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }
}
