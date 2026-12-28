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

/// Keeping the Mac from running hot. Agents' compilers are moved to background priority, where the same work
/// takes a fraction of the power and two to four times as long, and moved back once the Mac has cooled.
/// Nothing is stopped. Test runs are not slowed, since they fail on time limits of their own.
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

        public init() {}
    }

    /// One workload whose compilers run gently.
    public struct Slowed: Sendable, Equatable, Identifiable {
        /// The workload's id.
        public var id: String
        public var title: String
        public var pids: [Int32]
        public var since: Date
        /// How hot the Mac was, or nil when it is slowed whatever the temperature.
        public var temperature: Double?

        public init(id: String, title: String, pids: [Int32], since: Date, temperature: Double? = nil) {
            self.id = id
            self.title = title
            self.pids = pids
            self.since = since
            self.temperature = temperature
        }
    }

    public enum Why: Sendable, Equatable {
        /// The Mac has been cool for long enough.
        case cooled
        /// It reached the longest time anything stays slowed.
        case tooLong
        /// Its compilers are done.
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
    /// Builds that have been slowed for as long as they may be.
    private var finishing: Set<String> = []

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
        finishing = mode == .balanced ? finishing.filter { snapshot.cause($0) != nil } : []

        var steps: [Step] = []
        for one in slowed {
            let workload = snapshot.workload(one.id)
            if workload.map({ compiling($0, in: snapshot).isEmpty }) ?? true {
                steps.append(.restore(one, .gone))
            } else if mode == .balanced, now.timeIntervalSince(one.since) >= tuning.longestSlow {
                steps.append(.restore(one, .tooLong))
                finishing.formUnion(workload.map(snapshot.agentBuilds)?.map(\.id) ?? [])
            }
        }
        let released = Set(steps.compactMap { step -> String? in
            if case .restore(let one, _) = step { return one.id }
            return nil
        })
        slowed.removeAll { released.contains($0.id) }

        let taken = Set(slowed.map(\.id)).union(released).union(handsOff).union(spared.keys)
        let candidates = mode == .fast ? [] : snapshot.workloads.filter { !taken.contains($0.id) && !compiling($0, in: snapshot).isEmpty }
        func slow(_ workload: Workload, at celsius: Double?) {
            let one = Slowed(id: workload.id, title: workload.title, pids: compiling(workload, in: snapshot), since: now, temperature: celsius)
            slowed.append(one)
            steps.append(.slow(one))
        }

        switch mode {
        case .fast:
            break
        case .cool:
            for workload in candidates { slow(workload, at: nil) }
        case .balanced:
            if let one = slowed.last, average(over: calmNeeded, now: now).map({ $0 <= tuning.coolAt }) ?? false,
               lastEased.map({ now.timeIntervalSince($0) >= calmNeeded }) ?? true {
                // One at a time, the latest first, so that they do not heat it up again together.
                slowed.removeLast()
                lastEased = now
                steps.append(.restore(one, .cooled))
            } else if let celsius = average(over: tuning.hotFor, now: now), celsius >= tuning.hotAt,
                      lastSlow.map({ now.timeIntervalSince($0) >= tuning.nextAfter }) ?? true,
                      let hottest = candidates.filter({ snapshot.compilingWatts($0) >= tuning.minimumWatts })
                          .max(by: { (snapshot.compilingWatts($0), $0.id) < (snapshot.compilingWatts($1), $1.id) }) {
                if let lastEased, now.timeIntervalSince(lastEased) < 120 {
                    relapses = min(relapses + 1, 8)
                } else if lastSlow.map({ now.timeIntervalSince($0) > 900 }) ?? true {
                    relapses = 0
                }
                lastSlow = now
                slow(hottest, at: celsius)
            }
        }
        return steps
    }

    /// The compilers that may be slowed in a workload now: not those of a build that is left to finish.
    public func compiling(_ workload: Workload, in snapshot: Snapshot) -> [Int32] {
        snapshot.compiling(workload, except: finishing)
    }

    /// Whether what is left at full speed in a workload is so because it has been slowed for long enough.
    public func isFinishing(_ workload: Workload, in snapshot: Snapshot) -> Bool {
        !snapshot.compiling(workload).isEmpty && compiling(workload, in: snapshot).isEmpty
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

extension Snapshot {
    /// The builds in a workload that an agent has a hand in. What a person started themselves, in their own
    /// checkout, runs at the speed they expect.
    func agentBuilds(_ workload: Workload) -> [Cause] {
        (workload.buildIDs + workload.checkIDs).compactMap(cause).filter {
            $0.agentName != nil || !workload.agentIDs.isEmpty || $0.repo?.isWorktree == true
        }
    }

    /// The compilers to slow in a workload: never its tests, its agent or its servers.
    public func compiling(_ workload: Workload, except finishing: Set<String> = []) -> [Int32] {
        Set(agentBuilds(workload).filter { !finishing.contains($0.id) }.flatMap(\.compilingPIDs)).sorted()
    }

    func compilingWatts(_ workload: Workload) -> Double { agentBuilds(workload).reduce(0) { $0 + $1.watts } }
}
