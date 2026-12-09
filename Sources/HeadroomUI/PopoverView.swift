import AppKit
import HeadroomCore
import ServiceManagement
import SwiftUI

/// The menu answers two questions: is the Mac slow right now and why, and when was it slow today.
/// One number leads (the memory still free), the bar under it shows which agents and apps hold the rest,
/// and the whole menu takes its tint from the answer to the first question.
public struct PopoverView: View {
    @Bindable var model: AppModel
    var showsFooter: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isSnapshotRender) private var rendering
    @State private var contentHeight: CGFloat = 0
    @State private var windowHeight: CGFloat?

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
        // Its own height whatever the window offers: offered less, text would squeeze instead of running off.
        .fixedSize(horizontal: false, vertical: true)
        .background(strained ? Lun.tintSlow : Lun.tintCalm)
        .foregroundStyle(Lun.ink)
        .tint(Lun.ink)
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                Toast(text: toast)
                    .padding(.bottom, Lun.space6)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        // Show all, Show fewer, another page: the window is fitted to the menu (see WindowFit), and the menu
        // keeps to the top of it while the two differ.
        .background { if !rendering { WindowFitted { windowHeight = $0 } } }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        .frame(minHeight: heldHeight, maxHeight: rendering ? nil : .infinity, alignment: .top)
        .animation(reduceMotion ? nil : Lun.settle, value: model.toast)
        .animation(reduceMotion ? nil : Lun.glide, value: strained)
        .onExitCommand { if model.page != .overview { model.page = .overview } }
        // A question left unanswered is a no.
        .onChange(of: model.page) { _, page in if page != .disk { model.confirmingAutoClean = false } }
        // Opening the menu again starts from the overview, unless something is still running on another page.
        .onDisappear {
            model.confirmingAutoClean = false
            if model.cleaning == nil && !model.isAsking { model.page = .overview }
        }
        // The copy is English; keep dates and numbers from switching to the system language.
        .environment(\.locale, Locale(identifier: "en_GB"))
    }

    /// Slow, or kept from it by something Headroom has paused: either way the menu turns warm.
    private var strained: Bool { model.slowSince != nil || !model.holds.isEmpty }

    /// The least height the menu asks of its window: never more than the window has, so a menu that has just
    /// grown stays at the top and runs off the bottom until the window has grown too, instead of being centred.
    private var heldHeight: CGFloat? {
        guard !rendering, contentHeight > 0, let windowHeight else { return nil }
        return min(contentHeight, windowHeight)
    }

    /// What the memory card has a row for; a pause of one of those shows there.
    private var shownHolders: Set<String> {
        Set(model.snapshot.map { MemoryBreakdown($0).holders.map(\.id) } ?? [])
    }

    @ViewBuilder private var overview: some View {
        if let snapshot = model.snapshot {
            let breakdown = MemoryBreakdown(snapshot)
            VStack(alignment: .leading, spacing: Lun.space3) {
                Hero(model: model, snapshot: snapshot, headroom: breakdown.headroom)
                MemoryCard(model: model, breakdown: breakdown)
            }
            Today(model: model, snapshot: snapshot)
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
            if let paused = model.pausedSummary(besides: shownHolders) {
                Notice(text: paused, answer: "Resume") { model.resumePaused() }
            }
            HStack(spacing: Lun.space1) {
                AskField(model: model)
                if showsFooter { SettingsMenu(model: model) }
            }
        }
    }
}

// MARK: - Now

