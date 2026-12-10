import Foundation

/// Adds or removes Headroom's PreToolUse hook in a Claude Code settings.json, leaving everything else as it was.
public enum HookInstaller {
    public static let marker = "headroom gate"

    /// Fails open: if Headroom is gone, the hook exits 0 and the build runs.
    public static func command(cli: String) -> String {
        "H=\"\(cli)\"; [ -x \"$H\" ] && exec \"$H\" gate || exit 0 # \(marker)"
    }

    public static func settingsFile() -> URL {
        let environment = ProcessInfo.processInfo.environment
        let base = environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        // Write through symlinks (settings.json is often linked into a dotfiles repo).
        return base.appendingPathComponent("settings.json").resolvingSymlinksInPath()
    }

    public static func isInstalled(in settings: OrderedJSON) -> Bool {
        groups(in: settings).contains { group in
            hooks(of: group).contains { hook in hook["command"].flatMap(\.stringValue)?.contains(marker) == true }
        }
    }

    /// Returns `settings` with the hook added (once), timing out after `timeout` seconds.
    public static func installing(into settings: OrderedJSON, cli: String, timeout: Int) -> OrderedJSON {
        var settings = removing(from: settings)
        let hook = OrderedJSON.object([
            ("type", .string("command")),
            ("command", .string(command(cli: cli))),
            ("timeout", .number(String(timeout))),
        ])
        let group = OrderedJSON.object([("matcher", .string("Bash")), ("hooks", .array([hook]))])
        var hooksObject = settings["hooks"] ?? .object([])
        var preToolUse = hooksObject["PreToolUse"]?.arrayValue ?? []
        preToolUse.append(group)
        hooksObject["PreToolUse"] = .array(preToolUse)
        settings["hooks"] = hooksObject
        return settings
    }

    public static func removing(from settings: OrderedJSON) -> OrderedJSON {
        guard var hooksObject = settings["hooks"], let preToolUse = hooksObject["PreToolUse"]?.arrayValue else { return settings }
        let kept = preToolUse.compactMap { group -> OrderedJSON? in
            let remaining = hooks(of: group).filter { hook in hook["command"].flatMap(\.stringValue)?.contains(marker) != true }
            if remaining.isEmpty { return nil }
            var group = group
            group["hooks"] = .array(remaining)
            return group
        }
        var settings = settings
        hooksObject["PreToolUse"] = kept.isEmpty ? nil : .array(kept)
        settings["hooks"] = hooksObject
        return settings
    }

    public static func install(cli: String, timeout: Int) throws -> URL {
        try update { installing(into: $0, cli: cli, timeout: timeout) }
    }

    public static func uninstall() throws -> URL {
        try update { removing(from: $0) }
    }

    private static func update(_ change: (OrderedJSON) -> OrderedJSON) throws -> URL {
        let file = settingsFile()
        let original = (try? String(contentsOf: file, encoding: .utf8)) ?? "{}"
        let updated = change(try OrderedJSON.parse(original)).serialized() + "\n"
        guard updated != original else { return file }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: file.path) {
            try original.write(to: file.appendingPathExtension("headroom-backup"), atomically: true, encoding: .utf8)
        }
        try updated.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private static func groups(in settings: OrderedJSON) -> [OrderedJSON] {
        settings["hooks"]?["PreToolUse"]?.arrayValue ?? []
    }

    private static func hooks(of group: OrderedJSON) -> [OrderedJSON] {
        group["hooks"]?.arrayValue ?? []
    }
}

extension OrderedJSON {
    var arrayValue: [OrderedJSON]? {
        if case let .array(items) = self { return items }
        return nil
    }

    var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }
}
