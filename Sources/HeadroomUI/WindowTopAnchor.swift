import AppKit
import HeadroomCore
import SwiftUI

/// Keeps the menu's top edge under the menu bar when its content changes height. macOS resizes the menu's
/// window around its centre, so a menu that gets shorter would otherwise drop away from the bar by half of
/// what it lost.
@MainActor
final class WindowTopAnchor {
    private weak var window: NSWindow?
    /// Where the top edge was when the menu opened; nil while it is closed or still being placed.
    private var top: CGFloat?
    private var observers: [NSObjectProtocol] = []

    init(_ window: NSWindow) {
        self.window = window
        observe(NSWindow.didBecomeKeyNotification) { $0.opened() }
        observe(NSWindow.didResignKeyNotification) { $0.closed() }
        observe(NSWindow.didResizeNotification) { $0.frameChanged("resize") }
        observe(NSWindow.didMoveNotification) { $0.frameChanged("move") }
        if window.isKeyWindow { opened() }
    }

    private func observe(_ name: Notification.Name, _ handle: @escaping @MainActor (WindowTopAnchor) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
            // Window notifications are posted on the main thread, from inside the change.
            MainActor.assumeIsolated { if let self { handle(self) } }
        })
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    /// The menu takes the keyboard as it opens. Its place is taken one turn of the run loop later, once
    /// macOS has finished putting it under its icon.
    private func opened() {
        top = nil
        log("open")
        DispatchQueue.main.async { [weak self] in self?.hold() }
    }

    /// Takes the window's top edge as it is now as the one to keep.
    func hold() {
        guard let window else { return }
        top = window.frame.maxY
        log("hold")
    }

    func closed() {
        top = nil
        log("close")
    }

    private func frameChanged(_ event: String) {
        guard let window, let top, abs(window.frame.maxY - top) > 0.5 else { return log(event) }
        log("\(event), put back")
        window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
    }

    private func log(_ event: String) {
        guard FrameLog.enabled, let window else { return }
        let frame = window.frame
        FrameLog.write("\(event): y \(Int(frame.minY)) to \(Int(frame.maxY)), height \(Int(frame.height)), "
            + "x \(Int(frame.minX)), held top \(top.map { String(Int($0)) } ?? "none"), visible \(window.isVisible)")
    }
}

/// What the menu's window did, for when it ends up in the wrong place. Off unless
/// `defaults write local.headroom windowLog -bool YES`; written to window.log beside the settings.
private enum FrameLog {
    static let enabled = UserDefaults.standard.bool(forKey: "windowLog")
    private static let file = HeadroomSettings.directory.appendingPathComponent("window.log")
    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    @MainActor static func write(_ line: String) {
        let data = Data("\(time.string(from: Date())) \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: file)
        }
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