/// How the Mac is doing in one number: the memory nothing is using. While it lags, also how long,
/// one sentence on why, and at most two things to do about it.
struct Hero: View {
    let model: AppModel
    let snapshot: Snapshot
    let headroom: UInt64
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space3) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Lun.space15) {
                    if let since = model.slowSince {
                        Circle().fill(Lun.unsafe).frame(width: 6, height: 6)
                        Text("Slow for \(Format.minutes(snapshot.system.timestamp.timeIntervalSince(since)))")
                            .foregroundStyle(Lun.unsafe)
                        Spacer()
                        ClaudeControl(model: model)
                    } else if !model.holds.isEmpty {
                        Circle().fill(Lun.slow).frame(width: 6, height: 6)
                        Text("Making room").foregroundStyle(Lun.muted)
                    } else {
                        Text("Keeping up").foregroundStyle(Lun.muted)
                    }
                }
                .font(Lun.calloutLabel)
                .monospacedDigit()
                .frame(height: 22)
                HStack(alignment: .firstTextBaseline, spacing: Lun.space15) {
                    Text(Format.bytes(headroom))
                        .font(Lun.hero)
                        .tracking(-1)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("of headroom")
                        .font(Lun.title3)
                        .foregroundStyle(Lun.muted)
                }
                .animation(reduceMotion ? nil : Lun.quick, value: headroom)
            }
            if let hold = model.holds.first {
                // What Headroom did about it comes before why it was needed.
                VStack(alignment: .leading, spacing: Lun.space1) {
                    Text(model.holds.count == 1 ? "Paused \(hold.title)" : "Paused \(model.holds.count) agents’ work")
                        .font(Lun.title3)
                    Text(model.holds.count == 1 ? hold.sentence : together)
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if model.slowSince != nil {
                Text(headline)
                    .font(Lun.title3)
                    .fixedSize(horizontal: false, vertical: true)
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
        }
        .padding(.horizontal, Lun.space4)
        .padding(.top, Lun.space2)
    }

    private var warnings: [Finding] { snapshot.findings.filter { $0.severity >= .warning } }

    private var together: String {
        let bytes = model.holds.reduce(0) { $0 + $1.bytes }
        return "Together they held \(Format.bytes(bytes)). They carry on one at a time when there is room."
    }

    private var headline: String {
        model.diagnosis?.headline ?? warnings.first?.title ?? "Memory is running low"
    }

    private var actions: [SuggestedAction] {
        let all = model.diagnosis != nil ? model.diagnosisActions : warnings.flatMap(\.actions)
        return Array(all.filter { action in
            action.kind != .pause || !(action.causeID.map(model.isPaused(causeID:)) ?? false)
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

/// The day in one card: memory as a line with the slow stretches lit, and each of them as a row under it,
/// newest first. A row leads to Claude's fuller answer about it.
struct Today: View {
    let model: AppModel
    let snapshot: Snapshot
    @State private var showsAll = false

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        let slow = model.slowSince != nil
        // Under a slowdown that is still going, the rows are the earlier ones.
        let moments = Array((slow ? model.moments.filter { !$0.ongoing } : model.moments).reversed())
        let charted = DayChart.hasEnough(model.dayLine)
        if charted || !moments.isEmpty {
            VStack(alignment: .leading, spacing: Lun.space2) {
                GroupLabel(text: slow ? "Today" : summary(moments)) {
                    if moments.count > 3 {
                        Button(showsAll ? "Show fewer" : "Show all") { showsAll.toggle() }
                            .buttonStyle(LunLinkStyle())
                    }
                }
                VStack(spacing: 0) {
                    if charted {
                        DayChart(line: model.dayLine, moments: model.moments, now: snapshot.system.timestamp,
                                 nowValue: snapshot.system.memoryUsedFraction, slowSince: model.slowSince) { model.ask(about: $0) }
                            .padding(.vertical, Lun.space3)
                            .padding(.horizontal, Lun.space4)
                    }
                    ForEach(Array((showsAll ? moments : Array(moments.prefix(3))).enumerated()), id: \.element.id) { index, moment in
                        if charted || index > 0 { Hairline().padding(.horizontal, Lun.space4) }
                        MomentRow(moment: moment, time: Self.time.string(from: moment.start)) { model.ask(about: moment) }
                    }
                }
                .lunCard()
            }
        }
    }

    private func summary(_ moments: [SlowMoment]) -> String {
        let total = Format.minutes(moments.map(\.duration).reduce(0, +))
        switch moments.count {
        case 0: return "No slowdowns today"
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
                // The same orange as its stretch on the chart above.
                Circle().fill(Lun.slow).frame(width: 8, height: 8)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                // The time sits on the title's line only, so the reason under it gets the row's full width.
                VStack(alignment: .leading, spacing: Lun.space1) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Format.minutes(moment.duration)).font(Lun.body)
                        Spacer(minLength: Lun.space2)
                        Text(time)
                            .font(Lun.subheadline)
                            .foregroundStyle(Lun.muted)
                    }
                    .monospacedDigit()
                    Text(moment.reason ?? moment.cause)
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                Toggle("Make Room Automatically", isOn: Binding { model.settings.stepsIn } set: { model.settings.autoRelief = $0 })
                Toggle("Explain Slowdowns Automatically", isOn: $model.autoExplain)
                Button("Free Up Space…") { model.page = .disk }
                Toggle("Clean Up Every Day…", isOn: Binding { model.settings.cleansUp } set: { on in
                    if on {
                        // The question is asked on the page that shows what would go.
                        model.page = .disk
                        model.confirmingAutoClean = true
                    } else {
                        model.turnOffAutoClean()
                    }
                })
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
