import Foundation

/// A stretch of minutes when the Mac was short of memory, found in the minute history.
public struct SlowMoment: Sendable, Equatable, Identifiable {
    public var start: Date
    /// The end of the last slow minute.
    public var end: Date
    public var ongoing: Bool
    /// What the rules saw most often, e.g. "3 builds running at once" or "Figma holds 7.5 GB".
    public var cause: String
    /// Claude's one-line reason, when it was asked during the moment.
    public var reason: String?

    public var id: Date { start }
    public var duration: TimeInterval { end.timeIntervalSince(start) }

    public init(start: Date, end: Date, ongoing: Bool, cause: String, reason: String? = nil) {
        self.start = start
        self.end = end
        self.ongoing = ongoing
        self.cause = cause
        self.reason = reason
    }
}

/// Claude's headline for a slowdown, saved when it was asked so the timeline can show it later.
public struct MomentReason: Sendable, Equatable {
    public var at: Date
    public var text: String

    public init(at: Date, text: String) {
        self.at = at
        self.text = text
    }
}

public enum SlowMoments {
    /// Minutes apart that still count as one slowdown: two calm minutes in the middle don't split it.
    public static let maxGap: TimeInterval = 180

    /// Memory pressure, or heavy swapping before macOS calls it pressure, is what makes this Mac lag.
    public static func isSlow(_ row: MinuteRow) -> Bool {
        row.pressure >= 1 || row.swapMBps >= 20
    }

    /// The live test over the last minute of samples: memory pressure for at least half of it,
    /// or swapping at 20 MB/s on average.
    public static func isSlow(window: [SystemStats]) -> Bool {
        guard !window.isEmpty else { return false }
        let pressured = window.filter { $0.pressure != .normal }.count
        let swap = window.map(\.swapPerSec).reduce(0, +) / Double(window.count)
        return pressured * 2 >= window.count || swap >= 20 * 1_048_576
    }

    /// Joins slow minutes into moments and drops single slow minutes, which are blips rather than lag.
    public static func detect(_ rows: [MinuteRow], reasons: [MomentReason] = [], now: Date = Date(),
                              minimumMinutes: Int = 2) -> [SlowMoment] {
        var groups: [[MinuteRow]] = []
        for row in rows.sorted(by: { $0.minute < $1.minute }) where isSlow(row) {
            if let last = groups.last?.last, row.minute.timeIntervalSince(last.minute) <= maxGap {
                groups[groups.count - 1].append(row)
            } else {
                groups.append([row])
            }
        }
        return groups.filter { $0.count >= minimumMinutes }.map { group in
            let start = group[0].minute
            let end = group[group.count - 1].minute.addingTimeInterval(60)
            // The app asks Claude about a minute into a slowdown, before that minute is written.
            let reason = reasons.last { $0.at >= start.addingTimeInterval(-maxGap) && $0.at <= end.addingTimeInterval(60) }
            return SlowMoment(start: start, end: end, ongoing: now.timeIntervalSince(end) < 120,
                              cause: cause(of: group), reason: reason?.text)
        }
    }

    /// The finding seen most often, preferring causes (builds, a memory hog, a stuck process) over symptoms
    /// (low memory, swapping), and ignoring disk findings that don't make the Mac lag.
    static func cause(of rows: [MinuteRow]) -> String {
        let titles = rows.flatMap(\.findings).filter { !$0.hasPrefix("Only ") && !$0.hasSuffix("written to the SSD") }
        let causes = titles.filter { $0.hasSuffix("builds running at once") || $0.contains(" holds ") || $0.contains(" is stuck at ") }
        // Numbers drift from minute to minute ("holds 7.5 GB", then "7.4 GB"), so group without them.
        var order: [String] = []
        var counts: [String: (count: Int, latest: String)] = [:]
        for title in causes.isEmpty ? titles : causes {
            let key = String(title.filter { !$0.isNumber && $0 != "." })
            if counts[key] == nil { order.append(key) }
            counts[key] = ((counts[key]?.count ?? 0) + 1, title)
        }
        var best: (count: Int, latest: String)?
        for key in order where counts[key]!.count > (best?.count ?? 0) { best = counts[key] }
        return best?.latest ?? "Memory ran low"
    }
}

extension Format {
    /// "6 min", "1 h 20 min".
    public static func minutes(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int((interval / 60).rounded()))
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
