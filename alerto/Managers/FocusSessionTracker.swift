import AppKit
import Combine
import Foundation

@MainActor
final class FocusSessionTracker: ObservableObject {
    static let shared = FocusSessionTracker()

    static let focusMinuteRange = 1...180
    static let recoveryMinuteRange = 1...60

    enum Phase: String, Codable {
        case focus = "Focus"
        case recovery = "Recovery"
    }

    enum StopReason: String, Codable {
        case focusEndedEarly = "Focus ended early"
        case recoverySkipped = "Recovery skipped"
        case recoveryEndedEarly = "Recovery ended early"
    }

    enum Status: Codable, Equatable {
        case running(Phase, deadline: Date)
        case paused(Phase, remaining: TimeInterval)
        case recoveryReady
        case completed(recoveryEndedAt: Date)
        case stopped(StopReason)

        var deadline: Date? {
            if case let .running(_, deadline) = self { return deadline }
            return nil
        }
    }

    struct Session: Codable, Identifiable {
        struct NotificationEvent: Codable {
            let type: String
            let timestamp: Date
        }

        struct Plan: Codable {
            struct Pause: Codable {
                let startedAt: Date
                var endedAt: Date?

                func contains(_ date: Date) -> Bool {
                    date >= startedAt && endedAt.map { date < $0 } != false
                }
            }

            let focusMinutes: Int
            let recoveryMinutes: Int
            var status: Status
            var focusPauses: [Pause] = []
        }

        let id: UUID
        let startedAt: Date
        var endedAt: Date?
        var manualInterruptionTimes: [Date] = []
        var notificationCountsByType: [String: Int] = [:]
        var notificationEvents: [NotificationEvent] = []
        // Older sessions have no timer plan. Their existing metadata remains readable.
        var plan: Plan?

        init(startedAt: Date, plan: Plan? = nil) {
            id = UUID()
            self.startedAt = startedAt
            self.plan = plan
        }

        // Only running focus contributes to interruption totals. Boundaries are
        // start-inclusive/end-exclusive, including during pauses.
        func contains(_ date: Date) -> Bool {
            guard date >= startedAt else { return false }
            if let endedAt, date >= endedAt { return false }
            if case let .running(.focus, deadline) = plan?.status, date >= deadline { return false }
            return plan?.focusPauses.contains { $0.contains(date) } != true
        }

        mutating func finishFocus(at date: Date) {
            endedAt = date
            notificationCountsByType = Dictionary(
                grouping: notificationEvents.filter { contains($0.timestamp) },
                by: \.type
            ).mapValues(\.count)
            notificationEvents.removeAll()
        }
    }

    @Published private(set) var session: Session?

