import Foundation
import Combine

/// Refreshes direct, read-only Claude Code and Codex quota requests on a conservative cadence.
@MainActor
final class UsageManager: ObservableObject {
    static let shared = UsageManager()

    @Published private(set) var snapshot: UsageSnapshot?
    @Published private(set) var history: [UsageSnapshot]
    @Published private(set) var enabledProviders: [UsageProvider]
    @Published private(set) var providerErrors: [UsageProvider: String] = [:]
    @Published private(set) var providerErrorKinds: [UsageProvider: UsageFetchError] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefreshAt: Date?

    private let client: UsageClient
    private let defaults: UserDefaults
    private let historyStore: UsageHistoryStore
    private var refreshTimer: Timer?
    private var lastAttemptAt: [UsageProvider: Date] = [:]
    private var refreshTasks: [UsageProvider: Task<ProviderUsage, Error>] = [:]

    init(
        client: UsageClient? = nil,
        defaults: UserDefaults = .standard,
        historyStore: UsageHistoryStore? = nil
    ) {
        self.client = client ?? UsageClient()
        self.defaults = defaults
        self.historyStore = historyStore ?? UsageHistoryStore(defaults: defaults)
        self.history = self.historyStore.load()
        self.enabledProviders = UsageReportPreferences.enabledProviders(in: defaults)
        startAutomaticRefresh()
    }

    deinit {
        refreshTimer?.invalidate()
    }

    func clearUsageHistory() {
        historyStore.clear()
        history = []
    }

    func setUsageEnabled(_ enabled: Bool, for provider: UsageProvider) {
        guard enabled != enabledProviders.contains(provider) else { return }
        defaults.set(enabled, forKey: UsageReportPreferences.key(for: provider))
        enabledProviders = UsageReportPreferences.enabledProviders(in: defaults)
        lastAttemptAt.removeValue(forKey: provider)

        if enabled {
            Task { [weak self] in
                await self?.refresh()
            }
        } else {
            refreshTasks.removeValue(forKey: provider)?.cancel()
            isRefreshing = !refreshTasks.isEmpty
            providerErrors.removeValue(forKey: provider)
            providerErrorKinds.removeValue(forKey: provider)
            snapshot?.providers.removeAll { $0.provider == provider }
            if snapshot?.providers.isEmpty == true {
                snapshot = nil
            }
        }
    }

    /// Automatic refreshes are spaced five minutes apart. Manual refreshes are coalesced for
    /// 30 seconds to avoid accidental API hammering.
    func refresh(manual: Bool = false) async {
        let now = Date()
        let minimumInterval: TimeInterval = manual ? 30 : 5 * 60
        let providers = enabledProviders.filter { provider in
            guard refreshTasks[provider] == nil else { return false }
            guard let lastAttempt = lastAttemptAt[provider] else { return true }
            return now.timeIntervalSince(lastAttempt) >= minimumInterval
        }
        guard !providers.isEmpty else { return }

        let tasks = providers.map { provider in
            let task = Task { [client] in
                try Task.checkCancellation()
                switch provider {
                case .claude:
                    // Only manual refresh may bootstrap Claude credentials from the Keychain.
                    return try await client.fetchClaude(allowKeychainBootstrap: manual)
                case .codex:
                    return try await client.fetchCodex()
                }
            }
            refreshTasks[provider] = task
            lastAttemptAt[provider] = now
            return (provider, task)
        }
        isRefreshing = true

        var results: [(UsageProvider, Task<ProviderUsage, Error>, Result<ProviderUsage, Error>)] = []
        for (provider, task) in tasks {
            results.append((provider, task, await task.result))
        }

        // Discard requests that were cancelled or replaced while a report was disabled.
        let activeResults = results.filter { provider, task, _ in refreshTasks[provider] == task }
        guard !activeResults.isEmpty else { return }
        let finishedAt = Date()
        var updated = UsageSnapshot(generatedAt: finishedAt, providers: snapshot?.providers ?? [])
        var didReceiveUsage = false
        for (provider, _, result) in activeResults {
            refreshTasks.removeValue(forKey: provider)
            switch result {
            case .success(let usage):
                didReceiveUsage = true
                updated.replace(usage)
                providerErrors.removeValue(forKey: provider)
                providerErrorKinds.removeValue(forKey: provider)
            case .failure(let error):
                updated.markStale(provider)
                providerErrors[provider] = error.localizedDescription
                providerErrorKinds[provider] = error as? UsageFetchError
            }
        }

        snapshot = updated.providers.isEmpty ? nil : updated
        if didReceiveUsage {
            history = historyStore.append(updated)
        }
        isRefreshing = !refreshTasks.isEmpty
        lastRefreshAt = finishedAt
    }

    private func startAutomaticRefresh() {
        Task { [weak self] in
            await self?.refresh()
        }

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refresh()
            }
        }
    }
}
