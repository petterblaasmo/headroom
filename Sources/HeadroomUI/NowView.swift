import HeadroomCore
import SwiftUI

/// The first page: how the Mac is doing in one line and three figures, what is worth doing about it, and
/// who holds the memory. Everything else is one tap away.
struct NowView: View {
    @Bindable var model: AppModel
    let snapshot: Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space3) {
            StatusHead(model: model, snapshot: snapshot)
            Meters(model: model, system: snapshot.system)
        }
        Suggested(model: model, snapshot: snapshot)
        QueueCard(model: model, running: snapshot.builds.count + snapshot.checks.count)
        UsingMemory(model: model, snapshot: snapshot)
    }
}

/// One line on top: what Headroom has paused, that the Mac is short of memory, or that it keeps up. While
/// the Mac lags, also one sentence on why and Claude's own suggestions.
struct StatusHead: View {
    let model: AppModel
    let snapshot: Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space2) {
            HStack(alignment: .firstTextBaseline, spacing: Lun.space2) {
                if model.slowSince != nil || !model.holds.isEmpty {
                    Circle().fill(model.slowSince != nil ? Lun.unsafe : Lun.slow).frame(width: 7, height: 7)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                }
                Text(title)
                    .font(Lun.title2)
                    .tracking(-0.17)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: Lun.space2)
                if model.slowSince != nil {
                    ClaudeControl(model: model)
                } else {
                    Button(today) { model.page = .activity }
                        .buttonStyle(LunLinkStyle())
                        .help("Show What Headroom Did Today")
                }
            }
            .frame(minHeight: 22)
            if let line {
                Text(line)
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.slowSince != nil {
                if !actions.isEmpty {
                    Flow {
                        ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                            Button(action.label) { model.perform(action) }
                                .buttonStyle(LunButtonStyle(small: true))
                        }
                    }
                }
                if let error = model.diagnosisError {
                    Text(error)
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, Lun.space4)
        .padding(.top, Lun.space1)
    }

    /// What Headroom did about it comes before why it was needed.
    private var title: String {
        switch model.holds.count {
        case 0: break
        case 1: return "Paused one agent’s work"
        default: return "Paused \(model.holds.count) agents’ work"
        }
        return model.slowSince != nil ? "Short of memory" : "Keeping up"
    }

    /// "2 h 20 min slow today".
    private var today: String {
        let slow = model.moments.map(\.duration).reduce(0, +)
        return slow > 0 ? "\(Format.minutes(slow)) slow today" : "Not slow today"
    }

    private var line: String? {
        if let hold = model.holds.first {
            guard model.holds.count > 1 else { return hold.sentence }
            let bytes = model.holds.reduce(0) { $0 + $1.bytes }
            return "Together they held \(Format.bytes(bytes)). They carry on one at a time when there is room."
        }
        guard let since = model.slowSince else { return nil }
        let headline = model.diagnosis?.headline ?? warnings.first?.title ?? "Memory is running low"
        return "Slow for \(Format.minutes(snapshot.system.timestamp.timeIntervalSince(since))). \(headline)"
    }

    private var warnings: [Finding] { snapshot.findings.filter { $0.severity >= .warning } }

    private var actions: [SuggestedAction] {
        let all = model.diagnosis != nil ? model.diagnosisActions : warnings.flatMap(\.actions)
        return Array(all.filter { action in
            action.kind != .pause || !(action.causeID.map(model.isPaused(causeID:)) ?? false)
        }.prefix(2))
    }
}

/// Memory, swap and processor as three figures with a bar each. The fuller picture is behind them.
struct Meters: View {
    let model: AppModel
    let system: SystemStats

    var body: some View {
        Button { model.page = .system } label: {
            HStack(spacing: Lun.space15) {
                cell("Memory", gigabytes(system.usedMemory), "of \(gigabytes(system.physicalMemory)) GB",
                     fraction: system.memoryUsedFraction, alarming: system.pressure != .normal)
                cell("Swap", gigabytes(system.swapUsed), system.swapTotal > 0 ? "of \(gigabytes(system.swapTotal)) GB" : "GB",
                     fraction: system.swapFraction, alarming: system.swapFraction >= 0.75)
                cell("Processor", "\(Int(((system.cpuUser + system.cpuSystem) * 100).rounded()))", "% · load \(Int(system.loadAverage.rounded()))",
                     fraction: system.cpuUser + system.cpuSystem, alarming: system.loadAverage > Double(system.cores) * 1.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show Memory, Processor and Disk in Full")
    }

    /// "19", or "8.8" below ten.
    private func gigabytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        return gb >= 10 || gb < 0.05 ? "\(Int(gb.rounded()))" : String(format: "%.1f", gb)
    }

    private func cell(_ name: String, _ value: String, _ unit: String, fraction: Double, alarming: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(Lun.subheadline).foregroundStyle(Lun.muted)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(Lun.title2)
                Text(unit).font(Lun.subheadline).foregroundStyle(Lun.muted).lineLimit(1).minimumScaleFactor(0.8)
            }
            .monospacedDigit()
            GeometryReader { proxy in
                Capsule().fill(Lun.wash)
                    .overlay(alignment: .leading) {
                        Capsule().fill(alarming ? Lun.slow : Lun.ink).frame(width: proxy.size.width * min(max(fraction, 0), 1))
                    }
            }
            .frame(height: 4)
            .padding(.top, 3)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, Lun.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lunCard()
    }
}

/// What is worth doing right now, each with what it gives back and one button that does it.
struct Suggested: View {
    let model: AppModel
    let snapshot: Snapshot

