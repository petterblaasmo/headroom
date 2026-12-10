import AppKit
import HeadroomCore
import SwiftUI

/// Who holds the memory: one bar as wide as the Mac's RAM, and a row for each holder under it. An agent's
/// row counts everything it has running and carries the one thing to do about it. What is too small to name
/// is still counted, in rows that say what it is, so the rows account for all the memory in use.
struct MemoryCard: View {
    let model: AppModel
    let breakdown: MemoryBreakdown
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Entry: Identifiable {
        let id: String
        let title: String
        var line: String?
        var lineLimit = 1
        let bytes: UInt64
        let share: Double
        let color: Color
        var paused = false
        var act: Act?
    }

    /// Less than this squeezed out is not worth a line.
    private static let leastSqueezed: UInt64 = 536_870_912

    private struct Act {
        let label: String
        var filled = false
        let help: String
        let perform: () -> Void
    }

    var body: some View {
        let entries = entries
        let acts = entries.contains { $0.act != nil }
        VStack(alignment: .leading, spacing: Lun.space3) {
            GeometryReader { proxy in
                // A 2 point gap of the card's own colour keeps neighbours apart without an outline.
                HStack(spacing: 2) {
                    ForEach(entries) { entry in
                        Rectangle()
                            .fill(entry.color)
                            .opacity(entry.paused ? 0.45 : 1)
                            .frame(width: max(2, proxy.size.width * entry.share - 2))
                            .help("\(entry.title) · \(Format.bytes(entry.bytes))")
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 14)
            .background(Lun.wash)
            .clipShape(Capsule())
            VStack(spacing: 10) {
                ForEach(entries) { entry in
                    HStack(spacing: Lun.space2) {
                        HStack(alignment: .firstTextBaseline, spacing: Lun.space2) {
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(entry.color)
                                .opacity(entry.paused ? 0.45 : 1)
                                .frame(width: 8, height: 8)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                            RowText(title: entry.title, line: entry.line, lineLimit: entry.lineLimit)
                        }
                        // The sizes and the buttons are columns of their own, so both line up down the card.
                        Text(Format.bytes(entry.bytes))
                            .font(Lun.callout)
                            .foregroundStyle(Lun.muted)
                            .monospacedDigit()
                            .fixedSize()
                            .frame(width: 50, alignment: .trailing)
                        if acts {
                            // A row with nothing to do keeps the column, or its size would slide to the edge.
                            ZStack(alignment: .trailing) {
                                Color.clear.frame(height: 0)
                                if let act = entry.act {
                                    Button(act.label, action: act.perform)
                                        .buttonStyle(LunButtonStyle(kind: act.filled ? .filled : .tinted, small: true))
                                        .fixedSize()
                                        .help(act.help)
                                }
                            }
                            .frame(minWidth: 64, alignment: .trailing)
                        }
                    }
                }
            }
            // The rows count what each holds in all; this is the part of it that is not in memory just now,
            // and why they add up to more than is in use.
            if breakdown.squeezed >= Self.leastSqueezed {
                Text("\(Format.bytes(breakdown.squeezed)) of this is compressed or swapped out")
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .monospacedDigit()
                    .help("macOS compresses memory that has not been used for a while and moves some of it to disk")
            }
        }
        .padding(.vertical, Lun.space3)
        .padding(.horizontal, Lun.space4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lunCard()
        .animation(reduceMotion ? nil : Lun.glide, value: breakdown.shares)
    }

    private var entries: [Entry] {
        let colors = HolderColours.assign(breakdown.holders)
        var entries = zip(breakdown.holders, zip(breakdown.shares, colors)).map { holder, rest in
            var entry = Entry(id: holder.id, title: holder.title, bytes: holder.bytes, share: rest.0, color: rest.1)
            if holder.id == MemoryHolder.leftoversID {
                idle(&entry, holder.workloads)
            } else if holder.id == MemoryHolder.smallWorkID {
                several(&entry, holder.workloads)
            } else if let workload = holder.workloads.first {
                work(&entry, workload)
            } else if holder.kind == .simulator, let simulator = model.snapshot?.cause(holder.id) {
                entry.line = model.shuttingDown.contains(holder.id) ? "Shutting down" : simulator.simulatorLine
                if !model.shuttingDown.contains(holder.id) {
                    entry.act = Act(label: "Shut down", help: "Shut the Simulator Down; What Is Installed in It Stays") {
                        model.shutDown(simulator)
                    }
                }
            }
            return entry
        }
        let small = breakdown.smallApps
        if small.share >= MemoryBreakdown.leastShare {
            entries.append(Entry(id: "apps", title: entries.isEmpty ? "Apps" : "Smaller apps", line: counts(small), lineLimit: 2,
                                 bytes: small.bytes, share: small.share, color: Lun.rest))
        }
        if breakdown.system.share >= MemoryBreakdown.leastShare {
            entries.append(Entry(id: "system", title: "macOS", bytes: breakdown.system.bytes, share: breakdown.system.share,
                                 color: Lun.system))
        }
        return entries
    }

    /// "71 apps, 174 processes": short enough for one line beside a column of buttons.
    private func counts(_ rest: MemoryRest) -> String {
        func count(_ number: Int, _ one: String, _ many: String) -> String? {
            number == 0 ? nil : number == 1 ? "1 \(one)" : "\(number) \(many)"
        }
        return [count(rest.apps, "app", "apps"), count(rest.processes, "process", "processes"),
                count(rest.workloads, "agent", "agents")].compactMap { $0 }.joined(separator: ", ")
    }

    /// One agent's or one checkout's row.
    private func work(_ entry: inout Entry, _ workload: Workload) {
        let paused = model.isPaused(workload)
        entry.paused = paused
        entry.line = workload.summary(pausedFor: model.pausedFor(workload))
        if paused {
            entry.act = Act(label: "Resume", filled: true, help: "Let It Carry On") { model.resume(workload) }
        } else if !workload.leftoverIDs.isEmpty {
            entry.lineLimit = 2
            entry.act = Act(label: "End", help: "End the Dev Server Nothing Is Connected To") { model.endLeftovers(of: [workload]) }
        } else if model.canPause(workload) {
            let help = workload.agentIDs.isEmpty ? "Freeze It Until You Resume" : "Freeze What It Runs; the Agent Keeps Its Place"
            entry.act = Act(label: "Pause", help: help) { model.pause(workload) }
        }
    }

    /// The agents, dev servers and test browsers too small for a row each, as one row.
    private func several(_ entry: inout Entry, _ workloads: [Workload]) {
        entry.line = Workloads.summary(of: workloads)
        entry.lineLimit = 2
        let idle = workloads.filter { !$0.leftoverIDs.isEmpty }
        if !idle.isEmpty {
            entry.act = Act(label: "End", help: "End the Dev Servers Nothing Is Connected To") { model.endLeftovers(of: idle) }
        }
    }

    /// Dev servers left running in several checkouts, as one row.
    private func idle(_ entry: inout Entry, _ workloads: [Workload]) {
        var projects: [String] = []
        for workload in workloads where !projects.contains(workload.project) { projects.append(workload.project) }
        let names = projects.count > 2 ? "\(projects[0]) and \(projects.count - 1) more" : projects.joined(separator: ", ")
        let quiet = workloads.map(\.quietFor).min() ?? 0
        entry.line = "Idle for \(Format.minutes(quiet)) · \(names)"
        entry.act = Act(label: "End", help: "End These Dev Servers") { model.endLeftovers(of: workloads) }
    }
}

/// Gives each holder one of the four series colours and lets it keep it. An app asks for the colour nearest
/// its icon; if a bigger holder already has that one, it takes the next free colour in the fixed order.
@MainActor
enum HolderColours {
    private static var assigned: [String: Int] = [:]
    private static var iconHues: [String: Double] = [:]
    /// The hues of `Lun.series`, in degrees.
    private static let hues: [Double] = [215, 154, 261, 342]

    static func assign(_ holders: [MemoryHolder]) -> [Color] {
        var used = Set<Int>()
        return holders.map { holder in
            var index = assigned[holder.id] ?? preferred(holder)
            if used.contains(index) { index = hues.indices.first { !used.contains($0) } ?? index }
            used.insert(index)
            assigned[holder.id] = index
            return Lun.series[index % Lun.series.count]
        }
    }

    private static func preferred(_ holder: MemoryHolder) -> Int {
        if let path = holder.appPath, let hue = iconHue(path) {
            func distance(_ index: Int) -> Double {
                let d = abs(hues[index] - hue)
                return min(d, 360 - d)
            }
            return hues.indices.min { distance($0) < distance($1) } ?? 0
        }
        // An agent's work has no icon to go by: a colour that is at least the same every time.
        return Int(holder.id.utf8.reduce(UInt32(0)) { ($0 &* 31) &+ UInt32($1) } % UInt32(hues.count))
    }

    /// The hue most of the icon's coloured pixels share, or nil for an icon that is mostly grey.
    private static func iconHue(_ path: String) -> Double? {
        if let known = iconHues[path] { return known < 0 ? nil : known }
        let hue = measureHue(of: NSWorkspace.shared.icon(forFile: path))
        iconHues[path] = hue ?? -1
        return hue
    }

    private static func measureHue(of icon: NSImage) -> Double? {
        let size = 32
        var rect = CGRect(x: 0, y: 0, width: size, height: size)
        guard let image = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: rect)
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: size * size * 4)
        var bins = [Double](repeating: 0, count: 12)
        var coloured = 0
        for index in 0..<(size * size) {
            let alpha = Double(pixels[index * 4 + 3]) / 255
            guard alpha > 0.5 else { continue }
            let r = Double(pixels[index * 4]) / 255 / alpha
            let g = Double(pixels[index * 4 + 1]) / 255 / alpha
            let b = Double(pixels[index * 4 + 2]) / 255 / alpha
            let high = max(r, g, b), delta = high - min(r, g, b)
            // Grey, white and black say nothing about the icon's colour.
            guard high > 0.2, delta / high > 0.3 else { continue }
            var hue = high == r ? (g - b) / delta : high == g ? 2 + (b - r) / delta : 4 + (r - g) / delta
            hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
            bins[Int(hue / 30) % 12] += delta
            coloured += 1
        }
        guard coloured * 20 >= size * size, let top = bins.indices.max(by: { bins[$0] < bins[$1] }) else { return nil }
        return Double(top) * 30 + 15
    }
}
