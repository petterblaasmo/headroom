import Foundation

/// Settings shared by the app and the CLI (the hook runs as the CLI, so UserDefaults won't do).
public struct HeadroomSettings: Codable, Sendable, Equatable {
    public var gateEnabled = true
    /// Heavy builds allowed at once. Two fits a 24 GB Mac doing cold Swift builds.
    public var maxConcurrentBuilds = 2
    /// Test runs and type checks allowed at once. Nil means two.
    public var maxConcurrentChecks: Int?
    /// How long the gate holds an agent's build before giving up and telling it why.
    public var maxWaitSeconds = 480
    /// Folders whose git repos the disk janitor looks at. Nil means ~/Developer and the like, plus
    /// wherever the repos behind T3 Code's worktrees live. Optional so older settings files still decode.
    public var scanRoots: [String]?
    /// Whether Headroom pauses agents' builds by itself when memory runs short. Nil means yes.
    /// Optional so older settings files still decode.
    public var autoRelief: Bool?
    /// Whether Headroom removes what a daily scan marks safe without asking. Nil means no: only the person
    /// turns this on, after seeing what the first run takes. Optional so older settings files still decode.
    public var autoClean: Bool?
    /// The longest Headroom keeps an agent's work frozen, in seconds. Nil means five minutes.
    public var longestPauseSeconds: Int?
    /// Projects Headroom never holds in line and never pauses, by name: "my-app".
    public var exempt: [String]?
    /// Whether Headroom ends dev servers nothing has used for a long while. Nil means no: ending is not
    /// undone, so only the person turns it on.
    public var autoEndServers: Bool?
    /// How long a server must have gone unused before that, in seconds. Nil means two hours.
    public var endServersAfterSeconds: Int?
    /// Whether Headroom shuts down simulators nothing has been done in for a long while. Nil means no.
    public var autoShutSimulators: Bool?
    /// How long a simulator must have gone unused before that, in seconds. Nil means four hours.
    public var shutSimulatorsAfterSeconds: Int?

    /// How a cool Mac is weighed against quick builds. Nil means balanced.
    public var heatMode: HeatMode?

    public init() {}

    public static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Headroom", isDirectory: true)
    }

    static var file: URL { directory.appendingPathComponent("settings.json") }

    public static func load() -> HeadroomSettings {
        guard let data = try? Data(contentsOf: file),
              let settings = try? JSONDecoder().decode(HeadroomSettings.self, from: data) else { return HeadroomSettings() }
        return settings
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.file, options: .atomic)
    }

    public var checksAtOnce: Int { maxConcurrentChecks ?? 2 }
    /// Checks are short, and an agent runs them all day, so the wait for one is too.
    public static let longestCheckWait: TimeInterval = 120
    public func longestWait(_ lane: BuildGate.Lane) -> TimeInterval {
        lane == .check ? min(Self.longestCheckWait, TimeInterval(maxWaitSeconds)) : TimeInterval(maxWaitSeconds)
    }
    public func atOnce(_ lane: BuildGate.Lane) -> Int { lane == .check ? checksAtOnce : maxConcurrentBuilds }
    public var heat: HeatMode { heatMode ?? .balanced }
    public var stepsIn: Bool { autoRelief ?? true }
    public var cleansUp: Bool { autoClean ?? false }
    public var endsServers: Bool { autoEndServers ?? false }
    public var endServersAfter: TimeInterval { TimeInterval(endServersAfterSeconds ?? 7_200) }
    public var shutsSimulators: Bool { autoShutSimulators ?? false }
    public var shutSimulatorsAfter: TimeInterval { TimeInterval(shutSimulatorsAfterSeconds ?? 14_400) }
    public var longestPause: TimeInterval { TimeInterval(longestPauseSeconds ?? 300) }

    public func leavesAlone(_ project: String) -> Bool { exempt?.contains(project) ?? false }

    public mutating func leaveAlone(_ project: String, _ alone: Bool) {
        var projects = (exempt ?? []).filter { $0 != project }
        if alone { projects.append(project) }
        exempt = projects.isEmpty ? nil : projects.sorted()
    }

    /// The project in a title such as "my-app · feat/search".
    public static func project(in title: String) -> String {
        title.components(separatedBy: " · ").first ?? title
    }

    public var thresholds: Thresholds {
        var thresholds = Thresholds()
        thresholds.maxConcurrentBuilds = maxConcurrentBuilds
        return thresholds
    }
}
