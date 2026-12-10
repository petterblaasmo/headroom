import Foundation

/// Maps a working directory to the git checkout it belongs to, by reading `.git` files directly
/// (no `git` subprocess, so it is cheap enough to run on every sample).
final class RepoResolver: @unchecked Sendable {
    private var cache: [String: RepoInfo?] = [:]
    private var pending = Set<String>()
    private var stalled = false
    private let lock = NSLock()
    private let maxWait: TimeInterval
    private let queue = DispatchQueue(label: "headroom.repo-resolver", qos: .utility)
    private let lookup: @Sendable (String) -> RepoInfo?

    /// Reading a repo under ~/Documents blocks for as long as macOS shows its privacy prompt, so lookups run
    /// on a queue and `resolve` waits at most `maxWait` seconds (0: never; the answer shows up on a later call).
    /// After one wait runs out it stops waiting at all, since the queue is stuck behind the prompt.
    init(maxWait: TimeInterval = .infinity, lookup: @escaping @Sendable (String) -> RepoInfo? = RepoResolver.lookup) {
        self.maxWait = maxWait
        self.lookup = lookup
    }

    func resolve(_ path: String) -> RepoInfo? {
        lock.lock()
        if let cached = cache[path] {
            lock.unlock()
            return cached
        }
        let started = pending.insert(path).inserted
        let mayWait = maxWait > 0 && !stalled
        lock.unlock()
        guard started else { return nil }
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            store(lookup(path), for: path)
            done.signal()
        }
        guard mayWait else { return nil }
        let deadline: DispatchTime = maxWait.isFinite ? .now() + maxWait : .distantFuture
        guard done.wait(timeout: deadline) == .success else {
            lock.withLock { stalled = true }
            return nil
        }
        return lock.withLock { cache[path] ?? nil }
    }

    private func store(_ info: RepoInfo?, for path: String) {
        lock.withLock {
            if cache.count > 2_000 { cache.removeAll() }
            // updateValue, because assigning nil would drop the key and forget that the path has no repo.
            cache.updateValue(info, forKey: path)
            pending.remove(path)
        }
    }

    static func lookup(_ path: String) -> RepoInfo? {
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
