import HeadroomCore
import SwiftUI

/// Free up space: what the scan found, Claude's picks, and the one button that removes what is ticked.
struct JanitorView: View {
    @Bindable var model: AppModel
    @State private var showsKept = false
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space4) {
            topBar
            if let report = model.diskReport {
                summary(report)
                AdviceRow(model: model)
                AutoCleanRow(model: model)
                if let failures = model.cleanResult?.failures, !failures.isEmpty {
                    VStack(alignment: .leading, spacing: Lun.space1) {
                        ForEach(failures.prefix(3)) { failure in
                            Text("\(failure.title): \(failure.message ?? "couldn’t be removed")")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .padding(.horizontal, Lun.space4)
                }
                BoundedScroll(maxHeight: 300) { lists(report, limit: rendering ? 3 : nil) }
                Foot(model: model)
            } else {
                intro
            }
        }
    }

    private var topBar: some View {
        HStack {
            IconButton(symbol: "chevron.left", help: "Back") { model.page = .overview }
            Spacer()
            if let progress = model.scanProgress, model.diskReport != nil {
                ProgressBar(fraction: Double(progress.done) / Double(max(progress.total, 1)))
                    .frame(width: 60)
                    .padding(.trailing, Lun.space2)
            } else if model.diskReport != nil && model.cleaning == nil {
                Button("Rescan") { model.scanDisk() }
                    .buttonStyle(LunLinkStyle())
                    .padding(.trailing, Lun.space2)
            }
        }
        .padding(.horizontal, Lun.space2)
        .padding(.top, Lun.space1)
    }

    private func summary(_ report: DiskReport) -> some View {
        VStack(alignment: .leading, spacing: Lun.space1) {
            Text(report.bytes(.safe) > 0 ? "\(Format.bytes(report.bytes(.safe))) can go" : "Nothing to remove")
                .lunTitle()
            Text("\(Format.bytes(report.freeBytes)) free of \(Format.bytes(report.totalBytes)) · scanned \(report.scannedAt, format: .relative(presentation: .named))")
                .font(Lun.callout)
                .foregroundStyle(Lun.muted)
                .monospacedDigit()
        }
        .padding(.horizontal, Lun.space4)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: Lun.space4) {
            VStack(alignment: .leading, spacing: Lun.space1) {
                Text("Find space you can get back")
                    .lunTitle()
                Text("Finished worktrees, old builds, Xcode leftovers and caches. Nothing goes until you say so.")
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let progress = model.scanProgress {
                VStack(alignment: .leading, spacing: Lun.space15) {
                    ProgressBar(fraction: Double(progress.done) / Double(max(progress.total, 1)))
                    Text(progress.total > 1 ? "Checking \(progress.done) of \(progress.total)" : "Finding checkouts")
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                        .monospacedDigit()
                }
            } else {
                Button("Scan") { model.scanDisk() }
                    .buttonStyle(LunButtonStyle(kind: .filled))
            }
        }
        .padding(.horizontal, Lun.space4)
        .padding(.bottom, Lun.space2)
    }

    @ViewBuilder
    private func lists(_ report: DiskReport, limit: Int?) -> some View {
        let picks = model.advicePicks
        VStack(alignment: .leading, spacing: Lun.space6) {
            ForEach([CleanupSafety.safe, .check], id: \.self) { safety in
                let items = report.items(safety)
                if !items.isEmpty {
                    let allSelected = items.allSatisfy { model.selection.contains($0.id) }
                    VStack(alignment: .leading, spacing: Lun.space2) {
                        GroupLabel(text: "\(safety == .safe ? "Safe to remove" : "Check first") · \(Format.bytes(report.bytes(safety)))") {
                            Button(allSelected ? "Select none" : "Select all") {
                                if allSelected { model.deselectAll(safety) } else { model.selectAll(safety) }
                            }
                            .buttonStyle(LunLinkStyle())
                        }
                        RowGroup(data: limit.map { Array(items.prefix($0)) } ?? items) { item in
                            CleanupRow(item: item, selected: model.selection.contains(item.id), pick: picks[item.id]) {
                                model.toggle(item)
                            }
                        }
                        if let limit, items.count > limit {
                            Text("\(items.count - limit) more")
                                .font(Lun.callout)
                                .foregroundStyle(Lun.muted)
                                .padding(.horizontal, Lun.space4)
                        }
                    }
                }
            }
            let kept = report.items(.keep)
            if !kept.isEmpty {
                VStack(alignment: .leading, spacing: Lun.space2) {
                    GroupLabel(text: "In use, kept · \(Format.bytes(report.bytes(.keep)))") {
                        Button(showsKept ? "Hide" : "Show") { showsKept.toggle() }
                            .buttonStyle(LunLinkStyle())
                    }
                    if showsKept {
                        RowGroup(data: kept) { item in
                            CleanupRow(item: item, selected: false, pick: nil, action: {})
                        }
                    }
                }
            }
        }
    }
}

