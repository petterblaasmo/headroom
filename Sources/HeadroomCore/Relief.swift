import Foundation

/// Stepping in without being asked. When memory stays short, the builds and test browsers of the heaviest
/// agent are frozen so the others can finish instead of all of them thrashing, and when memory has been calm
/// for a while they carry on. Nothing is ended, and an agent itself is never touched.
public struct Relief: Sendable {
    public struct Tuning: Sendable {
        /// Strain has to last this long before anything is paused; shorter spikes pass by themselves.
        public var triggerAfter: TimeInterval = 18
        /// The wait before pausing one more, to see what the last pause did.
        public var nextAfter: TimeInterval = 20
        /// Calm needed before paused work carries on. It doubles each time letting go brought the strain back.
        public var calmFor: TimeInterval = 30
        public var longestCalm: TimeInterval = 240
        /// Nothing stays paused longer than this, whatever memory says.
        public var longestHold: TimeInterval = 300
        /// How long work is left alone after a person, or the limit above, let it go.
        public var spareFor: TimeInterval = 300
        /// Freezing less than this is not worth interrupting anyone for.
        public var minimumBytes: UInt64 = 1_073_741_824

        public init() {}
    }

    /// One workload this has frozen.
    public struct Hold: Sendable, Equatable, Identifiable {
        /// The workload's id.
        public var id: String
        public var title: String
        /// What of it is frozen: "build, 4 test browsers".
        public var parts: String
        public var pids: [Int32]
        public var bytes: UInt64
        public var since: Date
        /// Its agent was in the middle of a turn, likely waiting on what was frozen: nothing idler was big enough.
        public var agentWorking: Bool

        public init(id: String, title: String, parts: String, pids: [Int32], bytes: UInt64, since: Date,
                    agentWorking: Bool = false) {
            self.id = id
            self.title = title
            self.parts = parts
            self.pids = pids
            self.bytes = bytes
            self.since = since
            self.agentWorking = agentWorking
        }

        /// "The build and 4 test browsers in shop · main held 6.1 GB. They carry on when there is room."
        public var sentence: String {
            let phrase = parts.replacingOccurrences(of: ", ", with: " and ")
            let several = phrase.contains(" and ") || phrase.first?.isNumber == true
            return "The \(phrase) in \(title) held \(Format.bytes(bytes)). "
                + (several ? "They carry" : "It carries") + " on when there is room."
        }
    }

    public enum Why: Sendable, Equatable {
        /// Memory has been calm for long enough.
        case room
        /// It reached the longest time anything may stay paused.
        case tooLong
        /// The work ended while it was frozen.
        case gone
    }

    public enum Step: Sendable, Equatable {
        case pause(Hold)
        case resume(Hold, Why)
    }

    public var tuning: Tuning
    public private(set) var holds: [Hold] = []
    private var samples: [(at: Date, strained: Bool)] = []
    private var lastPause: Date?
    /// The last time anything was let go, which spaces out the next.
    private var lastResume: Date?
    /// The last time something was let go because memory looked calm; strain soon after is a relapse.
    private var lastEased: Date?
    private var relapses = 0
    private var spared: [String: Date] = [:]

