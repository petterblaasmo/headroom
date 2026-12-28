import Foundation

/// Something that draws power: a checkout's work, an app, a simulator.
public struct HeatSource: Sendable, Equatable, Identifiable {
    /// The workload's or the cause's own id.
    public var id: String
    public var title: String
    public var watts: Double

    public init(id: String, title: String, watts: Double) {
        self.id = id
        self.title = title
        self.watts = watts
    }
}

extension HeatSource {
    /// The same sources averaged over several samples, the most first. One sample jumps about: a compiler lives
    /// for seconds.
    public static func averaged(_ snapshots: [Snapshot]) -> [HeatSource] {
        var sums: [String: HeatSource] = [:]
        for source in snapshots.flatMap({ $0.heatSources() }) {
            sums[source.id, default: HeatSource(id: source.id, title: source.title, watts: 0)].watts += source.watts / Double(snapshots.count)
        }
        return sums.values.sorted { ($0.watts, $0.id) > ($1.watts, $1.id) }
    }
}

/// How hot a day has been: the figures to judge Headroom by.
public struct HeatDay: Sendable, Equatable {
    /// From this many °C, averaged over a minute, the Mac counts as hot.
    public static let hotAt = Cooling.Tuning().hotAt
    public var averageWatts: Double
    public var hotSeconds: TimeInterval
    /// Minutes with a reading; the Mac was asleep, or Headroom not running, for the rest.
    public var minutes: Int

    /// Nil when nothing was measured.
    public init?(_ rows: [MinuteRow]) {
        let watts = rows.compactMap(\.watts)
        guard !watts.isEmpty else { return nil }
        averageWatts = watts.reduce(0, +) / Double(watts.count)
        hotSeconds = Double(rows.filter { ($0.temperature ?? 0) >= Self.hotAt }.count) * 60
        minutes = watts.count
    }

    /// "48 W on average · hot for 2 h 10 min".
    public var line: String {
        "\(Format.watts(averageWatts)) on average · " + (hotSeconds > 0 ? "hot for \(Format.minutes(hotSeconds))" : "never hot")
    }
}

/// One minute on the power chart.
public struct PowerPoint: Sendable, Equatable, Identifiable {
    public var at: Date
    public var watts: Double
    public var id: Date { at }

    public init(at: Date, watts: Double) {
        self.at = at
        self.watts = watts
    }
}

extension Snapshot {
    /// Everything that draws power and can be named, the most first. macOS's own processes are not among them:
    /// what they draw is not told to an ordinary app, so it is only known as part of what is left over.
    public func heatSources() -> [HeatSource] {
        let working = Set(workloads.flatMap(\.causeIDs))
        let work = workloads.map { HeatSource(id: $0.id, title: $0.title, watts: $0.watts) }
        let others = causes.filter { !working.contains($0.id) && $0.kind != .system }
            .map { HeatSource(id: $0.id, title: $0.title, watts: $0.watts) }
        return (work + others).filter { $0.watts > 0 }.sorted { ($0.watts, $0.id) > ($1.watts, $1.id) }
    }

    /// The watts nobody above accounts for: macOS, the screen, memory, the graphics cores, and processes that
    /// came and went between two samples. Nil when the Mac does not say what it draws.
    public var unnamedWatts: Double? {
        system.watts.map { max(0, $0 - heatSources().reduce(0) { $0 + $1.watts }) }
    }
}

extension SystemStats {
    /// "61 W · 93 °C · fans 65%", with whatever the Mac can tell.
    public var heatLine: String? {
        let parts = [watts.map(Format.watts), temperature.map(Format.temperature), fan.map { "fans \(Format.percent($0))" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension Format {
    /// "61 W", "0.4 W".
    public static func watts(_ value: Double) -> String {
        value >= 9.95 || value < 0.05 ? String(format: "%.0f W", value) : String(format: "%.1f W", value)
    }

    public static func temperature(_ value: Double) -> String { String(format: "%.0f °C", value) }
}
