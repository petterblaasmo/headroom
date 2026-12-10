import Foundation
import Testing
@testable import HeadroomUI

@MainActor
@Suite struct UpdatesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func restartsOnlyOnceTheMenuHasBeenClosedForAWhile() {
        let model = AppModel()
        #expect(model.canRestart(at: now))
        model.menuOpened()
        #expect(!model.canRestart(at: now.addingTimeInterval(86_400)))
        model.menuClosed(at: now)
        #expect(!model.canRestart(at: now.addingTimeInterval(60)))
        #expect(model.canRestart(at: now.addingTimeInterval(AppModel.quietBeforeRestart)))
    }

    @Test func waitsWhileSomethingIsGoingOn() {
        let slow = AppModel()
        slow.slowSince = now
        #expect(!slow.canRestart(at: now))
        let cleaning = AppModel()
        cleaning.cleaning = (done: 1, total: 3)
        #expect(!cleaning.canRestart(at: now))
        let asking = AppModel()
        asking.isAsking = true
        #expect(!asking.canRestart(at: now))
    }

    @Test func switchingOffReachesTheUpdaterOnce() {
        var told: [Bool] = []
        let updates = Updates(isAutomatic: true, setAutomatic: { told.append($0) }, check: {}, restart: {})
        updates.isAutomatic = true
        updates.isAutomatic = false
        #expect(told == [false])
    }

    @Test func anUpdateIsNotedOnceAndAFirstRunIsNotOne() throws {
        let name = "headroom.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppModel.versionBefore("0.2.0", in: defaults) == nil)
        #expect(AppModel.versionBefore("0.2.0", in: defaults) == nil)
        #expect(AppModel.versionBefore("0.3.0", in: defaults) == "0.2.0")
        #expect(AppModel.versionBefore("0.3.0", in: defaults) == nil)
    }
}
