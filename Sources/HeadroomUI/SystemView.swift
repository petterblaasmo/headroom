import HeadroomCore
import SwiftUI

/// The Mac's own figures in one place: memory, processor, disk, and what is using the processor right now.
/// Each has its number, the last ten minutes as a line, and the few facts behind it.
struct SystemView: View {
    let model: AppModel

    var body: some View {
        if let snapshot = model.snapshot {
            let system = snapshot.system
            let history = model.systemHistory
            VStack(alignment: .leading, spacing: Lun.space4) {
                VStack(alignment: .leading, spacing: Lun.space1) {
                    Text("This Mac").lunTitle()
                    Text("\(system.cores) cores · \(Format.bytes(system.physicalMemory)) memory · up \(Format.duration(system.uptime)) · \(heat)")
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                        .monospacedDigit()
                }
                .padding(.horizontal, Lun.space4)

                StatCard(name: "Memory", value: "\(gigabytes(system.usedMemory)) of \(gigabytes(system.physicalMemory)) GB",
                         state: pressure(system.pressure), alarming: system.pressure != .normal,
                         line: history.map(\.memoryUsedFraction),
                         parts: [("Apps", system.appMemory, Lun.series[0]), ("Wired", system.wiredMemory, Lun.series[1]),
                                 ("Compressed", system.compressedMemory, Lun.series[2])],
                         whole: system.physicalMemory,
                         facts: [("Swap used", Format.bytes(system.swapUsed)), ("Swapping", Format.rate(system.swapPerSec)),
                                 ("Cached files", Format.bytes(system.cachedFiles))])

                StatCard(name: "Processor", value: Format.percent(system.cpuUser + system.cpuSystem),
                         state: "load \(String(format: "%.1f", system.loadAverage))", alarming: system.loadAverage > Double(system.cores) * 1.5,
                         line: history.map { $0.cpuUser + $0.cpuSystem },
                         parts: [("Apps", UInt64(system.cpuUser * 1_000), Lun.series[0]), ("macOS", UInt64(system.cpuSystem * 1_000), Lun.series[1])],
                         whole: 1_000,
                         facts: [("Apps", Format.percent(system.cpuUser)), ("macOS", Format.percent(system.cpuSystem)),
                                 ("Cores", "\(system.cores)")])

                StatCard(name: "Disk", value: "\(Format.bytes(system.diskFree)) free",
                         state: "of \(Format.bytes(system.diskTotal))", alarming: system.diskFreeFraction < 0.1,
                         line: history.map { min(1, ($0.diskReadPerSec + $0.diskWritePerSec) / peak(history)) },
                         parts: [("Used", system.diskTotal - min(system.diskTotal, system.diskFree), Lun.series[0])],
                         whole: system.diskTotal,
                         facts: [("Reading", Format.rate(system.diskReadPerSec)), ("Writing", Format.rate(system.diskWritePerSec)),
                                 ("Written a day", system.writtenPerDay > 0 ? Format.bytes(UInt64(system.writtenPerDay)) : "–")])

                Busiest(causes: snapshot.causes)
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    private func gigabytes(_ bytes: UInt64) -> String { "\(Int((Double(bytes) / 1_073_741_824).rounded()))" }

    /// The busiest moment of disk traffic in the window, so the line fills its height; never below 1 MB/s.
    private func peak(_ history: [SystemStats]) -> Double {
        max(history.map { $0.diskReadPerSec + $0.diskWritePerSec }.max() ?? 0, 1_048_576)
    }

    private func pressure(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal: "pressure normal"
        case .warning: "pressure high"
        case .critical: "pressure critical"
        }
    }

    private var heat: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "cool"
        case .fair: "warm"
        case .serious: "hot"
        case .critical: "very hot"
        @unknown default: "cool"
        }
    }
}

