import AppKit
import SwiftUI
import XCTest
@testable import Alerto

final class MenuBarViewLayoutTests: XCTestCase {
    @MainActor
    func testLongMiddleContentGetsScrollableSpaceBetweenHeaderAndFooter() {
        let hostingView = NSHostingView(rootView: PopoverFixture(maxHeight: 500))
        hostingView.layoutSubtreeIfNeeded()

        let scrollView = descendants(of: hostingView)
            .compactMap { $0 as? NSScrollView }
            .max { $0.frame.height < $1.frame.height }

        XCTAssertNotNil(scrollView, "The menu center should be hosted in a scroll view")
        XCTAssertGreaterThan(scrollView?.frame.height ?? 0, 300, "Long content must receive a usable viewport")
        XCTAssertLessThanOrEqual(hostingView.fittingSize.height, 500.5, "The popup should respect the screen-sized maximum")
    }

    @MainActor
    func testLongNotificationHistoryDoesNotExpandTheWholePopover() {
        let hostingView = NSHostingView(rootView: NotificationHistoryFixture())
        hostingView.layoutSubtreeIfNeeded()

        let scrollViews = descendants(of: hostingView)
            .compactMap { $0 as? NSScrollView }
            .sorted { $0.frame.height < $1.frame.height }

        XCTAssertEqual(scrollViews.count, 2, "The notification list should have its own scroll viewport inside the popover")
        XCTAssertGreaterThan(scrollViews[0].frame.height, 150)
        XCTAssertLessThanOrEqual(
            scrollViews[0].frame.height,
            MenuPopoverLayout.notificationHistoryMaxHeight + 0.5,
            "Notification history should stay within its viewport cap"
        )
        XCTAssertLessThan(hostingView.fittingSize.height, 450, "Long history must not stretch the whole popover toward screen height")
    }

    private func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants(of:))
    }
}

private struct NotificationHistoryFixture: View {
    var body: some View {
        VStack(spacing: 0) {
            Text("Header").frame(height: 40)
            Divider()
            MenuPopoverScrollView(maxHeight: 500) {
                VStack(spacing: 0) {
                    Text("Usage and focus").frame(height: 100)
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(0..<80) { index in
                                Text("Notification \(index)").frame(height: 40)
                            }
                        }
                        .padding()
                    }
                    .frame(height: MenuPopoverLayout.notificationHistoryMaxHeight)
                }
            }
            Divider()
            Text("Footer").frame(height: 40)
        }
        .frame(width: 360)
        .frame(maxHeight: 500)
    }
}

private struct PopoverFixture: View {
    let maxHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Text("Header").frame(height: 40)
            Divider()
            MenuPopoverScrollView(maxHeight: maxHeight - 82) {
                VStack(spacing: 0) {
                    ForEach(0..<20) { index in
                        Text("Notification \(index)").frame(height: 40)
                    }
                }
            }
            Divider()
            Text("Footer").frame(height: 40)
        }
        .frame(width: 360)
        .frame(maxHeight: maxHeight)
    }
}
