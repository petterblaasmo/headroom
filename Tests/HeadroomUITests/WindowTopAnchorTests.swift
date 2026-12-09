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

    @Test func shrinkingInPlaceKeepsTheTop() {
        let window = window(height: 600)
        let anchor = WindowTopAnchor(window)
        defer { anchor.stop() }
        // What AppKit does when the content gets shorter: same origin, less height.
        window.setFrame(NSRect(x: 100, y: 300, width: 360, height: 400), display: false)
        #expect(window.frame == NSRect(x: 100, y: 500, width: 360, height: 400))
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 360, height: 700)), display: false)
        #expect(window.frame == NSRect(x: 100, y: 200, width: 360, height: 700))
    }

    @Test func aMovedWindowIsHeldAtItsNewPlace() {
        let window = window(height: 600)
        let anchor = WindowTopAnchor(window)
        defer { anchor.stop() }
        // Opening under the icon on another screen moves and resizes at once; that is not to be undone.
        window.setFrame(NSRect(x: 900, y: 50, width: 360, height: 500), display: false)
        #expect(window.frame == NSRect(x: 900, y: 50, width: 360, height: 500))
        window.setFrame(NSRect(x: 900, y: 50, width: 360, height: 300), display: false)
        #expect(window.frame.maxY == 550)
    }

    @Test func stoppingLetsTheWindowBe() {
        let window = window(height: 600)
        let anchor = WindowTopAnchor(window)
        anchor.stop()
        window.setFrame(NSRect(x: 100, y: 300, width: 360, height: 400), display: false)
        #expect(window.frame.origin.y == 300)
    }
}
