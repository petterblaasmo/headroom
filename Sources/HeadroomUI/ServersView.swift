import HeadroomCore
import SwiftUI

/// Every dev server on the Mac: where it answers, how long it has been up, whether anyone is connected, and
/// what it holds. Each can be opened or ended, and the idle ones ended together.
struct ServersView: View {
    @Bindable var model: AppModel
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        let snapshot = model.snapshot
        let servers = (snapshot?.workloads ?? []).filter { !$0.serverIDs.isEmpty }
            .sorted { ($0.quietFor, $0.serverAge) > ($1.quietFor, $1.serverAge) }
        let idle = servers.filter { !$0.leftoverIDs.isEmpty }
        let bytes = servers.reduce(UInt64(0)) { $0 + (snapshot?.serverBytes($1) ?? 0) }
        VStack(alignment: .leading, spacing: Lun.space4) {
            VStack(alignment: .leading, spacing: Lun.space1) {
                Text(title(servers.count)).lunTitle()
                Text(servers.isEmpty ? "Nothing is listening for a browser." : "They hold \(Format.bytes(bytes)). \(idleLine(idle.count))")
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .monospacedDigit()
            }
            .padding(.horizontal, Lun.space4)
            if !servers.isEmpty {
                VStack(alignment: .leading, spacing: Lun.space2) {
                    GroupLabel(text: "Longest unused first") {
                        if !idle.isEmpty {
                            Button(idle.count == 1 ? "End the idle one" : "End the \(idle.count) idle") { model.endLeftovers(of: idle) }
                                .buttonStyle(LunLinkStyle())
                        }
                    }
                    BoundedScroll(maxHeight: 380) {
                        RowGroup(data: Array(servers.prefix(rendering ? 6 : 100))) { workload in
                            HStack(spacing: Lun.space2) {
                                RowText(title: workload.title, line: workload.serverLine, lineLimit: 2, dim: !workload.leftoverIDs.isEmpty)
                                Spacer(minLength: 0)
                                Text(Format.bytes(snapshot?.serverBytes(workload) ?? 0))
                                    .font(Lun.callout)
                                    .foregroundStyle(Lun.muted)
                                    .monospacedDigit()
                                if let port = workload.ports.first {
                                    Button("Open") { model.open(port: port) }
                                        .buttonStyle(LunButtonStyle(small: true))
                                        .help("Open localhost:\(port) in the Browser")
                                }
                                Button("End") { model.endServers(of: workload) }
                                    .buttonStyle(LunButtonStyle(small: true))
                                    .help("End This Dev Server")
                            }
                            .lunRow()
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: Lun.space2) {
                GroupLabel("By itself")
                VStack(spacing: 0) { ServerRule(model: model) }.lunCard()
            }
        }
    }

    private func title(_ count: Int) -> String {
        switch count {
        case 0: "No dev servers"
        case 1: "1 dev server"
        default: "\(count) dev servers"
        }
    }

    private func idleLine(_ count: Int) -> String {
        switch count {
        case 0: "None is idle."
        case 1: "1 is idle."
        default: "\(count) are idle."
        }
    }
}
