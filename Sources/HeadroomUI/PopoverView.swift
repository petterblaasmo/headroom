import AppKit
import HeadroomCore
import ServiceManagement
import SwiftUI

/// The menu says what Headroom is doing about the Mac right now, or what it did today, and under that who
/// holds the memory, with the one thing to do about each. The whole menu takes its tint from whether the
/// Mac is short of memory.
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
        VStack(alignment: .leading, spacing: Lun.space4) {
            switch model.page {
            case .disk:
                JanitorView(model: model)
            case .ask:
                AskView(model: model)
            case .overview:
                Tabs(model: model)
                overview
            case .activity:
                Tabs(model: model)
                ActivityView(model: model)
            case .processes:
                Tabs(model: model)
                ProcessesView(model: model)
            case .system:
                Tabs(model: model)
                SystemView(model: model)
            case .rules:
                Tabs(model: model)
                RulesView(model: model)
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
        .onAppear { model.menuOpened() }
        .onDisappear {
            model.menuClosed()
            model.confirmingAutoClean = false
            if model.cleaning == nil && !model.isAsking { model.page = .overview }
            model.openItem = nil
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

    @ViewBuilder private var overview: some View {
        if let snapshot = model.snapshot {
            NowView(model: model, snapshot: snapshot)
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
            if let paused = model.pausedSummary() {
                Notice(text: paused, answer: "Resume") { model.resumePaused() }
            }
            if let updates = model.updates {
                switch updates.waiting {
                case .downloaded(let version): Notice(text: "Headroom \(version) is ready", answer: "Restart") { updates.restart() }
                case .found(let version): Notice(text: "Headroom \(version) is out", answer: "Update") { updates.check() }
                case nil: EmptyView()
                }
            }
            HStack(spacing: Lun.space1) {
                AskField(model: model)
                if showsFooter { SettingsMenu(model: model) }
            }
        }
    }
}

// MARK: - Tabs

/// The menu's pages, side by side at the top: what is going on now, and what Headroom did about it.
struct Tabs: View {
    @Bindable var model: AppModel

    static let all: [(page: AppModel.Page, name: String)] = [(.overview, "Now"), (.processes, "Processes"), (.activity, "Activity"), (.rules, "Rules")]

    var body: some View {
        HStack(spacing: Lun.space1) {
            ForEach(Self.all, id: \.name) { tab in
                let chosen = model.page == tab.page
                Button(tab.name) { model.page = tab.page }
                    .buttonStyle(.plain)
                    .font(Lun.calloutLabel)
                    .foregroundStyle(chosen ? Lun.ink : Lun.muted)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(chosen ? Lun.wash : .clear, in: Capsule())
                    .contentShape(Capsule())
            }
            Spacer()
        }
        .padding(.horizontal, Lun.space2)
        .padding(.top, Lun.space1)
    }
}

// MARK: - Activity

/// Everything Headroom did by itself today and yesterday, newest first: what, to whom, for how long and why.
struct ActivityView: View {
    let model: AppModel
    @Environment(\.isSnapshotRender) private var rendering

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private struct Entry: Identifiable {
        let id: Int
        let event: HistoryEvent
    }

    private struct Day: Identifiable {
        let id: String
        let entries: [Entry]
    }

    var body: some View {
        let today = Calendar.current.startOfDay(for: Date())
        let entries = Array(model.activity.enumerated().map { Entry(id: $0.offset, event: $0.element) }.reversed())
        let days = [Day(id: "Today", entries: entries.filter { $0.event.at >= today }),
                    Day(id: "Yesterday", entries: entries.filter { $0.event.at < today })].filter { !$0.entries.isEmpty }
        VStack(alignment: .leading, spacing: Lun.space4) {
            VStack(alignment: .leading, spacing: Lun.space1) {
                Text(headline(entries.filter { $0.event.at >= today && $0.event.kind != .updated }.count))
                    .lunTitle()
                Text("Everything Headroom did by itself, and why.")
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
            }
            .padding(.horizontal, Lun.space4)
            if !model.tally.isEmpty { TallyCard(tally: model.tally) }
            Today(model: model)
            BoundedScroll(maxHeight: 360) {
                VStack(alignment: .leading, spacing: Lun.space4) {
                    ForEach(days) { day in
                        VStack(alignment: .leading, spacing: Lun.space2) {
                            GroupLabel(day.id)
                            RowGroup(data: Array(day.entries.prefix(rendering ? 4 : 200))) { entry in row(entry.event) }
                        }
                    }
                }
            }
        }
    }

    /// "Stepped in 20 times today".
    private func headline(_ today: Int) -> String {
        switch today {
        case 0: return "Nothing today"
        case 1: return "Stepped in once today"
        case 2: return "Stepped in twice today"
        default: return "Stepped in \(today) times today"
        }
    }

    private func row(_ event: HistoryEvent) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Lun.space3) {
            Image(systemName: symbol(event.kind))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Lun.muted)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: Lun.space1) {
                HStack(alignment: .firstTextBaseline) {
                    FadingLine(text: event.who)
                    Spacer(minLength: Lun.space2)
                    Text(Self.time.string(from: event.at))
                        .font(Lun.subheadline)
                        .foregroundStyle(Lun.muted)
                        .monospacedDigit()
                }
                Text(event.what)
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if event.kind != .freed && event.kind != .updated {
                    let project = HeadroomSettings.project(in: event.subject)
                    if model.leavesAlone(project) {
                        Text("\(project) is left alone now")
                            .font(Lun.subheadline)
                            .foregroundStyle(Lun.muted)
                    } else {
                        Button("Never do this to \(project)") { model.leaveAlone(project) }
                            .buttonStyle(LunLinkStyle())
                            .font(Lun.subheadline)
                            .help("Headroom Will Never Hold or Pause This Project’s Work")
                    }
                }
            }
        }
        .lunRow()
    }

    private func symbol(_ kind: HistoryEvent.Kind) -> String {
        switch kind {
        case .hold: "hourglass"
        case .pause: "pause.fill"
        case .slow: "tortoise"
        case .freed: "trash"
        case .ended: "xmark"
        case .shutDown: "power"
        case .updated: "arrow.down"
        }
    }
}

