import XCTest
@testable import Alerto

final class UsageSnapshotTests: XCTestCase {
    func testUsesOpenUsageBrandColors() {
        XCTAssertEqual(UsageProvider.claude.brandColorHex, "#DE7356")
        XCTAssertEqual(UsageProvider.codex.brandColorHex, "#10A37F")
    }

    func testUsageAuthErrorsExplainReauthenticationState() {
        XCTAssertEqual(
            UsageFetchError.invalidToken(.claude).errorDescription,
            "The token Alerto is using for Claude Code is invalid. Authenticate again."
        )
        XCTAssertEqual(
            UsageFetchError.rateLimited(.claude).errorDescription,
            "Claude Code usage is rate limited (HTTP 429). It will be checked again on the next scheduled refresh."
        )
    }

    func testMapsClaudeRemainingSessionAndWeeklyLimits() throws {
        let usage = try UsageResponseMapper.claude(data: Data(#"""
        {
          "five_hour": { "utilization": 5, "resets_at": "2026-08-07T09:00:00.103Z" },
          "seven_day": { "utilization": 1, "resets_at": "2026-08-14T04:00:00.103Z" }
        }
        """#.utf8))

        XCTAssertEqual(usage.provider, .claude)
        XCTAssertEqual(usage.limits.map(\.formattedRemaining), ["95% left", "99% left"])
        XCTAssertEqual(usage.limits.map(\.formattedUsed), ["5% used", "1% used"])
        XCTAssertNotNil(usage.limits.first?.resetsAt)
    }

    func testMapsCodexWindowsByDurationInsteadOfSlot() throws {
        let usage = try UsageResponseMapper.codex(data: Data(#"""
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": {
              "used_percent": 63,
              "limit_window_seconds": 604800,
              "reset_after_seconds": 120
            }
          }
        }
        """#.utf8), now: Date(timeIntervalSince1970: 1_000))

        XCTAssertEqual(usage.plan, "Plus")
        XCTAssertEqual(usage.limits.map(\.label), ["Weekly"])
        XCTAssertEqual(usage.limits.first?.remainingPercent, 37)
        XCTAssertEqual(usage.limits.first?.resetsAt, Date(timeIntervalSince1970: 1_120))
    }

    func testMapsCodexEmbeddedResetCreditCount() throws {
        let usage = try UsageResponseMapper.codex(data: Data(#"""
        {
          "rate_limit": {
            "primary_window": { "used_percent": 20, "limit_window_seconds": 3600 }
          },
          "rate_limit_reset_credits": { "available_count": 2 }
        }
        """#.utf8))

        XCTAssertEqual(usage.resetCredits?.count, 2)
        XCTAssertEqual(usage.resetCredits?.expiries, [])
    }

    func testMapsOnlyFutureAvailableCodexResetCreditExpiriesInOrder() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let credits = try XCTUnwrap(UsageResponseMapper.codexResetCredits(data: Data(#"""
        {
          "available_count": 4,
          "credits": [
            { "expires_at": "1970-01-01T00:25:00Z", "status": "available" },
            { "expires_at": "1970-01-01T00:30:00Z", "status": "used" },
            { "expires_at": "1970-01-01T00:20:00Z" },
            { "expires_at": "1970-01-01T00:10:00Z", "status": "available" },
            { "expires_at": "1970-01-01T00:05:00Z", "status": "available" }
          ]
        }
        """#.utf8), now: now))

        XCTAssertEqual(credits.count, 4)
        XCTAssertEqual(credits.expiries, [
            Date(timeIntervalSince1970: 1_200),
            Date(timeIntervalSince1970: 1_500)
        ])
    }

    func testCodexResetCreditsAreExcludedFromUsageHistoryCoding() throws {
        let usage = ProviderUsage(
            provider: .codex,
            plan: "Plus",
            isStale: false,
            limits: [UsageLimit(label: "Weekly", remainingPercent: 50, resetsAt: nil)],
            resetCredits: CodexResetCredits(count: 2, expiries: [Date(timeIntervalSince1970: 1_500)])
        )

        let encoded = try JSONEncoder().encode(usage)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(object["resetCredits"])
        XCTAssertNil(try JSONDecoder().decode(ProviderUsage.self, from: encoded).resetCredits)
    }

    func testRejectsMissingCodexLimits() {
        XCTAssertThrowsError(try UsageResponseMapper.codex(data: Data(#"{"rate_limit":{}}"#.utf8))) { error in
            XCTAssertEqual(error as? UsageFetchError, .invalidResponse(.codex))
        }
    }

    func testUsageReportsCanBeConfiguredPerProvider() throws {
        let suiteName = "UsageSnapshotTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(
            UsageReportPreferences.enabledProviders(in: defaults),
            [.claude, .codex]
        )

        defaults.set(false, forKey: UsageReportPreferences.key(for: .claude))
        XCTAssertEqual(
            UsageReportPreferences.enabledProviders(in: defaults),
            [.codex]
        )

        defaults.set(false, forKey: UsageReportPreferences.key(for: .codex))
        XCTAssertTrue(UsageReportPreferences.enabledProviders(in: defaults).isEmpty)
    }
}
