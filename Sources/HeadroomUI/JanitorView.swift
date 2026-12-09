import HeadroomCore
import SwiftUI

struct JanitorView: View {
    @Bindable var model: AppModel
    @State private var showsKept = false
    @State private var showsAdviceWhy = false
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            topBar
            if let report = model.diskReport {
                summary(report)
                AdviceView(model: model, expanded: $showsAdviceWhy)
                if let result = model.cleanResult { ResultBanner(result: result) }
                // Shorter while Claude's reasoning is open, so the menu stays within the screen.
                BoundedScroll(maxHeight: showsAdviceWhy ? 170 : 320) {
                    lists(report, limit: rendering ? 3 : nil)
                        .padding(.trailing, rendering ? 0 : 6)
                }
                ActionBar(model: model)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Find space you can get back.")
                        .lunHeadline()
                    Text("Finished worktrees, build output, Xcode data and caches. Nothing goes until you confirm.")
                        .font(Lun.body)
                        .foregroundStyle(Lun.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let progress = model.scanProgress {
                    ScanningView(progress: progress)
                } else {
                    Button("Scan") { model.scanDisk() }
                        .buttonStyle(PillButtonStyle(kind: .primary))
                }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            BackButton { model.page = .overview }
            Text("Free up space")
                .font(Lun.smallLabel)
                .foregroundStyle(Lun.eyebrow)
            Spacer()
            if let progress = model.scanProgress, model.diskReport != nil {
                ThinBar(fraction: Double(progress.done) / Double(max(progress.total, 1)))
                    .frame(width: 60)
            } else if model.diskReport != nil {
                Button("Rescan") { model.scanDisk() }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(model.cleaning != nil)
            }
        }
    }

    private func summary(_ report: DiskReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(report.bytes(.safe) > 0 ? "\(Format.bytes(report.bytes(.safe))) can go." : "Nothing to remove.")
                    .lunHeadline()
                Text("\(Format.bytes(report.freeBytes)) free of \(Format.bytes(report.totalBytes)) · scanned \(report.scannedAt, format: .relative(presentation: .named))")
                    .font(Lun.small)
                    .foregroundStyle(Lun.muted)
            }
            DiskBar(report: report)
        }
    }

    @ViewBuilder
    private func lists(_ report: DiskReport, limit: Int?) -> some View {
        let picks = model.advicePicks
        VStack(alignment: .leading, spacing: 18) {
            ForEach([CleanupSafety.safe, .check], id: \.self) { safety in
                let items = report.items(safety)
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Circle().fill(safety.color).frame(width: 6, height: 6)
                            Text(safety == .safe ? "Safe to remove" : "Check first")
                            Text(Format.bytes(report.bytes(safety)))
                                .foregroundStyle(Lun.faint)
                                .monospacedDigit()
                            Spacer()
                            Button("Select all") { model.selectAll(safety) }
                                .buttonStyle(QuietButtonStyle())
                        }
                        .font(Lun.smallLabel)
                        .foregroundStyle(Lun.muted)
                        .padding(.bottom, 4)
                        ForEach(limit.map { Array(items.prefix($0)) } ?? items) { item in
                            CleanupRow(item: item, selected: model.selection.contains(item.id), pick: picks[item.id]) {
                                model.toggle(item)
                            }
                        }
                        if let limit, items.count > limit {
                            Text("\(items.count - limit) more")
                                .font(Lun.small)
                                .foregroundStyle(Lun.muted)
                                .padding(.leading, 26)
                                .padding(.top, 2)
                        }
                    }
                }
            }
            let kept = report.items(.keep)
            if !kept.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { showsKept.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Lun.fillStrong).frame(width: 6, height: 6)
                            Text("In use, kept")
                            Text(Format.bytes(report.bytes(.keep)))
                                .foregroundStyle(Lun.faint)
                                .monospacedDigit()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .rotationEffect(.degrees(showsKept ? 90 : 0))
                        }
                    }
                    .buttonStyle(QuietButtonStyle())
                    .padding(.bottom, 4)
                    if showsKept {
                        ForEach(kept) { item in
                            CleanupRow(item: item, selected: false, pick: nil, action: {})
                        }
                    }
                }
            }
        }
    }
}

/// Where the disk goes: used, then what to check, then what is safe, then free.
struct DiskBar: View {
    let report: DiskReport

    var body: some View {
        let total = Double(max(report.totalBytes, 1))
        let safe = Double(report.bytes(.safe)) / total
        let check = Double(report.bytes(.check)) / total
        let free = Double(report.freeBytes) / total
        GeometryReader { proxy in
            HStack(spacing: 0) {
                Rectangle().fill(Lun.fillStrong)
                    .frame(width: proxy.size.width * max(0, 1 - safe - check - free))
                Rectangle().fill(CleanupSafety.check.color).frame(width: proxy.size.width * check)
                Rectangle().fill(CleanupSafety.safe.color).frame(width: proxy.size.width * safe)
                Rectangle().fill(Lun.fill)
            }
            .clipShape(Capsule())
        }
        .frame(height: 6)
    }
}

