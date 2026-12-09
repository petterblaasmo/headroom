import Foundation

/// One slice of the memory bar: an app, or everything of one kind (all builds, all agents).
public struct MemoryHolder: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var kind: CauseKind
    public var appPath: String?
    public var bytes: UInt64

    public init(id: String, title: String, kind: CauseKind, appPath: String? = nil, bytes: UInt64) {
        self.id = id
        self.title = title
        self.kind = kind
        self.appPath = appPath
        self.bytes = bytes
    }
}

/// Who holds the Mac's memory right now, as shares of the physical memory.
public struct MemoryBreakdown: Sendable, Equatable {
    /// The biggest holders, largest first.
    public var holders: [MemoryHolder]
    /// Each holder's share of physical memory, in the same order.
    public var shares: [Double]
    /// Used memory that belongs to none of `holders`.
    public var restShare: Double
    public var restBytes: UInt64
    /// Physical memory nothing is using.
    public var headroom: UInt64

    /// Builds, agents and language servers count as one holder each; no single one of them is the story.
    public init(_ snapshot: Snapshot, limit: Int = 4, minimumShare: Double = 0.04) {
        let system = snapshot.system
        var grouped: [String: MemoryHolder] = [:]
        var order: [String] = []
        var counts: [String: Int] = [:]
        for cause in snapshot.causes where cause.kind != .system {
            let id: String
            switch cause.kind {
            case .build: id = "builds"
            case .agent: id = "agents"
            case .languageServer: id = "language-servers"
            default: id = cause.id
            }
            counts[id, default: 0] += 1
            if grouped[id] == nil {
                order.append(id)
                grouped[id] = MemoryHolder(id: id, title: cause.title, kind: cause.kind, appPath: cause.appPath, bytes: 0)
            }
            grouped[id]?.bytes += cause.footprint
        }
        for (id, count) in counts where count > 1 {
            switch grouped[id]?.kind {
            case .build: grouped[id]?.title = "\(count) builds"
            case .agent: grouped[id]?.title = "\(count) agents"
            case .languageServer: grouped[id]?.title = "Language servers"
            default: break
            }
        }
        let physical = Double(max(system.physicalMemory, 1))
        let used = Double(system.usedMemory)
        // Footprints count compressed and swapped pages too, so together they can exceed what is in RAM.
        // Scaling them down keeps the bar inside the memory the Mac has, with the proportions intact.
        let claimed = Double(snapshot.causes.map(\.footprint).reduce(0, +))
        let scale = claimed > used && claimed > 0 ? used / claimed : 1
        let ranked = order.compactMap { grouped[$0] }.sorted { $0.bytes > $1.bytes }
        let kept = Array(ranked.filter { Double($0.bytes) * scale / physical >= minimumShare }.prefix(limit))
        holders = kept
        shares = kept.map { Double($0.bytes) * scale / physical }
        let usedShare = min(1, used / physical)
        restShare = max(0, usedShare - shares.reduce(0, +))
        restBytes = UInt64(restShare * physical)
        headroom = system.physicalMemory > system.usedMemory ? system.physicalMemory - system.usedMemory : 0
    }
}

/// A point on the day's memory line.
public struct DayPoint: Sendable, Equatable {
    public var at: Date
    /// Peak share of RAM in use around that time.
    public var memoryUsed: Double

    public init(at: Date, memoryUsed: Double) {
        self.at = at
        self.memoryUsed = memoryUsed
    }
}

public enum DayLine {
    /// The day's minutes as a line: one point per `bucket`, at the bucket's peak, cut into separate runs
    /// wherever the Mac was asleep or the app wasn't running, so the line never bridges time it didn't see.
    public static func runs(_ rows: [MinuteRow], bucket: TimeInterval = 300, maxGap: TimeInterval = 900) -> [[DayPoint]] {
        var points: [DayPoint] = []
        for row in rows.sorted(by: { $0.minute < $1.minute }) {
            let slot = Date(timeIntervalSince1970: (row.minute.timeIntervalSince1970 / bucket).rounded(.down) * bucket)
            if let last = points.last, last.at == slot {
                points[points.count - 1].memoryUsed = max(last.memoryUsed, row.memoryUsed)
            } else {
                points.append(DayPoint(at: slot, memoryUsed: row.memoryUsed))
            }
        }
        var runs: [[DayPoint]] = []
        for point in points {
            if let last = runs.last?.last, point.at.timeIntervalSince(last.at) <= maxGap {
                runs[runs.count - 1].append(point)
            } else {
                runs.append([point])
            }
        }
        return runs
    }
}
