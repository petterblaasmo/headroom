import AppKit
import Charts
import HeadroomCore
import ServiceManagement
import SwiftUI

public struct PopoverView: View {
    @Bindable var model: AppModel
    var showsFooter: Bool

    public init(model: AppModel, showsFooter: Bool = true) {
        self.model = model
        self.showsFooter = showsFooter
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            switch model.page {
            case .disk:
                JanitorView(model: model)
            case .ask:
                AskView(model: model)
            case .why:
                WhyView(model: model)
            case .overview:
                if let snapshot = model.snapshot {
                    StatusHeader(model: model, snapshot: snapshot)
                    MetricRow(model: model, system: snapshot.system)
                    TopUsers(model: model, snapshot: snapshot)
                    VStack(spacing: 0) {
                        Hairline()
                        DiskRow(model: model)
                        Hairline()
                        GateRow(model: model, running: snapshot.builds.count)
                        Hairline()
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 160)
                }
                if let notice = model.notice {
                    Text(notice)
                        .font(Lun.small)
                        .foregroundStyle(Lun.muted)
                        .transition(.opacity)
                }
                HStack(spacing: 10) {
                    AskField(model: model)
                    if showsFooter { SettingsMenu(model: model) }
                }
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(Lun.paper)
        .foregroundStyle(Lun.ink)
        .tint(Lun.ink)
        // The copy is English; keep dates and numbers from switching to the system language.
        .environment(\.locale, Locale(identifier: "en_US"))
    }
}

// MARK: - Header

/// The state in one word, one sentence on why, and the few things to do about it.
/// Claude's explanation and the full findings open on their own page under "Why".
struct StatusHeader: View {
    let model: AppModel
    let snapshot: Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(snapshot.severity.color)
                    .frame(width: 6, height: 6)
                Text(snapshot.severity.word)
                    .font(Lun.smallLabel)
                    .foregroundStyle(snapshot.severity.color)
                Spacer()
                ClaudeControl(model: model)
            }
            Text(headline)
                .lunHeadline()
                .fixedSize(horizontal: false, vertical: true)
            if let subline {
                Text(subline)
                    .font(Lun.body)
                    .foregroundStyle(Lun.muted)
                    .lineLimit(2)
            }
            if !actions.isEmpty || hasDetails {
                Flow(spacing: 6) {
                    ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                        Button(action.label) { model.perform(action) }
                            .buttonStyle(PillButtonStyle(kind: index == 0 ? .primary : .secondary))
                    }
                    if hasDetails {
                        Button { model.page = .why } label: {
                            HStack(spacing: 3) {
                                Text("Why")
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                        }
                        .buttonStyle(QuietButtonStyle())
                        .padding(.leading, actions.isEmpty ? 0 : 4)
                        .frame(height: actions.isEmpty ? nil : 26)
                    }
                }
            }
            if let error = model.diagnosisError {
                Text(error)
                    .font(Lun.small)
                    .foregroundStyle(Lun.danger)
            }
        }
    }

    private var warnings: [Finding] { snapshot.findings.filter { $0.severity >= .warning } }

    private var headline: String {
        if let diagnosis = model.diagnosis { return diagnosis.headline }
        if let first = warnings.first { return first.title }
        return "Your Mac has headroom."
    }

    private var subline: String? {
        guard model.diagnosis == nil else { return nil }
        if !warnings.isEmpty {
            let rest = warnings.dropFirst().prefix(2).map(\.title)
            return rest.isEmpty ? nil : rest.joined(separator: " · ")
        }
        let s = snapshot.system
        return "\(Format.bytes(s.physicalMemory - min(s.usedMemory, s.physicalMemory))) memory free · \(Format.bytes(s.diskFree)) disk free"
    }

    private var actions: [SuggestedAction] {
        let all = model.diagnosis != nil ? model.diagnosisActions : warnings.flatMap(\.actions)
        return Array(all.filter { action in
            action.kind != .pause || !(action.causeID.map { model.paused[$0] != nil } ?? false)
        }.prefix(3))
    }

    private var hasDetails: Bool { model.diagnosis != nil || !snapshot.findings.isEmpty }
}

