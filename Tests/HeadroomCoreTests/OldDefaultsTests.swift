import Foundation
import HeadroomCore
import Testing

@Suite struct OldDefaultsTests {
    @Test func bringsWhatIsMissingOnceAndKeepsWhatIsThere() throws {
        let old = "headroom.tests.old.\(UUID().uuidString)", new = "headroom.tests.new.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: new))
        defer {
            defaults.removePersistentDomain(forName: old)
            defaults.removePersistentDomain(forName: new)
        }
        defaults.setPersistentDomain(["lastAutoCleanBytes": 42, "autoExplain": false], forName: old)
        defaults.set(true, forKey: "autoExplain")

        OldDefaults.bring(from: old, to: defaults)
        #expect(defaults.integer(forKey: "lastAutoCleanBytes") == 42)
        #expect(defaults.bool(forKey: "autoExplain"))

        // A value removed afterwards does not come back with the next start.
        defaults.removeObject(forKey: "lastAutoCleanBytes")
        OldDefaults.bring(from: old, to: defaults)
        #expect(defaults.object(forKey: "lastAutoCleanBytes") == nil)
    }
}
