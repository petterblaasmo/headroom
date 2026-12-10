import Foundation

/// One slice of the memory bar: an app, or everything one agent or checkout has running.
public struct MemoryHolder: Sendable, Equatable, Identifiable {
    /// The holder for several idle dev servers counted together.
    public static let leftoversID = "leftovers"
    /// The holder for the agents, dev servers and test browsers that are too small for a row each.
    public static let smallWorkID = "work:small"

    public var id: String
    public var title: String
    public var kind: CauseKind
    public var appPath: String?
    public var bytes: UInt64
    /// The work behind it: one workload, or several counted together. Empty for an app.
    public var workloads: [Workload]

    public init(id: String, title: String, kind: CauseKind, appPath: String? = nil, bytes: UInt64, workloads: [Workload] = []) {
        self.id = id
        self.title = title
        self.kind = kind
        self.appPath = appPath
        self.bytes = bytes
        self.workloads = workloads
    }
}

/// Memory that is counted together instead of holder by holder: how much, and how many things it is.
public struct MemoryRest: Sendable, Equatable {
    public var bytes: UInt64 = 0
    /// Its share of physical memory.
    public var share: Double = 0
    public var apps = 0
    public var processes = 0
    /// Agents and checkouts whose work was too small to show, even together.
    public var workloads = 0

    public init(bytes: UInt64 = 0, share: Double = 0, apps: Int = 0, processes: Int = 0, workloads: Int = 0) {
        self.bytes = bytes
        self.share = share
        self.apps = apps
        self.processes = processes
        self.workloads = workloads
    }
}

/// Who holds the Mac's memory right now. Every byte in use is in one of `holders`, `smallApps` or `system`,
/// so the rows of the menu account for all of it.
public struct MemoryBreakdown: Sendable, Equatable {
    /// Below this share of physical memory, what is counted together is not worth a row.
    public static let leastShare = 0.01

    /// The holders with a row of their own, largest first. The agents' work that is too small for a row each
    /// comes last, as one holder.
    public var holders: [MemoryHolder]
    /// Each holder's share of physical memory, in the same order.
    public var shares: [Double]
    /// Apps and background processes too small for a row of their own.
    public var smallApps: MemoryRest
    /// macOS: its own processes, and the memory in use that no process accounts for.
    public var system: MemoryRest
    /// How much of what the holders, the small apps and the system add up to is not in memory right now:
    /// macOS has compressed it or moved it to disk.
    public var squeezed: UInt64
    /// Physical memory nothing is using.
    public var headroom: UInt64

    /// An agent's session with its builds, browsers and servers is one holder, named after its checkout.
    /// Dev servers left running in several checkouts are small one by one, so they count as one holder too,
    /// and so does the rest of the agents' work that would otherwise disappear among the small apps.
    public init(_ snapshot: Snapshot, limit: Int = 4, minimumShare: Double = 0.04) {
        let stats = snapshot.system
        let physical = Double(max(stats.physicalMemory, 1))
        let used = Double(stats.usedMemory)
        // Footprints count compressed and swapped pages too, so together they can exceed what is in RAM.
        // Scaling them down keeps the bar inside the memory the Mac has, with the proportions intact.
        let claimed = Double(snapshot.causes.map(\.footprint).reduce(0, +))
        let scale = claimed > used && claimed > 0 ? used / claimed : 1
        func share(_ bytes: UInt64) -> Double { Double(bytes) * scale / physical }
        func bytes(_ workloads: [Workload]) -> UInt64 { workloads.reduce(0) { $0 + $1.footprint } }
        func holder(_ workload: Workload) -> MemoryHolder {
            MemoryHolder(id: workload.id, title: workload.title, kind: workload.agentIDs.isEmpty ? .server : .agent,
                         bytes: workload.footprint, workloads: [workload])
        }

        var all: [MemoryHolder] = []
        let idle = snapshot.workloads.filter(\.isLeftover)
        for workload in snapshot.workloads where idle.count < 2 || !workload.isLeftover { all.append(holder(workload)) }
        if idle.count > 1 {
            all.append(MemoryHolder(id: MemoryHolder.leftoversID, title: "\(idle.count) idle dev servers", kind: .server,
                                    bytes: bytes(idle), workloads: idle))
        }
        let working = Set(snapshot.workloads.flatMap(\.causeIDs))
        let loose = snapshot.causes.filter { $0.kind != .system && !working.contains($0.id) }
        all += loose.map { MemoryHolder(id: $0.id, title: $0.title, kind: $0.kind, appPath: $0.appPath, bytes: $0.footprint) }

        let ranked = all.sorted { ($0.bytes, $0.id) > ($1.bytes, $1.id) }
        var kept = Array(ranked.filter { share($0.bytes) >= minimumShare }.prefix(limit))
        /// The work that has no row among `kept`.
        func unnamed() -> [Workload] {
            let named = Set(kept.flatMap { $0.workloads.map(\.id) })
            return snapshot.workloads.filter { !named.contains($0.id) }
        }
        var small = unnamed()
        // Together the small ones can outweigh the smallest holder with a row; then they take its place.
        if kept.count == limit, let last = kept.last, bytes(small) > last.bytes {
            kept.removeLast()
            small = unnamed()
        }
        if kept.count < limit, share(bytes(small)) >= Self.leastShare {
            if small.count == 1 {
                kept.append(holder(small[0]))
            } else {
                let others = kept.contains { !$0.workloads.isEmpty }
                kept.append(MemoryHolder(id: MemoryHolder.smallWorkID, title: Workloads.title(of: small, besideOthers: others),
                                         kind: .agent, bytes: bytes(small), workloads: small))
            }
            small = []
        }
        holders = kept
        shares = kept.map { share($0.bytes) }

        let named = Set(kept.map(\.id))
        var apps = MemoryRest(workloads: small.count)
        for cause in loose where !named.contains(cause.id) {
            apps.bytes += cause.footprint
            if cause.kind == .app { apps.apps += 1 } else { apps.processes += 1 }
        }
        apps.bytes += bytes(small)
        apps.share = share(apps.bytes)
        smallApps = apps

        let own = snapshot.causes.filter { $0.kind == .system }
        // What is in use beyond every process's footprint is the kernel's own.
        let kernel = used > claimed ? UInt64(used - claimed) : 0
        system = MemoryRest(bytes: own.reduce(0) { $0 + $1.footprint } + kernel,
                            share: max(0, min(1, used / physical) - shares.reduce(0, +) - apps.share), processes: own.count)
        squeezed = claimed > used ? UInt64(claimed - used) : 0
        headroom = stats.physicalMemory > stats.usedMemory ? stats.physicalMemory - stats.usedMemory : 0
    }
}
