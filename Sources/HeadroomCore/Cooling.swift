import Foundation

/// How Headroom weighs a cool Mac against quick builds.
public enum HeatMode: String, Codable, Sendable, CaseIterable {
    /// Agents always compile gently.
    case cool
    /// Agents compile at full speed until the Mac is hot, and gently until it has cooled.
    case balanced
    /// Heat is never a reason to slow anything.
    case fast

    public var name: String {
        switch self {
        case .cool: "Cool"
        case .balanced: "Balanced"
        case .fast: "Fast"
        }
    }
}

/// Keeping the Mac from running hot. What agents run is moved to background priority, where the same work takes a
/// fraction of the power and two to four times as long, and moved back once the Mac has cooled. Nothing is stopped.
/// Compilers go first, since a build can take its time. Tests, test browsers, scripts and test copies of apps may
/// run into time limits of their own, so they are slowed only when that was not enough, and get their speed back first.
public struct Cooling: Sendable {
    public struct Tuning: Sendable {
        /// °C, averaged over `hotFor`, from which the Mac counts as hot. An M5 Pro with every core busy settles at
        /// 82 to 83 with its fans at two thirds.
        public var hotAt = 80.0
        public var hotFor: TimeInterval = 30
        /// °C, averaged over the calm asked for, below which it has cooled.
        public var coolAt = 70.0
        /// Cool needed before work gets its speed back. It doubles each time that made the Mac hot again.
        public var calmFor: TimeInterval = 60
        public var longestCalm: TimeInterval = 480
        /// The wait before slowing one more, to see what the last one did.
        public var nextAfter: TimeInterval = 24
        /// In Balanced no build stays slowed longer than this: an agent gives a command only so many minutes.
        /// After it that build finishes at full speed, and the next one in the checkout is slowed as usual.
        public var longestSlow: TimeInterval = 300
        /// How long work is left at full speed after a person asked for it.
        public var spareFor: TimeInterval = 600
        /// Work drawing less than this is not what makes the Mac hot.
        public var minimumWatts = 2.0
        /// The same for tests and scripts, which are many and small, and draw more than macOS says: what a browser
        /// draws on the graphics cores is not counted.
        public var minimumRestWatts = 0.5

        public init() {}
    }

    /// What of a workload may be slowed.
    public enum Part: String, Sendable, CaseIterable {
        case compilers
        /// Its tests, test browsers, the commands its agent runs, and copies of an app it opened to try.
        case rest
    }

    /// One workload with a part of it running gently.
    public struct Slowed: Sendable, Equatable {
        /// The workload's id.
        public var id: String
        public var part: Part
        public var title: String
        public var pids: [Int32]
        public var since: Date
        /// How hot the Mac was, or nil when it is slowed whatever the temperature.
        public var temperature: Double?

        public init(id: String, title: String, pids: [Int32], since: Date, temperature: Double? = nil, part: Part = .compilers) {
            self.id = id
            self.part = part
            self.title = title
            self.pids = pids
            self.since = since
            self.temperature = temperature
        }

        /// The two parts of a workload are slowed apart from each other.
        public var key: String { "\(id)/\(part.rawValue)" }
    }

    public enum Why: Sendable, Equatable {
        /// The Mac has been cool for long enough.
        case cooled
        /// It reached the longest time anything stays slowed.
        case tooLong
        /// It is done.
        case gone
    }

    public enum Step: Sendable, Equatable {
        case slow(Slowed)
        case restore(Slowed, Why)
    }

    public var tuning: Tuning
    public private(set) var slowed: [Slowed] = []
    private var samples: [(at: Date, celsius: Double)] = []
    private var lastSlow: Date?
    /// The last time work got its speed back because the Mac had cooled; heat soon after is a relapse.
    private var lastEased: Date?
    private var relapses = 0
    private var spared: [String: Date] = [:]
    /// What has been slowed for as long as it may be.
    private var finishing: Set<String> = []
    /// The app a person is looking at. Whatever it is part of is not slowed.
    public var inFront: Int32?
    /// Processes that something may connect to. A command with one of them in it is a server, whatever its name.
    public var serving: Set<Int32> = []

