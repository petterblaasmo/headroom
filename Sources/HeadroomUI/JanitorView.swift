import HeadroomCore
import SwiftUI

/// Entry point on the main page.
struct DiskRow: View {
    let model: AppModel

    var body: some View {
        Button { model.page = .disk } label: {
            HStack(spacing: 10) {
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.teal)
                    .frame(width: 24, height: 24)
                    .background(.teal.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Free up space")
                        .font(.callout.weight(.medium))
                    caption
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let report = model.diskReport, report.bytes(.safe) > 0 {
                    Text(Format.bytes(report.bytes(.safe)))
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.green)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A Text, not a String, so the date follows the view's English locale rather than the system's.
    private var caption: Text {
        if model.isScanning { return Text("Scanning…") }
        guard let report = model.diskReport else { return Text("Find finished worktrees, build output and caches") }
        let status = report.bytes(.safe) > 0 ? "Safe to remove" : "Nothing to remove"
        return Text("\(status) · scanned \(report.scannedAt, format: .relative(presentation: .named))")
    }
}

struct JanitorView: View {
    @Bindable var model: AppModel
    @State private var showsKept = false
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let report = model.diskReport {
                DiskBar(report: report)
                AdviceCard(model: model)
                if let result = model.cleanResult { ResultBanner(result: result) }
                if rendering {
                    lists(report, limit: 4)
                } else {
                    ScrollView {
                        lists(report, limit: nil)
                            .padding(.trailing, 8)
                    }
                    .frame(maxHeight: 380)
                }
                ActionBar(model: model)
            } else if let progress = model.scanProgress {
                ScanningView(progress: progress)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Headroom looks through your git checkouts and agent worktrees, Xcode's folders, simulators and tool caches, and lists what can go. Nothing is removed until you confirm.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Scan") { model.scanDisk() }
                        .buttonStyle(PillButtonStyle())
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { model.page = .overview } label: {
                Image(systemName: "chevron.left")
                    .font(.callout.weight(.semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 1) {
                Text("Free up space")
                    .font(.headline)
                if let report = model.diskReport {
                    Text("\(report.checkouts) checkouts scanned \(report.scannedAt, format: .relative(presentation: .named))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let progress = model.scanProgress, model.diskReport != nil {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    .frame(width: 60)
            } else if model.diskReport != nil {
                Button("Rescan") { model.scanDisk() }
                    .buttonStyle(PillButtonStyle())
                    .disabled(model.cleaning != nil)
            }
        }
    }

    @ViewBuilder
    private func lists(_ report: DiskReport, limit: Int?) -> some View {
        let picks = model.advicePicks
        VStack(alignment: .leading, spacing: 14) {
            ForEach([CleanupSafety.safe, .check], id: \.self) { safety in
                let items = report.items(safety)
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(safety == .safe ? "SAFE TO REMOVE" : "CHECK FIRST")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(Format.bytes(report.bytes(safety)))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                            Spacer()
                            Button("Select all") { model.selectAll(safety) }
                                .buttonStyle(LinkButtonStyle())
                        }
                        ForEach(limit.map { Array(items.prefix($0)) } ?? items) { item in
                            CleanupRow(item: item, selected: model.selection.contains(item.id), pick: picks[item.id]) {
                                model.toggle(item)
                            }
                        }
                        if let limit, items.count > limit {
                            Text("\(items.count - limit) more")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 30)
                        }
                    }
                }
            }
            let kept = report.items(.keep)
            if !kept.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Button { showsKept.toggle() } label: {
                        HStack(spacing: 4) {
                            Text("IN USE, KEPT")
                                .font(.caption.weight(.semibold))
                            Text("\(Format.bytes(report.bytes(.keep))) in \(kept.count)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                            Image(systemName: showsKept ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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

struct DiskBar: View {
    let report: DiskReport

    var body: some View {
        let total = Double(max(report.totalBytes, 1))
        let safe = Double(report.bytes(.safe)) / total
        let check = Double(report.bytes(.check)) / total
        let free = Double(report.freeBytes) / total
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    Rectangle().fill(Color.primary.opacity(0.22))
                        .frame(width: proxy.size.width * max(0, 1 - safe - check - free))
                    Rectangle().fill(Color.orange).frame(width: proxy.size.width * check)
                    Rectangle().fill(Color.green).frame(width: proxy.size.width * safe)
                    Rectangle().fill(Color.primary.opacity(0.06))
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            HStack(spacing: 12) {
                legend(.green, "\(Format.bytes(report.bytes(.safe))) safe")
                legend(.orange, "\(Format.bytes(report.bytes(.check))) check")
                legend(Color.primary.opacity(0.12), "\(Format.bytes(report.freeBytes)) free of \(Format.bytes(report.totalBytes))")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
        }
    }
}

struct AdviceCard: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(.purple)
                Text("Claude")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if model.isAdvising {
                    ProgressView().controlSize(.small)
                    Text("Reading the scan…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button(model.cleanupAdvice == nil ? "What should go?" : "Ask again") {
                        Task { await model.adviseCleanup() }
                    }
                    .buttonStyle(PillButtonStyle())
                }
            }
            if let advice = model.cleanupAdvice {
                Text(advice.headline)
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(advice.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(advice.cautions, id: \.self) { caution in
                    Label {
                        Text(caution).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.circle")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                let picks = model.advicePicks
                if !picks.isEmpty {
                    let bytes = picks.keys.compactMap { model.diskReport?.item($0)?.bytes }.reduce(0, +)
                    Button("Select Claude's \(picks.count) picks · \(Format.bytes(bytes))") { model.selectAdvice() }
                        .buttonStyle(PillButtonStyle())
                }
            } else if !model.isAdvising {
                Text("Ask Claude which of these to remove, and why the space piled up.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = model.adviceError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [.purple.opacity(0.12), .blue.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
}

struct CleanupRow: View {
    let item: CleanupItem
    let selected: Bool
    let pick: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: item.safety == .keep ? "lock.fill" : selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(item.safety == .keep ? Color.secondary : selected ? Color.accentColor : Color.secondary)
                    .frame(width: 18, height: 18)
                Image(systemName: item.kind.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(item.kind.tint)
                    .frame(width: 20, height: 20)
                    .background(item.kind.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let pick {
                        Label(pick, systemImage: "sparkles")
                            .font(.caption)
                            .foregroundStyle(.purple)
                            .lineLimit(2)
                    } else if item.safety != .safe {
                        Text(item.reason)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 6)
                Text(Format.bytes(item.bytes))
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.safety == .keep)
        .help(item.reason)
    }
}

struct ActionBar: View {
    @Bindable var model: AppModel

    var body: some View {
        let items = model.selectedItems
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            if let cleaning = model.cleaning {
                HStack(spacing: 8) {
                    ProgressView(value: Double(cleaning.done), total: Double(max(cleaning.total, 1)))
                    Text("Removing \(min(cleaning.done + 1, cleaning.total)) of \(cleaning.total)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            } else if model.confirmingClean {
                Text(confirmation(items))
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") { model.confirmingClean = false }
                        .buttonStyle(PillButtonStyle())
                    Button("Remove \(Format.bytes(model.selectedBytes))") { model.cleanSelected() }
                        .buttonStyle(PillButtonStyle(tint: .red))
                }
            } else {
                HStack {
                    Text(items.isEmpty ? "Select what to remove" : "\(items.count) selected · \(Format.bytes(model.selectedBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    if !items.isEmpty {
                        Button("Clear") { model.selection.removeAll() }
                            .buttonStyle(LinkButtonStyle())
                    }
                    Button("Remove…") { model.confirmingClean = true }
                        .buttonStyle(PillButtonStyle())
                        .disabled(items.isEmpty || model.isScanning)
                }
            }
        }
    }

    private func confirmation(_ items: [CleanupItem]) -> String {
        let worktrees = items.filter { $0.kind == .worktree }.count
        var parts: [String] = []
        if worktrees > 0 { parts.append("\(worktrees) worktree\(worktrees == 1 ? "" : "s") go through `git worktree remove`; branches and commits stay") }
        if items.count > worktrees { parts.append("the rest is deleted, not moved to the Trash") }
        return "Remove \(items.count) item\(items.count == 1 ? "" : "s") (\(Format.bytes(model.selectedBytes)))? "
            + parts.joined(separator: ", and ").prefix(1).uppercased() + parts.joined(separator: ", and ").dropFirst() + "."
    }
}

struct ResultBanner: View {
    let result: CleanResult

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Freed \(Format.bytes(UInt64(max(0, result.freedBytes))))", systemImage: "checkmark.circle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(.green)
            ForEach(result.failures) { failure in
                Text("\(failure.title): \(failure.message ?? "failed")")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ScanningView: View {
    let progress: ScanProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
            Text(progress.total > 1 ? "Checking \(progress.done) of \(progress.total)…" : "Finding checkouts…")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if !progress.current.isEmpty {
                Text((progress.current as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

extension CleanupKind {
    var symbol: String {
        switch self {
        case .worktree: "arrow.triangle.branch"
        case .buildOutput: "hammer.fill"
        case .xcode: "wrench.and.screwdriver.fill"
        case .simulator: "iphone"
        case .cache: "archivebox.fill"
        }
    }

    var tint: Color {
        switch self {
        case .worktree: .indigo
        case .buildOutput: .orange
        case .xcode: .blue
        case .simulator: .teal
        case .cache: .brown
        }
    }
}
