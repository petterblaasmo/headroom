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
        VStack(alignment: .leading, spacing: 14) {
            if model.page == .disk {
                JanitorView(model: model)
            } else if let snapshot = model.snapshot {
                StatusHeader(snapshot: snapshot)
                AICard(model: model)
                MetricGrid(model: model, system: snapshot.system)
                if !snapshot.findings.isEmpty {
                    Section(title: "What's wrong") {
                        ForEach(Array(snapshot.findings.enumerated()), id: \.element.id) { index, finding in
                            // Claude's card already explains and offers actions; keep the rule list short then.
                            FindingRow(finding: finding, model: model, expanded: model.diagnosis == nil && index < 3)
                        }
                    }
                }
                GateRow(model: model, running: snapshot.builds.count)
                DiskRow(model: model)
                Section(title: "Using the most") {
                    ForEach(snapshot.causes.prefix(6)) { cause in
                        CauseRow(cause: cause, model: model, total: snapshot.system.physicalMemory)
                    }
                }
            } else {
                ProgressView("Measuring…")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
            if let notice = model.notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
            if showsFooter {
                Divider()
                Footer(model: model)
            }
        }
        .padding(16)
        .frame(width: 420)
        // The copy is English; keep dates and numbers from switching to the system language.
        .environment(\.locale, Locale(identifier: "en_US"))
    }
}

// MARK: - Header

struct StatusHeader: View {
    let snapshot: Snapshot

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: snapshot.severity.symbol)
                .font(.title2)
                .foregroundStyle(snapshot.severity.color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.headline)
                Text(subheadline)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    private var headline: String {
        switch snapshot.severity {
        case .critical: "Your Mac is overloaded"
        case .warning: "Your Mac is under strain"
        case .info, .ok: "Your Mac has headroom"
        }
    }

    private var subheadline: String {
        let top = snapshot.findings.filter { $0.severity >= .warning }.prefix(2).map(\.title)
        if !top.isEmpty { return top.joined(separator: " · ") }
        let s = snapshot.system
        return "\(Format.bytes(s.physicalMemory - min(s.usedMemory, s.physicalMemory))) memory free · \(Format.bytes(s.diskFree)) disk free"
    }
}

// MARK: - Claude

struct AICard: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.purple)
                Text("Claude")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let date = model.diagnosis?.generatedAt {
                    Text("· \(date, format: .relative(presentation: .named))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                if model.isDiagnosing {
                    ProgressView().controlSize(.small)
                    Text("Asking Claude…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button(model.diagnosis == nil ? "Explain" : "Ask again") {
                        Task { await model.explain() }
                    }
                    .buttonStyle(PillButtonStyle())
                }
            }
            if let diagnosis = model.diagnosis {
                Text(diagnosis.headline)
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(diagnosis.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.diagnosisActions.isEmpty {
                    FlowButtons(actions: model.diagnosisActions, model: model)
                }
                if !diagnosis.prevention.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Next time")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(diagnosis.prevention, id: \.self) { tip in
                            Label {
                                Text(tip).fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "arrow.turn.down.right")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 2)
                }
            } else if !model.isDiagnosing {
                Text("Ask Claude to read these numbers and say what's wrong and what to do.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = model.diagnosisError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            AskBox(model: model)
                .padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [.purple.opacity(0.12), .blue.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
}

// MARK: - Metrics

struct MetricGrid: View {
    let model: AppModel
    let system: SystemStats

    var body: some View {
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                MetricTile(title: "Memory",
                           value: "\(Format.bytes(system.usedMemory)) of \(Format.bytes(system.physicalMemory))",
                           caption: "Pressure \(system.pressure.rawValue)",
                           tint: system.pressure.color,
                           points: model.memoryHistory, range: 0...1)
                MetricTile(title: "Swap",
                           value: Format.bytes(system.swapUsed),
                           caption: system.swapPerSec >= 1_048_576 ? "Moving \(Format.rate(system.swapPerSec))" : "Of \(Format.bytes(system.swapTotal))",
                           tint: system.swapPerSec >= 10 * 1_048_576 ? .red : system.swapFraction > 0.7 ? .orange : .accentColor,
                           points: model.swapHistory, range: nil)
            }
            GridRow {
                MetricTile(title: "CPU",
                           value: Format.percent(system.cpuUser + system.cpuSystem),
                           caption: system.cpuSystem > 0.3 ? "\(Format.percent(system.cpuSystem)) in the kernel" : "Load \(String(format: "%.0f", system.loadAverage)) on \(system.cores) cores",
                           tint: system.cpuSystem > 0.3 ? .orange : .accentColor,
                           points: model.cpuHistory, range: 0...1)
                MetricTile(title: "Disk",
                           value: "\(Format.bytes(system.diskFree)) free",
                           caption: "I/O \(Format.rate(system.diskReadPerSec + system.diskWritePerSec))",
                           tint: system.diskFreeFraction < 0.15 ? .orange : .accentColor,
                           points: model.diskHistory, range: nil)
            }
        }
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    let caption: String
    let tint: Color
    let points: [HistoryPoint]
    let range: ClosedRange<Double>?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Sparkline(points: points, tint: tint, range: range)
                .frame(height: 26)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct Sparkline: View {
    let points: [HistoryPoint]
    let tint: Color
    let range: ClosedRange<Double>?

    var body: some View {
        let top = range?.upperBound ?? max(points.map(\.value).max() ?? 1, 1)
        Chart(points) { point in
            AreaMark(x: .value("Time", point.date), y: .value("Value", point.value))
                .foregroundStyle(tint.opacity(0.18))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Time", point.date), y: .value("Value", point.value))
                .foregroundStyle(tint)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...top)
        .chartLegend(.hidden)
    }
}

// MARK: - Lists

struct Section<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
    }
}