    public init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
    }

    /// Short of memory right now: macOS says so, or it is swapping hard before it does.
    public static func strained(_ system: SystemStats) -> Bool {
        system.pressure != .normal || system.swapPerSec >= 20 * 1_048_576
    }

    /// The calm needed right now before the next hold is let go.
    public var calmNeeded: TimeInterval {
        min(tuning.calmFor * pow(2, Double(relapses)), tuning.longestCalm)
    }

    /// Takes one sample and says what to freeze or let go. `handsOff` are workloads a person paused themselves:
    /// those are theirs to resume. `working` are workloads whose agent is in the middle of a turn.
    public mutating func step(_ snapshot: Snapshot, handsOff: Set<String> = [], working: Set<String> = [],
                              now: Date) -> [Step] {
        var steps: [Step] = []
        samples.append((now, Self.strained(snapshot.system)))
        samples.removeAll { now.timeIntervalSince($0.at) > tuning.longestCalm + 60 }
        spared = spared.filter { $0.value > now }

        for hold in holds {
            if snapshot.workload(hold.id) == nil {
                steps.append(.resume(hold, .gone))
            } else if now.timeIntervalSince(hold.since) >= tuning.longestHold {
                steps.append(.resume(hold, .tooLong))
                // Its turn to get somewhere: if memory is still short, someone else waits next.
                spared[hold.id] = now.addingTimeInterval(tuning.spareFor)
                lastResume = now
            }
        }
        let released = Set(steps.compactMap { step -> String? in
            if case .resume(let hold, _) = step { return hold.id }
            return nil
        })
        holds.removeAll { released.contains($0.id) }

        if let hold = holds.last, share(strained: false, over: calmNeeded, now: now) >= 0.9,
           lastResume.map({ now.timeIntervalSince($0) >= calmNeeded }) ?? true {
            // One at a time, the latest first, so letting go can't bring everything back at once.
            holds.removeLast()
            lastResume = now
            lastEased = now
            steps.append(.resume(hold, .room))
        } else if share(strained: true, over: tuning.triggerAfter, now: now) >= 0.8,
                  lastPause.map({ now.timeIntervalSince($0) >= tuning.nextAfter }) ?? true,
                  let hold = pick(snapshot, handsOff: handsOff, working: working, now: now) {
            if let lastEased, now.timeIntervalSince(lastEased) < 90 {
                relapses = min(relapses + 1, 8)
            } else if lastPause.map({ now.timeIntervalSince($0) > 600 }) ?? true {
                relapses = 0
            }
            lastPause = now
            holds.append(hold)
            steps.append(.pause(hold))
        }
        return steps
    }

    /// A person resumed it themselves: it is theirs now, and is left alone for a while.
    public mutating func letGo(_ id: String, now: Date) {
        guard holds.contains(where: { $0.id == id }) else { return }
        holds.removeAll { $0.id == id }
        spared[id] = now.addingTimeInterval(tuning.spareFor)
        lastResume = now
        lastEased = now
    }

    /// Drops a hold whose processes are gone.
    public mutating func forget(_ id: String) {
        holds.removeAll { $0.id == id }
    }

    /// Drops every hold and returns them, for when stepping in is switched off or the app quits.
    public mutating func letGoAll() -> [Hold] {
        defer { holds = [] }
        return holds
    }

    /// The heaviest work that may be frozen, as long as someone else's keeps running: with one build on the
    /// Mac there is nobody to make room for. Work no agent is waiting on goes first, since freezing a build an
    /// agent is in the middle of stalls the person's work too.
    private func pick(_ snapshot: Snapshot, handsOff: Set<String>, working: Set<String>, now: Date) -> Hold? {
        let held = Set(holds.map(\.id))
        let running = snapshot.workloads.filter { workload in
            !held.contains(workload.id) && !handsOff.contains(workload.id) && !snapshot.pausable(workload, .tools).isEmpty
        }
        guard running.count > 1 else { return nil }
        let candidates = running.filter { spared[$0.id] == nil }
            .map { workload in
                Hold(id: workload.id, title: workload.title, parts: workload.toolsLine, pids: snapshot.pausable(workload, .tools),
                     bytes: snapshot.toolBytes(workload), since: now, agentWorking: working.contains(workload.id))
            }
            .filter { $0.bytes >= tuning.minimumBytes }
        let idle = candidates.filter { !$0.agentWorking }
        return (idle.isEmpty ? candidates : idle).max { ($0.bytes, $0.id) < ($1.bytes, $1.id) }
    }

    /// The share of the last `seconds` that was strained, or calm. Too few samples say nothing: the app has
    /// just started, or the Mac has just woken.
    private func share(strained: Bool, over seconds: TimeInterval, now: Date) -> Double {
        let window = samples.filter { now.timeIntervalSince($0.at) <= seconds }
        guard let first = window.first, now.timeIntervalSince(first.at) >= seconds * 0.8, window.count >= 3 else { return 0 }
        return Double(window.filter { $0.strained == strained }.count) / Double(window.count)
    }
}

/// The processes Headroom has frozen, kept on disk so that a crash or a forced quit cannot leave them frozen:
/// the next launch lets them all go.
public enum PausedLedger {
    public static var file: URL { HeadroomSettings.directory.appendingPathComponent("paused.json") }

    /// The same for processes slowed to keep the Mac cool.
    public static var slowedFile: URL { HeadroomSettings.directory.appendingPathComponent("slowed.json") }

    public static func write(_ pids: [Int32], to file: URL = PausedLedger.file) {
        if pids.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(pids.sorted()).write(to: file, options: .atomic)
    }

    /// Resumes whatever an earlier run left frozen. Resuming a process that is not frozen does nothing to it.
    @discardableResult
    public static func recover(from file: URL = PausedLedger.file,
                               resume: ([Int32]) -> Void = { ProcessControl.resume($0) }) -> [Int32] {
        guard let data = try? Data(contentsOf: file), let pids = try? JSONDecoder().decode([Int32].self, from: data) else { return [] }
        resume(pids)
        try? FileManager.default.removeItem(at: file)
        return pids
    }
}
