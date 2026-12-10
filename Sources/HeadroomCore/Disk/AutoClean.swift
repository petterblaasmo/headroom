import Foundation

/// Cleaning the disk without being asked: once a day, the part of a fresh scan that nobody would miss.
/// It is off until the person turns it on, and every item is checked again by `Janitor.clean` as it goes.
public enum AutoClean {
    /// How often it runs.
    public static let interval: TimeInterval = 86_400
    /// A scan older than this is done again first: what was idle and merged then may be in use by now.
    public static let freshness: TimeInterval = 900
    /// Caches and Xcode's leftovers go only after a week unused. They are safe to remove at any time,
    /// but removing them every day would make every day start with a download and a full rebuild.
    public static let cacheIdle: TimeInterval = 7 * 86_400

    public enum Step: Equatable, Sendable {
        case wait
        case scan
        case clean([CleanupItem])
    }

    /// What to do now. `busy` covers anything that makes this a bad moment: a scan or a clean under way,
    /// or a Mac that is short of memory already.
    public static func next(enabled: Bool, lastRun: Date?, report: DiskReport?, busy: Bool, now: Date) -> Step {
        guard enabled, !busy else { return .wait }
        if let lastRun, now.timeIntervalSince(lastRun) < interval { return .wait }
        guard let report, now.timeIntervalSince(report.scannedAt) < freshness else { return .scan }
        return .clean(picks(report, now: now))
    }

    /// What goes without asking: only what the scan marks safe, and of that the finished worktrees and idle
    /// build output (which have their own idle rules) plus caches nothing has touched for a week.
    public static func picks(_ report: DiskReport, now: Date) -> [CleanupItem] {
        report.items(.safe).filter { item in
            switch item.kind {
            case .worktree, .buildOutput:
                return true
            case .xcode, .cache, .simulator:
                guard let lastUsed = item.lastUsed else { return false }
                return now.timeIntervalSince(lastUsed) >= cacheIdle
            }
        }
    }

    /// "48 finished worktrees, 32 build folders, 2 caches".
    public static func describe(_ items: [CleanupItem]) -> String {
        func count(_ kinds: Set<CleanupKind>, _ one: String, _ many: String) -> String? {
            let number = items.filter { kinds.contains($0.kind) }.count
            return number == 0 ? nil : number == 1 ? "1 \(one)" : "\(number) \(many)"
        }
        return [count([.worktree], "finished worktree", "finished worktrees"),
                count([.buildOutput], "build folder", "build folders"),
                count([.xcode, .simulator], "Xcode leftover", "Xcode leftovers"),
                count([.cache], "cache", "caches")].compactMap { $0 }.joined(separator: ", ")
    }
}
