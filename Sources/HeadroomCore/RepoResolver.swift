import Foundation

/// Maps a working directory to the git checkout it belongs to, by reading `.git` files directly
/// (no `git` subprocess, so it is cheap enough to run on every sample).
final class RepoResolver: @unchecked Sendable {
    private var cache: [String: RepoInfo?] = [:]
    private var pending = Set<String>()
    private let lock = NSLock()
    private let inBackground: Bool
    private let queue = DispatchQueue(label: "headroom.repo-resolver", qos: .utility)

    /// With `inBackground`, lookups never block the caller: reading a repo under ~/Documents waits for as long
    /// as macOS shows its privacy prompt, and the menu bar app must keep sampling meanwhile. A path's first
    /// lookup then returns nil and the answer shows up on a later sample.
    init(inBackground: Bool = false) {
        self.inBackground = inBackground
    }

    func resolve(_ path: String) -> RepoInfo? {
        lock.lock()
        if let cached = cache[path] {
            lock.unlock()
            return cached
        }
        guard inBackground else {
            lock.unlock()
            let info = Self.lookup(path)
            store(info, for: path)
            return info
        }
        let started = pending.insert(path).inserted
        lock.unlock()
        if started {
            queue.async { [self] in store(Self.lookup(path), for: path) }
        }
        return nil
    }

    private func store(_ info: RepoInfo?, for path: String) {
        lock.withLock {
            if cache.count > 2_000 { cache.removeAll() }
            // updateValue, because assigning nil would drop the key and forget that the path has no repo.
            cache.updateValue(info, forKey: path)
            pending.remove(path)
        }
    }

    private static func lookup(_ path: String) -> RepoInfo? {
        let fileManager = FileManager.default
        var directory = URL(fileURLWithPath: path).standardizedFileURL
        for _ in 0..<32 {
            let dotGit = directory.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) {
                return Self.info(root: directory.path, dotGit: dotGit, isDirectory: isDirectory.boolValue)
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { break }
            directory = parent
        }
        return nil
    }

    static func info(root: String, dotGit: URL, isDirectory: Bool) -> RepoInfo {
        var gitDir = dotGit
        if !isDirectory,
           let contents = try? String(contentsOf: dotGit, encoding: .utf8),
           let line = contents.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) {
            let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            gitDir = URL(fileURLWithPath: target, relativeTo: URL(fileURLWithPath: root)).standardizedFileURL
        }
        return RepoInfo(root: root, project: project(root: root, gitDir: gitDir, isWorktree: !isDirectory),
                        branch: branch(gitDir: gitDir), isWorktree: !isDirectory)
    }

    static func project(root: String, gitDir: URL, isWorktree: Bool) -> String {
        // T3 Code lays worktrees out as ~/.t3/worktrees/<project>/<worktree>.
        let parts = root.split(separator: "/")
        if let index = parts.firstIndex(of: "worktrees"), index > 0, parts[index - 1] == ".t3", index + 1 < parts.count {
            return String(parts[index + 1])
        }
        if isWorktree {
            // <repo>/.git/worktrees/<name> -> <repo>
            let repo = gitDir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            return repo.lastPathComponent
        }
        return (root as NSString).lastPathComponent
    }

    static func branch(gitDir: URL) -> String? {
        guard let head = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8) else { return nil }
        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("ref: refs/heads/") { return String(trimmed.dropFirst("ref: refs/heads/".count)) }
        return trimmed.isEmpty ? nil : String(trimmed.prefix(8))
    }
}
