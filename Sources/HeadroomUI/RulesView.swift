import HeadroomCore
import ServiceManagement
import SwiftUI

/// Everything Headroom does by itself, one line each, and the projects it leaves alone. What keeps the Mac
/// cool is chosen on the one screen instead.
struct RulesView: View {
    @Bindable var model: AppModel
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space4) {
            PageBar(model: model, title: "Settings", line: "Point at a row to read what it does.")
            BoundedScroll(maxHeight: 560) {
                VStack(alignment: .leading, spacing: Lun.space4) {
                    group("Agents’ builds and tests") {
                        rule("Take turns", "Compiles and whole-project tests wait in line instead of all running at once") {
                            LunSwitch(isOn: $model.settings.gateEnabled)
                        }
                        if model.settings.gateEnabled {
                            rule("Builds at once", "How many may run side by side") {
                                Choice(value: $model.settings.maxConcurrentBuilds, options: Array(1...6)) { "\($0)" }
                            }
                            rule("Test runs at once", "Whole-project tests and type checks have a line of their own") {
                                Choice(value: Binding { model.settings.checksAtOnce } set: { model.settings.maxConcurrentChecks = $0 },
                                       options: Array(1...6)) { "\($0)" }
                            }
                            rule("Longest wait", "After it they run anyway, if memory keeps up. Test runs wait two minutes at most") {
                                Choice(value: $model.settings.maxWaitSeconds, options: [60, 120, 240, 480]) { Format.duration(Double($0)) }
                            }
                        }
                        rule("Claude Code", model.hookInstalled ? "Asks Headroom before it builds" : "Not connected, so nothing waits in line") {
                            if model.hookInstalled {
                                Button("Disconnect") { model.uninstallHook() }.buttonStyle(LunButtonStyle(small: true))
                            } else {
                                Button("Connect") { model.installHook() }.buttonStyle(LunButtonStyle(small: true))
                            }
                        }
                    }
                    group("Automatically") {
                        rule("Pause work when memory is short", "Freezes the heaviest agent’s builds and test browsers, which then carry on by themselves") {
                            limit("Up to", isOn: model.settings.stepsIn, seconds: model.settings.longestPause, [60, 120, 300, 600]) {
                                model.settings.autoRelief = $0 != nil
                                if let seconds = $0 { model.settings.longestPauseSeconds = seconds }
                            }
                        }
                        rule("End unused dev servers", "Nothing connected to them, and no agent beside them") {
                            limit("After", isOn: model.settings.endsServers, seconds: model.settings.endServersAfter,
                                  [1_800, 3_600, 7_200, 14_400, 28_800]) {
                                model.settings.autoEndServers = $0 != nil
                                if let seconds = $0 { model.settings.endServersAfterSeconds = seconds }
                            }
                        }
                        rule("Shut down unused simulators", "Nothing has happened in them; what is installed stays") {
                            limit("After", isOn: model.settings.shutsSimulators, seconds: model.settings.shutSimulatorsAfter,
                                  [3_600, 7_200, 14_400, 28_800, 86_400]) {
                                model.settings.autoShutSimulators = $0 != nil
                                if let seconds = $0 { model.settings.shutSimulatorsAfterSeconds = seconds }
                            }
                        }
                        rule("Clean up the disk every day", "Finished worktrees, idle build folders and caches unused for a week") {
                            LunSwitch(isOn: Binding { model.settings.cleansUp } set: { on in
                                if on {
                                    // The question is asked on the page that shows what would go.
                                    model.page = .disk
                                    model.confirmingAutoClean = true
                                } else {
                                    model.turnOffAutoClean()
                                }
                            })
                        }
                        rule("Explain slowdowns", "Asks Claude why the Mac lags, and what would help") { LunSwitch(isOn: $model.autoExplain) }
                    }
                    LeftAlone(model: model)
                    group("Headroom") {
                        rule("Open at login") { LunSwitch(isOn: $launchAtLogin) }
                        if let updates = model.updates {
                            rule("Stay up to date", "New versions install while the menu is closed and nothing is going on") {
                                LunSwitch(isOn: Binding { updates.isAutomatic } set: { updates.isAutomatic = $0 })
                            }
                        }
                    }
                }
                .padding(.horizontal, Lun.space2)
            }
            HStack(spacing: Lun.space4) {
                Button("Free up disk…") { model.page = .disk }
                if let updates = model.updates { Button("Check for updates…") { updates.check() } }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(LunLinkStyle())
            .lineLimit(1)
            .padding(.horizontal, Lun.space4 + Lun.space2)
            .padding(.bottom, Lun.space2)
        }
        .onChange(of: launchAtLogin) { _, enabled in
            do {
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }

    private func group(_ name: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Lun.space2) {
            GroupLabel(name)
            VStack(spacing: 0) {
                Group(subviews: rows()) { rows in
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Hairline().padding(.horizontal, Lun.space4) }
                        row
                    }
                }
            }
            .lunCard()
        }
    }

    /// A name and its control. What it means is under the pointer: the page is read once and used many times.
    private func rule(_ title: String, _ help: String = "", @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: Lun.space3) {
            FadingLine(text: title)
            control()
        }
        .padding(.horizontal, Lun.space4)
        .frame(height: 38)
        .contentShape(Rectangle())
        .help(help)
    }

    /// Off, or on with a time: one pill instead of a switch and a row under it.
    private func limit(_ word: String, isOn: Bool, seconds: TimeInterval, _ options: [Int], set: @escaping (Int?) -> Void) -> some View {
        Choice(value: Binding { isOn ? Int(seconds) : 0 } set: { set($0 == 0 ? nil : $0) }, options: [0] + options) {
            $0 == 0 ? "Never" : "\(word) \(Format.duration(Double($0)))"
        }
    }
}

