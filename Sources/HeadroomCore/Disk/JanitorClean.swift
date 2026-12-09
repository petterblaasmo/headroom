import Foundation

public struct CleanOutcome: Codable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var succeeded: Bool
    public var message: String?
}

public struct CleanResult: Codable, Sendable {
    public var outcomes: [CleanOutcome]
    /// Measured from the volume's free space, so it includes what other apps did meanwhile.
    public var freedBytes: Int64

    public var failures: [CleanOutcome] { outcomes.filter { !$0.succeeded } }
}

extension Janitor {
    /// Cleans the given items. Every step is checked again first: the folder must still be what the
    /// scan saw, unused, and (for build output) ignored and untracked by git. Worktrees go through
    /// `git worktree remove` without `--force`, so git itself refuses if anything uncommitted is there.
    public static func clean(_ items: [CleanupItem],
                             progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) -> CleanResult {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let live = LiveFolders.current(home: home)
        let before = Sys.diskSpace().free
        var outcomes: [CleanOutcome] = []
        for (index, item) in items.enumerated() {
            progress(index, items.count)
            var failure: String?
            if item.safety == .keep {
                failure = "In use."
            } else {
                for step in item.steps {
                    if let error = perform(step, home: home, live: live) {
                        failure = error
                        break
                    }
                }
            }
            outcomes.append(CleanOutcome(id: item.id, title: item.title, succeeded: failure == nil, message: failure))
        }
        progress(items.count, items.count)
        let after = Sys.diskSpace().free
        return CleanResult(outcomes: outcomes, freedBytes: Int64(after) - Int64(before))
    }

    /// Runs one step. Returns why it was refused or failed, or nil on success.
    static func perform(_ step: CleanupStep, home: String, live: LiveFolders) -> String? {
        let fileManager = FileManager.default
        switch step {
        case let .deleteBuildOutput(checkout, path):
            if let refusal = refuseBuildOutput(checkout: checkout, path: path, live: live) { return refusal }
            guard fileManager.fileExists(atPath: path) else { return nil }
            return remove(path)

        case let .removeWorktree(repo, path):
            guard fileManager.fileExists(atPath: path) else { return nil }
            if live.contains(path) { return "A process started working in it." }
            guard let git = Subprocess.locate("git") else { return "git not found." }
            let result = Subprocess.run(git, ["worktree", "remove", path], in: repo, timeout: 600)
            return result.succeeded ? nil : (result.error.isEmpty ? "git worktree remove failed." : result.error)

        case let .deleteCache(path):
            guard isAllowedCache(path, home: home) else { return "Not a folder Headroom cleans." }
            guard fileManager.fileExists(atPath: path) else { return nil }
            if isSymlink(path) { return "It is a symbolic link." }
            return remove(path)

        case let .simulator(action, udid):
            guard ["delete", "erase"].contains(action), UUID(uuidString: udid) != nil else { return "Unknown simulator step." }
            let result = Subprocess.run("/usr/bin/xcrun", ["simctl", action, udid], timeout: 300)
            return result.succeeded ? nil : (result.error.isEmpty ? "simctl \(action) failed." : result.error)
        }
    }

    static func refuseBuildOutput(checkout: String, path: String, live: LiveFolders) -> String? {
        let name = (path as NSString).lastPathComponent
        guard path.hasPrefix(checkout + "/"), !path.contains("/../"), buildOutputNames.contains(name) else {
            return "Not a build folder."
        }
        if isSymlink(path) { return "It is a symbolic link." }
        if live.contains(checkout) { return "A process started working in this checkout." }
        guard let git = Subprocess.locate("git") else { return "git not found." }
        let relative = String(path.dropFirst(checkout.count + 1))
        guard Subprocess.run(git, ["check-ignore", "--quiet", "--", relative], in: checkout).succeeded else {
            return "git no longer ignores it."
        }
        let tracked = Subprocess.run(git, ["ls-files", "--", relative], in: checkout)
        guard tracked.succeeded, tracked.output.isEmpty else { return "It contains files git tracks." }
        return nil
    }

    /// Only the caches the scan knows about, and the folders inside DerivedData and device support.
    static func isAllowedCache(_ path: String, home: String) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard standardized == path else { return false }
        if knownCaches(home: home).contains(where: { $0.path == path }) { return true }
        let parent = (path as NSString).deletingLastPathComponent
        if parent == "\(home)/Library/Caches", isUpdaterCache(path) { return true }
        let xcode = "\(home)/Library/Developer/Xcode"
        let parents = ["\(xcode)/DerivedData"] + ["iOS", "watchOS", "tvOS", "visionOS"].map { "\(xcode)/\($0) DeviceSupport" }
        return parents.contains(parent)
    }

    static func isSymlink(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeSymbolicLink
    }

    private static func remove(_ path: String) -> String? {
        do {
            try FileManager.default.removeItem(atPath: path)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