    private let defaults: UserDefaults
    private let storageKey = "focusSession.latest.v1"
    private var clockObservers: Set<AnyCancellable> = []
    private var deadlineTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, now: Date = .now) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey),
           let stored = try? JSONDecoder().decode(Session.self, from: data) {
            session = stored
        }
        reconcile(at: now)
    }

    var status: Status? { session?.plan?.status }
    var isActive: Bool { session.map { $0.endedAt == nil } ?? false }

    var canMarkInterruption: Bool {
        switch status {
        case .running(.focus, _): return true
        case nil: return isActive
        default: return false
        }
    }

    func observeClock() {
        guard clockObservers.isEmpty else { return }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemClockDidChange))
            .sink { [weak self] _ in
                Task { @MainActor in self?.clockDidChange() }
            }
            .store(in: &clockObservers)
        clockDidChange()
    }

    // Kept for untimed sessions created by the original focus tracker.
    func start(at date: Date = .now) {
        guard canStart(at: date) else { return }
        save(Session(startedAt: date))
    }

    func startTimed(focusMinutes: Int, recoveryMinutes: Int, at date: Date = .now) {
        guard Self.focusMinuteRange.contains(focusMinutes),
              Self.recoveryMinuteRange.contains(recoveryMinutes),
              canStart(at: date) else { return }
        let deadline = date.addingTimeInterval(TimeInterval(focusMinutes) * 60)
        let plan = Session.Plan(
            focusMinutes: focusMinutes,
            recoveryMinutes: recoveryMinutes,
            status: .running(.focus, deadline: deadline)
        )
        save(Session(startedAt: date, plan: plan))
    }

    private func canStart(at date: Date) -> Bool {
        reconcile(at: date)
        if isActive { return false }
        switch status {
        case .running, .paused, .recoveryReady: return false
        case .completed, .stopped, nil: return true
        }
    }

    func pause(at date: Date = .now) {
        reconcile(at: date)
        guard var current = session,
              var plan = current.plan,
              date >= current.startedAt,
              case let .running(phase, deadline) = plan.status else { return }
        plan.status = .paused(phase, remaining: deadline.timeIntervalSince(date))
        if phase == .focus {
            plan.focusPauses.append(.init(startedAt: date))
        }
        current.plan = plan
        save(current)
    }

    func resume(at date: Date = .now) {
        guard var current = session,
              var plan = current.plan,
              date >= current.startedAt,
              case let .paused(phase, remaining) = plan.status else { return }
        if phase == .focus, let index = plan.focusPauses.indices.last {
            guard date >= plan.focusPauses[index].startedAt else { return }
            plan.focusPauses[index].endedAt = date
        }
        plan.status = .running(phase, deadline: date.addingTimeInterval(remaining))
        current.plan = plan
        save(current)
    }

    func startRecovery(at date: Date = .now) {
        reconcile(at: date)
        guard var current = session,
              var plan = current.plan,
              let focusEndedAt = current.endedAt, date >= focusEndedAt,
              case .recoveryReady = plan.status else { return }
        plan.status = .running(.recovery, deadline: date.addingTimeInterval(TimeInterval(plan.recoveryMinutes) * 60))
        current.plan = plan
        save(current)
    }

    func end(at date: Date = .now) {
        let previousStatus = status
        reconcile(at: date)
        if previousStatus != status { return }
        guard var current = session, date >= current.startedAt else { return }
        switch previousStatus {
        case .running(.focus, _), .paused(.focus, _):
            current.finishFocus(at: date)
            current.plan?.status = .stopped(.focusEndedEarly)
        case .recoveryReady:
            current.plan?.status = .stopped(.recoverySkipped)
        case .running(.recovery, _), .paused(.recovery, _):
            current.plan?.status = .stopped(.recoveryEndedEarly)
        case nil where current.endedAt == nil:
            current.finishFocus(at: date)
        case .stopped, .completed, nil:
            return
        }
        save(current)
    }

    func reconcile(at date: Date = .now) {
        guard var current = session,
              var plan = current.plan,
              case let .running(phase, deadline) = plan.status,
              date >= deadline else { return }
        switch phase {
        case .focus:
            current.finishFocus(at: deadline)
            plan.status = .recoveryReady
        case .recovery:
            plan.status = .completed(recoveryEndedAt: deadline)
        }
        current.plan = plan
        save(current)
    }

    func markInterruption(at date: Date = .now) {
        reconcile(at: date)
        guard var current = session, current.endedAt == nil, current.contains(date) else { return }
        current.manualInterruptionTimes.append(date)
        save(current)
    }

    var notificationCountsByType: [NotificationType: Int] {
        guard let session else { return [:] }
        let storedCounts = session.endedAt == nil
            ? Dictionary(grouping: session.notificationEvents.filter { session.contains($0.timestamp) }, by: \.type)
                .mapValues(\.count)
            : session.notificationCountsByType
        return Dictionary(uniqueKeysWithValues: storedCounts.compactMap { rawType, count in
            guard let type = NotificationType(rawValue: rawType) else { return nil }
            return (type, count)
        })
    }

    // NotificationManager passes in accepted metadata after deduplication.
    func recordNotification(type: NotificationType, at timestamp: Date, receivedAt: Date = .now) {
        reconcile(at: receivedAt)
        guard var current = session,
              current.endedAt == nil,
              current.contains(timestamp),
              timestamp <= receivedAt else { return }
        current.notificationEvents.append(.init(type: type.rawValue, timestamp: timestamp))
        save(current)
    }

    func manualInterruptionCount(through now: Date = .now) -> Int {
        guard let session else { return 0 }
        return session.manualInterruptionTimes.filter { session.contains($0) && $0 <= now }.count
    }

    private func save(_ current: Session) {
        let previousDeadline = status?.deadline
        session = current
        if let data = try? JSONEncoder().encode(current) {
            defaults.set(data, forKey: storageKey)
        }
        if previousDeadline != status?.deadline { scheduleDeadline() }
    }

    private func clockDidChange() {
        reconcile()
        scheduleDeadline()
    }

    private func scheduleDeadline() {
        deadlineTask?.cancel()
        deadlineTask = nil
        guard !clockObservers.isEmpty, let deadline = status?.deadline else { return }
        deadlineTask = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))) != nil else { return }
            self?.clockDidChange()
        }
    }
}
