import Foundation

/// Settings shared by the app and the CLI (the hook runs as the CLI, so UserDefaults won't do).
public struct HeadroomSettings: Codable, Sendable, Equatable {
    public var gateEnabled = true
    /// Heavy builds allowed at once. Two fits a 24 GB Mac doing cold Swift builds.
    public var maxConcurrentBuilds = 2
    /// How long the gate holds an agent's build before giving up and telling it why.
    public var maxWaitSeconds = 480
    /// Folders whose git repos the disk janitor looks at. Nil means ~/Developer and the like, plus
    /// wherever the repos behind T3 Code's worktrees live. Optional so older settings files still decode.
    public var scanRoots: [String]?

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

    public var thresholds: Thresholds {
        var thresholds = Thresholds()
        thresholds.maxConcurrentBuilds = maxConcurrentBuilds
        return thresholds
    }
}
