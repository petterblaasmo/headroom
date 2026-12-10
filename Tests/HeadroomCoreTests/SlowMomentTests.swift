import Foundation
import Testing
@testable import HeadroomCore

@Suite struct SlowMomentTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func row(_ minute: Int, pressure: Int = 0, swap: Double = 0, findings: [String] = []) -> MinuteRow {
        MinuteRow(minute: start.addingTimeInterval(Double(minute) * 60), memoryUsed: 0.8, swapUsedGB: 7, swapMBps: swap,
                  cpuUser: 0.2, cpuKernel: 0.05, diskFreeGB: 77, diskIOMBps: 30, pressure: pressure, builds: 0,
                  findings: findings, top: [])
    }

    @Test func slowMeansMemoryPressureOrHeavySwapping() {
        #expect(SlowMoments.isSlow(row(0, pressure: 1)))
        #expect(SlowMoments.isSlow(row(0, swap: 27)))
        #expect(!SlowMoments.isSlow(row(0, swap: 8)))
    }

    @Test func liveWindowNeedsPressureForHalfTheMinuteOrSteadySwapping() {
        func stats(_ pressure: MemoryPressure, swapMB: Double = 0) -> SystemStats {
            HeadroomCoreTests.stats(pressure: pressure, swapRate: swapMB * 1_048_576)
        }
        #expect(!SlowMoments.isSlow(window: []))
        #expect(!SlowMoments.isSlow(window: [stats(.warning)] + Array(repeating: stats(.normal), count: 19)))
        #expect(SlowMoments.isSlow(window: Array(repeating: stats(.warning), count: 10) + Array(repeating: stats(.normal), count: 10)))
        #expect(SlowMoments.isSlow(window: Array(repeating: stats(.normal, swapMB: 25), count: 20)))
    }

    @Test func joinsShortGapsAndDropsBlips() {
        let rows = [
            row(0, swap: 30),                       // a single slow minute: a blip
            row(10, pressure: 1), row(11, pressure: 1),
            row(12), row(13),                       // two calm minutes don't split it
            row(14, pressure: 1),
            row(30, pressure: 1), row(31, pressure: 2),
        ] + (15...29).map { row($0) }
        let moments = SlowMoments.detect(rows, now: start.addingTimeInterval(33 * 60))
        #expect(moments.map(\.start) == [start.addingTimeInterval(600), start.addingTimeInterval(1_800)])
        #expect(moments[0].duration == 5 * 60)
        #expect(!moments[0].ongoing)
        #expect(moments[1].ongoing)
    }

    @Test func causePrefersWhatCausedItOverSymptomsAndDiskNoise() {
        let lowMemory = "Memory is running low"
        let rows = [
            row(0, pressure: 1, findings: [lowMemory, "Figma holds 7.5 GB", "Only 80 GB disk space left"]),
            row(1, pressure: 1, findings: [lowMemory, "Figma holds 7.4 GB", "1.9 TB a day written to the SSD"]),
            row(2, pressure: 1, findings: [lowMemory, "2 builds running at once"]),
        ]
        #expect(SlowMoments.detect(rows).first?.cause == "Figma holds 7.4 GB")
        #expect(SlowMoments.detect([row(0, pressure: 1, findings: [lowMemory]), row(1, pressure: 1)]).first?.cause == lowMemory)
        #expect(SlowMoments.detect([row(0, pressure: 1), row(1, pressure: 1)]).first?.cause == "Memory ran low")
    }

    @Test func picksUpClaudesReasonFromAroundTheMoment() {
        let rows = [row(10, pressure: 1), row(11, pressure: 1)]
        let reasons = [
            MomentReason(at: start.addingTimeInterval(60), text: "Earlier, unrelated"),
            MomentReason(at: start.addingTimeInterval(10 * 60 + 50), text: "Three builds fill memory"),
        ]
        #expect(SlowMoments.detect(rows, reasons: reasons).first?.reason == "Three builds fill memory")
    }

    @Test func storesReasonsAndFindsMomentsInHistory() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-moments-\(UUID().uuidString).sqlite")
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
        }
        let history = try #require(History(file: file))
        [row(0, pressure: 1), row(1, pressure: 1), row(2)].forEach(history.record)
        history.recordReason(MomentReason(at: start.addingTimeInterval(70), text: "Figma holds 7.6 GB"))
        let moments = history.moments(since: start, now: start.addingTimeInterval(3_600))
        #expect(moments.count == 1)
        #expect(moments.first?.reason == "Figma holds 7.6 GB")

        history.prune(now: start.addingTimeInterval(History.retention + 3_600))
        #expect(history.reasons(since: .distantPast).isEmpty)
    }

    @Test func formatsDurations() {
        #expect(Format.minutes(40) == "1 min")
        #expect(Format.minutes(28 * 60) == "28 min")
        #expect(Format.minutes(120 * 60) == "2 h")
        #expect(Format.minutes(80 * 60) == "1 h 20 min")
    }
}
