import AppKit
import HeadroomCore
import ServiceManagement
import SwiftUI

/// The menu answers two questions: is the Mac slow right now and why, and when was it slow today.
public struct PopoverView: View {
    @Bindable var model: AppModel
    var showsFooter: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: AppModel, showsFooter: Bool = true) {
        self.model = model
        self.showsFooter = showsFooter
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Lun.space6) {
            switch model.page {
            case .disk:
                JanitorView(model: model)
            case .ask:
                AskView(model: model)
            case .overview:
                overview
            }
        }
        .padding(Lun.space2)
        .frame(width: 360)
        .background(Lun.ground)
        .foregroundStyle(Lun.ink)
        .tint(Lun.ink)
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                Toast(text: toast)
                    .padding(.bottom, Lun.space6)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(reduceMotion ? nil : Lun.settle, value: model.toast)
        .onExitCommand { if model.page != .overview { model.page = .overview } }
        // Opening the menu again starts from the overview, unless something is still running on another page.
        .onDisappear { if model.cleaning == nil && !model.isAsking { model.page = .overview } }
        // The copy is English; keep dates and numbers from switching to the system language.
        .environment(\.locale, Locale(identifier: "en_GB"))
    }

    @ViewBuilder private var overview: some View {
        if let snapshot = model.snapshot {
            if let since = model.slowSince {
                SlowNow(model: model, snapshot: snapshot, since: since)
            } else {
                CalmHeader(hasMoments: !model.moments.isEmpty)
            }
            Moments(model: model, slow: model.slowSince != nil)
            SpaceRow(model: model)
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 120)
        }
        VStack(alignment: .leading, spacing: Lun.space2) {
            if let notice = model.notice {
                Text(notice)
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
            }
            if let paused = model.pausedSummary {
                Notice(text: paused, answer: "Resume") { model.resumePaused() }
            }
            HStack(spacing: Lun.space1) {
                AskField(model: model)
                if showsFooter { SettingsMenu(model: model) }
            }
            if let system = model.snapshot?.system { Numbers(system: system) }
        }
    }
}

// MARK: - Now

/// While the Mac lags: how long, one sentence on why, and at most two things to do about it.
struct SlowNow: View {
    let model: AppModel
    let snapshot: Snapshot
    let since: Date

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space3) {
            VStack(alignment: .leading, spacing: Lun.space15) {
                HStack(spacing: Lun.space15) {
                    Circle().fill(Lun.unsafe).frame(width: 6, height: 6)
                    Text("Slow for \(Format.minutes(snapshot.system.timestamp.timeIntervalSince(since)))")
                        .font(Lun.calloutLabel)
                        .foregroundStyle(Lun.unsafe)
                        .monospacedDigit()
                    Spacer()
                    ClaudeControl(model: model)
                }
                .frame(height: 26)
                Text(headline)
                    .lunTitle()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !actions.isEmpty {
                Flow {
                    ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                        Button(action.label) { model.perform(action) }
                            .buttonStyle(LunButtonStyle(kind: index == 0 ? .filled : .tinted))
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
        .padding(.horizontal, Lun.space4)
        .padding(.top, Lun.space2)
    }

    private var warnings: [Finding] { snapshot.findings.filter { $0.severity >= .warning } }

    private var headline: String {
        model.diagnosis?.headline ?? warnings.first?.title ?? "Memory is running low"
    }

    private var actions: [SuggestedAction] {
        let all = model.diagnosis != nil ? model.diagnosisActions : warnings.flatMap(\.actions)
        return Array(all.filter { action in
            action.kind != .pause || !(action.causeID.map { model.paused[$0] != nil } ?? false)
        }.prefix(2))
    }
}

/// At the end of the status line: Claude thinking, a way to ask again, or a way to ask at all.
struct ClaudeControl: View {
    let model: AppModel

    var body: some View {
        if model.isDiagnosing {
            HStack(spacing: Lun.space15) {
                ProgressView().controlSize(.mini)
                Text("Claude is looking")
            }
            .font(Lun.callout)
            .foregroundStyle(Lun.muted)
        } else if model.diagnosis != nil {
            IconButton(symbol: "arrow.clockwise", help: "Ask Claude Again", small: true) {
                Task { await model.explain() }
            }
        } else {
            Button("Ask Claude") { Task { await model.explain() } }
                .buttonStyle(LunButtonStyle(small: true))
        }
    }
}

// MARK: - Today

struct CalmHeader: View {
    let hasMoments: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space1) {
            Text("Your Mac is keeping up")
                .lunTitle()
            if !hasMoments {
                Text("No slowdowns today.")
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
            }
        }
        .padding(.horizontal, Lun.space4)
        .padding(.top, Lun.space3)
    }
}

