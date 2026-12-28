import Foundation
import Testing
@testable import HeadroomCore

@Suite struct HistoryTests {
    let utc = TimeZone(identifier: "UTC")!
    let start = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00 UTC

    func row(_ offsetMinutes: Int, memory: Double = 0.5, swap: Double = 0, findings: [String] = [],
             top: [String] = ["Swift build · app · feat/x: 5.0 GB, 400% CPU"]) -> MinuteRow {
        MinuteRow(minute: start.addingTimeInterval(Double(offsetMinutes) * 60), memoryUsed: memory, swapUsedGB: 2,
                  swapMBps: swap, cpuUser: 0.3, cpuKernel: 0.1, diskFreeGB: 98, diskIOMBps: 12, pressure: 0, builds: 1,
                  findings: findings, top: top)
    }

    @Test func storesReadsAndPrunesRows() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-history-\(UUID().uuidString).sqlite")
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
        }
        let history = try #require(History(file: file))
        let rows = [row(0, findings: ["Swapping to disk at 400 MB/s"]), row(1), row(2, memory: 0.97)]
        rows.forEach(history.record)
        // Same minute again replaces the row.
        history.record(row(2, memory: 0.99))
        let read = history.rows(since: start)
        #expect(read.count == 3)
        #expect(read[0] == rows[0])
        #expect(read[2].memoryUsed == 0.99)
        #expect(history.rows(since: start.addingTimeInterval(90)).count == 1)

        history.prune(now: start.addingTimeInterval(History.retention + 90))
        #expect(history.rows(since: .distantPast).map(\.minute) == [rows[2].minute])
    }

    @Test func aDiskThatIsTakenOutDoesNotCountAsPetabytes() throws {
        #expect(Monitor.gain(300, 100) == 200)
        #expect(Monitor.gain(100, 300) == 0)
        // Rows from before that was so are still in people's histories.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-history-\(UUID().uuidString).sqlite")
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
        }
        let history = try #require(History(file: file))
        var wrong = row(0), right = row(1)
        wrong.diskIOMBps = 303_329_757_190
        right.diskIOMBps = 2_180
        [wrong, right].forEach(history.record)
        #expect(history.rows(since: start).map(\.diskIOMBps) == [0, 2_180])
    }

    @Test func minuteLinesRepeatOnlyWhatChanged() {
        let lines = AskPrompt.minutes([
            row(0, swap: 380, findings: ["Swapping"]),
            row(1, swap: 120, findings: ["Swapping"], top: ["Swift build · app · feat/x: 5.4 GB, 420% CPU"]),
            row(2, findings: []),
        ], utc)
        #expect(lines.count == 3)
        #expect(lines[0].hasPrefix("08:00 mem 50 swap 2/380 cpu 30/10"))
        #expect(lines[0].contains("findings: Swapping"))
        #expect(lines[0].contains("top: Swift build"))
        // Same findings and the same causes (only their numbers moved): nothing repeated.
        #expect(!lines[1].contains("findings"))
        #expect(!lines[1].contains("top:"))
        #expect(lines[2].contains("findings: none"))
    }

    @Test func olderHistoryIsSummarisedPerHour() {
        let rows = (0..<90).map { row($0, memory: $0 == 30 ? 0.99 : 0.5, swap: Double($0), findings: $0 < 10 ? ["Swapping"] : []) }
        let lines = AskPrompt.hourly(rows, utc)
        #expect(lines.count == 2)
        #expect(lines[0].hasPrefix("2027-01-15 08:00 60 min recorded mem max 99"))
        #expect(lines[0].contains("max 59"))
        #expect(lines[0].contains("findings: Swapping (10 min)"))
        #expect(lines[1].hasPrefix("2027-01-15 09:00 30 min recorded"))
    }

    @Test func promptSaysWhenThereIsNoHistory() {
        let message = AskPrompt.userMessage(question: "Why was it slow at 2?", conversation: [], rows: [], snapshot: nil,
                                            disk: nil, now: start, timeZone: utc)
        #expect(message.contains("History: none recorded yet."))
        #expect(message.hasSuffix("Question: Why was it slow at 2?"))
    }

    @Test func promptSplitsRecentMinutesFromEarlierHoursAndKeepsTheConversation() {
        let rows = (0..<180).map { row($0) }
        let now = start.addingTimeInterval(180 * 60)
        let turns = [AskTurn(question: "What happened?", answer: AskAnswer(answer: "Four builds ran.", followUps: []))]
        let message = AskPrompt.userMessage(question: "And then?", conversation: turns, rows: rows, snapshot: nil,
                                            disk: nil, now: now, timeZone: utc)
        #expect(message.contains("Earlier (per hour):\n2027-01-15 08:00 60 min"))
        #expect(message.contains("Last hour (per minute):\n10:00 mem 50"))
        #expect(message.contains("Q: What happened?\nA: Four builds ran."))
    }
}