struct FindingRow: View {
    let finding: Finding
    let model: AppModel
    var expanded = true

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: finding.severity.symbol)
                .foregroundStyle(finding.severity.color)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(finding.title)
                    .font(.callout.weight(.medium))
                if expanded {
                    Text(finding.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let actions = finding.actions.filter { action in
                    action.kind != .pause || !(action.causeID.map { model.paused[$0] != nil } ?? false)
                }
                if expanded && !actions.isEmpty {
                    FlowButtons(actions: Array(actions.prefix(3)), model: model)
                }
            }
        }
    }
}

struct CauseRow: View {
    let cause: Cause
    let model: AppModel
    let total: UInt64
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        HStack(spacing: 10) {
            CauseIcon(cause: cause)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(cause.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if model.isPaused(cause) {
                        Text("Paused")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.orange.opacity(0.2), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text(cause.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(Format.bytes(cause.footprint))
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                Text("\(Format.cpu(cause.cpuPercent)) CPU")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if rendering {
                Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
            } else {
                Menu {
                    actions
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(!cause.isControllable && cause.repo == nil)
            }
        }
    }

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
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(cause.kind.tint)
                    .frame(width: 24, height: 24)
                    .background(cause.kind.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .frame(width: 24, height: 24)
    }
}

struct Footer: View {
    @Bindable var model: AppModel
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        HStack(spacing: 14) {
            if rendering {
                Image(systemName: "gearshape").foregroundStyle(.secondary)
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
                } label: {
                    Image(systemName: "gearshape")
                }
                .menuStyle(.borderlessButton)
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
            Spacer()
            Button("Activity Monitor") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
            .buttonStyle(LinkButtonStyle())
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(LinkButtonStyle())
        }
    }
}

struct GateRow: View {
    let model: AppModel
    let running: Int

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "gauge.with.needle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.indigo)
                .frame(width: 24, height: 24)
                .background(.indigo.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text("Build gate")
                    .font(.callout.weight(.medium))
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if !model.hookInstalled && model.settings.gateEnabled {
                Button("Add to Claude Code") { model.installHook() }
                    .buttonStyle(PillButtonStyle())
            } else if model.settings.gateEnabled {
                SlotDots(used: running + model.gateState.reservations.count, total: model.settings.maxConcurrentBuilds)
            }
        }
    }

    private var caption: String {
        guard model.settings.gateEnabled else { return "Off: agents can start any number of builds" }
        guard model.hookInstalled else { return "Not connected to Claude Code yet" }
        let waiting = model.gateState.waiting.count
        let used = running + model.gateState.reservations.count
        var text = "\(min(used, model.settings.maxConcurrentBuilds)) of \(model.settings.maxConcurrentBuilds) build slots in use"
        if waiting > 0 { text += " · \(waiting) waiting" }
        return text
    }
}

struct SlotDots: View {
    let used: Int
    let total: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<total, id: \.self) { index in
                Circle()
                    .fill(index < used ? Color.indigo : Color.primary.opacity(0.15))
                    .frame(width: 8, height: 8)
            }
        }
        .accessibilityLabel("\(used) of \(total) build slots in use")
    }
}

struct FlowButtons: View {
    let actions: [SuggestedAction]
    let model: AppModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { buttons }
            VStack(alignment: .leading, spacing: 6) { buttons }
        }
    }

    private var buttons: some View {
        ForEach(actions) { action in
            Button(action.label) { model.perform(action) }
                .buttonStyle(PillButtonStyle())
        }
    }
}

/// Drawn in SwiftUI (not NSButton) so it looks the same in the menu and in rendered screenshots.
/// A tint makes it a filled button, for the one action that deletes things.
struct PillButtonStyle: ButtonStyle {
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, tint: tint)
    }

    private struct Pill: View {
        let configuration: Configuration
        let tint: Color?
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(tint == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(tint.map { $0.opacity(pressed ? 0.7 : 0.9) } ?? Color.primary.opacity(pressed ? 0.16 : 0.08),
                            in: Capsule())
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.45)
        }
    }
}

struct LinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption)
            .foregroundStyle(Color.accentColor.opacity(configuration.isPressed ? 0.6 : 1))
            .contentShape(Rectangle())
    }
}

extension EnvironmentValues {
    /// True while `HeadroomApp --render` draws the popover offscreen.
    @Entry public var isSnapshotRender = false
}

// MARK: - Styling

extension Severity {
    public var color: Color {
        switch self {
        case .ok: .green
        case .info: .blue
        case .warning: .orange
        case .critical: .red
        }
    }

    public var symbol: String {
        switch self {
        case .ok: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "exclamationmark.octagon.fill"
        }
    }
}

extension MemoryPressure {
    var color: Color {
        switch self {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
    }
}

extension CauseKind {
    var symbol: String {
        switch self {
        case .build: "hammer.fill"
        case .languageServer: "curlybraces"
        case .agent: "sparkles"
        case .app: "app.fill"
        case .system: "gearshape.fill"
        case .other: "terminal.fill"
        }
    }

    var tint: Color {
        switch self {
        case .build: .orange
        case .languageServer: .purple
        case .agent: .pink
        case .app: .blue
        case .system: .gray
        case .other: .teal
        }
    }
}
