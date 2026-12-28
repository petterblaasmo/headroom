import Darwin
import Foundation

/// Admits heavy builds a few at a time so parallel coding agents can't swamp memory.
/// Agents reach it through a Claude Code PreToolUse hook (`headroom gate`).
public enum BuildGate {
    /// Builds and checks take turns in lines of their own: a type check of ten seconds should not stand behind
    /// builds of ten minutes.
    public enum Lane: String, Codable, Sendable {
        /// Compiles a project.
        case build
        /// Runs tests over a whole project, or checks its types.
        case check

        var noun: String { self == .build ? "build" : "test" }
    }

    /// Commands that start a full-core compile. Matched per shell segment, so `cd x && swift build` counts.
    static let heavyPatterns: [NSRegularExpression] = [
        #"^swift\s+(build|test|run)\b"#,
        #"^(\S*/)?swift-build\b"#,
        #"^xcodebuild\b(?!.*\s-(list|showBuildSettings|version)\b)"#,
        #"^cargo\s+(build|test|run|check|clippy)\b"#,
        #"^(npm|pnpm|yarn|bun)\s+(run\s+)?build\b"#,
        #"^(npx\s+|bunx\s+)?(next|vite|astro|nuxt)\s+build\b"#,
        #"^(bash\s+|sh\s+|zsh\s+)?(\./)?[\w./-]*build\.sh\b"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// Scripts that by custom run a project's tests or type checks.
    static let checkScripts = try! NSRegularExpression(
        pattern: #"^(npm|pnpm|yarn|bun)\s+(run\s+)?(test|t|check|typecheck|type-check|tsc|e2e)(:[\w:-]+)?(\s|$)"#)
    /// What only hands the command on: `npx jest`, `pnpm exec tsc`, `node_modules/.bin/vitest`.
    static let runners = try! NSRegularExpression(
        pattern: #"^((npx|bunx)(\s+(--yes|-y|--no-install|--bun))*|(npm|pnpm|yarn|bun)\s+(exec|dlx|x)(\s+--)?|node|yarn|pnpm)\s+(?=[\w./@-]*(tsc|jest|vitest|mocha|playwright)\S*(\s|$))"#)

    public static func isHeavyBuild(_ command: String) -> Bool { heavyPart(of: command) != nil }

    /// Which line a command stands in, and the part of it that says so; nil when it need not wait. A command
    /// that both checks and builds goes with the builds.
    public static func heavy(_ command: String) -> (lane: Lane, part: String)? {
        if let part = heavyPart(of: command) { return (.build, part) }
        return segments(of: command).first(where: isCheck).map { (.check, tidied($0)) }
    }

    static func isCheck(_ segment: String) -> Bool {
        let range = NSRange(segment.startIndex..., in: segment)
        let plain = tidied(runners.stringByReplacingMatches(in: segment, range: range, withTemplate: ""))
        let words = plain.split(separator: " ").map(String.init)
        guard Known.check(words) != nil || checkScripts.firstMatch(in: segment, range: range) != nil else { return false }
        return !Known.isNarrow(words) && Set(words).isDisjoint(with: ["--watch", "--help", "--version"])
    }

    /// Where its output goes is not part of what a command is.
    private static func tidied(_ segment: String) -> String {
        segment.replacingOccurrences(of: #"\s+\d*[<>].*$"#, with: "", options: .regularExpression)
    }

    /// The part of a command that is the build: `swift test` out of `cd app && swift test 2>&1 | tail`.
    public static func heavyPart(of command: String) -> String? {
        segments(of: command).first { segment in
            let range = NSRange(segment.startIndex..., in: segment)
            return heavyPatterns.contains { $0.firstMatch(in: segment, range: range) != nil }
        }
        .map(tidied)
    }

    /// The project a build runs in: the repository's name, or the folder's outside one.
    public static func project(cwd: String) -> String {
        RepoResolver.lookup(cwd)?.project ?? (cwd as NSString).lastPathComponent
    }

    /// What to call the checkout a build runs in: "my-app · feat/search", or the folder's name outside a repository.
    public static func title(cwd: String) -> String {
        guard let repo = RepoResolver.lookup(cwd) else { return (cwd as NSString).lastPathComponent }
        return repo.shortName == repo.project ? repo.project : "\(repo.project) · \(repo.shortName)"
    }

    /// Splits a shell command into the commands it runs, without quoted text or heredoc bodies,
    /// so `git commit -m "fix swift build"` is not mistaken for a build.
    static func segments(of command: String) -> [String] {
        var text = command
        // Heredoc bodies: <<EOF ... EOF (also <<-'EOF' and <<"EOF").
        let heredoc = try! NSRegularExpression(pattern: #"<<-?\s*['"]?(\w+)['"]?[^\n]*\n[\s\S]*?\n\s*\1\s*(\n|$)"#)
        text = heredoc.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\n")
        let quoted = try! NSRegularExpression(pattern: #"'[^']*'|"(\\.|[^"\\])*""#)
        text = quoted.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "''")
        let assignment = try! NSRegularExpression(pattern: #"^(\w+=\S*\s+)+"#)
        return text
            .components(separatedBy: CharacterSet(charactersIn: ";|&\n()"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .map { segment in
                var segment = assignment.stringByReplacingMatches(in: segment, range: NSRange(segment.startIndex..., in: segment), withTemplate: "")
                for prefix in ["time ", "nice ", "caffeinate ", "env ", "exec ", "command "] where segment.hasPrefix(prefix) {
                    segment = String(segment.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                }
                return segment
            }
            .filter { !$0.isEmpty }
    }

    public struct Ticket: Codable, Sendable, Equatable {
        public var id: String
        public var pid: Int32
        public var since: Date
        public var cwd: String
        public var command: String
        /// The build itself, without what the agent wrapped around it: "swift test".
        public var build: String?
        /// The checkout by name: "my-app · feat/search".
        public var title: String?
        /// Why it is waiting, as the gate last put it.
        public var reason: String?
        /// It comes from a T3 Code thread a person started, not one an agent started for its own work. Nil when
        /// T3 Code could not say, or in a state file written by an older version.
        public var fromPerson: Bool?
        /// Which line it stands in. Nil in a state file written by an older version, which only knew builds.
        public var lane: Lane?

        public init(id: String = UUID().uuidString, pid: Int32, since: Date = Date(), cwd: String, command: String,
                    build: String? = nil, title: String? = nil, reason: String? = nil, fromPerson: Bool? = nil,
                    lane: Lane? = nil) {
            self.lane = lane
            self.id = id
            self.pid = pid
            self.since = since
            self.cwd = cwd
            self.command = command
            self.build = build
            self.title = title
            self.reason = reason
            self.fromPerson = fromPerson
        }

        public var line: Lane { lane ?? .build }
        public var name: String { title ?? (cwd as NSString).lastPathComponent }
    }

    public struct State: Codable, Sendable, Equatable {
        /// Admitted builds whose processes may not have shown up yet.
        public var reservations: [Ticket] = []
        /// Agents waiting for a slot, oldest first.
        public var waiting: [Ticket] = []
        /// Waiting builds a person said to run now, whatever else is running. Optional so a state file
        /// written by an older version still decodes.
        public var passes: [String]?

        public init(reservations: [Ticket] = [], waiting: [Ticket] = [], passes: [String]? = nil) {
            self.reservations = reservations
            self.waiting = waiting
            self.passes = passes
        }

        /// Puts a waiting build in line. A build from a thread a person started goes before those of threads
        /// agents started, since the person is the one waiting on it; otherwise the oldest goes first. The
        /// longest wait still bounds how long anyone waits.
        public mutating func enqueue(_ ticket: Ticket) {
            func before(_ a: Ticket, _ b: Ticket) -> Bool {
                let first = a.fromPerson == true, second = b.fromPerson == true
                return first != second ? first : a.since < b.since
            }
            waiting.insert(ticket, at: waiting.firstIndex { before(ticket, $0) } ?? waiting.endIndex)
        }
    }

    public enum Verdict: Equatable, Sendable {
        case admit
        case wait(String)
    }

    /// How long an admitted build keeps its slot before its compiler processes are visible on their own.
    public static let reservationLifetime: TimeInterval = 45

    /// Pure decision: may `ticket` start now? Running builds come from the process table, so a
    /// build that ends frees its slot without any bookkeeping. `runningBuilds` are those in the ticket's own lane.
    public static func decide(ticket: Ticket, state: State, runningBuilds: [Cause], pressure: MemoryPressure,
                              settings: HeadroomSettings, now: Date = Date()) -> Verdict {
        // A person's word goes before the count and before memory: it is their Mac.
        if state.passes?.contains(ticket.id) == true { return .admit }
        let lane = ticket.line
        let slots = settings.atOnce(lane)
        let reserved = state.reservations.filter { $0.line == lane && now.timeIntervalSince($0.since) < reservationLifetime }.count
        let used = runningBuilds.count + reserved
        let free = slots - used
        if pressure == .critical {
            return .wait("memory pressure is critical")
        }
        guard free > 0 else {
            let names = runningBuilds.prefix(3).map { build in
                [build.title, build.repo?.shortName].compactMap { $0 }.joined(separator: " ")
            }
            let list = names.isEmpty ? "" : " (\(names.joined(separator: ", ")))"
            return .wait("\(used) of \(slots) \(lane.noun) slots are in use\(list)")
        }
        // First come, first served: only the oldest `free` waiters may go.
        let ahead = state.waiting.filter { $0.line == lane }.prefix { $0.id != ticket.id }.count
        return ahead < free ? .admit : .wait("\(ahead) other \(lane.noun)\(ahead == 1 ? " is" : "s are") queued first")
    }

    /// Whether a build whose longest wait has run out may start anyway. The slots stand for memory: when memory
    /// keeps up, refusing only makes the agent ask again later, so it starts. When memory is short, it is refused.
    public static func runsAfterLongestWait(_ system: SystemStats) -> Bool {
        !Relief.strained(system)
    }

    // MARK: Shared state on disk

    static var stateFile: URL { HeadroomSettings.directory.appendingPathComponent("gate.json") }
    static var lockFile: URL { HeadroomSettings.directory.appendingPathComponent("gate.lock") }

    /// Runs `body` with the gate state locked across processes (flock), saving what it returns.
    public static func withState<T>(_ body: (inout State) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: HeadroomSettings.directory, withIntermediateDirectories: true)
        let fd = open(lockFile.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileLocking) }
        defer { flock(fd, LOCK_UN) }

        var state = (try? Data(contentsOf: stateFile)).flatMap { try? JSONDecoder.gate.decode(State.self, from: $0) } ?? State()
        let now = Date()
        state.reservations.removeAll { now.timeIntervalSince($0.since) >= reservationLifetime }
        state.waiting.removeAll { kill($0.pid, 0) != 0 } // waiters whose hook process died
        if let passes = state.passes {
            let kept = passes.filter { id in state.waiting.contains { $0.id == id } }
            state.passes = kept.isEmpty ? nil : kept
        }
        let result = try body(&state)
        try JSONEncoder.gate.encode(state).write(to: stateFile, options: .atomic)
        return result
    }

    /// Lets a waiting build start the next time its hook looks, within a few seconds.
    public static func letThrough(_ id: String) throws {
        try withState { state in
            guard state.waiting.contains(where: { $0.id == id }) else { return }
            state.passes = (state.passes ?? []) + [id]
        }
    }

    public static func readState() -> State {
        (try? withState { $0 }) ?? State()
    }
}

extension JSONEncoder {
    static var gate: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var gate: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
