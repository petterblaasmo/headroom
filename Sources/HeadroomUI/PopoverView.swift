import AppKit
import HeadroomCore
import ServiceManagement
import SwiftUI

/// The menu answers two questions: is the Mac slow right now and why, and when was it slow today.
public struct PopoverView: View {
    @Bindable var model: AppModel
    var showsFooter: Bool

    public init(model: AppModel, showsFooter: Bool = true) {
        self.model = model
        self.showsFooter = showsFooter
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            switch model.page {
            case .disk:
                JanitorView(model: model)
            case .ask:
                AskView(model: model)
            case .overview:
                if let snapshot = model.snapshot {
                    if let since = model.slowSince {
                        SlowNow(model: model, snapshot: snapshot, since: since)
                    } else {
                        CalmHeader(moments: model.moments)
                    }
                    Timeline(moments: model.slowSince == nil ? model.moments : model.moments.filter { !$0.ongoing },
                             earlier: model.slowSince != nil)
                    SpaceSuggestion(model: model)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
                if let notice = model.notice {
                    Text(notice)
                        .font(Lun.small)
                        .foregroundStyle(Lun.muted)
                        .transition(.opacity)
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        AskField(model: model)
                        if showsFooter { SettingsMenu(model: model) }
                    }
                    if let system = model.snapshot?.system { Numbers(system: system) }
                }
            }
        }
        .padding(20)
        .frame(width: 340)
        .background(Lun.paper)
        .foregroundStyle(Lun.ink)
        .tint(Lun.ink)
        // The copy is English; keep dates and numbers from switching to the system language.
        .environment(\.locale, Locale(identifier: "en_US"))
    }
}

// MARK: - Now

/// While the Mac lags: how long, Claude's one sentence on why, and up to two fixes.
struct SlowNow: View {
    let model: AppModel
    let snapshot: Snapshot
    let since: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 6, height: 6)
                Text("Slow for \(Format.minutes(snapshot.system.timestamp.timeIntervalSince(since)))")
                    .font(Lun.smallLabel)
                    .foregroundStyle(tint)
                Spacer()
                ClaudeControl(model: model)
            }
            Text(headline)
                .lunHeadline()
                .fixedSize(horizontal: false, vertical: true)
            if !actions.isEmpty {
                Flow(spacing: 6) {
                    ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                        Button(action.label) { model.perform(action) }
                            .buttonStyle(PillButtonStyle(kind: index == 0 ? .primary : .secondary))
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

    private var tint: Color { snapshot.system.pressure == .critical ? Lun.danger : Lun.unsafe }

    private var warnings: [Finding] { snapshot.findings.filter { $0.severity >= .warning } }

    private var headline: String {
        model.diagnosis?.headline ?? warnings.first?.title ?? "Memory is running low."
    }

    private var actions: [SuggestedAction] {
        let all = model.diagnosis != nil ? model.diagnosisActions : warnings.flatMap(\.actions)
        return Array(all.filter { action in
            action.kind != .pause || !(action.causeID.map { model.paused[$0] != nil } ?? false)
        }.prefix(2))
    }
}

/// Top right while slow: Claude thinking, a button to ask again, or one to ask at all.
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
        } else if model.diagnosis != nil {
            Button {
                Task { await model.explain() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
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

// MARK: - Today

struct CalmHeader: View {
    let moments: [SlowMoment]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(Lun.safe).frame(width: 6, height: 6)
                Text("Fine now")
                    .font(Lun.smallLabel)
                    .foregroundStyle(Lun.safe)
            }
            Text(headline)
                .lunHeadline()
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headline: String {
        let total = Format.minutes(moments.map(\.duration).reduce(0, +))
        switch moments.count {
        case 0: return "No slowdowns today."
        case 1: return "Slow once today, for \(total)."
        case 2: return "Slow twice today, \(total) in all."
        default: return "Slow \(moments.count) times today, \(total) in all."
        }
    }
}

/// Today's slow moments, newest first, each with Claude's reason or what the rules saw.
struct Timeline: View {
    let moments: [SlowMoment]
    /// True under a slowdown that is still going, where these are the earlier ones.
    let earlier: Bool

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        if !moments.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if earlier {
                    Text("Earlier today")
                        .font(Lun.smallLabel)
                        .foregroundStyle(Lun.muted)
                }
                ForEach(moments.reversed().prefix(4)) { moment in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(Self.time.string(from: moment.start))
                            .font(Lun.small)
                            .foregroundStyle(Lun.muted)
                            .monospacedDigit()
                            .frame(width: 34, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(Format.minutes(moment.duration)) slow")
                                .font(Lun.label)
                            Text(moment.reason ?? moment.cause)
                                .font(Lun.small)
                                .foregroundStyle(Lun.muted)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if moments.count > 4 {
                    Text("\(moments.count - 4) earlier")
                        .font(Lun.small)
                        .foregroundStyle(Lun.muted)
                        .padding(.leading, 46)
                }
            }
        }
    }
}

// MARK: - Space

/// One line when the disk scan found something to free; the janitor page is behind it.
struct SpaceSuggestion: View {
    let model: AppModel

    var body: some View {
        if model.isScanning || (model.diskReport?.bytes(.safe) ?? 0) > 0 {
            VStack(spacing: 0) {
                Hairline()
                Button { model.page = .disk } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkle")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Lun.eyebrow)
                        if model.isScanning {
                            Text("Looking for space to free…").font(Lun.label)
                        } else if let report = model.diskReport {
                            Text("\(Format.bytes(report.bytes(.safe))) can be freed").font(Lun.label)
                        }
                        Spacer()
                        Text("Review")
                            .font(Lun.smallLabel)
                            .foregroundStyle(Lun.muted)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Lun.faint)
                    }
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Hairline()
            }
        }
    }
}

/// The raw numbers, kept to one quiet line.
struct Numbers: View {
    let system: SystemStats

    var body: some View {
        Text("Memory \(Format.bytes(system.usedMemory)) of \(Format.bytes(system.physicalMemory)) · Swap \(Format.bytes(system.swapUsed)) · \(Format.bytes(system.diskFree)) free")
            .font(Lun.small)
            .foregroundStyle(Lun.muted)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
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
                Toggle("Explain Slowdowns Automatically", isOn: $model.autoExplain)
                Button("Free Up Space…") { model.page = .disk }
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
