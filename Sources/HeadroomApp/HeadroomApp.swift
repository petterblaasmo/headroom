import AppKit
import HeadroomCore
import HeadroomUI
import SwiftUI

@main
enum Entry {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--render"), index + 1 < arguments.count {
            let page: AppModel.Page = arguments.contains("disk") ? .disk : arguments.contains("ask") ? .ask
                : arguments.contains("activity") ? .activity : arguments.contains("rules") ? .rules
                : arguments.contains("processes") ? .processes : arguments.contains("system") ? .system : .overview
            let filter = arguments.firstIndex(of: "--filter").flatMap { $0 + 1 < arguments.count ? RunningFilter(rawValue: arguments[$0 + 1]) : nil }
            Renderer.run(output: arguments[index + 1], dark: arguments.contains("--dark"), demo: arguments.contains("--demo"),
                         calm: arguments.contains("--calm"), paused: arguments.contains("--paused"), page: page,
                         confirmDaily: arguments.contains("--confirm-daily"), filter: filter ?? .all,
                         open: arguments.contains("--open"), byCPU: arguments.contains("--by-cpu"),
                         update: arguments.contains("--update"))
            return
        }
        // Before the model reads its first preference.
        if Bundle.main.bundleIdentifier != nil { OldDefaults.bring() }
        HeadroomApp.main()
    }
}

struct HeadroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            PopoverView(model: delegate.model)
        } label: {
            MenuBarLabel(snapshot: delegate.model.snapshot, slow: delegate.model.slowSince != nil)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var updater: Updater?
    private var terminations: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Also keeps an unbundled `swift run` out of the Dock.
        NSApp.setActivationPolicy(.accessory)
        // `kill` and a reinstall end the app with SIGTERM, which would skip applicationWillTerminate and
        // leave whatever is paused frozen. Quitting the ordinary way lets it all go first.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        source.resume()
        terminations = source
        model.start()
        updater = Updater(model: model)
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.resumeAllPaused()
        model.stopCooling(wait: true)
    }
}
