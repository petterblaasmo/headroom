import AppKit
import SwiftUI

/// Keeps the menu's top edge under the menu bar when its content changes height. A window that is resized
/// in place keeps its bottom-left corner, so a menu that gets shorter would otherwise drop away from the bar.
@MainActor
final class WindowTopAnchor {
    private weak var window: NSWindow?
    private var last: NSRect
    private var observers: [NSObjectProtocol] = []

    init(_ window: NSWindow) {
        self.window = window
        last = window.frame
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                // Posted on the main thread, from inside the frame change.
                MainActor.assumeIsolated { self?.frameChanged() }
            })
        }
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private func frameChanged() {
        guard let window else { return }
        let frame = window.frame
        // Only a change of size alone is put back. When the window was moved as well (the menu opening under
        // its icon, another screen), wherever it went is the new place to hold.
        if frame.origin == last.origin, frame.maxY != last.maxY {
            window.setFrameOrigin(NSPoint(x: frame.minX, y: last.maxY - frame.height))
        }
        last = window.frame
    }
}

/// Puts a `WindowTopAnchor` on whichever window the view lands in.
struct TopAnchored: NSViewRepresentable {
    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ view: AnchorView, context: Context) {}

    final class AnchorView: NSView {
        private var anchor: WindowTopAnchor?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            anchor?.stop()
            anchor = window.map { WindowTopAnchor($0) }
        }
    }
}