extension HeatMode {
    var line: String {
        switch self {
        case .cool: "Builds always run gently; agents’ other work while the Mac is hot."
        case .balanced: "Agents’ builds, tests and scripts slow down while the Mac is hot."
        case .fast: "Nothing is slowed to keep the Mac cool."
        }
    }
}

/// The projects Headroom never holds, slows or pauses.
private struct LeftAlone: View {
    @Bindable var model: AppModel
    @Environment(\.isSnapshotRender) private var rendering

    private struct Project: Identifiable {
        let id: String
    }

    var body: some View {
        let exempt = (model.settings.exempt ?? []).map(Project.init)
        let others = model.projects.filter { !model.leavesAlone($0) }
        VStack(alignment: .leading, spacing: Lun.space2) {
            GroupLabel(text: "Left alone") {
                if rendering || others.isEmpty {
                    if !others.isEmpty { Text("Add…").font(Lun.callout).foregroundStyle(Lun.muted) }
                } else {
                    Menu("Add…") {
                        ForEach(others, id: \.self) { project in
                            Button(project) { model.leaveAlone(project) }
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(LunLinkStyle())
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            if exempt.isEmpty {
                Text("No project yet. Headroom never holds, slows or pauses the work of a project listed here.")
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Lun.space4)
            } else {
                RowGroup(data: exempt) { project in
                    HStack(spacing: Lun.space3) {
                        RowText(title: project.id, line: "Never held, slowed or paused")
                        Spacer(minLength: 0)
                        Button("Remove") { model.leaveAlone(project.id, false) }
                            .buttonStyle(LunButtonStyle(small: true))
                    }
                    .lunRow()
                }
            }
        }
    }
}

/// A switch drawn by hand, so it looks the same in the menu and in a picture of it.
struct LunSwitch: View {
    @Binding var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { isOn.toggle() } label: {
            Capsule()
                .fill(isOn ? Lun.ink : Lun.faint)
                .frame(width: 34, height: 20)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(Lun.ground).frame(width: 16, height: 16).padding(2)
                }
                .animation(reduceMotion ? nil : Lun.quick, value: isOn)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// One value out of a few, as a pill that opens the system's menu.
struct Choice: View {
    @Binding var value: Int
    let options: [Int]
    let name: (Int) -> String
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        if rendering {
            label
        } else {
            Menu {
                ForEach(options, id: \.self) { option in
                    Button(name(option)) { value = option }
                }
            } label: {
                Text(name(value))
            }
            .menuStyle(.button)
            .buttonStyle(LunButtonStyle(small: true))
            .fixedSize()
        }
    }

    private var label: some View {
        Text(name(value))
            .font(Lun.calloutLabel)
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Lun.wash, in: Capsule())
    }
}
