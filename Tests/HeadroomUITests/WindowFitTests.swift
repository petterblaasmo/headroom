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

    @Test func aWindowThatIsTooShortGrowsDownwards() {
        #expect(WindowFit.frame(of: window, fitting: 1_100) == NSRect(x: 1483, y: 188, width: 360, height: 1_100))
        #expect(WindowFit.frame(of: window, fitting: 961) == nil)
    }

    @Test func contentThatHasNotBeenMeasuredChangesNothing() {
        #expect(WindowFit.frame(of: window, fitting: 0) == nil)
    }
}

@MainActor
@Suite struct MenuFitTests {
    /// The whole chain in a window that is never shown, hosted the way a menu bar window hosts its content:
    /// it may not be smaller than the content asks, and nothing makes it smaller.
    func hosted(_ model: AppModel, height: CGFloat) -> (NSWindow, NSHostingController<PopoverView>) {
        let host = NSHostingController(rootView: PopoverView(model: model))
        host.sizingOptions = [.minSize]
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 360, height: height), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.contentViewController = host
        window.setFrame(NSRect(x: 100, y: 100, width: 360, height: height), display: false)
        return (window, host)
    }

    /// Lays the window out until `done`, checking after every pass that the menu's top is the window's top.
    func settle(_ window: NSWindow, until done: () -> Bool) async throws {
        for _ in 0..<40 {
            // A window that isn't on screen is never asked to draw, so ask.
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.display()
            if let menu = fitView(in: window.contentView), menu.bounds.height > 0 {
                #expect(menu.convert(menu.bounds, to: nil).maxY == window.contentView?.bounds.height)
            }
            if done() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    func fitView(in view: NSView?) -> WindowFitted.FitView? {
        guard let view else { return nil }
        if let found = view as? WindowFitted.FitView { return found }
        return view.subviews.lazy.compactMap { self.fitView(in: $0) }.first
    }

    @Test func theWindowFollowsTheMenuBothWaysWithItsTopInPlace() async throws {
        let model = AppModel()
        model.loadDemo(calm: true)
        let (window, host) = hosted(model, height: 1_200)
        // Too tall to begin with: it comes down to the menu.
        try await settle(window) { window.frame.height != 1_200 }
        let overview = window.frame.height
        #expect(overview > 300 && overview < 1_000)
        #expect(window.frame.maxY == 1_300)
        #expect(fitView(in: window.contentView)?.bounds.height.rounded(.up) == overview)

        // The menu gets taller: the window grows downwards, and the menu never leaves the top on the way.
        model.notice = Array(repeating: "A notice long enough to take several lines in the menu.", count: 4).joined(separator: " ")
        host.rootView = PopoverView(model: model)
        try await settle(window) { window.frame.height > overview }
        let taller = window.frame.height
        #expect(taller > overview + 30, "overview \(overview), taller \(taller), menu \(String(describing: fitView(in: window.contentView)?.frame))")
        #expect(window.frame.maxY == 1_300)
        #expect(fitView(in: window.contentView)?.bounds.height.rounded(.up) == taller)

        // And back.
        model.notice = nil
        host.rootView = PopoverView(model: model)
        try await settle(window) { window.frame.height < taller }
        #expect(window.frame.height == overview)
        #expect(window.frame.maxY == 1_300)
    }

    /// A toast used to animate the whole menu, so the window was resized for every frame of it, also while the
    /// menu was closed.
    @Test func aToastDoesNotDragTheWindowThroughAnAnimation() async throws {
        let model = AppModel()
        model.loadDemo(calm: true)
        let (window, _) = hosted(model, height: 1_200)
        try await settle(window) { window.frame.height != 1_200 }
        let before = window.frame.height
        var resizes = 0
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: nil) { _ in
            MainActor.assumeIsolated { resizes += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        model.notice = Array(repeating: "A notice long enough to take several lines in the menu.", count: 4).joined(separator: " ")
        model.show(toast: "Done")
        try await settle(window) { false }
        #expect(window.frame.height > before + 30)
        #expect(resizes <= 3, "resized \(resizes) times")
    }
}