/// One figure: its name and number, the last ten minutes, what it is made of, and three facts.
private struct StatCard: View {
    let name: String
    let value: String
    let state: String
    let alarming: Bool
    let line: [Double]
    let parts: [(name: String, amount: UInt64, color: Color)]
    let whole: UInt64
    let facts: [(name: String, value: String)]

    /// What the bar's full width stands for: the whole, or the parts together where they add up to more.
    private var scale: Double {
        Double(max(whole, parts.reduce(0) { $0 + $1.amount }, 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space3) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(Lun.calloutLabel).foregroundStyle(Lun.muted)
                    Text(value).font(Lun.title2).monospacedDigit()
                    Text(state).font(Lun.subheadline).foregroundStyle(alarming ? Lun.unsafe : Lun.muted).monospacedDigit()
                }
                Spacer(minLength: Lun.space3)
                Sparkline(values: line)
                    .frame(width: 132, height: 40)
                    .help("The Last Ten Minutes")
            }
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(part.color)
                            .frame(width: max(2, (proxy.size.width - 2 * Double(parts.count)) * Double(part.amount) / scale))
                    }
                    Spacer(minLength: 0)
                }
                .background(Lun.wash, in: RoundedRectangle(cornerRadius: 2))
            }
            .frame(height: 6)
            .clipShape(RoundedRectangle(cornerRadius: 2))
            if parts.count > 1 {
                HStack(spacing: Lun.space3) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        HStack(spacing: Lun.space1) {
                            RoundedRectangle(cornerRadius: 2).fill(part.color).frame(width: 8, height: 8)
                            Text(part.name).font(Lun.subheadline).foregroundStyle(Lun.muted)
                        }
                    }
                }
            }
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(fact.value).font(Lun.body).monospacedDigit()
                        Text(fact.name).font(Lun.subheadline).foregroundStyle(Lun.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, Lun.space3)
        .padding(.horizontal, Lun.space4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lunCard()
    }
}

/// A line over a faint fill, from nothing to all of it. Too few samples draw nothing.
struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { proxy in
            let points = points(in: proxy.size)
            if points.count > 1 {
                Path { path in
                    path.move(to: CGPoint(x: points[0].x, y: proxy.size.height))
                    for point in points { path.addLine(to: point) }
                    path.addLine(to: CGPoint(x: points[points.count - 1].x, y: proxy.size.height))
                    path.closeSubpath()
                }
                .fill(Lun.wash)
                Path { path in
                    path.move(to: points[0])
                    for point in points.dropFirst() { path.addLine(to: point) }
                }
                .stroke(Lun.ink, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            } else {
                Rectangle().fill(Lun.hairline).frame(height: 1).frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        return values.enumerated().map { index, value in
            CGPoint(x: size.width * Double(index) / Double(values.count - 1),
                    y: 1 + (size.height - 2) * (1 - min(max(value, 0), 1)))
        }
    }
}

/// What is using the processor right now, busiest first.
private struct Busiest: View {
    let causes: [Cause]

    var body: some View {
        let busy = causes.filter { $0.cpuPercent >= 1 }.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(4)
        if !busy.isEmpty {
            VStack(alignment: .leading, spacing: Lun.space2) {
                GroupLabel(text: "Using the processor") {
                    Text("100% is one core").font(Lun.callout).foregroundStyle(Lun.muted)
                }
                RowGroup(data: Array(busy)) { cause in
                    HStack(spacing: Lun.space3) {
                        RowText(title: cause.title, line: cause.detail.isEmpty ? nil : cause.detail)
                        Spacer(minLength: 0)
                        Text(Format.cpu(cause.cpuPercent)).font(Lun.callout).foregroundStyle(Lun.muted).monospacedDigit()
                        Text(Format.bytes(cause.footprint)).font(Lun.callout).foregroundStyle(Lun.muted).monospacedDigit()
                            .frame(width: 56, alignment: .trailing)
                    }
                    .lunRow()
                }
            }
        }
    }
}