    public init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
    }

    /// The cool needed right now before the next one gets its speed back.
    public var calmNeeded: TimeInterval { min(tuning.calmFor * pow(2, Double(relapses)), tuning.longestCalm) }

    /// Whether the Mac has been hot for the last half minute.
    public func isHot(now: Date) -> Bool { average(over: tuning.hotFor, now: now).map { $0 >= tuning.hotAt } ?? false }

    /// Takes one sample and says what to slow or restore. `handsOff` are workloads of projects left alone.
    public mutating func step(_ snapshot: Snapshot, mode: HeatMode, handsOff: Set<String> = [], now: Date) -> [Step] {
        if let celsius = snapshot.system.temperature { samples.append((now, celsius)) }
        samples.removeAll { now.timeIntervalSince($0.at) > tuning.longestCalm + 60 }
        spared = spared.filter { $0.value > now }
        let units = snapshot.workloads.flatMap(snapshot.slowable)
        // A build stays let go for as long as it exists, also while no compiler of it happens to run.
        let known = Set(units.map(\.id) + snapshot.causes.flatMap { cause in Part.allCases.map { Slowable.id(cause, $0) } })
        finishing = finishing.filter { known.contains($0) && (mode == .balanced || !$0.hasSuffix("/\(Part.compilers.rawValue)")) }
        // In Cool a build may take as long as it takes; what has time limits of its own may not.
        func hasLimit(_ part: Part) -> Bool { mode == .balanced || part == .rest }

        var steps: [Step] = []
        for one in slowed {
            let left = snapshot.workload(one.id).map { self.units($0, one.part, in: snapshot) } ?? []
            if left.isEmpty {
                steps.append(.restore(one, .gone))
            } else if hasLimit(one.part), now.timeIntervalSince(one.since) >= tuning.longestSlow {
                steps.append(.restore(one, .tooLong))
                finishing.formUnion(left.map(\.id))
            }
        }
        let released = Set(steps.compactMap { step -> String? in
            if case .restore(let one, _) = step { return one.key }
            return nil
        })
        slowed.removeAll { released.contains($0.key) }

        func candidates(_ part: Part) -> [(workload: Workload, watts: Double)] {
            mode == .fast ? [] : self.candidates(part, in: snapshot, handsOff: handsOff).filter { !released.contains("\($0.workload.id)/\(part.rawValue)") }
        }
        func slow(_ workload: Workload, _ part: Part, at celsius: Double?) {
            let one = Slowed(id: workload.id, title: workload.title, pids: pids(workload, part, in: snapshot), since: now, temperature: celsius, part: part)
            slowed.append(one)
            steps.append(.slow(one))
        }

        if mode == .cool {
            for one in candidates(.compilers) { slow(one.workload, .compilers, at: nil) }
        }
        // Cool keeps compilers slowed whatever the temperature, so only the rest comes and goes with the heat.
        let easing = slowed.last { mode == .balanced || $0.part == .rest }
        if let one = easing, average(over: calmNeeded, now: now).map({ $0 <= tuning.coolAt }) ?? false,
           lastEased.map({ now.timeIntervalSince($0) >= calmNeeded }) ?? true {
            // One at a time, the latest first, so that they do not heat it up again together.
            slowed.removeAll { $0.key == one.key }
            lastEased = now
            steps.append(.restore(one, .cooled))
        } else if let celsius = average(over: tuning.hotFor, now: now), celsius >= tuning.hotAt {
            let waited = lastSlow.map { now.timeIntervalSince($0) >= tuning.nextAfter } ?? true
            let build = candidates(.compilers).first { $0.watts >= least(.compilers) }
            var next: [(Workload, Part)] = []
            if waited, let build { next.append((build.workload, .compilers)) }
            // The rest once a build slowed was not enough, or there is none. All of it, and what is new as it comes:
            // tests are over within a minute or so, before their turn if they were taken one at a time.
            if slowed.contains(where: { $0.part == .rest }) || (waited && (build == nil || !slowed.isEmpty)) {
                next += candidates(.rest).filter { $0.watts >= least(.rest) }.map { ($0.workload, .rest) }
            }
            if !next.isEmpty {
                if let lastEased, now.timeIntervalSince(lastEased) < 120 {
                    relapses = min(relapses + 1, 8)
                } else if lastSlow.map({ now.timeIntervalSince($0) > 900 }) ?? true {
                    relapses = 0
                }
                lastSlow = now
                for (workload, part) in next { slow(workload, part, at: celsius) }
            }
        }
        return steps
    }

    private func least(_ part: Part) -> Double { part == .compilers ? tuning.minimumWatts : tuning.minimumRestWatts }

    /// The workloads with this part left to slow, the hungriest first, and what it draws.
    private func candidates(_ part: Part, in snapshot: Snapshot, handsOff: Set<String>) -> [(workload: Workload, watts: Double)] {
        snapshot.workloads.compactMap { workload in
            guard !slowed.contains(where: { $0.id == workload.id && $0.part == part }), !handsOff.contains(workload.id),
                  spared[workload.id] == nil else { return nil }
            let units = units(workload, part, in: snapshot)
            return units.isEmpty ? nil : (workload, units.reduce(0) { $0 + $1.watts })
        }
        .sorted { ($0.watts, $0.workload.id) > ($1.watts, $1.workload.id) }
    }

    /// Whether there is anything left to slow if it stays hot.
    public func hasMore(in snapshot: Snapshot, handsOff: Set<String> = []) -> Bool {
        Part.allCases.contains { part in candidates(part, in: snapshot, handsOff: handsOff).contains { $0.watts >= least(part) } }
    }

    /// The processes that could turn out to be servers: what agents' commands and builds started.
    public func mayServe(in snapshot: Snapshot) -> Set<Int32> {
        Set(snapshot.workloads.flatMap(snapshot.slowable).filter(\.mayServe).flatMap(\.pids))
    }

    /// What may be slowed in a part of a workload now: not what is left to finish, a server, or the app in front.
    private func units(_ workload: Workload, _ part: Part, in snapshot: Snapshot) -> [Slowable] {
        snapshot.slowable(workload).filter { unit in
            unit.part == part && !finishing.contains(unit.id) && !(inFront.map(unit.pids.contains) ?? false)
                && !(unit.mayServe && !serving.isDisjoint(with: unit.pids))
        }
    }

    /// Its processes.
    public func pids(_ workload: Workload, _ part: Part, in snapshot: Snapshot) -> [Int32] {
        Set(units(workload, part, in: snapshot).flatMap(\.pids)).sorted()
    }

    /// Whether what is left at full speed in a workload is so because it has been slowed for long enough.
    public func isFinishing(_ workload: Workload, in snapshot: Snapshot) -> Bool {
        snapshot.slowable(workload).contains { finishing.contains($0.id) }
            && Part.allCases.allSatisfy { units(workload, $0, in: snapshot).isEmpty }
    }

    /// A person asked for full speed: it is left alone for a while.
    public mutating func letGo(_ id: String, now: Date) {
        slowed.removeAll { $0.id == id }
        spared[id] = now.addingTimeInterval(tuning.spareFor)
    }

    /// Drops everything slowed and returns it, for when the mode changes or the app quits.
    public mutating func letGoAll() -> [Slowed] {
        defer { slowed = [] }
        return slowed
    }

    /// The temperature averaged over the last `seconds`, or nil when that much has not been seen yet.
    private func average(over seconds: TimeInterval, now: Date) -> Double? {
        let window = samples.filter { now.timeIntervalSince($0.at) <= seconds }
        guard let first = window.first, now.timeIntervalSince(first.at) >= seconds * 0.8, window.count >= 3 else { return nil }
        return window.reduce(0) { $0 + $1.celsius } / Double(window.count)
    }
}

