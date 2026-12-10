import HeadroomCore
import SwiftUI

public struct MenuBarLabel: View {
    let snapshot: Snapshot?
    let slow: Bool

    public init(snapshot: Snapshot?, slow: Bool = false) {
        self.snapshot = snapshot
        self.slow = slow
    }

    /// Words only while the Mac actually lags; low disk or a busy minute alone stays a plain gauge.
    public var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
            if slow { Text("Slow") }
        }
        .accessibilityLabel(slow ? "Headroom: your Mac is slow" : "Headroom")
    }

    /// The gauge tracks memory use.
    private var symbol: String {
        guard let snapshot else { return "gauge.with.dots.needle.33percent" }
        switch snapshot.system.memoryUsedFraction {
        case ..<0.5: return "gauge.with.dots.needle.0percent"
        case ..<0.7: return "gauge.with.dots.needle.33percent"
        case ..<0.85: return "gauge.with.dots.needle.50percent"
        case ..<0.95: return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }
}
