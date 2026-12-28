import HeadroomCore
import SwiftUI

/// The one screen: how the Mac is doing in a sentence, the last hour's power, and, only when something is
/// wrong, who is behind it with the one thing to do about each. Everything else is a page away.
struct NowView: View {
    @Bindable var model: AppModel
    let snapshot: Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space3) {
            StatusHead(model: model, snapshot: snapshot)
            if snapshot.system.watts != nil { PowerChart(points: model.chart, now: snapshot.system, hot: model.isHot) }
        }
        if model.isShort {
            MemoryList(model: model, snapshot: snapshot)
        } else if model.isHot || !model.slowed.isEmpty {
            HeatList(model: model, snapshot: snapshot)
        }
        QueueCard(model: model, running: snapshot.builds.count + snapshot.checks.count)
        Tidy(model: model, snapshot: snapshot)
        ModePicker(model: model)
    }
}

/// The state in two or three words, the sentence that goes with it, and the two figures behind it. While the
/// Mac lags, also Claude's own suggestions.
struct StatusHead: View {
    let model: AppModel
    let snapshot: Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space1) {
            HStack(alignment: .firstTextBaseline, spacing: Lun.space2) {
                Text(title)
                    .font(Lun.title1)
                    .tracking(-0.2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: Lun.space2)
                if let figures {
                    Text(figures)
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                        .monospacedDigit()
                        .fixedSize()
                        .help("What the Whole Mac Draws, and Its Hottest Sensor")
                }
            }
            .frame(minHeight: 24)
            Text(line)
                .font(Lun.body)
                .foregroundStyle(Lun.muted)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            if model.slowSince != nil {
                Flow {
                    ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                        Button(action.label) { model.perform(action) }
                            .buttonStyle(LunButtonStyle(small: true))
                    }
                    ClaudeControl(model: model)
                }
                .padding(.top, Lun.space1)
                if let error = model.diagnosisError {
                    Text(error)
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, Lun.space4)
        .padding(.top, Lun.space3)
    }

    /// Short of memory comes first: it is what makes the Mac lag, and heat only makes it loud.
    private var title: String {
        switch model.holds.count {
        case 0: break
        case 1: return "Paused one agent’s work"
        default: return "Paused \(model.holds.count) agents’ work"
        }
        if model.slowSince != nil { return "Short of memory" }
        guard let celsius = snapshot.system.temperature else { return "Keeping up" }
        if model.hotSince != nil, celsius >= HeatDay.hotAt { return "Running hot" }
        // Only once it is on its way down, not from the moment something is slowed.
        if model.isHot { return "Cooling down" }
        return celsius >= 65 ? "Warm" : "Cool"
    }

    private var line: String {
        if let hold = model.holds.first {
            guard model.holds.count > 1 else { return hold.sentence }
            let bytes = model.holds.reduce(0) { $0 + $1.bytes }
            return "Together they held \(Format.bytes(bytes)). They carry on one at a time when there is room."
        }
        if let since = model.slowSince {
            let headline = model.diagnosis?.headline ?? warnings.first?.title ?? "Memory is running low"
            return "Slow for \(Format.minutes(snapshot.system.timestamp.timeIntervalSince(since))). \(headline)"
        }
        if !model.slowed.isEmpty {
            let count = Set(model.slowed.map(\.id)).count
            let what = model.slowed.contains { $0.part == .rest } ? "work runs" : "builds run"
            let whose = count == 1 ? "One agent’s \(what)" : "\(count) agents’ \(what)"
            return model.settings.heat == .cool && !model.isHot ? "\(whose) gently, and take longer." : "\(whose) gently until it has cooled."
        }
        if model.hotSince != nil {
            if model.settings.heat == .fast { return "Nothing is slowed while it is set to Fast." }
            // Slowed for as long as an agent waits for a command.
            if snapshot.workloads.contains(where: model.isFinishing) { return "What is left is finishing at full speed." }
            if snapshot.workloads.contains(where: snapshot.canSlow) { return "Agents’ work is about to be slowed." }
            let named = model.heatSources.reduce(0) { $0 + $1.watts }
            return named < (snapshot.system.watts ?? 0) * 0.4 ? "Most of it is macOS’s own work, the screen and graphics." : "No agent’s work is behind it."
        }
        return "Nothing for you to do."
    }

    /// "41 W · 82 °C".
    private var figures: String? {
        let parts = [snapshot.system.watts.map(Format.watts), snapshot.system.temperature.map(Format.temperature)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var warnings: [Finding] { snapshot.findings.filter { $0.severity >= .warning } }

    private var actions: [SuggestedAction] {
        let all = model.diagnosis != nil ? model.diagnosisActions : warnings.flatMap(\.actions)
        return Array(all.filter { action in
            // A stuck process has a row of its own, which says what it is before it is ended.
            action.kind != .killProcess && (action.kind != .pause || !(action.causeID.map(model.isPaused(causeID:)) ?? false))
        }.prefix(2))
    }
}

/// Watts over the last hour. Orange only while the Mac is hot. Under the pointer, the minute it is over.
struct PowerChart: View {
    let points: [PowerPoint]
    let now: SystemStats
    let hot: Bool
    @State private var pointed: PowerPoint?

    private static let height: CGFloat = 56
    /// A calm Mac draws a low line, not a flat one blown up to fill the space.
    private static let leastTop = 60.0
    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        let line = points.filter { now.timestamp.timeIntervalSince($0.at) <= 3_600 } + [PowerPoint(at: now.timestamp, watts: now.watts ?? 0)]
        let start = min(line[0].at, now.timestamp.addingTimeInterval(-600))
        let peak = line.map(\.watts).max() ?? 0
        let colour = hot ? Lun.slow : Lun.ink
        VStack(spacing: Lun.space1) {
            GeometryReader { proxy in
                let place = { (point: PowerPoint) in
                    CGPoint(x: proxy.size.width * point.at.timeIntervalSince(start) / max(now.timestamp.timeIntervalSince(start), 1),
                            y: proxy.size.height * (1 - point.watts / max(peak, Self.leastTop)))
                }
                let stretches = Self.stretches(line).map { $0.map(place) }
                ZStack {
                    Path { path in
                        for stretch in stretches {
                            path.move(to: CGPoint(x: stretch[0].x, y: proxy.size.height))
                            stretch.forEach { path.addLine(to: $0) }
                            path.addLine(to: CGPoint(x: stretch[stretch.count - 1].x, y: proxy.size.height))
                            path.closeSubpath()
                        }
                    }
                    .fill(colour.opacity(hot ? 0.16 : 0.07))
                    Path { path in stretches.forEach { path.addLines($0) } }
                        .stroke(colour, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    if let pointed {
                        let at = place(pointed)
                        Path { path in
                            path.move(to: CGPoint(x: at.x, y: 0))
                            path.addLine(to: CGPoint(x: at.x, y: proxy.size.height))
                        }
                        .stroke(Lun.hairline, lineWidth: 1)
                        Circle().fill(colour).frame(width: 7, height: 7).position(at)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard case .active(let location) = phase else { return pointed = nil }
                    pointed = line.min { abs(place($0).x - location.x) < abs(place($1).x - location.x) }
                }
            }
            .frame(height: Self.height)
            HStack {
                let span = now.timestamp.timeIntervalSince(start)
                Text(span > 3_400 ? "1 h ago" : "\(Format.minutes(span)) ago")
                Spacer()
                if let pointed {
                    Text("\(Self.time.string(from: pointed.at)) · \(Format.watts(pointed.watts))").foregroundStyle(Lun.ink)
                } else {
                    Text("peak \(Format.watts(peak))")
                }
                Spacer()
                Text("now")
            }
            .font(Lun.subheadline)
            .foregroundStyle(Lun.muted)
            .monospacedDigit()
        }
        .padding(.horizontal, Lun.space4)
        .accessibilityElement()
        .accessibilityLabel("Power over the last hour: peak \(Format.watts(peak)), now \(Format.watts(now.watts ?? 0))")
    }

    /// Split where minutes are missing, so a Mac that slept is not drawn as if it had worked.
    static func stretches(_ points: [PowerPoint]) -> [[PowerPoint]] {
        points.reduce(into: []) { result, point in
            if let last = result.last?.last, point.at.timeIntervalSince(last.at) <= 180 {
                result[result.count - 1].append(point)
            } else {
                result.append([point])
            }
        }
    }
}

/// Who draws the power, averaged over half a minute: whatever is slowed, the hungriest of the rest, and what is
/// left over. Shown only while the Mac is hot.
struct HeatList: View {
    let model: AppModel
    let snapshot: Snapshot
    private static let most = 3

    var body: some View {
        let sources = model.heatSources
        let slowed = Set(model.slowed.map(\.id))
        let rows = Array((sources.filter { slowed.contains($0.id) } + sources.filter { !slowed.contains($0.id) && $0.watts >= 1.5 })
            .prefix(max(Self.most, slowed.count))).sorted { $0.watts > $1.watts }
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(text: "Making the heat") { Text("watts").font(Lun.callout).foregroundStyle(Lun.muted) }
                .padding(.bottom, Lun.space1)
            ForEach(rows) { source in
                ListRow(title: source.title, line: line(source, slowed: slowed.contains(source.id)), value: number(source.watts)) {
                    show(source.id)
                } control: {
                    if slowed.contains(source.id) {
                        Button("Full speed") { model.fullSpeed(source.id) }
                            .buttonStyle(LunButtonStyle(small: true))
                            .help("Leave It at Full Speed for Ten Minutes")
                    }
                }
                Hairline().padding(.horizontal, Lun.space4)
            }
            if let watts = snapshot.system.watts {
                ListRow(title: "macOS and the rest", line: "Its own work, screen and graphics",
                        value: number(max(0, watts - rows.reduce(0) { $0 + $1.watts })), action: nil) {}
            }
        }
    }

    private func number(_ watts: Double) -> String { Format.watts(watts).replacingOccurrences(of: " W", with: "") }

    private func line(_ source: HeatSource, slowed: Bool) -> String {
        let work = snapshot.workload(source.id).map { workload in
            (workload.buildIDs + workload.checkIDs).compactMap { snapshot.cause($0)?.title }.first ?? workload.summary()
        }
        let what = work ?? snapshot.cause(source.id).map { $0.kind == .app ? "App" : $0.detail } ?? "Just finished"
        if slowed { return "\(what), slowed" }
        return snapshot.workload(source.id).map(model.isFinishing) ?? false ? "\(what), finishing at full speed" : what
    }

    private func show(_ id: String) {
        model.runningSort = .watts
        model.runningFilter = .all
        model.openItem = id
        model.page = .processes
    }
}

/// Who holds the memory, while there is too little of it.
struct MemoryList: View {
    let model: AppModel
    let snapshot: Snapshot

    var body: some View {
        // What can simply go is listed below, with the button for it.
        let tidy = Set(snapshot.suggestions().flatMap { [$0.id] + $0.subjects })
        let items = snapshot.running().filter { $0.kind != .process && $0.kind != .system && !tidy.contains($0.id) }
        // Whatever is paused is always here, since this is where it is resumed.
        let paused = items.filter { item in snapshot.workload(item.id).map(model.isPaused) ?? false }
        let rest = items.filter { item in !paused.contains { $0.id == item.id } }.prefix(max(0, 4 - paused.count))
        let rows = (paused + rest).sorted { ($0.footprint, $0.id) > ($1.footprint, $1.id) }
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(text: "Using memory") {
                Text("\(Format.bytes(snapshot.system.usedMemory)) of \(Format.bytes(snapshot.system.physicalMemory))")
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .monospacedDigit()
            }
            .padding(.bottom, Lun.space1)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Hairline().padding(.horizontal, Lun.space4) }
                let workload = snapshot.workload(item.id)
                let line = workload.map { $0.summary(pausedFor: model.pausedFor($0)) } ?? item.line
                ListRow(title: item.title, line: model.slowed.contains { $0.id == item.id } ? "\(line), slowed" : line,
                        value: Format.bytes(item.footprint)) {
                    model.runningSort = .memory
                    model.runningFilter = .all
                    model.openItem = item.id
                    model.page = .processes
                } control: {
                    if let workload {
                        if model.isPaused(workload) {
                            Button("Resume") { model.resume(workload) }.buttonStyle(LunButtonStyle(small: true))
                        } else if model.canPause(workload) {
                            Button("Pause") { model.pause(workload) }.buttonStyle(LunButtonStyle(small: true))
                                .help("Freeze What It Runs; the Agent Keeps Its Place")
                        }
                    }
                }
            }
        }
    }
}

