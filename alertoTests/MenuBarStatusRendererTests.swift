import AppKit
import XCTest
@testable import Alerto

final class MenuBarStatusRendererTests: XCTestCase {
    @MainActor
    func testWeeklyPercentagesAlignWhenOnlyClaudeReportsSessionUsage() throws {
        let claude = ProviderUsage(provider: .claude, plan: nil, isStale: false, limits: [
            UsageLimit(label: "Session", remainingPercent: 100, resetsAt: nil),
            UsageLimit(label: "Weekly", remainingPercent: 7, resetsAt: nil)
        ])
        let codex = ProviderUsage(provider: .codex, plan: nil, isStale: false, limits: [
            UsageLimit(label: "Weekly", remainingPercent: 37, resetsAt: nil)
        ])
        let snapshot = UsageSnapshot(generatedAt: Date(), providers: [claude, codex])
        let combined = try XCTUnwrap(MenuBarStatusRenderer.image(
            iconName: "bell", snapshot: snapshot, visibleProviders: [.claude, .codex]
        ))
        let codexOnly = try XCTUnwrap(MenuBarStatusRenderer.image(
            iconName: "bell", snapshot: snapshot, visibleProviders: [.codex]
        ))
        let cgImage = try XCTUnwrap(combined.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        try attachRender(bitmap, name: "Claude and Codex")
        let codexImage = try XCTUnwrap(codexOnly.cgImage(forProposedRect: nil, context: nil, hints: nil))
        try attachRender(NSBitmapImageRep(cgImage: codexImage), name: "Codex only")

        let middle = bitmap.pixelsHigh / 2
        let upper = try XCTUnwrap(rightmostInk(in: bitmap, rows: 0..<middle))
        let lower = try XCTUnwrap(rightmostInk(in: bitmap, rows: middle..<bitmap.pixelsHigh))

        XCTAssertEqual(Double(upper), Double(lower), accuracy: 1)
        XCTAssertLessThan(codexOnly.size.width, combined.size.width)
    }

    private func attachRender(_ image: NSBitmapImageRep, name: String) throws {
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func rightmostInk(in image: NSBitmapImageRep, rows: Range<Int>) -> Int? {
        (0..<image.pixelsWide).reversed().first { x in
            rows.contains { y in
                (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25
            }
        }
    }
}