/// Claude's read of the scan: one line, its picks, and the reasoning folded away.
struct AdviceView: View {
    let model: AppModel
    @Binding var expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let advice = model.cleanupAdvice {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "sparkle")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Lun.eyebrow)
                    Text(advice.headline)
                        .font(Lun.label)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Flow(spacing: 6) {
                    let picks = model.advicePicks
                    if !picks.isEmpty {
                        let bytes = picks.keys.compactMap { model.diskReport?.item($0)?.bytes }.reduce(0, +)
                        Button("Select Claude's picks · \(Format.bytes(bytes))") { model.selectAdvice() }
                            .buttonStyle(PillButtonStyle(kind: .primary))
                    }
                    WhyToggle(expanded: $expanded)
                        .padding(.leading, 4)
                        .frame(height: 26)
                    if !model.isAdvising {
                        Button {
                            Task { await model.adviseCleanup() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(QuietButtonStyle())
                        .frame(height: 26)
                        .help("Ask Claude again")
                    }
                }
                if expanded {
                    BoundedScroll(maxHeight: 150) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(advice.explanation)
                            ForEach(advice.cautions, id: \.self) { Text($0) }
                        }
                        .font(Lun.body)
                        .foregroundStyle(Lun.muted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .transition(.opacity)
                }
            }
            if model.isAdvising {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Claude is reading the scan…")
                }
                .font(Lun.small)
                .foregroundStyle(Lun.muted)
            } else if model.cleanupAdvice == nil {
                Button {
                    Task { await model.adviseCleanup() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkle")
                        Text("Ask Claude what can go")
                    }
                }
                .buttonStyle(PillButtonStyle())
            }
            if let error = model.adviceError {
                Text(error)
                    .font(Lun.small)
                    .foregroundStyle(Lun.danger)
            }
        }
    }
}

struct CleanupRow: View {
    let item: CleanupItem
    let selected: Bool
    let pick: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Checkbox(selected: selected, locked: item.safety == .keep)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(Lun.label)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Group {
                        if let pick {
                            HStack(spacing: 4) {
                                Image(systemName: "sparkle")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(Lun.eyebrow)
                                Text(pick)
                            }
                        } else {
                            Text(item.detail)
                        }
                    }
                    .font(Lun.small)
                    .foregroundStyle(Lun.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text(Format.bytes(item.bytes))
                    .font(Lun.label)
                    .monospacedDigit()
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.safety == .keep)
        .help(item.reason)
    }
}

struct Checkbox: View {
    let selected: Bool
    let locked: Bool

    var body: some View {
        ZStack {
            if locked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(Lun.faint)
            } else if selected {
                Circle().fill(Lun.ink)
                Image(systemName: "checkmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Lun.paper)
            } else {
                Circle().strokeBorder(Lun.faint, lineWidth: 1.25)
            }
        }
        .frame(width: 16, height: 16)
    }
}

struct ActionBar: View {
    @Bindable var model: AppModel

    var body: some View {
        let items = model.selectedItems
        VStack(alignment: .leading, spacing: 12) {
            Hairline()
            if let cleaning = model.cleaning {
                VStack(alignment: .leading, spacing: 6) {
                    ThinBar(fraction: Double(cleaning.done) / Double(max(cleaning.total, 1)))
                    Text("Removing \(min(cleaning.done + 1, cleaning.total)) of \(cleaning.total)…")
                        .font(Lun.small)
                        .foregroundStyle(Lun.muted)
                        .monospacedDigit()
                }
            } else if model.confirmingClean {
                Text(confirmation(items))
                    .font(Lun.body)
                    .foregroundStyle(Lun.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Spacer()
                    Button("Cancel") { model.confirmingClean = false }
                        .buttonStyle(PillButtonStyle())
                    Button("Remove \(Format.bytes(model.selectedBytes))") { model.cleanSelected() }
                        .buttonStyle(PillButtonStyle(kind: .danger))
                }
            } else {
                HStack(spacing: 12) {
                    Text(items.isEmpty ? "Nothing selected" : "\(items.count) selected · \(Format.bytes(model.selectedBytes))")
                        .font(Lun.small)
                        .foregroundStyle(Lun.muted)
                        .monospacedDigit()
                    Spacer()
                    if !items.isEmpty {
                        Button("Clear") { model.selection.removeAll() }
                            .buttonStyle(QuietButtonStyle())
                    }
                    Button("Remove…") { model.confirmingClean = true }
                        .buttonStyle(PillButtonStyle(kind: .primary))
                        .disabled(items.isEmpty || model.isScanning)
                }
            }
        }
    }

    private func confirmation(_ items: [CleanupItem]) -> String {
        let worktrees = items.filter { $0.kind == .worktree }.count
        var parts: [String] = []
        if worktrees > 0 { parts.append("Worktrees go through git worktree remove, so branches and commits stay.") }
        if items.count > worktrees { parts.append("The rest is deleted, not moved to the Trash.") }
        return parts.joined(separator: " ")
    }
}

struct ResultBanner: View {
    let result: CleanResult

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Freed \(Format.bytes(UInt64(max(0, result.freedBytes))))")
                .font(Lun.label)
                .foregroundStyle(Lun.safe)
            ForEach(result.failures) { failure in
                Text("\(failure.title): \(failure.message ?? "failed")")
                    .font(Lun.small)
                    .foregroundStyle(Lun.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ScanningView: View {
    let progress: ScanProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ThinBar(fraction: Double(progress.done) / Double(max(progress.total, 1)))
            Text(progress.total > 1 ? "Checking \(progress.done) of \(progress.total)…" : "Finding checkouts…")
                .font(Lun.small)
                .foregroundStyle(Lun.muted)
                .monospacedDigit()
        }
    }
}

extension CleanupSafety {
    var color: Color {
        switch self {
        case .safe: Lun.safe
        case .check: Lun.unsafe
        case .keep: Lun.fillStrong
        }
    }
}
