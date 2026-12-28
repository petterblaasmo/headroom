import Foundation
import SQLite3

/// One minute of the machine's life, condensed from the app's 3-second samples.
public struct MinuteRow: Codable, Sendable, Equatable {
    public var minute: Date
    /// Peak share of RAM in use.
    public var memoryUsed: Double
    public var swapUsedGB: Double
    public var swapMBps: Double
    public var cpuUser: Double
    public var cpuKernel: Double
    public var diskFreeGB: Double
    public var diskIOMBps: Double
    /// Worst pressure seen: 0 normal, 1 warning, 2 critical.
    public var pressure: Int
    public var builds: Int
    /// Warning and critical findings at the minute's worst sample.
    public var findings: [String]
    /// The biggest causes at that sample, e.g. "Swift build · my-app · feat/x: 5.5 GB, 420% CPU".
    public var top: [String]
    /// Averages of what the sensors said; nil where there are none, and in rows from before they were read.
    public var watts: Double?
    public var temperature: Double?
    public var fan: Double?
    /// Who drew the most power over the minute, e.g. "my-app · feat/x: 12 W".
    public var heat: [String]

    public init(minute: Date, memoryUsed: Double, swapUsedGB: Double, swapMBps: Double, cpuUser: Double, cpuKernel: Double,
                diskFreeGB: Double, diskIOMBps: Double, pressure: Int, builds: Int, findings: [String], top: [String],
                watts: Double? = nil, temperature: Double? = nil, fan: Double? = nil, heat: [String] = []) {
        self.minute = minute
        self.memoryUsed = memoryUsed
        self.swapUsedGB = swapUsedGB
        self.swapMBps = swapMBps
        self.cpuUser = cpuUser
        self.cpuKernel = cpuKernel
        self.diskFreeGB = diskFreeGB
        self.diskIOMBps = diskIOMBps
        self.pressure = pressure
        self.builds = builds
        self.findings = findings
        self.top = top
        self.watts = watts
        self.temperature = temperature
        self.fan = fan
        self.heat = heat
    }

