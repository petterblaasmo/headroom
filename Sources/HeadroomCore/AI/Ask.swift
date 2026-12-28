import Foundation

/// Claude's answer to a free-form question about the Mac, grounded in the recorded history.
public struct AskAnswer: Codable, Sendable, Equatable {
    public var answer: String
    public var followUps: [String]

    public init(answer: String, followUps: [String]) {
        self.answer = answer
        self.followUps = followUps
    }

    public static let schema = """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["answer", "followUps"],
      "properties": {
        "answer": {"type": "string", "description": "2-6 plain sentences that answer the question first."},
        "followUps": {"type": "array", "items": {"type": "string"}, "description": "Up to 3 short next questions."}
      }
    }
    """
}

public struct AskTurn: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var question: String
    public var answer: AskAnswer?
    public var error: String?

    public init(question: String, answer: AskAnswer? = nil, error: String? = nil) {
        self.question = question
        self.answer = answer
        self.error = error
    }
}

public enum AskPrompt {
    public static let system = """
    You are Headroom, a macOS menu bar assistant on a developer's Mac. The developer often runs several AI coding \
    agents at once, each building in its own git worktree. Answer their question about the Mac from the data given:
    - "Last hour": one line per minute.
    - "Earlier": one line per hour for up to 14 days, with peaks and the causes seen most.
    - "Now": the current snapshot as JSON. "Disk scan": what Headroom found could be removed.
    Times are local. mem is % of RAM in use, swap is GB used and MB/s moved, cpu is user/kernel %, free is GB of disk, \
    heat is watts drawn by the whole Mac / hottest sensor in °C / fans in % of top speed. hot names who drew the watts.

    How to answer:
    - Answer the question in the first sentence, with times and numbers from the data. If the data doesn't cover \
    it (Headroom wasn't running, or it's older than 14 days), say so instead of guessing.
    - Name the cause (which build, branch, project or app) when the data shows it. Heavy swap with high kernel CPU \
    means memory ran out; say who filled it.
    - When something can be done, say what: pause a build, let Headroom's build gate allow fewer builds, \
    "Free up space" in Headroom's menu, or a change in how they work.
    - Plain, exact, a little dry. British spelling, no exclamation marks, no markdown, 2-4 sentences. followUps: up to 3 short questions this data can answer.
    """

    public static func userMessage(question: String, conversation: [AskTurn], rows: [MinuteRow], snapshot: Snapshot?,
                                   disk: DiskReport?, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var parts: [String] = []
        parts.append("Local time now: \(stamp(now, timeZone, "yyyy-MM-dd HH:mm (EEE)")), time zone \(timeZone.identifier)")
        let hourAgo = now.addingTimeInterval(-3_600)
        let earlier = rows.filter { $0.minute < hourAgo }
        let recent = rows.filter { $0.minute >= hourAgo }
        if rows.isEmpty {
            parts.append("History: none recorded yet.")
        } else {
            parts.append("History starts \(stamp(rows[0].minute, timeZone, "yyyy-MM-dd HH:mm")).")
        }
        if !earlier.isEmpty { parts.append("Earlier (per hour):\n" + hourly(earlier, timeZone).joined(separator: "\n")) }
        if !recent.isEmpty { parts.append("Last hour (per minute):\n" + minutes(recent, timeZone).joined(separator: "\n")) }
        if let snapshot {
            let json = DiagnosisPrompt.userMessage(snapshot: snapshot, trend: nil, paused: [])
                .split(separator: "\n", maxSplits: 1).last.map(String.init) ?? "{}"
            parts.append("Now:\n\(json)")
        }
        if let disk {
            let top = disk.items(.safe).sorted { $0.bytes > $1.bytes }.prefix(5)
                .map { "\($0.title) (\($0.kind.rawValue), \(Format.bytes($0.bytes)))" }.joined(separator: "; ")
            parts.append("Disk scan \(stamp(disk.scannedAt, timeZone, "yyyy-MM-dd HH:mm")): \(Format.bytes(disk.bytes(.safe))) safe to remove, "
                + "\(Format.bytes(disk.bytes(.check))) to check first. Largest: \(top)")
        }
        let earlierTurns = conversation.suffix(4).compactMap { turn in
            turn.answer.map { "Q: \(turn.question)\nA: \($0.answer)" }
        }
        if !earlierTurns.isEmpty { parts.append("Conversation so far:\n" + earlierTurns.joined(separator: "\n")) }
        parts.append("Question: \(question)")
        return parts.joined(separator: "\n\n")
    }