    private struct Row: Identifiable {
        let id: String
        let title: String
        let line: String
        let bytes: UInt64
        let label: String
        let help: String
        let perform: () -> Void
    }

    var body: some View {
        let rows = rows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: Lun.space2) {
                GroupLabel(text: "Worth doing") {
                    if frees > 0 {
                        Text("frees \(Format.bytes(frees)) of memory")
                            .font(Lun.callout)
                            .foregroundStyle(Lun.muted)
                            .monospacedDigit()
                    }
                }
                RowGroup(data: rows) { row in
                    HStack(spacing: Lun.space2) {
                        RowText(title: row.title, line: row.line)
                        Spacer(minLength: 0)
                        Text(Format.bytes(row.bytes))
                            .font(Lun.callout)
                            .foregroundStyle(Lun.muted)
                            .monospacedDigit()
                            .fixedSize()
                        Button(row.label, action: row.perform)
                            // The first way to get memory back is the one thing the page is for.
                            .buttonStyle(LunButtonStyle(kind: row.id == rows.first?.id && row.id != "disk" ? .filled : .tinted, small: true))
                            .fixedSize()
                            .frame(minWidth: 76, alignment: .trailing)
                            .help(row.help)
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, Lun.space4)
                }
            }
        }
    }

    private var suggestions: [Suggestion] { snapshot.suggestions().filter { !model.shuttingDown.contains($0.id) } }

    /// What the rows that give everything back add up to.
    private var frees: UInt64 { suggestions.filter(\.freesAll).reduce(0) { $0 + $1.bytes } }

    private var rows: [Row] {
        var rows = suggestions.map { suggestion in
            let label: String, help: String
            switch suggestion.kind {
            case .simulator: (label, help) = ("Shut down", "Shut the Simulator Down; What Is Installed in It Stays")
            case .servers: (label, help) = ("End", "End the Dev Servers Nothing Is Connected To")
            case .browsers: (label, help) = ("Close", "Close the Test Browsers Nothing Happens In")
            case .app: (label, help) = ("Restart", "Quit It and Open It Again; It May Ask You to Save First")
            }
            return Row(id: suggestion.id, title: suggestion.title, line: suggestion.line, bytes: suggestion.bytes, label: label,
                       help: help) { model.perform(suggestion) }
        }
        let disk = model.diskReport?.bytes(.safe) ?? 0
        if disk > 0 {
            rows.append(Row(id: "disk", title: "Free up disk space", line: "Worktrees, builds and caches", bytes: disk,
                            label: "Review…", help: "See What Would Go Before Anything Is Removed") { model.page = .disk })
        }
        return rows
    }
}

/// Who holds the memory, in five rows at most. A row leads to the list of everything running.
struct UsingMemory: View {
    let model: AppModel
    let snapshot: Snapshot

    var body: some View {
        let groups = snapshot.memoryGroups()
        let most = Double(max(groups.map(\.bytes).max() ?? 1, 1))
        VStack(alignment: .leading, spacing: Lun.space2) {
            GroupLabel(text: "Using memory") {
                Button("Show everything") { show(.all) }
                    .buttonStyle(LunLinkStyle())
            }
            VStack(spacing: 0) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    if index > 0 { Hairline().padding(.horizontal, Lun.space4) }
                    GroupRow(group: group, color: group.id == "rest" ? Lun.rest : Lun.series[index % Lun.series.count],
                             fraction: Double(group.bytes) / most) { show(group.filter) }
                }
            }
            .lunCard()
        }
    }

    private func show(_ filter: RunningFilter) {
        model.runningFilter = filter
        model.runningSort = .memory
        model.openItem = nil
        model.page = .processes
    }
}

private struct GroupRow: View {
    let group: MemoryGroup
    let color: Color
    let fraction: Double
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Lun.space2) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(color).frame(width: 8, height: 8)
                FadingLine(text: group.title)
                Capsule().fill(Lun.wash)
                    .overlay(alignment: .leading) { Capsule().fill(color).frame(width: max(3, 56 * fraction)) }
                    .frame(width: 56, height: 4)
                Text(Format.bytes(group.bytes))
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .monospacedDigit()
                    .frame(width: 50, alignment: .trailing)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Lun.faint)
            }
            .padding(.vertical, Lun.space2)
            .padding(.horizontal, Lun.space4)
            .background(hovering ? Lun.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Show What This Is Made Of")
    }
}
