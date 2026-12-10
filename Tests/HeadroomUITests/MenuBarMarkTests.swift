import AppKit
import Testing
@testable import HeadroomUI

@MainActor
@Suite struct MenuBarMarkTests {
    @Test func theCrossbarRisesWithMemoryAndStaysInside() {
        #expect(MenuBarMark.steps(0) == 0)
        #expect(MenuBarMark.steps(0.5) < MenuBarMark.steps(0.75))
        #expect(MenuBarMark.steps(1.2) == MenuBarMark.steps(1))
        #expect(MenuBarMark.steps(-1) == 0)
    }

    @Test func aChangeTooSmallToSeeKeepsTheSameImage() {
        #expect(MenuBarMark.image(usedFraction: 0.700) === MenuBarMark.image(usedFraction: 0.701))
        #expect(MenuBarMark.image(usedFraction: 0.5) !== MenuBarMark.image(usedFraction: 0.8))
        #expect(MenuBarMark.image(usedFraction: 0.4).isTemplate)
    }
}
