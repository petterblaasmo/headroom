import AppKit
import Testing
@testable import HeadroomUI

@MainActor
@Suite struct WindowTopAnchorTests {
    /// A window that is never ordered in: frame changes behave the same, and nothing appears on screen.
    func window(height: CGFloat) -> NSWindow {
        NSWindow(contentRect: NSRect(x: 100, y: 300, width: 360, height: height), styleMask: .borderless,
                 backing: .buffered, defer: true)
    }

    @Test func resizingAroundTheCentreKeepsTheTop() {
        let window = window(height: 600)   // top edge at 900
        let anchor = WindowTopAnchor(window)
        defer { anchor.stop() }
        anchor.hold()
        // What macOS does when the menu loses 200 points: 100 off the top, 100 off the bottom.
        window.setFrame(NSRect(x: 100, y: 400, width: 360, height: 400), display: false)
        #expect(window.frame == NSRect(x: 100, y: 500, width: 360, height: 400))
        window.setFrame(NSRect(x: 100, y: 350, width: 360, height: 700), display: false)
        #expect(window.frame == NSRect(x: 100, y: 200, width: 360, height: 700))
    }

    @Test func resizingFromTheBottomKeepsTheTopToo() {
        let window = window(height: 600)
        let anchor = WindowTopAnchor(window)
        defer { anchor.stop() }
        anchor.hold()
        window.setFrame(NSRect(x: 100, y: 300, width: 360, height: 400), display: false)
        #expect(window.frame.maxY == 900)
    }

    @Test func aClosedMenuIsLeftAlone() {
        let window = window(height: 600)
        let anchor = WindowTopAnchor(window)
        defer { anchor.stop() }
        // Nothing is held before the menu opens, so macOS can put it under its icon, on any screen.
        window.setFrame(NSRect(x: 900, y: 50, width: 360, height: 500), display: false)
        #expect(window.frame == NSRect(x: 900, y: 50, width: 360, height: 500))
        anchor.hold()
        anchor.closed()
        window.setFrame(NSRect(x: 900, y: 100, width: 360, height: 300), display: false)
        #expect(window.frame.origin.y == 100)
    }
}
