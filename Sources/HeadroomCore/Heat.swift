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
