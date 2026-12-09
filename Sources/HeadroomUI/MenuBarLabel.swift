import HeadroomCore
import SwiftUI

public struct MenuBarLabel: View {
    let snapshot: Snapshot?

    public init(snapshot: Snapshot?) {
        self.snapshot = snapshot
    }

    public var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
            if let text {
                Text(text)
            }
        }
        .accessibilityLabel(snapshot?.findings.first?.title ?? "Headroom")
    }

    /// The gauge tracks memory use; the text only appears when something needs attention.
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

    private var text: String? {
        guard let snapshot, snapshot.severity >= .warning,
              let finding = snapshot.findings.first(where: { $0.severity >= .warning }) else { return nil }
        switch finding.id {
        case "build-storm": return "\(snapshot.builds.count) builds"
        case "memory": return snapshot.system.swapPerSec >= 1_048_576 ? "Swapping" : "Memory"
        case "disk-space": return "Disk"
        case "ssd-wear": return "SSD"
        default: return finding.id.hasPrefix("runaway") ? "CPU" : "!"
        }
    }
}