    /// Condenses one minute of snapshots: averages for rates, peaks for pressure, and the causes and findings
    /// from the moment memory was fullest.
    public init?(minute: Date, snapshots: [Snapshot]) {
        guard !snapshots.isEmpty else { return nil }
        let gb = 1_073_741_824.0
        let mb = 1_048_576.0
        let systems = snapshots.map(\.system)
        func average(_ value: (SystemStats) -> Double) -> Double { systems.map(value).reduce(0, +) / Double(systems.count) }
        func known(_ value: (SystemStats) -> Double?) -> Double? {
            let values = systems.compactMap(value)
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        let worst = snapshots.max { $0.system.memoryUsedFraction < $1.system.memoryUsedFraction } ?? snapshots[snapshots.count - 1]
        let last = systems[systems.count - 1]
        self.init(
            minute: minute,
            memoryUsed: worst.system.memoryUsedFraction,
            swapUsedGB: Double(last.swapUsed) / gb,
            swapMBps: average { $0.swapPerSec } / mb,
            cpuUser: average { $0.cpuUser },
            cpuKernel: average { $0.cpuSystem },
            diskFreeGB: Double(last.diskFree) / gb,
            diskIOMBps: average { $0.diskReadPerSec + $0.diskWritePerSec } / mb,
            pressure: systems.map { $0.pressure.level }.max() ?? 0,
            builds: snapshots.map { $0.builds.count }.max() ?? 0,
            findings: worst.findings.filter { $0.severity >= .warning }.map(\.title),
            top: worst.causes.prefix(3).map {
                let detail = $0.detail.isEmpty ? "" : " · \($0.detail)"
                return "\($0.title)\(detail): \(Format.bytes($0.footprint)), \(Format.cpu($0.cpuPercent)) CPU"
            },
            watts: known(\.watts), temperature: known(\.temperature), fan: known(\.fan),
            heat: Self.hottest(snapshots).map { "\($0.title): \(Format.watts($0.watts))" })
    }

    /// Who drew the most over all the samples, averaged. A build comes and goes within a minute, so one sample
    /// says little. Anything under a watt is left out.
    static func hottest(_ snapshots: [Snapshot], limit: Int = 4) -> [HeatSource] {
        var sums: [String: HeatSource] = [:]
        for source in snapshots.flatMap({ $0.heatSources() }) {
            sums[source.id, default: HeatSource(id: source.id, title: source.title, watts: 0)].watts += source.watts / Double(snapshots.count)
        }
        return Array(sums.values.filter { $0.watts >= 1 }.sorted { ($0.watts, $0.id) > ($1.watts, $1.id) }.prefix(limit))
    }
}

extension MemoryPressure {
    var level: Int {
        switch self {
        case .normal: 0
        case .warning: 1
        case .critical: 2
        }
    }
}

/// Something Headroom did by itself, kept so the day can be summed up.
public struct HistoryEvent: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// Froze an agent's work to make room. `seconds` is how long, `bytes` the memory it held.
        case pause
        /// Ran an agent's compilers at background priority for `seconds` to keep the Mac cool.
        case slow
        /// The build gate kept a build waiting for `seconds`.
        case hold
        /// Removed `bytes` from the disk.
        case freed
        /// Ended a dev server that held `bytes` and had gone unused for `seconds`.
        case ended
        /// Closed test browsers that held `bytes` and had gone unused for `seconds`.
        case closed
        /// Shut down a simulator that held `bytes` and had gone unused for `seconds`.
        case shutDown
        /// Replaced itself with version `subject`.
        case updated
    }

    public var at: Date
    public var kind: Kind
    /// What it was done to: "my-app · feat/search".
    public var subject: String
    public var seconds: TimeInterval
    public var bytes: UInt64
    /// Why, or how it ended: "2 of 2 build slots are in use", "let through by you".
    public var note: String

    public init(at: Date, kind: Kind, subject: String, seconds: TimeInterval = 0, bytes: UInt64 = 0, note: String = "") {
        self.at = at
        self.kind = kind
        self.subject = subject
        self.seconds = seconds
        self.bytes = bytes
        self.note = note
    }

    /// Who it was done to, for the head of a row. Removing files is done to the disk.
    public var who: String {
        switch kind {
        case .freed: "Disk"
        case .updated: "Headroom"
        case .pause, .slow, .hold, .closed, .ended, .shutDown: subject
        }
    }

    /// What was done and why, in one line: "Waited 8 min · 2 of 2 build slots are in use".
    public var what: String {
        let done: String
        switch kind {
        case .hold: done = "Waited \(Format.duration(seconds))"
        case .pause: done = "Paused for \(Format.duration(seconds))" + (bytes > 0 ? ", held \(Format.bytes(bytes))" : "")
        case .slow: done = "Build slowed for \(Format.duration(seconds))"
        case .freed: done = "Freed \(Format.bytes(bytes))"
        case .ended: done = "Dev server ended" + (bytes > 0 ? ", held \(Format.bytes(bytes))" : "")
        case .closed: done = "Test browser closed" + (bytes > 0 ? ", held \(Format.bytes(bytes))" : "")
        case .shutDown: done = "Shut down" + (bytes > 0 ? ", held \(Format.bytes(bytes))" : "")
        case .updated: done = "Updated to \(subject)"
        }
        let why = kind == .freed ? subject : note
        return why.isEmpty ? done : "\(done) · \(why)"
    }
}

/// What Headroom did in a day, summed from its events.
public struct DayTally: Sendable, Equatable {
    /// Builds the gate kept waiting, and for how long in all.
    public var buildsHeld = 0
    public var heldSeconds: TimeInterval = 0
    /// Times it froze an agent's work to make room, and for how long in all.
    public var pauses = 0
    public var pausedSeconds: TimeInterval = 0
    public var freedBytes: UInt64 = 0

    public init(buildsHeld: Int = 0, heldSeconds: TimeInterval = 0, pauses: Int = 0, pausedSeconds: TimeInterval = 0,
                freedBytes: UInt64 = 0) {
        self.buildsHeld = buildsHeld
        self.heldSeconds = heldSeconds
        self.pauses = pauses
        self.pausedSeconds = pausedSeconds
        self.freedBytes = freedBytes
    }