/// Claude's read of the scan, as one row: what it would remove, and a button that ticks exactly that.
struct AdviceRow: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: Lun.space3) {
            RowText(title: "Claude’s picks", line: line, lineLimit: 2)
            if model.isAdvising {
                ProgressView().controlSize(.small)
            } else if model.cleanupAdvice == nil {
                Button("Ask") { Task { await model.adviseCleanup() } }
                    .buttonStyle(LunButtonStyle(small: true))
            } else if !picks.isEmpty && model.selection != picks {
                Button("Select") { model.selectAdvice() }
                    .buttonStyle(LunButtonStyle(small: true))
            }
        }
        .lunRow()
        .lunCard()
    }

    private var picks: Set<String> { Set(model.advicePicks.keys) }

    private var line: String {
        if model.isAdvising { return "Reading the scan" }
        if let advice = model.cleanupAdvice { return advice.headline }
        return model.adviceError ?? "Ask which of these are worth removing"
    }
}

/// The daily clean as one row: what it does, and its switch. Turning it on asks first, in the foot.
struct AutoCleanRow: View {
    let model: AppModel

    var body: some View {
        let on = model.settings.cleansUp
        HStack(spacing: Lun.space3) {
            RowText(title: on ? "Cleans up by itself" : "Clean up by itself", line: line, lineLimit: 2)
            if on {
                Button("Turn Off") { model.turnOffAutoClean() }
                    .buttonStyle(LunButtonStyle(small: true))
            } else if !model.confirmingAutoClean {
                Button("Turn On…") {
                    model.confirmingClean = false
                    model.confirmingAutoClean = true
                }
                .buttonStyle(LunButtonStyle(small: true))
            }
        }
        .lunRow()
        .lunCard()
    }

    private var line: String {
        guard model.settings.cleansUp else { return "Once a day, what is safe to remove" }
        guard let last = model.lastAutoClean else { return "Once a day, starting with a fresh scan" }
        let when = Date.RelativeFormatStyle(presentation: .named, locale: Locale(identifier: "en_GB")).format(last)
        let freed = model.lastAutoCleanBytes > 0 ? "Freed \(Format.bytes(model.lastAutoCleanBytes))" : "Found nothing to remove"
        return "\(freed) \(when) · runs once a day"
    }
}

struct CleanupRow: View {
    let item: CleanupItem
    let selected: Bool
    let pick: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Lun.space3) {
                Checkbox(selected: selected, locked: item.safety == .keep)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                RowText(title: item.title, line: line, lineLimit: item.safety == .safe ? 1 : 3, dim: item.safety == .keep)
                Text(Format.bytes(item.bytes))
                    .font(Lun.body)
                    .foregroundStyle(item.safety == .keep ? Lun.muted : Lun.ink)
                    .monospacedDigit()
            }
            .lunRow()
            .background(hovering && item.safety != .keep ? Lun.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.safety == .keep)
        .animation(Lun.quick, value: hovering)
        .onHover { hovering = $0 }
        .help(item.reason)
    }

    /// Claude's reason when it picked this; what would be lost for things to check; why it stays for things kept.
    private var line: String {
        if let pick { return pick }
        return item.safety == .safe ? item.detail : item.reason
    }
}

