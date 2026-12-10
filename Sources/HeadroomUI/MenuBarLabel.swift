import HeadroomCore
import SwiftUI

public struct MenuBarLabel: View {
    let snapshot: Snapshot?
    let slow: Bool

    public init(snapshot: Snapshot?, slow: Bool = false) {
        self.snapshot = snapshot
        self.slow = slow
    }

    /// Until the first sample: where the crossbar sits in the app's icon.
    private static let unknown = 0.6

    /// Words only while the Mac actually lags; low disk or a busy minute alone stays the plain mark.
    public var body: some View {
        HStack(spacing: 3) {
            Image(nsImage: MenuBarMark.image(usedFraction: snapshot?.system.memoryUsedFraction ?? Self.unknown))
            if slow { Text("Slow") }
        }
        .accessibilityLabel(slow ? "Headroom: your Mac is slow" : "Headroom")
    }
}
