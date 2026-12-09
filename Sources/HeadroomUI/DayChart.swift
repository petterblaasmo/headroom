import HeadroomCore
import SwiftUI

/// Memory through the day as one line, with the time the Mac was slow lit behind it.
struct DayChart: View {
    let line: [[DayPoint]]
    let moments: [SlowMoment]
    let now: Date
    /// Share of memory in use right now, where the line ends.
    let nowValue: Double
    let slowSince: Date?
    let ask: (SlowMoment) -> Void
    @State private var hover: DayPoint?

    private let plotHeight: CGFloat = 64
    private static let hour: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH"
        return formatter
    }()
    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    /// A line needs two points; before that there is nothing to draw.
    static func hasEnough(_ line: [[DayPoint]]) -> Bool {
        line.map(\.count).reduce(0, +) >= 2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Memory in use")
                Spacer()
                Text(readout).monospacedDigit()
            }
            .font(Lun.subheadline)
            .foregroundStyle(Lun.muted)
            GeometryReader { proxy in
                let scale = Scale(runs: runs, moments: moments, now: now, width: proxy.size.width, height: plotHeight)
                ZStack(alignment: .topLeading) {
                    bands(scale)
                    ForEach(Array(runs.enumerated()), id: \.offset) { _, run in
                        Path { path in
                            path.addLines(run.map { CGPoint(x: scale.x($0.at), y: scale.y($0.memoryUsed)) })
                        }
                        .stroke(Lun.ink, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                    }
                    if let hover {
                        Rectangle().fill(Lun.hairline)
                            .frame(width: 1, height: plotHeight)
                            .offset(x: scale.x(hover.at))
                        dot(at: hover, scale, halo: false)
                    } else {
                        dot(at: DayPoint(at: now, memoryUsed: nowValue), scale, halo: true)
                    }
                    Hairline().offset(y: plotHeight)
                    labels(scale).offset(y: plotHeight + Lun.space1)
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location): hover = scale.nearest(to: location.x, in: runs)
                    case .ended: hover = nil
                    }
                }
            }
            .frame(height: plotHeight + Lun.space1 + 14)
        }
    }

    /// The recorded line, carried on to this moment so it ends at "now" and not at the last full minute.
    private var runs: [[DayPoint]] {
        var runs = line
        let live = DayPoint(at: now, memoryUsed: nowValue)
        if let last = runs.last?.last, now.timeIntervalSince(last.at) <= 900 {
            if now > last.at { runs[runs.count - 1].append(live) }
        } else {
            runs.append([live])
        }
        return runs
    }

    private var readout: String {
        if let hover { return "\(Self.time.string(from: hover.at)) · \(Format.percent(hover.memoryUsed))" }
        return "\(Format.percent(nowValue)) now"
    }

    private struct Band: Identifiable {
        let start: Date
        let end: Date
        let moment: SlowMoment?
        var id: Date { start }
    }

    @ViewBuilder private func bands(_ scale: Scale) -> some View {
        // A slowdown that is still going is drawn up to this second; the history only knows its finished minutes.
        let finished = moments.filter { slowSince == nil || !$0.ongoing }.map { Band(start: $0.start, end: $0.end, moment: $0) }
        let all = finished + (slowSince.map { [Band(start: $0, end: now, moment: nil)] } ?? [])
        ForEach(all) { band in
            let width = max(4, scale.x(band.end) - scale.x(band.start))
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Lun.slow.opacity(0.3))
                .frame(width: width, height: plotHeight)
                .offset(x: min(scale.x(band.start), scale.width - width))
                .help(help(band))
                .onTapGesture { if let moment = band.moment { ask(moment) } }
        }
    }

    private func help(_ band: Band) -> String {
        guard let moment = band.moment else { return "Slow now" }
        return "\(Self.time.string(from: moment.start)), \(Format.minutes(moment.duration)): \(moment.reason ?? moment.cause)"
    }

    private func dot(at point: DayPoint, _ scale: Scale, halo: Bool) -> some View {
        ZStack {
            if halo { Circle().fill(Lun.ink.opacity(0.12)).frame(width: 14, height: 14) }
            Circle().fill(Lun.ink).frame(width: 7, height: 7)
        }
        .frame(width: 14, height: 14)
        .offset(x: scale.x(point.at) - 7, y: scale.y(point.memoryUsed) - 7)
        .allowsHitTesting(false)
    }

    private func labels(_ scale: Scale) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(scale.hours, id: \.self) { hour in
                Text(Self.hour.string(from: hour))
                    .fixedSize()
                    .offset(x: scale.x(hour))
            }
            Text("now").frame(width: scale.width, alignment: .trailing)
        }
        .font(Lun.subheadline)
        .foregroundStyle(Lun.muted)
        .monospacedDigit()
        .allowsHitTesting(false)
    }
}

/// Where a time and a share of memory land in the plot.
private struct Scale {
    let start: Date
    let end: Date
    /// The share of memory at the bottom of the plot. The top is always all of it.
    let floor: Double
    let width: CGFloat
    let height: CGFloat
    /// Room above the line at 100 %, so a full Mac doesn't clip the stroke.
    private let inset: CGFloat = 5

    init(runs: [[DayPoint]], moments: [SlowMoment], now: Date, width: CGFloat, height: CGFloat) {
        let points = runs.flatMap { $0 }
        let first = min(points.first?.at ?? now, moments.first?.start ?? now)
        let onTheHour = Date(timeIntervalSince1970: (first.timeIntervalSince1970 / 3_600).rounded(.down) * 3_600)
        // Never less than an hour across, or the first minutes of a day are one steep cliff.
        start = min(onTheHour, now.addingTimeInterval(-3_600))
        end = now
        let lowest = points.map(\.memoryUsed).min() ?? 0
        // The Mac never runs near empty, so the plot starts a little under the day's lowest point instead of at zero.
        floor = min(0.8, max(0, ((lowest - 0.05) * 10).rounded(.down) / 10))
        self.width = width
        self.height = height
    }

    func x(_ date: Date) -> CGFloat {
        let span = max(end.timeIntervalSince(start), 1)
        return width * min(max(date.timeIntervalSince(start) / span, 0), 1)
    }

    func y(_ share: Double) -> CGFloat {
        let fraction = min(max((share - floor) / (1 - floor), 0), 1)
        return inset + (height - inset) * (1 - fraction)
    }

    /// At most five hour marks, none so close to the right edge that it would run into "now".
    var hours: [Date] {
        let span = end.timeIntervalSince(start) / 3_600
        let step = [1.0, 2, 3, 4, 6, 8].first { span / $0 <= 4 } ?? 12
        return stride(from: start.timeIntervalSince1970, to: end.timeIntervalSince1970, by: step * 3_600)
            .map(Date.init(timeIntervalSince1970:))
            .filter { x($0) < width - 48 }
    }

    func nearest(to position: CGFloat, in runs: [[DayPoint]]) -> DayPoint? {
        runs.flatMap { $0 }.min { abs(x($0.at) - position) < abs(x($1.at) - position) }
    }
}
