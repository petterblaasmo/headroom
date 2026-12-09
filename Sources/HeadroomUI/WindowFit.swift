import AppKit
import HeadroomCore
import SwiftUI

/// Shrinks the menu's window when its content gets shorter. macOS grows the window to fit taller content and
/// keeps its top edge while it does, but never shrinks it again: after Show fewer the menu floated in the
/// middle of a window that was still as tall as the long list.
@MainActor
enum WindowFit {
    /// The frame that fits content of `contentHeight` with the top edge where it is now, or nil when the
    /// window isn't too tall. Growing is left to macOS.
    static func frame(of window: NSWindow, fitting contentHeight: CGFloat) -> NSRect? {
        let current = window.frame
        let content = NSRect(x: 0, y: 0, width: current.width, height: contentHeight.rounded(.up))
        let height = window.frameRect(forContentRect: content).height
        guard contentHeight > 0, current.height - height > 0.5 else { return nil }
        return NSRect(x: current.minX, y: current.maxY - height, width: current.width, height: height)
    }
}

/// Fits whichever window the view lands in to `contentHeight`, each time that changes.
struct WindowFitted: NSViewRepresentable {
    let contentHeight: CGFloat

    func makeNSView(context: Context) -> FitView { FitView() }

    func updateNSView(_ view: FitView, context: Context) {
        view.contentHeight = contentHeight
    }

    final class FitView: NSView {
        var contentHeight: CGFloat = 0 {
            didSet { if contentHeight != oldValue { fitSoon() } }
        }
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            if FrameLog.enabled, let window {
                observer = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window,
                                                                  queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.log("resize") }
                }
            }
            fitSoon()
        }

        /// One turn of the run loop later: this is called from inside SwiftUI's update, where a window must not be resized.
        private func fitSoon() {
            DispatchQueue.main.async { [weak self] in self?.fit() }
        }

        private func fit() {
            guard let window, let frame = WindowFit.frame(of: window, fitting: contentHeight) else { return }
            log("fit to content \(Int(contentHeight))")
            window.setFrame(frame, display: true)
        }

        private func log(_ event: String) {
            guard FrameLog.enabled, let window else { return }
            let frame = window.frame
            FrameLog.write("\(event): y \(Int(frame.minY)) to \(Int(frame.maxY)), height \(Int(frame.height)), "
                + "content \(Int(contentHeight)), visible \(window.isVisible)")
        }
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
