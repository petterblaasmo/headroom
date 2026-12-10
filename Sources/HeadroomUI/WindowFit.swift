import AppKit
import HeadroomCore
import SwiftUI

/// Keeps the menu's window exactly as tall as the menu, with its top edge under the menu bar.
///
/// Left to itself macOS only ever grows the window, and a turn late: the taller menu is first laid out in the
/// old window, centred, so everything jumps up for a frame before the window follows. And it never shrinks the
/// window again, which left a shorter menu floating in the middle of it. So the menu holds its own least
/// height at the window's, which keeps it at the top whatever the window is doing, and this resizes the
/// window from the bottom edge the moment the menu's height changes.
@MainActor
enum WindowFit {
    /// The frame that fits content of `contentHeight` with the top edge where it is now, or nil when the
    /// window already fits.
    static func frame(of window: NSWindow, fitting contentHeight: CGFloat) -> NSRect? {
        let current = window.frame
        let content = NSRect(x: 0, y: 0, width: current.width, height: contentHeight.rounded(.up))
        let height = window.frameRect(forContentRect: content).height
        guard contentHeight > 0, abs(current.height - height) > 0.5 else { return nil }
        return NSRect(x: current.minX, y: current.maxY - height, width: current.width, height: height)
    }
}

/// Sits behind the menu, so it is as tall as the menu is. Fits its window to itself and reports the
/// window's height back.
struct WindowFitted: NSViewRepresentable {
    let onWindowHeight: (CGFloat) -> Void

    func makeNSView(context: Context) -> FitView { FitView() }

    func updateNSView(_ view: FitView, context: Context) {
        view.onWindowHeight = onWindowHeight
    }

    final class FitView: NSView {
        var onWindowHeight: ((CGFloat) -> Void)?
        private var observer: NSObjectProtocol?
        private var fitting = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window,
                                                              queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.log("resize")
                    self?.report()
                }
            }
            report()
            fit()
        }

        /// Called while the menu is laid out, before anything is drawn: the window changes in the same frame.
        override func setFrameSize(_ newSize: NSSize) {
            let changed = newSize.height != frame.height
            super.setFrameSize(newSize)
            if changed { fit() }
        }

        private func fit() {
            guard !fitting, let window, let frame = WindowFit.frame(of: window, fitting: bounds.height) else { return }
            fitting = true
            defer { fitting = false }
            log("fit")
            window.setFrame(frame, display: false)
        }

        /// A turn of the run loop later: this is reached from inside SwiftUI's update, where state must not change.
        private func report() {
            guard let window else { return }
            let height = window.contentRect(forFrameRect: window.frame).height
            DispatchQueue.main.async { [weak self] in self?.onWindowHeight?(height) }
        }

        private func log(_ event: String) {
            guard FrameLog.enabled, let window else { return }
            let frame = window.frame
            FrameLog.write("\(event): y \(Int(frame.minY)) to \(Int(frame.maxY)), height \(Int(frame.height)), "
                + "menu \(Int(bounds.height)), menu top \(Int(convert(bounds, to: nil).maxY)), visible \(window.isVisible)")
        }
    }
}

/// What the menu's window did, for when it ends up in the wrong place. Off unless
/// `defaults write com.petterblaasmo.headroom windowLog -bool YES`; written to window.log beside the settings.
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
