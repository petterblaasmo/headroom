import HeadroomCore
import SwiftUI

/// The rules Headroom follows when it acts by itself, each one to change or switch off, and the projects
/// it is told to leave alone.
struct RulesView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space4) {
            VStack(alignment: .leading, spacing: Lun.space1) {
                Text("What Headroom may do").lunTitle()
                Text("It acts by these rules and no others.")
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
            }
            .padding(.horizontal, Lun.space4)

            group("Builds") {
                rule("Make builds take turns", "Agents’ compiles and test runs wait in line instead of all running at once.") {
                    LunSwitch(isOn: $model.settings.gateEnabled)
                }
                if model.settings.gateEnabled {
                    Hairline().padding(.horizontal, Lun.space4)
                    rule("Builds at once", "How many may run side by side.") {
                        Choice(value: $model.settings.maxConcurrentBuilds, options: Array(1...6)) { "\($0)" }
                    }
                    Hairline().padding(.horizontal, Lun.space4)
                    rule("Test runs at once", "Whole-project tests and type checks, in a line of their own.") {
                        Choice(value: Binding { model.settings.checksAtOnce } set: { model.settings.maxConcurrentChecks = $0 },
                               options: Array(1...6)) { "\($0)" }
                    }
                    Hairline().padding(.horizontal, Lun.space4)
                    rule("Longest wait", "Two minutes at most for test runs. After it, they run if memory keeps up.") {
                        Choice(value: $model.settings.maxWaitSeconds, options: [60, 120, 240, 480]) { Format.duration(Double($0)) }
                    }
                    if !model.hookInstalled {
                        Hairline().padding(.horizontal, Lun.space4)
                        rule("Not connected to Claude Code", "Until it is, no build waits.") {
                            Button("Connect") { model.installHook() }.buttonStyle(LunButtonStyle(small: true))
                        }
                    }
                }
            }

            group("Heat") {
                rule("When the Mac is hot", model.settings.heat.line) {
                    Choice(value: Binding { HeatMode.allCases.firstIndex(of: model.settings.heat) ?? 1 }
                                  set: { model.settings.heatMode = HeatMode.allCases[$0] },
                           options: Array(HeatMode.allCases.indices)) { HeatMode.allCases[$0].name }
                }
            }

            group("Memory") {
                rule("Pause work when memory runs short", "The heaviest agent’s builds and test browsers are frozen, then carry on by themselves.") {
                    LunSwitch(isOn: Binding { model.settings.stepsIn } set: { model.settings.autoRelief = $0 })
                }
                if model.settings.stepsIn {
                    Hairline().padding(.horizontal, Lun.space4)
                    rule("Longest pause", "Nothing stays frozen longer, whatever memory says.") {
                        Choice(value: Binding { Int(model.settings.longestPause) } set: { model.settings.longestPauseSeconds = $0 },
                               options: [60, 120, 300, 600]) { Format.duration(Double($0)) }
                    }
                }
            }

            group("Dev servers") { ServerRule(model: model) }

            group("Simulators") {
                rule("Shut down simulators nobody uses", "A booted simulator holds a few gigabytes whether it is used or not. What is installed in it stays.") {
                    LunSwitch(isOn: Binding { model.settings.shutsSimulators } set: { model.settings.autoShutSimulators = $0 })
                }
                if model.settings.shutsSimulators {
                    Hairline().padding(.horizontal, Lun.space4)
                    rule("After", "How long nothing must have happened in it.") {
                        Choice(value: Binding { Int(model.settings.shutSimulatorsAfter) } set: { model.settings.shutSimulatorsAfterSeconds = $0 },
                               options: [3_600, 7_200, 14_400, 28_800, 86_400]) { Format.duration(Double($0)) }
                    }
                }
            }

            group("Disk") {
                rule("Clean up every day", "Finished worktrees, idle build folders and caches unused for a week.") {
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
            }

            if let updates = model.updates {
                group("Headroom") {
                    rule("Stay up to date", "New versions install themselves while the menu is closed and nothing is going on.") {
                        LunSwitch(isOn: Binding { updates.isAutomatic } set: { updates.isAutomatic = $0 })
                    }
                }
            }

            LeftAlone(model: model)
        }
    }

    private func group(_ name: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Lun.space2) {
            GroupLabel(name)
            VStack(spacing: 0) { rows() }.lunCard()
        }
    }

    private func rule(_ title: String, _ line: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: Lun.space3) {
            RowText(title: title, line: line, lineLimit: 3)
            Spacer(minLength: 0)
            control()
        }
        .lunRow()
    }
}

extension HeatMode {
    var line: String {
        switch self {
        case .cool: "Agents always compile gently. Coolest, and builds take two to four times as long."
        case .balanced: "Agents’ builds are slowed until it has cooled, for five minutes at most."
        case .fast: "Nothing is slowed to keep it cool."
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
                Text("No project yet. Headroom never holds or pauses the work of a project listed here.")
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Lun.space4)
            } else {
                RowGroup(data: exempt) { project in
                    HStack(spacing: Lun.space3) {
                        RowText(title: project.id, line: "Never held in line, never paused")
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

/// The switch for ending unused dev servers, and how long unused means. On the Rules page and under the
/// list of servers.
struct ServerRule: View {
    @Bindable var model: AppModel

    var body: some View {
        row("End servers nobody uses", "Dev servers with nothing connected and no agent beside them are ended by themselves.") {
            LunSwitch(isOn: Binding { model.settings.endsServers } set: { model.settings.autoEndServers = $0 })
        }
        if model.settings.endsServers {
            Hairline().padding(.horizontal, Lun.space4)
            row("After", "How long nothing must have been connected.") {
                Choice(value: Binding { Int(model.settings.endServersAfter) } set: { model.settings.endServersAfterSeconds = $0 },
                       options: [1_800, 3_600, 7_200, 14_400, 28_800]) { Format.duration(Double($0)) }
            }
        }
    }

    private func row(_ title: String, _ line: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: Lun.space3) {
            RowText(title: title, line: line, lineLimit: 3)
            Spacer(minLength: 0)
            control()
        }
        .lunRow()
    }
}