/// Claude's full explanation, or every finding when Claude hasn't been asked.
/// A page of its own, scrolled when long, so it can never make the menu taller than the screen.
struct WhyView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                BackButton { model.page = .overview }
                Text("Why")
                    .font(Lun.smallLabel)
                    .foregroundStyle(Lun.eyebrow)
                Spacer()
            }
            BoundedScroll(maxHeight: 440) {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let diagnosis = model.diagnosis {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(diagnosis.headline)
                        .font(.system(size: 15, weight: .semibold))
                        .tracking(-0.2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(diagnosis.explanation)
                        .font(Lun.body)
                        .foregroundStyle(Lun.muted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !diagnosis.prevention.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Next time")
                            .font(Lun.label)
                        ForEach(diagnosis.prevention, id: \.self) { tip in
                            Text(tip)
                                .font(Lun.body)
                                .foregroundStyle(Lun.muted)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        } else if let findings = model.snapshot?.findings, !findings.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(findings) { finding in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(finding.title)
                            .font(Lun.label)
                        Text(finding.detail)
                            .font(Lun.small)
                            .foregroundStyle(Lun.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } else {
            Text("Nothing is wrong right now.")
                .font(Lun.body)
                .foregroundStyle(Lun.muted)
        }
    }
}

/// Top right of the header: ask Claude, or when it last answered.
struct ClaudeControl: View {
    let model: AppModel

    var body: some View {
        if model.isDiagnosing {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Thinking…")
            }
            .font(Lun.small)
            .foregroundStyle(Lun.muted)
        } else if let date = model.diagnosis?.generatedAt {
            Button {
                Task { await model.explain() }
            } label: {
                HStack(spacing: 5) {
                    Text("Claude · \(date, format: .relative(presentation: .named))")
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(QuietButtonStyle())
            .help("Ask Claude again")
        } else {
            Button {
                Task { await model.explain() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkle")
                    Text("Explain")
                }
            }
            .buttonStyle(PillButtonStyle())
        }
    }
}

// MARK: - Metrics

struct MetricRow: View {
    let model: AppModel
    let system: SystemStats

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Metric(title: "Memory", value: Format.bytes(system.usedMemory),
                   alert: system.pressure == .critical ? Lun.danger : system.pressure == .warning ? Lun.unsafe : nil,
                   points: model.memoryHistory, range: 0...1)
                .help("\(Format.bytes(system.usedMemory)) of \(Format.bytes(system.physicalMemory)) in use, pressure \(system.pressure.rawValue)")
            Metric(title: "Swap", value: Format.bytes(system.swapUsed),
                   alert: system.swapPerSec >= 10 * 1_048_576 ? Lun.danger : system.swapFraction > 0.7 ? Lun.unsafe : nil,
                   points: model.swapHistory, range: nil)
                .help("Moving \(Format.rate(system.swapPerSec)), \(Format.bytes(system.swapTotal)) set aside")
            Metric(title: "CPU", value: Format.percent(system.cpuUser + system.cpuSystem),
                   alert: system.cpuSystem > 0.3 ? Lun.unsafe : nil,
                   points: model.cpuHistory, range: 0...1)
                .help("\(Format.percent(system.cpuSystem)) in the kernel, load \(String(format: "%.0f", system.loadAverage)) on \(system.cores) cores")
            Metric(title: "Free disk", value: Format.bytes(system.diskFree),
                   alert: system.diskFreeFraction < 0.05 ? Lun.danger : system.diskFreeFraction < 0.15 ? Lun.unsafe : nil,
                   points: model.diskHistory, range: nil)
                .help("Reading and writing \(Format.rate(system.diskReadPerSec + system.diskWritePerSec))")
        }
    }
}

struct Metric: View {
    let title: String
    let value: String
    let alert: Color?
    let points: [HistoryPoint]
    let range: ClosedRange<Double>?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Lun.small)
                .foregroundStyle(Lun.muted)
            Text(value)
                .font(.system(size: 15, weight: .semibold))
                .tracking(-0.2)
                .monospacedDigit()
                .foregroundStyle(alert ?? Lun.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Sparkline(points: points, tint: Lun.faint, range: range)
                .frame(height: 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Sparkline: View {
    let points: [HistoryPoint]
    let tint: Color
    let range: ClosedRange<Double>?

    var body: some View {
        let top = range?.upperBound ?? max(points.map(\.value).max() ?? 1, 1)
        Chart(points) { point in
            LineMark(x: .value("Time", point.date), y: .value("Value", point.value))
                .foregroundStyle(tint)
                .lineStyle(StrokeStyle(lineWidth: 1.25, lineCap: .round))
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...top)
        .chartLegend(.hidden)
    }
}

// MARK: - Who is using it

struct TopUsers: View {
    let model: AppModel
    let snapshot: Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Using the most")
                .font(Lun.smallLabel)
                .foregroundStyle(Lun.muted)
                .padding(.bottom, 6)
            ForEach(snapshot.causes.prefix(4)) { cause in
                CauseRow(cause: cause, model: model)
            }
        }
    }
}

struct CauseRow: View {
    let cause: Cause
    let model: AppModel
    @State private var hovering = false
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        HStack(spacing: 10) {
            CauseIcon(cause: cause)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(cause.title)
                        .font(Lun.label)
                        .lineLimit(1)
                    if model.isPaused(cause) {
                        Text("Paused")
                            .font(Lun.small)
                            .foregroundStyle(Lun.unsafe)
                    }
                }
                Text(cause.detail)
                    .font(Lun.small)
                    .foregroundStyle(Lun.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(Format.bytes(cause.footprint))
                    .font(Lun.label)
                    .monospacedDigit()
                Text("\(Format.cpu(cause.cpuPercent)) CPU")
                    .font(Lun.small)
                    .foregroundStyle(Lun.muted)
                    .monospacedDigit()
            }
            if !rendering && hasActions {
                Menu {
                    actions
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                }
                .menuStyle(.button)
                .buttonStyle(QuietButtonStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .opacity(hovering ? 1 : 0)
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { if hasActions { actions } }
    }

    private var hasActions: Bool { cause.isControllable || cause.repo != nil || cause.appPath != nil }

    @ViewBuilder private var actions: some View {
        if cause.isControllable {
            if model.isPaused(cause) {
                Button("Resume") { model.perform(SuggestedAction(kind: .resume, causeID: cause.id, label: "Resume")) }
            } else {
                Button("Pause") { model.perform(SuggestedAction(kind: .pause, causeID: cause.id, label: "Pause")) }
            }
            if cause.kind == .app {
                Button("Quit \(cause.title)") { model.perform(SuggestedAction(kind: .quitApp, causeID: cause.id, label: "Quit")) }
            }
            Button(cause.processCount == 1 ? "End Process" : "End \(cause.processCount) Processes", role: .destructive) {
                model.perform(SuggestedAction(kind: .terminate, causeID: cause.id, label: "End"))
            }
        }
        if cause.repo != nil || cause.appPath != nil {
            Divider()
            Button("Show in Finder") { model.perform(SuggestedAction(kind: .revealInFinder, causeID: cause.id, label: "Show")) }
        }
    }
}

struct CauseIcon: View {
    let cause: Cause

    var body: some View {
        Group {
            if let appPath = cause.appPath {
                Image(nsImage: NSWorkspace.shared.icon(forFile: appPath))
                    .resizable()
            } else {
                Image(systemName: cause.kind.symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Lun.muted)
                    .frame(width: 24, height: 24)
                    .background(Lun.fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .frame(width: 24, height: 24)
    }
}

// MARK: - Rows that lead somewhere

struct NavRow<Trailing: View>: View {
    let title: String
    var action: (() -> Void)?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        if let action {
            Button(action: action) { row(chevron: true) }
                .buttonStyle(.plain)
        } else {
            row(chevron: false)
        }
    }

    private func row(chevron: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(Lun.label)
            Spacer()
            trailing
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Lun.faint)
            }
        }
        .frame(minHeight: 40)
        .contentShape(Rectangle())
    }
}

struct DiskRow: View {
    let model: AppModel

    var body: some View {
        NavRow(title: "Free up space", action: { model.page = .disk }) {
            if model.isScanning {
                Text("Scanning…").font(Lun.body).foregroundStyle(Lun.muted)
            } else if let report = model.diskReport {
                if report.bytes(.safe) > 0 {
                    Text(Format.bytes(report.bytes(.safe)))
                        .font(Lun.label)
                        .monospacedDigit()
                        .foregroundStyle(Lun.safe)
                } else {
                    Text("Nothing to remove").font(Lun.body).foregroundStyle(Lun.muted)
                }
            } else {
                Text("Scan").font(Lun.body).foregroundStyle(Lun.muted)
            }
        }
    }
}

struct GateRow: View {
    let model: AppModel
    let running: Int

    var body: some View {
        NavRow(title: "Build gate") {
            if !model.settings.gateEnabled {
                Text("Off").font(Lun.body).foregroundStyle(Lun.muted)
            } else if !model.hookInstalled {
                Button("Connect") { model.installHook() }
                    .buttonStyle(PillButtonStyle())
                    .help("Add the gate to Claude Code so agents wait their turn to build")
            } else {
                let waiting = model.gateState.waiting.count
                if waiting > 0 {
                    Text("\(waiting) waiting")
                        .font(Lun.body)
                        .foregroundStyle(Lun.muted)
                        .monospacedDigit()
                }
                SlotDots(used: running + model.gateState.reservations.count, total: model.settings.maxConcurrentBuilds)
            }
        }
        .help("Agents in Claude Code wait for a free slot before they build")
    }
}

struct SlotDots: View {
    let used: Int
    let total: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<total, id: \.self) { index in
                Circle()
                    .fill(index < used ? Lun.ink : Lun.fillStrong)
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityLabel("\(min(used, total)) of \(total) build slots in use")
    }
}

// MARK: - Settings

struct SettingsMenu: View {
    @Bindable var model: AppModel
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        if rendering {
            icon
        } else {
            Menu {
                Toggle("Explain Automatically When Critical", isOn: $model.autoExplain)
                Divider()
                Toggle("Build Gate", isOn: $model.settings.gateEnabled)
                Picker("Builds at Once", selection: $model.settings.maxConcurrentBuilds) {
                    ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
                }
                if model.hookInstalled {
                    Button("Remove Gate from Claude Code") { model.uninstallHook() }
                } else {
                    Button("Add Gate to Claude Code") { model.installHook() }
                }
                Divider()
                Toggle("Open at Login", isOn: $launchAtLogin)
                Button("Open Activity Monitor") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                }
                Divider()
                Button("Quit Headroom") { NSApp.terminate(nil) }
            } label: {
                icon
            }
            .menuStyle(.button)
            .buttonStyle(QuietButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .onChange(of: launchAtLogin) { _, enabled in
                do {
                    if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                }
            }
        }
    }

    private var icon: some View {
        Image(systemName: "gearshape")
            .font(.system(size: 13))
            .foregroundStyle(Lun.muted)
            .frame(width: 30, height: 30)
            .background(Lun.fill, in: Circle())
    }
}

extension CauseKind {
    var symbol: String {
        switch self {
        case .build: "hammer"
        case .languageServer: "curlybraces"
        case .agent: "sparkle"
        case .app: "app"
        case .system: "gearshape"
        case .other: "terminal"
        }
    }
}
