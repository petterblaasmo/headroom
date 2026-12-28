import Foundation
import HeadroomCore
import Testing
@testable import HeadroomUI

@MainActor
@Suite struct OneScreenTests {
    @Test func aHotMacNamesWhoIsBehindItAndACalmOneDoesNot() {
        let hot = AppModel()
        hot.loadDemo(hot: true)
        #expect(hot.isHot && !hot.isShort)
        #expect(hot.slowed.count == 2)
        #expect(hot.heatSources.first?.title.contains("feat/search") == true)

        let calm = AppModel()
        calm.loadDemo(calm: true)
        #expect(!calm.isHot && !calm.isShort)
    }

    @Test func hotNeedsHalfAMinuteAndLastsUntilItIsFiveDegreesCooler() {
        let model = AppModel()
        model.recordsHistory = false
        let start = Date()
        func feed(_ celsius: Double, from: Int, to: Int) {
            for second in stride(from: from, to: to, by: 3) {
                var next = Demo.calmSnapshot(at: start.addingTimeInterval(Double(second)))
                next.system.temperature = celsius
                model.trackSlowdown(next)
                model.trackHeat(next)
            }
        }
        feed(50, from: 0, to: 60)
        feed(95, from: 60, to: 66)
        #expect(model.hotSince == nil)
        feed(95, from: 66, to: 100)
        #expect(model.hotSince != nil)
        feed(77, from: 100, to: 160)
        #expect(model.hotSince != nil)
        feed(70, from: 160, to: 220)
        #expect(model.hotSince == nil)
    }

    @Test func theChartDrawsTheLastMinutesUntilThereIsAnHour() {
        let model = AppModel()
        model.recordsHistory = false
        #expect(model.chart.isEmpty)
        for second in 0..<4 { model.apply(Demo.calmSnapshot(at: Date().addingTimeInterval(Double(second) * 3))) }
        #expect(model.chart.count == 4)
        model.loadDemo(calm: true)
        #expect(model.chart == model.hour)
    }

    @Test func theChartHasAGapWhereTheMacSlept() {
        let now = Date()
        func at(_ minute: Double) -> PowerPoint { PowerPoint(at: now.addingTimeInterval(minute * 60), watts: 10) }
        #expect(PowerChart.stretches([at(0), at(1), at(2), at(30), at(31)]).map(\.count) == [3, 2])
        #expect(PowerChart.stretches([]).isEmpty)
    }
}