/// Something in a workload that can be slowed by itself: a build's compilers, a test run, one command of an agent.
struct Slowable: Equatable {
    var id: String
    var part: Cooling.Part
    var pids: [Int32]
    var watts: Double
    /// Whether it could be a server. A browser and a test copy of an app listen for the test that drives them.
    var mayServe = false

    static func id(_ cause: Cause, _ part: Cooling.Part) -> String { "\(cause.id)/\(part.rawValue)" }
}

extension Snapshot {
    /// Everything that may be slowed in a workload: never its agent, its language servers or its dev servers.
    func slowable(_ workload: Workload) -> [Slowable] {
        var units: [Slowable] = []
        for cause in (workload.buildIDs + workload.checkIDs + workload.browserIDs).compactMap(cause) {
            // What a person started themselves, in their own checkout, runs at the speed they expect.
            let isAgents = cause.agentName != nil || cause.repo?.isWorktree == true
            let compiling = Set(cause.compilingPIDs)
            let rest = cause.pids.filter { !compiling.contains($0) }
            // A build that went through a queue does not say who asked for it; an agent beside it probably did.
            if !compiling.isEmpty, isAgents || !workload.agentIDs.isEmpty {
                units.append(Slowable(id: Slowable.id(cause, .compilers), part: .compilers, pids: cause.compilingPIDs, watts: cause.watts))
            }
            // The driver above the compilers waits for them, so what it draws is only counted when there are none.
            if !rest.isEmpty, isAgents {
                units.append(Slowable(id: Slowable.id(cause, .rest), part: .rest, pids: rest, watts: compiling.isEmpty ? cause.watts : 0,
                                      mayServe: cause.kind == .build))
            }
        }
        for agent in workload.agentIDs.compactMap(cause) {
            // By command, so that one that has had its five minutes is told from the next.
            let share = agent.watts / Double(max(1, agent.taskPIDs.count))
            units += agent.tasks.sorted { $0.key < $1.key }.map { shell, pids in
                Slowable(id: "\(agent.id)/\(shell)", part: .rest, pids: pids.sorted(), watts: share * Double(pids.count), mayServe: true)
            }
        }
        // Nobody but an agent opens an app from a worktree or a temporary folder.
        units += workload.testAppIDs.compactMap(cause).map { Slowable(id: Slowable.id($0, .rest), part: .rest, pids: $0.pids, watts: $0.watts) }
        return units
    }
}