// MARK: - Now

/// What Headroom did today, as three numbers side by side.
struct TallyCard: View {
    let tally: DayTally

    var body: some View {
        HStack(spacing: 0) {
            cell("\(tally.buildsHeld)", tally.buildsHeld == 1 ? "build waited" : "builds waited", none: tally.buildsHeld == 0,
                 help: "Builds Headroom made wait for their turn, so no more than a few ran at once"
                     + (tally.heldSeconds >= 60 ? ": \(Format.minutes(tally.heldSeconds)) of waiting in all" : ""))
            rule
            cell("\(tally.pauses)", pauses, none: tally.pauses == 0,
                 help: "Times Headroom froze an agent’s builds and test browsers until there was room again")
            rule
            cell(tally.freedBytes == 0 ? "0 GB" : Format.bytes(tally.freedBytes), "disk freed", none: tally.freedBytes == 0,
                 help: "Finished worktrees, build folders and caches removed today")
        }
        .fixedSize(horizontal: false, vertical: true)
        .lunCard()
    }

    private var rule: some View {
        Rectangle().fill(Lun.hairline).frame(width: 1).padding(.vertical, Lun.space3)
    }

    private var pauses: String {
        let word = tally.pauses == 1 ? "pause" : "pauses"
        return tally.pausedSeconds >= 60 ? "\(word) · \(Format.minutes(tally.pausedSeconds))" : word
    }

    private func cell(_ value: String, _ caption: String, none: Bool, help: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(Lun.title2)
                .monospacedDigit()
                .opacity(none ? 0.4 : 1)
            Text(caption)
                .font(Lun.subheadline)
                .foregroundStyle(Lun.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, Lun.space3)
        .padding(.horizontal, Lun.space4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(help)
    }
}

/// The builds Headroom is holding back right now: one row, which opens to each build and the way past it.
struct QueueCard: View {
    let model: AppModel
    let running: Int
    @State private var shows = false

    var body: some View {
        let waiting = model.gateState.waiting
        if !waiting.isEmpty {
            VStack(spacing: 0) {
                Button { shows.toggle() } label: {
                    HStack(spacing: Lun.space2) {
                        FadingLine(text: waiting.count == 1 ? "1 build waiting for a turn" : "\(waiting.count) builds waiting for a turn")
                        Text("\(running) of \(model.settings.maxConcurrentBuilds) running")
                            .font(Lun.callout)
                            .foregroundStyle(Lun.muted)
                            .monospacedDigit()
                            .fixedSize()
                        Image(systemName: shows ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Lun.faint)
                            .frame(width: 10)
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, Lun.space4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show the Builds That Are Waiting")
                if shows {
                    ForEach(waiting.map(Waiting.init)) { item in
                        Hairline().padding(.horizontal, Lun.space4)
                        HStack(spacing: Lun.space3) {
                            RowText(title: item.ticket.name, line: line(item.ticket))
                            Spacer(minLength: 0)
                            Button("Run now") { model.letThrough(item.ticket) }
                                .buttonStyle(LunButtonStyle(small: true))
                                .help("Start It Now, Whatever Else Is Running")
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, Lun.space4)
                        .help(item.ticket.reason.map { "Waiting because \($0)" } ?? "")
                    }
                }
            }
            .lunCard()
        }
    }

    private struct Waiting: Identifiable {
        let ticket: BuildGate.Ticket
        var id: String { ticket.id }
    }

    /// "swift test · waiting 3 min".
    private func line(_ ticket: BuildGate.Ticket) -> String {
        let now = model.snapshot?.system.timestamp ?? Date()
        let waited = Format.duration(max(0, now.timeIntervalSince(ticket.since)))
        return [ticket.build, "waiting \(waited)"].compactMap { $0 }.joined(separator: " · ")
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

/// The day's slow moments, newest first, folded away until asked for. A row leads to Claude's fuller
/// answer about it.
struct Today: View {
    let model: AppModel
    @State private var shows = false

    private static let most = 5
    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        let slow = model.slowSince != nil
        // Under a slowdown that is still going, the rows are the earlier ones.
        let moments = Array((slow ? model.moments.filter { !$0.ongoing } : model.moments).reversed())
        if !moments.isEmpty {
            VStack(alignment: .leading, spacing: Lun.space2) {
                GroupLabel(text: summary(moments.count, earlier: slow)) {
                    Button(shows ? "Hide" : "Show") { shows.toggle() }
                        .buttonStyle(LunLinkStyle())
                }
                if shows {
                    VStack(spacing: 0) {
                        ForEach(Array(moments.prefix(Self.most).enumerated()), id: \.element.id) { index, moment in
                            if index > 0 { Hairline().padding(.horizontal, Lun.space4) }
                            MomentRow(moment: moment, time: Self.time.string(from: moment.start)) { model.ask(about: moment) }
                        }
                    }
                    .lunCard()
                }
            }
        }
    }

    private func summary(_ count: Int, earlier: Bool) -> String {
        let when = earlier ? "earlier today" : "today"
        switch count {
        case 1: return "Slow once \(when)"
        case 2: return "Slow twice \(when)"
        default: return "Slow \(count) times \(when)"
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
                if let updates = model.updates {
                    Button("Check for Updates…") { updates.check() }
                }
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