/// A row on the one screen: what it is, one figure, and at most one button. The words lead to everything about it.
struct ListRow<Control: View>: View {
    let title: String
    let line: String
    let value: String
    let action: (() -> Void)?
    @ViewBuilder let control: Control
    @State private var hovering = false

    var body: some View {
        HStack(spacing: Lun.space2) {
            if let action {
                Button(action: action) { words }.buttonStyle(.plain).help("Show What It Is Made Of")
            } else {
                words
            }
            // The same width in every row, so the figures stand in a column.
            HStack(spacing: 0) { control }.frame(width: 84, alignment: .trailing)
        }
        .padding(.horizontal, Lun.space4)
        .frame(height: 42)
        .background(hovering && action != nil ? Lun.hover : .clear)
        .animation(Lun.quick, value: hovering)
        .onHover { hovering = $0 }
    }

    private var words: some View {
        HStack(spacing: Lun.space2) {
            VStack(alignment: .leading, spacing: 1) {
                FadingLine(text: title)
                if !line.isEmpty { FadingLine(text: line, font: Lun.subheadline, color: Lun.muted) }
            }
            Text(value).font(Lun.body).monospacedDigit().fixedSize()
        }
        .contentShape(Rectangle())
    }
}

/// How much Headroom may slow agents to keep the Mac cool: three words side by side, and what the chosen one does.
struct ModePicker: View {
    @Bindable var model: AppModel
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space15) {
            HStack(spacing: 0) {
                ForEach(HeatMode.allCases, id: \.self) { mode in
                    let chosen = model.settings.heat == mode
                    Button {
                        model.settings.heatMode = mode
                    } label: {
                        Text(mode.name)
                            .font(chosen ? Lun.button : Lun.body)
                            .foregroundStyle(chosen ? Lun.ink : Lun.muted)
                            .frame(maxWidth: .infinity)
                            .frame(height: 26)
                            .background {
                                if chosen {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Lun.chosen)
                                        .shadow(color: .black.opacity(0.10), radius: 1, y: 0.5)
                                        .matchedGeometryEffect(id: "chosen", in: space)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            .padding(2)
            .background(Lun.wash, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .animation(reduceMotion ? nil : Lun.glide, value: model.settings.heat)
            Text(model.settings.heat.line)
                .font(Lun.subheadline)
                .foregroundStyle(Lun.muted)
                .padding(.horizontal, 2)
        }
        .padding(.horizontal, Lun.space4)
    }
}

/// What gives something back, each with one button. Open while memory is short; otherwise one quiet line, since
/// nothing is wrong.
struct Tidy: View {
    let model: AppModel
    let snapshot: Snapshot
    @State private var opened = false

    private struct Row: Identifiable {
        let id: String
        let title: String
        let line: String
        let value: String
        let label: String
        let help: String
        let perform: () -> Void
    }

    var body: some View {
        let pressing = pressing
        let rows = rows
        let open = opened || model.isShort
        if !pressing.isEmpty || !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(pressing) { view($0) }
                if !pressing.isEmpty, !rows.isEmpty { Color.clear.frame(height: Lun.space2) }
                if !rows.isEmpty {
                    if model.isShort {
                        GroupLabel("Gives memory back").padding(.bottom, Lun.space1)
                    } else {
                        Button { opened.toggle() } label: {
                            HStack(spacing: Lun.space15) {
                                Text(rows.count == 1 ? "1 thing to tidy up" : "\(rows.count) things to tidy up")
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .rotationEffect(.degrees(opened ? 90 : 0))
                                Spacer()
                            }
                        }
                        .buttonStyle(LunLinkStyle())
                        .padding(.horizontal, Lun.space4)
                        .padding(.vertical, Lun.space1)
                    }
                    if open { ForEach(rows) { view($0) } }
                }
            }
        }
    }

    private func view(_ row: Row) -> some View {
        ListRow(title: row.title, line: row.line, value: row.value, action: nil) {
            Button(row.label, action: row.perform).buttonStyle(LunButtonStyle(small: true)).help(row.help)
        }
    }

    /// Something is wrong whatever the memory: a process stuck for hours, a disk that is filling up.
    private var pressing: [Row] {
        snapshot.findings.compactMap { finding in
            if finding.id == "disk-space", finding.severity == .critical {
                return Row(id: finding.id, title: finding.title, line: "A full disk slows macOS down", value: "", label: "Free up…",
                           help: "See What Would Go Before Anything Is Removed") { model.page = .disk }
            }
            guard finding.id.hasPrefix("runaway-"), let action = finding.actions.first else { return nil }
            // "A web page in Mail is stuck at 157% CPU" is too long for a row's first line.
            let parts = finding.title.components(separatedBy: " at ")
            return Row(id: finding.id, title: parts[0], line: parts.count > 1 ? "At \(parts[1]), for a long time" : finding.detail, value: "",
                       label: "End it", help: finding.detail) { model.perform(action) }
        }
    }

    private var rows: [Row] {
        var rows = snapshot.suggestions().filter { !model.shuttingDown.contains($0.id) }.map { suggestion in
            let label: String, help: String
            switch suggestion.kind {
            case .simulator: (label, help) = ("Shut down", "Shut the Simulator Down; What Is Installed in It Stays")
            case .servers: (label, help) = ("End", "End the Dev Servers Nothing Is Connected To")
            case .browsers: (label, help) = ("Close", "Close the Test Browsers Nothing Happens In")
            case .app: (label, help) = ("Restart", "Quit It and Open It Again; It May Ask You to Save First")
            }
            return Row(id: suggestion.id, title: suggestion.title, line: suggestion.line, value: Format.bytes(suggestion.bytes), label: label,
                       help: help) { model.perform(suggestion) }
        }
        let disk = model.diskReport?.bytes(.safe) ?? 0
        let filling = snapshot.findings.first { $0.id == "disk-space" }
        if disk > 0 || filling != nil, filling?.severity != .critical, !model.isShort {
            rows.append(Row(id: "disk", title: "Disk space", line: "\(Format.bytes(snapshot.system.diskFree)) free",
                            value: disk > 0 ? Format.bytes(disk) : "",
                            label: "Review…", help: "See What Would Go Before Anything Is Removed") { model.page = .disk })
        }
        return rows
    }
}
