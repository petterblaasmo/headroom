import AppKit
import HeadroomCore
import HeadroomUI
import SwiftUI

/// Renders the popover to a PNG without opening a window: `HeadroomApp --render out.png [--dark] [--demo] [--calm|--hot|--paused] [--page disk|ask|processes|activity|rules] [--filter agents|servers|apps|system] [--open] [--by-cpu] [--confirm-daily] [--update]`.
/// `--demo` uses made-up data so screenshots never show real process or branch names.
/// Used for screenshots in PRs and to check the layout.
@MainActor
enum Renderer {
    static func run(output: String, dark: Bool, demo: Bool, calm: Bool = false, hot: Bool = false, paused: Bool = false,
                    page: AppModel.Page = .overview, confirmDaily: Bool = false, filter: RunningFilter = .all,
                    open: Bool = false, byCPU: Bool = false, update: Bool = false) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        Task { @MainActor in
            let model = AppModel()
            // A picture of the menu never pauses or removes anything, whichever binary draws it.
            model.onlyWatches = true
            model.confirmingAutoClean = confirmDaily
            if demo {
                model.loadDemo(calm: calm, hot: hot, paused: paused, update: update)
            } else {
                model.refreshMoments()
                // Several samples so rates have data.
                for _ in 0..<6 {
                    await model.refresh()
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
            model.page = page
            model.runningFilter = filter
            model.runningSort = byCPU ? .cpu : hot ? .watts : .memory
            // `--open` shows the first row's inside.
            if open { model.openItem = model.snapshot?.running(filter, by: model.runningSort).first?.id }
            let view = PopoverView(model: model, showsFooter: true)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.isSnapshotRender, true)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                FileHandle.standardError.write(Data("render failed\n".utf8))
                exit(1)
            }
            do {
                try png.write(to: URL(fileURLWithPath: output))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }
}
