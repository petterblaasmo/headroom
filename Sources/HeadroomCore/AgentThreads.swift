import Foundation

/// What T3 Code's agents are doing in each checkout, from T3 Code's own command line tool. An agent that is
/// working is likely waiting on its build, so freezing that build stalls the person's work as well; a thread
/// that is settled is done, and what it left running waits on nobody. Asking the agent itself would not help:
/// a busy thread only reads a message once its turn is over.
public final class AgentThreads: @unchecked Sendable {
    /// Runs `t3` with the given arguments and returns what it printed, or nil when it failed.
    public typealias Run = @Sendable ([String]) -> String?

    /// What the threads in one checkout are doing.
    public enum Activity: Sendable, Equatable {
        /// A thread is in the middle of a turn, or waits on background work of its own.
        case working
        /// A thread is between turns but not done: not settled yet, or snoozed to come back to.
        case open
        /// Every thread here is settled.
        case settled
        /// No thread works here as far as T3 Code says, or `t3` is missing or failed.
        case unknown
    }

    private let run: Run
    /// How long an answer counts as current, unless a call asks otherwise.
    private let fresh: TimeInterval
    /// Settled threads older than this are not looked up: whatever they left has long been judged by age.
    private let recent: TimeInterval
    private let isMainCheckout: @Sendable (String) -> Bool
    private let queue = DispatchQueue(label: "headroom.agent-threads", qos: .utility)
    private let lock = NSLock()
    private var answers: [String: (activity: Activity, at: Date)] = [:]
    private var pending = Set<String>()
    /// Where each thread works, by thread and the time it last changed: "" for the project's own folder.
    private var places: [String: String] = [:]

    public init(fresh: TimeInterval = 10, recent: TimeInterval = 3 * 86_400, run: Run? = nil,
                isMainCheckout: @escaping @Sendable (String) -> Bool = AgentThreads.isMainCheckout) {
        self.fresh = fresh
        self.recent = recent
        self.run = run ?? AgentThreads.t3
        self.isMainCheckout = isMainCheckout
    }

    /// The checkouts among `roots` whose agent was working when last asked. Never waits on `t3`.
    public func working(_ roots: [String], now: Date = Date()) -> Set<String> {
        Set(activities(roots, now: now).filter { $0.value == .working }.keys)
    }

    /// What the threads in each of `roots` were doing when last asked, for those with an answer. Never waits on
    /// `t3`: checkouts with no answer newer than `fresh` are asked in the background, and the answer shows up
    /// on a later call.
    public func activities(_ roots: [String], fresh: TimeInterval? = nil, now: Date = Date()) -> [String: Activity] {
        let fresh = fresh ?? self.fresh
        let (known, stale) = lock.withLock { () -> ([String: Activity], [String]) in
            if answers.count > 200 { answers = answers.filter { now.timeIntervalSince($0.value.at) < 600 } }
            var known: [String: Activity] = [:]
            for root in roots { known[root] = answers[root]?.activity }
            let stale = roots.filter { root in
                !pending.contains(root) && answers[root].map { now.timeIntervalSince($0.at) >= fresh } ?? true
            }
            pending.formUnion(stale)
            return (known, stale)
        }
        for root in stale {
            queue.async { [self] in
                let activity = ask(root)
                lock.withLock {
                    answers[root] = (activity, Date())
                    pending.remove(root)
                }
            }
        }
        return known
    }

    /// What T3 Code's threads are doing in this checkout. When `t3` is missing or fails, the answer is unknown,
    /// so that Headroom works as it did without it.
    func ask(_ root: String, now: Date = Date()) -> Activity {
        guard let output = run(["thread", "list", "--project", root, "--json"]),
              let threads = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [[String: Any]] else { return .unknown }
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func working(_ thread: [String: Any]) -> Bool {
            thread["status"] as? String == "running" || !((thread["pendingBackgroundTasks"] as? [Any]) ?? []).isEmpty
        }
        func open(_ thread: [String: Any]) -> Bool {
            thread["settled"] as? Bool != true || thread["snoozed"] as? Bool == true
        }
        let relevant = threads.filter { thread in
            working(thread) || open(thread)
                || (thread["updatedAt"] as? String).flatMap(dates.date(from:)).map { now.timeIntervalSince($0) < recent } == true
        }
        // The list covers the whole project, every worktree included: only a thread's own record says which
        // checkout it works in.
        let here = relevant.filter { works(in: root, $0) }
        if here.contains(where: working) { return .working }
        if here.contains(where: open) { return .open }
        return here.isEmpty ? .unknown : .settled
    }

    private func works(in root: String, _ thread: [String: Any]) -> Bool {
        guard let id = thread["threadId"] as? String else { return false }
        let key = "\(id)|\(thread["updatedAt"] as? String ?? "")"
        var place = lock.withLock { places[key] }
        if place == nil {
            guard let output = run(["thread", "show", id, "--json", "--messages", "0"]),
                  let shown = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
                  let record = shown["thread"] as? [String: Any] else { return false }
            let found = (record["worktreePath"] as? String).map(Self.standard) ?? ""
            lock.withLock {
                if places.count > 2_000 { places.removeAll() }
                places[key] = found
            }
            place = found
        }
        // No worktree: the thread works in the project's own folder, which is its main checkout.
        return place == "" ? isMainCheckout(root) : place == Self.standard(root)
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