    public init(_ events: [HistoryEvent]) {
        for event in events {
            switch event.kind {
            case .hold:
                buildsHeld += 1
                heldSeconds += event.seconds
            case .pause:
                pauses += 1
                pausedSeconds += event.seconds
            case .freed:
                freedBytes += event.bytes
            case .slow, .closed, .ended, .shutDown, .updated:
                break
            }
        }
    }

    public var isEmpty: Bool { buildsHeld == 0 && pauses == 0 && freedBytes == 0 }
}

/// Two weeks of minute rows in SQLite, so Claude can answer "why was it slow at two?" after the fact.
public final class History: @unchecked Sendable {
    public static var file: URL { HeadroomSettings.directory.appendingPathComponent("history.sqlite") }
    public static let retention: TimeInterval = 14 * 86_400

    private var db: OpaquePointer?
    private let lock = NSLock()
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    public init?(file: URL = History.file) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        // The app writes while the CLI reads.
        sqlite3_busy_timeout(db, 2_000)
        execute("PRAGMA journal_mode=WAL")
        execute("""
        CREATE TABLE IF NOT EXISTS minutes (
            minute INTEGER PRIMARY KEY,
            memory_used REAL, swap_used_gb REAL, swap_mbps REAL, cpu_user REAL, cpu_kernel REAL,
            disk_free_gb REAL, disk_io_mbps REAL, pressure INTEGER, builds INTEGER,
            findings TEXT, top TEXT
        )
        """)
        execute("CREATE TABLE IF NOT EXISTS reasons (at INTEGER PRIMARY KEY, text TEXT)")
        execute("""
        CREATE TABLE IF NOT EXISTS events (
            id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER, kind TEXT, subject TEXT, seconds REAL, bytes INTEGER
        )
        """)
        // Added later; on a table that has it already this fails and changes nothing.
        execute("ALTER TABLE events ADD COLUMN note TEXT")
        for column in ["watts REAL", "temperature REAL", "fan REAL", "heat TEXT"] {
            execute("ALTER TABLE minutes ADD COLUMN \(column)")
        }
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    private func execute(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    public func record(_ row: MinuteRow) {
        lock.withLock {
            var statement: OpaquePointer?
            let sql = """
            INSERT OR REPLACE INTO minutes (minute, memory_used, swap_used_gb, swap_mbps, cpu_user, cpu_kernel,
                disk_free_gb, disk_io_mbps, pressure, builds, findings, top, watts, temperature, fan, heat)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(row.minute.timeIntervalSince1970))
            for (index, value) in [row.memoryUsed, row.swapUsedGB, row.swapMBps, row.cpuUser, row.cpuKernel,
                                   row.diskFreeGB, row.diskIOMBps].enumerated() {
                sqlite3_bind_double(statement, Int32(index + 2), value)
            }
            sqlite3_bind_int(statement, 9, Int32(row.pressure))
            sqlite3_bind_int(statement, 10, Int32(row.builds))
            bindJSON(statement, 11, row.findings)
            bindJSON(statement, 12, row.top)
            for (index, value) in [row.watts, row.temperature, row.fan].enumerated() {
                if let value { sqlite3_bind_double(statement, Int32(index + 13), value) }
            }
            bindJSON(statement, 16, row.heat)
            sqlite3_step(statement)
        }
    }

    private func bindJSON(_ statement: OpaquePointer?, _ index: Int32, _ value: [String]) {
        let text = (try? Self.encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        // SQLITE_TRANSIENT: SQLite copies the string before this returns.
        sqlite3_bind_text(statement, index, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    public func rows(since: Date, until: Date = .distantFuture) -> [MinuteRow] {
        lock.withLock {
            var statement: OpaquePointer?
            let columns = "minute, memory_used, swap_used_gb, swap_mbps, cpu_user, cpu_kernel, disk_free_gb, disk_io_mbps, "
                + "pressure, builds, findings, top, watts, temperature, fan, heat"
            let sql = "SELECT \(columns) FROM minutes WHERE minute >= ? AND minute < ? ORDER BY minute"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(since.timeIntervalSince1970))
            sqlite3_bind_int64(statement, 2, Int64(min(until.timeIntervalSince1970, Double(Int64.max / 2))))
            var rows: [MinuteRow] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
                func known(_ column: Int32) -> Double? {
                    sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : double(column)
                }
                func strings(_ column: Int32) -> [String] {
                    guard let text = sqlite3_column_text(statement, column) else { return [] }
                    return (try? Self.decoder.decode([String].self, from: Data(String(cString: text).utf8))) ?? []
                }
                rows.append(MinuteRow(
                    minute: Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0))),
                    memoryUsed: double(1), swapUsedGB: double(2), swapMBps: double(3), cpuUser: double(4),
                    cpuKernel: double(5), diskFreeGB: double(6), diskIOMBps: double(7),
                    pressure: Int(sqlite3_column_int(statement, 8)), builds: Int(sqlite3_column_int(statement, 9)),
                    findings: strings(10), top: strings(11),
                    watts: known(12), temperature: known(13), fan: known(14), heat: strings(15)))
            }
            return rows
        }
    }

    public func recordReason(_ reason: MomentReason) {
        lock.withLock {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO reasons (at, text) VALUES (?,?)", -1, &statement, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(reason.at.timeIntervalSince1970))
            sqlite3_bind_text(statement, 2, reason.text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_step(statement)
        }
    }

    public func reasons(since: Date) -> [MomentReason] {
        lock.withLock {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT at, text FROM reasons WHERE at >= ? ORDER BY at", -1, &statement, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(since.timeIntervalSince1970))
            var reasons: [MomentReason] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let text = sqlite3_column_text(statement, 1) else { continue }
                reasons.append(MomentReason(at: Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0))),
                                            text: String(cString: text)))
            }
            return reasons
        }
    }

    public func record(_ event: HistoryEvent) {
        lock.withLock {
            var statement: OpaquePointer?
            let sql = "INSERT INTO events (at, kind, subject, seconds, bytes, note) VALUES (?,?,?,?,?,?)"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_int64(statement, 1, Int64(event.at.timeIntervalSince1970))
            sqlite3_bind_text(statement, 2, event.kind.rawValue, -1, transient)
            sqlite3_bind_text(statement, 3, event.subject, -1, transient)
            sqlite3_bind_double(statement, 4, event.seconds)
            sqlite3_bind_int64(statement, 5, Int64(clamping: event.bytes))
            sqlite3_bind_text(statement, 6, event.note, -1, transient)
            sqlite3_step(statement)
        }
    }

    public func events(since: Date) -> [HistoryEvent] {
        lock.withLock {
            var statement: OpaquePointer?
            let sql = "SELECT at, kind, subject, seconds, bytes, note FROM events WHERE at >= ? ORDER BY at, id"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(since.timeIntervalSince1970))
            var events: [HistoryEvent] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let kind = sqlite3_column_text(statement, 1).flatMap({ HistoryEvent.Kind(rawValue: String(cString: $0)) }) else { continue }
                events.append(HistoryEvent(
                    at: Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0))), kind: kind,
                    subject: sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? "",
                    seconds: sqlite3_column_double(statement, 3), bytes: UInt64(max(0, sqlite3_column_int64(statement, 4))),
                    note: sqlite3_column_text(statement, 5).map { String(cString: $0) } ?? ""))
            }
            return events
        }
    }

    /// Slow moments since `since`, with Claude's reasons where it was asked.
    public func moments(since: Date, now: Date = Date()) -> [SlowMoment] {
        day(since: since, now: now).moments
    }

    /// The time since `since` in one read: its slow moments, and what Headroom did about them.
    public func day(since: Date, now: Date = Date()) -> (moments: [SlowMoment], tally: DayTally) {
        let rows = rows(since: since)
        let reasons = reasons(since: since.addingTimeInterval(-SlowMoments.maxGap))
        return (SlowMoments.detect(rows, reasons: reasons, now: now), DayTally(events(since: since)))
    }

    public func prune(now: Date = Date()) {
        lock.withLock {
            let cutoff = Int64(now.addingTimeInterval(-Self.retention).timeIntervalSince1970)
            _ = execute("DELETE FROM minutes WHERE minute < \(cutoff)")
            _ = execute("DELETE FROM reasons WHERE at < \(cutoff)")
            _ = execute("DELETE FROM events WHERE at < \(cutoff)")
        }
    }
}
