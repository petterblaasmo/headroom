import Foundation

/// Which checkouts have a T3 Code agent in the middle of a turn, from T3 Code's own command line tool. An agent
/// that is working is likely waiting on its build, so freezing that build stalls the person's work as well; an
/// agent that has finished is not waiting on anything. Asking the agent itself would not help: a busy thread
/// only reads a message once its turn is over.
public final class AgentThreads: @unchecked Sendable {
    /// Runs `t3` with the given arguments and returns what it printed, or nil when it failed.
    public typealias Run = @Sendable ([String]) -> String?

    private let run: Run
    /// How long an answer counts as current.
    private let fresh: TimeInterval
    private let isMainCheckout: @Sendable (String) -> Bool
    private let queue = DispatchQueue(label: "headroom.agent-threads", qos: .utility)
    private let lock = NSLock()
    private var answers: [String: (working: Bool, at: Date)] = [:]
    private var pending = Set<String>()

    public init(fresh: TimeInterval = 10, run: Run? = nil,
                isMainCheckout: @escaping @Sendable (String) -> Bool = AgentThreads.isMainCheckout) {
        self.fresh = fresh
        self.run = run ?? AgentThreads.t3
        self.isMainCheckout = isMainCheckout
    }

    /// The checkouts among `roots` whose agent was working when last asked. Never waits on `t3`: checkouts with
    /// no current answer are asked in the background, and the answer shows up on a later call.
    public func working(_ roots: [String], now: Date = Date()) -> Set<String> {
        let (known, stale) = lock.withLock { () -> (Set<String>, [String]) in
            if answers.count > 200 { answers = answers.filter { now.timeIntervalSince($0.value.at) < fresh * 6 } }
            let known = Set(roots.filter { answers[$0]?.working == true })
            let stale = roots.filter { root in
                !pending.contains(root) && answers[root].map { now.timeIntervalSince($0.at) >= fresh } ?? true
            }
            pending.formUnion(stale)
            return (known, stale)
        }
        for root in stale {
            queue.async { [self] in
                let working = ask(root)
                lock.withLock {
                    answers[root] = (working, Date())
                    pending.remove(root)
                }
            }
        }
        return known
    }

    /// Whether a thread of T3 Code's is in the middle of a turn in this checkout. When `t3` is missing or fails,
    /// the answer is no, so that Headroom works as it did without it.
    func ask(_ root: String) -> Bool {
        guard let output = run(["thread", "list", "--project", root, "--json"]),
              let threads = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [[String: Any]] else { return false }
        let busy = threads.filter { thread in
            thread["status"] as? String == "running" || !((thread["pendingBackgroundTasks"] as? [Any]) ?? []).isEmpty
        }
        let checkout = Self.standard(root)
        // The list covers the whole project, every worktree included: only a thread's own record says which
        // checkout it works in.
        return busy.compactMap { $0["threadId"] as? String }.contains { id in
            guard let output = run(["thread", "show", id, "--json", "--messages", "0"]),
                  let shown = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
                  let thread = shown["thread"] as? [String: Any] else { return false }
            if let worktree = thread["worktreePath"] as? String { return Self.standard(worktree) == checkout }
            // No worktree: the thread works in the project's own folder, which is its main checkout.
            return isMainCheckout(root)
        }
    }

    /// Whether a person started this thread, rather than an agent for work of its own. Nil when T3 Code
    /// could not say.
    public static func startedByPerson(_ thread: String) -> Bool? {
        startedByPerson(thread, run: t3)
    }

    static func startedByPerson(_ thread: String, run: Run) -> Bool? {
        guard let output = run(["thread", "show", thread, "--json", "--messages", "0"]),
              let shown = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
              let record = shown["thread"] as? [String: Any], let creator = record["createdBy"] as? String else { return nil }
        return creator == "user" && record["parentThreadId"] as? String == nil
    }

    private static func standard(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// A repository's own folder rather than one of its worktrees, whose `.git` is a file.
    public static let isMainCheckout: @Sendable (String) -> Bool = { root in
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: "\(root)/.git", isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Where T3 Code installs its launcher, since an app started from Finder does not have it on PATH.
    static func locateT3() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/t3", "\(home)/.t3/bin/t3"].first { FileManager.default.isExecutableFile(atPath: $0) }
            ?? Subprocess.locate("t3")
    }

    static let t3: Run = { arguments in
        guard let executable = locateT3() else { return nil }
        let result = Subprocess.run(executable, arguments, timeout: 10)
        return result.succeeded ? result.output : nil
    }
}
