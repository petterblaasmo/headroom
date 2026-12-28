import HeadroomCore
import SwiftUI

/// How wide the figures of the list are, in its head, its rows and inside them.
private enum Columns {
    static let watts: CGFloat = 48
    static let cpu: CGFloat = 42
    static let memory: CGFloat = 54
}

/// Everything running on the Mac as the rows a person would name, by power, processor or memory. A row opens
/// to show what it is made of and what can be done about it.
struct ProcessesView: View {
    @Bindable var model: AppModel
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        if let snapshot = model.snapshot {
            let all = snapshot.running()
            let items = snapshot.running(model.runningFilter, by: model.runningSort)
            let idle = snapshot.workloads.filter { !$0.leftoverIDs.isEmpty }
            VStack(alignment: .leading, spacing: Lun.space3) {
                PageBar(model: model, title: "Running now",
                        line: "\(all.count) things in \(all.reduce(0) { $0 + $1.processes }) processes")
                HStack(spacing: Lun.space1) {
                    ForEach(RunningFilter.allCases, id: \.self) { filter in
                        let chosen = model.runningFilter == filter
                        Button(filter.name) {
                            model.runningFilter = filter
                            model.openItem = nil
                        }
                        .buttonStyle(.plain)
                        .font(Lun.calloutLabel)
                        .foregroundStyle(chosen ? Lun.ground : Lun.ink)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(chosen ? Lun.ink : Lun.wash, in: Capsule())
                        .contentShape(Capsule())
                    }
                    Spacer(minLength: 0)
                    if model.runningFilter == .servers, !idle.isEmpty {
                        Button(idle.count == 1 ? "End the idle one" : "End the \(idle.count) idle") { model.endLeftovers(of: idle) }
                            .buttonStyle(LunLinkStyle())
                    }
                }
                .padding(.horizontal, Lun.space4)
                VStack(spacing: 0) {
                    HStack(spacing: Lun.space2) {
                        Text(items.count == 1 ? "1 row" : "\(items.count) rows")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if snapshot.system.watts != nil { sort("Power", .watts).frame(width: Columns.watts, alignment: .trailing) }
                        sort("CPU", .cpu).frame(width: Columns.cpu, alignment: .trailing)
                        sort("Memory", .memory).frame(width: Columns.memory, alignment: .trailing)
                        Color.clear.frame(width: 10, height: 1)
                    }
                    .font(Lun.subheadline)
                    .foregroundStyle(Lun.muted)
                    .monospacedDigit()
                    .padding(.horizontal, Lun.space4)
                    .padding(.top, 10)
                    .padding(.bottom, Lun.space15)
                    if items.isEmpty {
                        Text("Nothing of this kind is running.")
                            .font(Lun.callout)
                            .foregroundStyle(Lun.muted)
                            .lunRow()
                    }
                    BoundedScroll(maxHeight: 400) {
                        LazyVStack(spacing: 0) {
                            ForEach(items.prefix(rendering ? 8 : 300)) { item in
                                Hairline().padding(.horizontal, Lun.space4)
                                RunningRow(model: model, snapshot: snapshot, item: item)
                            }
                        }
                    }
                }
                .lunCard()
                .padding(.horizontal, Lun.space2)
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    /// A column's name; the one the list is sorted by is in ink with an arrow.
    private func sort(_ name: String, _ sort: RunningSort) -> some View {
        let chosen = model.runningSort == sort
        return Button { model.runningSort = sort } label: {
            Text(chosen ? "\(name) ↓" : name)
                .fontWeight(chosen ? .medium : .regular)
                .foregroundStyle(chosen ? Lun.ink : Lun.muted)
                .fixedSize()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sort by \(name)")
    }
}

/// One thing that is running. Closed it is a line of figures; open it shows its heaviest processes and
/// what can be done about it.
private struct RunningRow: View {
    let model: AppModel
    let snapshot: Snapshot
    let item: RunningItem
    @State private var hovering = false

    private var open: Bool { model.openItem == item.id }

    var body: some View {
        VStack(spacing: 0) {
            Button { model.openItem = open ? nil : item.id } label: {
                HStack(spacing: Lun.space2) {
                    VStack(alignment: .leading, spacing: 2) {
                        FadingLine(text: item.title)
                        if !line.isEmpty {
                            // Open, the line is there in full.
                            Text(line).font(Lun.subheadline).foregroundStyle(Lun.muted).lineLimit(open ? 3 : 1)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if snapshot.system.watts != nil {
                        // macOS does not say what its own processes draw.
                        Text(item.watts >= 0.05 ? Format.watts(item.watts) : "–").frame(width: Columns.watts, alignment: .trailing)
                    }
                    Text(Format.cpu(item.cpuPercent)).frame(width: Columns.cpu, alignment: .trailing)
                    Text(Format.bytes(item.footprint)).frame(width: Columns.memory, alignment: .trailing)
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Lun.faint)
                        .frame(width: 10)
                }
                .font(Lun.callout)
                .foregroundStyle(Lun.muted)
                .monospacedDigit()
                .padding(.vertical, Lun.space2)
                .padding(.horizontal, Lun.space4)
                .background(hovering && !open ? Lun.hover : .clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            if open { inside }
        }
        .background(open ? Lun.hover : .clear)
    }

    private var line: String {
        if model.shuttingDown.contains(item.id) { return "Shutting down" }
        if let workload = snapshot.workload(item.id), model.isPaused(workload) {
            return workload.summary(pausedFor: model.pausedFor(workload))
        }
        return item.line
    }

    private var inside: some View {
        VStack(alignment: .leading, spacing: Lun.space2) {
            ForEach(item.parts) { part in
                HStack(spacing: Lun.space2) {
                    FadingLine(text: part.name, font: Lun.callout, color: Lun.muted)
                    Text(Format.cpu(part.cpuPercent)).frame(width: Columns.cpu, alignment: .trailing)
                    Text(Format.bytes(part.footprint)).frame(width: Columns.memory, alignment: .trailing)
                    Color.clear.frame(width: 10, height: 1)
                }
                .font(Lun.callout)
                .foregroundStyle(Lun.muted)
                .monospacedDigit()
            }
            if item.processes > item.parts.count, !item.parts.isEmpty {
                Text("and \(item.processes - item.parts.count) smaller")
                    .font(Lun.subheadline)
                    .foregroundStyle(Lun.muted)
                    .monospacedDigit()
            }
            Flow { actions }
                .padding(.top, item.parts.isEmpty ? 0 : Lun.space1)
        }
        .padding(.leading, Lun.space4 + Lun.space3)
        .padding(.trailing, Lun.space4)
        .padding(.bottom, Lun.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var actions: some View {
        if let workload = snapshot.workload(item.id) {
            if model.isPaused(workload) {
                act("Resume", "Let It Carry On", filled: true) { model.resume(workload) }
            } else if model.canPause(workload) {
                act("Pause", workload.agentIDs.isEmpty ? "Freeze It Until You Resume" : "Freeze What It Runs; the Agent Keeps Its Place") {
                    model.pause(workload)
                }
            }
            if let port = workload.ports.first {
                act("Open :\(String(port))", "Open localhost:\(String(port)) in the Browser") { model.open(port: port) }
            }
            if !workload.serverIDs.isEmpty {
                act(workload.serverIDs.count == 1 ? "End server" : "End servers", "End Its Dev Servers") { model.endServers(of: workload) }
            }
            if workload.agentIDs.isEmpty, !model.canPause(workload), workload.serverIDs.isEmpty { note("Nothing to do about it from here.") }
        } else if let cause = snapshot.cause(item.id) {
            switch item.kind {
            case .simulator:
                if model.shuttingDown.contains(cause.id) {
                    note("Shutting down.")
                } else {
                    act("Shut down", "Shut the Simulator Down; What Is Installed in It Stays", filled: cause.clients == 0) { model.shutDown(cause) }
                }
            case .app:
                if snapshot.agentHostIDs.contains(cause.id) {
                    note("Your agents run inside it. Quitting it would end their work.")
                } else {
                    act("Quit", "Ask It to Quit; It May Ask You to Save First") {
                        model.perform(SuggestedAction(kind: .quitApp, causeID: cause.id, label: "Quit"))
                    }
                    act("Restart", "Quit It and Open It Again; It May Ask You to Save First") { model.restart(cause) }
                    act("Force quit", "End It Now, Without Saving") {
                        model.perform(SuggestedAction(kind: .terminate, causeID: cause.id, label: "Force quit"))
                    }
                }
            case .process:
                act("End", "End This Process") { model.perform(SuggestedAction(kind: .terminate, causeID: cause.id, label: "End")) }
            case .system, .work:
                note("Part of macOS. It comes back if it is ended.")
            }
        }
    }

    private func act(_ label: String, _ help: String, filled: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(label, action: perform)
            .buttonStyle(LunButtonStyle(kind: filled ? .filled : .tinted, small: true))
            .help(help)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Lun.subheadline).foregroundStyle(Lun.muted).fixedSize(horizontal: false, vertical: true)
    }
}
