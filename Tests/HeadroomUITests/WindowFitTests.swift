import AppKit
import SwiftUI
import Testing
@testable import HeadroomUI

@MainActor
@Suite struct WindowFitTests {
    /// A window that is never ordered in, so nothing appears on screen. The frame is the one from the bug
    /// report: grown to 961 points for the long list, top edge at 1288.
    let window = NSWindow(contentRect: NSRect(x: 1483, y: 327, width: 360, height: 961), styleMask: .borderless,
                          backing: .buffered, defer: true)

    @Test func aWindowThatIsTooTallShrinksFromTheBottom() {
        #expect(WindowFit.frame(of: window, fitting: 691) == NSRect(x: 1483, y: 597, width: 360, height: 691))
    }

    @Test func halfPointsRoundUpSoNothingIsCutOff() {
        #expect(WindowFit.frame(of: window, fitting: 690.5)?.height == 691)
    }

    @Test func growingIsLeftToTheSystem() {
        #expect(WindowFit.frame(of: window, fitting: 961) == nil)
        #expect(WindowFit.frame(of: window, fitting: 1_100) == nil)
    }

    @Test func contentThatHasNotBeenMeasuredChangesNothing() {
        #expect(WindowFit.frame(of: window, fitting: 0) == nil)
    }
}

@MainActor
@Suite struct MenuFitTests {
    /// The whole chain in a window that is never shown, hosted the way a menu bar window hosts its content
    /// (it may not be smaller than the content, but nothing makes it smaller): the menu measures itself,
    /// and the window that is too tall comes down to it with its top edge where it was.
    @Test func theMenuShrinksAWindowThatIsTooTall() async throws {
        let model = AppModel()
        model.loadDemo(calm: true)
        let host = NSHostingController(rootView: PopoverView(model: model))
        host.sizingOptions = [.minSize]
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 360, height: 1_200), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.contentViewController = host
        window.setFrame(NSRect(x: 100, y: 100, width: 360, height: 1_200), display: false)
        for _ in 0..<20 where window.frame.height == 1_200 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        // The least height the menu can take is the height of what is in it.
        let content = host.sizeThatFits(in: NSSize(width: 360, height: 0)).height
        #expect(content > 300 && content < 1_000, "content \(content), window \(window.frame)")
        #expect(window.frame.height == content.rounded(.up))
        #expect(window.frame.maxY == 1_300)
    }
}
