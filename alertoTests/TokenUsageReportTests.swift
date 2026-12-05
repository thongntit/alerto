import XCTest
@testable import Alerto

final class TokenUsageReportTests: XCTestCase {
    func testTokscaleReportAggregatesModelsAndKeepsInactiveDays() throws {
        let graph = try JSONDecoder().decode(TokscaleGraph.self, from: Data(#"""
        {
          "contributions": [
            {
              "date": "2026-11-10",
              "totals": { "tokens": 90 },
              "tokenBreakdown": { "input": 40, "output": 10, "cacheRead": 30, "cacheWrite": 0, "reasoning": 10 },
              "clients": [
                {
                  "client": "codex", "modelId": "model-a",
                  "tokens": { "input": 40, "output": 10, "cacheRead": 30, "cacheWrite": 0, "reasoning": 10 }
                }
              ]
            },
            {
              "date": "2026-11-12",
              "totals": { "tokens": 30 },
              "tokenBreakdown": { "input": 20, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 10 },
              "clients": [
                {
                  "client": "codex", "modelId": "model-a",
                  "tokens": { "input": 10, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 10 }
                },
                {
                  "client": "codex", "modelId": "model-b",
                  "tokens": { "input": 10, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0 }
                }
              ]
            }
          ]
        }
        """#.utf8))
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 7 * 3600)
        format.dateFormat = "yyyy-MM-dd"
        let dates = try ["2026-11-10", "2026-11-11", "2026-11-12"].map {
            try XCTUnwrap(format.date(from: $0))
        }

        let report = graph.report(dates: dates, format: format, client: "codex")

        XCTAssertEqual(report.days.map(\.date), dates)
        XCTAssertEqual(report.days.map(\.totalTokens), [90, 0, 30])
        XCTAssertEqual(report.totalTokens, 120)
        XCTAssertEqual(report.tokens.total, 120)
        XCTAssertEqual(report.tokens.cacheRead, 30)
        XCTAssertEqual(report.tokens.reasoning, 20)
        XCTAssertEqual(report.models.map(\.name), ["model-a", "model-b"])
        XCTAssertEqual(report.models.map(\.totalTokens), [110, 10])
    }
}