/// Today's slow moments, newest first. Each row leads to Claude's fuller answer about it.
struct Moments: View {
    let model: AppModel
    /// True under a slowdown that is still going, where these are the earlier ones.
    let slow: Bool
    @State private var showsAll = false

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        let moments = Array((slow ? model.moments.filter { !$0.ongoing } : model.moments).reversed())
        if !moments.isEmpty {
            VStack(alignment: .leading, spacing: Lun.space2) {
                GroupLabel(text: slow ? "Earlier today" : summary(moments)) {
                    if moments.count > 3 {
                        Button(showsAll ? "Show fewer" : "Show all") { showsAll.toggle() }
                            .buttonStyle(LunLinkStyle())
                    }
                }
                RowGroup(data: showsAll ? moments : Array(moments.prefix(3))) { moment in
                    MomentRow(moment: moment, time: Self.time.string(from: moment.start)) { model.ask(about: moment) }
                }
            }
        }
    }

    private func summary(_ moments: [SlowMoment]) -> String {
        let total = Format.minutes(moments.map(\.duration).reduce(0, +))
        switch moments.count {
        case 1: return "Slow once today"
        case 2: return "Slow twice today, \(total) in all"
        default: return "Slow \(moments.count) times today, \(total) in all"
        }
    }
}

struct MomentRow: View {
    let moment: SlowMoment
    let time: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Lun.space3) {
                RowText(title: Format.minutes(moment.duration), line: moment.reason ?? moment.cause, lineLimit: 2)
                Text(time)
                    .font(Lun.subheadline)
                    .foregroundStyle(Lun.muted)
                    .monospacedDigit()
            }
            .lunRow()
            .background(hovering ? Lun.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(Lun.quick, value: hovering)
        .onHover { hovering = $0 }
        .help("Ask Claude About This")
    }
}

// MARK: - Space

/// Shown once the disk scan has found something to free; the list is behind it.
struct SpaceRow: View {
    let model: AppModel
    @State private var hovering = false

    var body: some View {
        if model.isScanning || (model.diskReport?.bytes(.safe) ?? 0) > 0 {
            Button { model.page = .disk } label: {
                HStack(spacing: Lun.space3) {
                    RowText(title: "Free up space", line: line)
                    Text("Review…")
                        .font(Lun.calloutLabel)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(Lun.wash, in: Capsule())
                }
                .lunRow()
                .background(hovering ? Lun.hover : .clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .lunCard()
            .animation(Lun.quick, value: hovering)
            .onHover { hovering = $0 }
        }
    }

    private var line: String {
        if model.isScanning { return "Looking through your checkouts" }
        return "\(Format.bytes(model.diskReport?.bytes(.safe) ?? 0)) can go"
    }
}

/// The raw numbers, kept to one quiet line.
struct Numbers: View {
    let system: SystemStats

    var body: some View {
        Text("Memory \(Format.bytes(system.usedMemory)) of \(Format.bytes(system.physicalMemory)) · Swap \(Format.bytes(system.swapUsed)) · \(Format.bytes(system.diskFree)) free")
            .font(Lun.subheadline)
            .foregroundStyle(Lun.muted)
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.top, Lun.space1)
    }
}

// MARK: - Settings

/// The menu itself is the system's; only its button is Lun's.
struct SettingsMenu: View {
    @Bindable var model: AppModel
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        if rendering {
            IconLabel(symbol: "gearshape").foregroundStyle(Lun.muted)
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
                IconLabel(symbol: "gearshape")
            }
            .menuStyle(.button)
            .buttonStyle(IconButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Settings")
            .onChange(of: launchAtLogin) { _, enabled in
                do {
                    if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                }
            }
        }
    }
}