    static func stamp(_ date: Date, _ timeZone: TimeZone, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    static func number(_ value: Double) -> String {
        value >= 10 || value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }

    /// One line per minute; findings and causes only when they change, to keep the prompt short.
    public static func minutes(_ rows: [MinuteRow], _ timeZone: TimeZone) -> [String] {
        var lines: [String] = []
        var lastFindings: [String] = []
        var lastTop: [String] = []
        for row in rows {
            var line = "\(stamp(row.minute, timeZone, "HH:mm")) mem \(number(row.memoryUsed * 100)) swap \(number(row.swapUsedGB))/\(number(row.swapMBps)) "
                + "cpu \(number(row.cpuUser * 100))/\(number(row.cpuKernel * 100)) io \(number(row.diskIOMBps)) free \(number(row.diskFreeGB)) builds \(row.builds)"
            if let heat = heat([row]) { line += " heat \(heat)" }
            if row.findings != lastFindings { line += " | findings: " + (row.findings.isEmpty ? "none" : row.findings.joined(separator: "; ")) }
            let names = row.top.map { $0.split(separator: ":").first.map(String.init) ?? $0 }
            if names != lastTop { line += " | top: " + row.top.joined(separator: "; ") }
            if !row.heat.isEmpty { line += " | hot: " + row.heat.joined(separator: "; ") }
            lastFindings = row.findings
            lastTop = names
            lines.append(line)
        }
        return lines
    }

    /// "61/93/65", averaged, with a dash for what was not measured. Nil when nothing was.
    static func heat(_ rows: [MinuteRow]) -> String? {
        let figures = [rows.compactMap(\.watts), rows.compactMap(\.temperature), rows.compactMap(\.fan).map { $0 * 100 }]
        guard figures.contains(where: { !$0.isEmpty }) else { return nil }
        return figures.map { $0.isEmpty ? "-" : String(format: "%.0f", $0.reduce(0, +) / Double($0.count)) }.joined(separator: "/")
    }

    static func hourly(_ rows: [MinuteRow], _ timeZone: TimeZone) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let groups = Dictionary(grouping: rows) { calendar.dateInterval(of: .hour, for: $0.minute)?.start ?? $0.minute }
        return groups.keys.sorted().map { hour in
            let group = groups[hour] ?? []
            func most(_ values: [String], _ limit: Int) -> String {
                let counts = Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +)
                return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit)
                    .map { "\($0.key) (\($0.value) min)" }.joined(separator: "; ")
            }
            let causes = group.flatMap { $0.top.prefix(2).map { $0.split(separator: ":").first.map(String.init) ?? $0 } }
            var line = "\(stamp(hour, timeZone, "yyyy-MM-dd HH:00")) \(group.count) min recorded"
            line += " mem max \(number((group.map(\.memoryUsed).max() ?? 0) * 100))"
            line += " swap \(number(group.last?.swapUsedGB ?? 0))/avg \(number(group.map(\.swapMBps).reduce(0, +) / Double(group.count)))"
            line += "/max \(number(group.map(\.swapMBps).max() ?? 0))"
            line += " cpu \(number(group.map(\.cpuUser).reduce(0, +) / Double(group.count) * 100))"
            line += "/\(number(group.map(\.cpuKernel).reduce(0, +) / Double(group.count) * 100))"
            line += " free min \(number(group.map(\.diskFreeGB).min() ?? 0)) builds max \(group.map(\.builds).max() ?? 0)"
            if let heat = heat(group) { line += " heat \(heat)" }
            let findings = group.flatMap(\.findings)
            if !findings.isEmpty { line += " | findings: " + most(findings, 3) }
            if !causes.isEmpty { line += " | top: " + most(causes, 3) }
            return line
        }
    }
}

extension DiagnosisService {
    public static func ask(question: String, conversation: [AskTurn], history: History?, snapshot: Snapshot?,
                           disk: DiskReport?, effort: String, backend: DiagnosisBackend) async throws -> AskAnswer {
        let now = Date()
        let rows = history?.rows(since: now.addingTimeInterval(-History.retention)) ?? []
        let message = AskPrompt.userMessage(question: question, conversation: conversation, rows: rows,
                                            snapshot: snapshot, disk: disk, now: now)
        let data = try await backend.complete(system: AskPrompt.system, user: message, schema: AskAnswer.schema, effort: effort)
        do {
            var answer = try JSONDecoder().decode(AskAnswer.self, from: data)
            answer.followUps = Array(answer.followUps.prefix(3))
            return answer
        } catch {
            throw DiagnosisError.badOutput(String(describing: error))
        }
    }
}