/// Ticked is ink with ground on top, as a switch that is on.
struct Checkbox: View {
    let selected: Bool
    let locked: Bool

    var body: some View {
        ZStack {
            if locked {
                Image(systemName: "lock")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Lun.muted)
            } else if selected {
                Circle().fill(Lun.ink)
                Image(systemName: "checkmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Lun.ground)
            } else {
                Circle().strokeBorder(Lun.faint, lineWidth: 1.5)
            }
        }
        .frame(width: 16, height: 16)
        .animation(Lun.quick, value: selected)
    }
}

/// The foot of the page: what is ticked and the one filled button, then the question before anything goes.
struct Foot: View {
    @Bindable var model: AppModel

    var body: some View {
        let items = model.selectedItems
        VStack(alignment: .leading, spacing: Lun.space3) {
            if let cleaning = model.cleaning {
                VStack(alignment: .leading, spacing: Lun.space15) {
                    ProgressBar(fraction: Double(cleaning.done) / Double(max(cleaning.total, 1)))
                    Text("Removing \(min(cleaning.done + 1, cleaning.total)) of \(cleaning.total)")
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                        .monospacedDigit()
                }
            } else if model.confirmingAutoClean {
                let picks = model.autoCleanPicks
                VStack(alignment: .leading, spacing: Lun.space1) {
                    Text("Remove what is safe every day?")
                        .font(Lun.body)
                    Text(daily(picks))
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Lun.space1) {
                    Button("Turn On") { model.turnOnAutoClean() }
                        .buttonStyle(LunButtonStyle(kind: .filled))
                    Button("Not now") { model.confirmingAutoClean = false }
                        .buttonStyle(LunButtonStyle(kind: .plain))
                }
            } else if model.confirmingClean {
                VStack(alignment: .leading, spacing: Lun.space1) {
                    Text("Remove \(Format.bytes(model.selectedBytes)) for good?")
                        .font(Lun.body)
                    Text(consequence(items))
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Lun.space1) {
                    Button("Remove") { model.cleanSelected() }
                        .buttonStyle(LunButtonStyle(kind: .filled))
                    Button("Not now") { model.confirmingClean = false }
                        .buttonStyle(LunButtonStyle(kind: .plain))
                }
            } else {
                HStack {
                    Text(items.isEmpty ? "Tick what should go" : "\(items.count) ticked · \(Format.bytes(model.selectedBytes))")
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                        .monospacedDigit()
                    Spacer()
                    if !items.isEmpty && !model.isScanning {
                        Button("Remove…") {
                            model.confirmingAutoClean = false
                            model.confirmingClean = true
                        }
                            .buttonStyle(LunButtonStyle(kind: .filled))
                    }
                }
                .frame(minHeight: 28)
            }
        }
        .padding(.leading, Lun.space4)
        .padding(.trailing, Lun.space2)
        .padding(.bottom, Lun.space2)
    }

    /// What switching the daily clean on does first, and from then on.
    private func daily(_ picks: [CleanupItem]) -> String {
        let bytes = picks.reduce(0) { $0 + $1.bytes }
        // "About", because the run starts with a fresh scan and removes what that one finds.
        let first = picks.isEmpty ? "Nothing goes right now, then"
            : "About \(Format.bytes(bytes)) goes now (\(AutoClean.describe(picks))), then"
        return "\(first) whatever turns safe each day. Branches and commits stay. Nothing goes to the Bin."
    }

    private func consequence(_ items: [CleanupItem]) -> String {
        let worktrees = items.contains { $0.kind == .worktree }
        let others = items.contains { $0.kind != .worktree }
        switch (worktrees, others) {
        case (true, true): return "Branches and commits stay. Nothing goes to the Bin."
        case (true, false): return "Branches and commits stay."
        default: return "Nothing goes to the Bin."
        }
    }
}
