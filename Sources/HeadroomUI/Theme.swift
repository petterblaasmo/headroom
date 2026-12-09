import AppKit
import HeadroomCore
import SwiftUI

/// Lun's palette and type (lunbrowser.com): warm paper, near-black ink, one muted grey,
/// hairlines instead of boxes, and colour only where something needs attention.
enum Lun {
    static let paper = dynamic(0xFDFCFA, 0x141312)
    static let ink = dynamic(0x171717, 0xEDEDED)
    static let muted = dynamic(0x5A5A5A, 0xA3A3A3)
    static let faint = dynamic(0xB4B4B4, 0x5C5C5C)
    static let hairline = dynamic(0xE8E8E8, 0x2E2E2E)
    static let fill = dynamic(0x171717, 0xEDEDED, lightAlpha: 0.07, darkAlpha: 0.08)
    static let fillStrong = dynamic(0x171717, 0xEDEDED, lightAlpha: 0.13, darkAlpha: 0.15)
    static let eyebrow = dynamic(0xA8521B, 0xF0A46E)
    static let safe = dynamic(0x14803D, 0x4ADE80)
    static let unsafe = dynamic(0xB5540A, 0xFABF24)
    static let danger = dynamic(0xE0484F, 0xFF5A52)

    static let headline = Font.system(size: 19, weight: .semibold)
    static let body = Font.system(size: 13)
    static let label = Font.system(size: 13, weight: .medium)
    static let small = Font.system(size: 11.5)
    static let smallLabel = Font.system(size: 12, weight: .medium)

    private static func dynamic(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return rgb(isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }

    private static func rgb(_ hex: UInt32, alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Text {
    /// Lun's headings are semibold with tight tracking.
    func lunHeadline() -> some View {
        font(Lun.headline).tracking(-0.45).foregroundStyle(Lun.ink)
    }
}

// MARK: - Buttons

/// Lun's pills: ink for the one thing to do, a grey wash for the rest, red only to confirm a delete.
/// Drawn in SwiftUI (not NSButton) so it looks the same in the menu and in rendered screenshots.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, danger }
    var kind = Kind.secondary

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, kind: kind)
    }

    private struct Pill: View {
        let configuration: Configuration
        let kind: Kind
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(Lun.smallLabel)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(kind == .secondary ? Lun.ink : kind == .primary ? Lun.paper : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(background, in: Capsule())
                .contentShape(Capsule())
                .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
        }

        private var background: Color {
            switch kind {
            case .primary: Lun.ink
            case .secondary: configuration.isPressed ? Lun.fillStrong : Lun.fill
            case .danger: Lun.danger
            }
        }
    }
}

/// Plain muted text that darkens when pressed.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Lun.smallLabel)
            .foregroundStyle(configuration.isPressed ? Lun.ink : Lun.muted)
            .contentShape(Rectangle())
    }
}

/// A "Why" link that folds the long text away until asked for.
struct WhyToggle: View {
    @Binding var expanded: Bool
    var title = "Why"

    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
        }
        .buttonStyle(QuietButtonStyle())
    }
}

struct BackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Lun.fill, in: Circle())
        }
        .buttonStyle(QuietButtonStyle())
    }
}

// MARK: - Layout

/// Wraps pills onto as many lines as they need.
struct Flow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, arrange(bounds.width, subviews).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let ideal = view.sizeThatFits(.unspecified)
            let size = CGSize(width: min(ideal.width, width), height: ideal.height)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: y + rowHeight))
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Lun.hairline).frame(height: 1)
    }
}

/// A thin track with a filled part, for progress.
struct ThinBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Lun.fill)
                .overlay(alignment: .leading) {
                    Capsule().fill(Lun.ink).frame(width: proxy.size.width * min(max(fraction, 0), 1))
                }
        }
        .frame(height: 4)
    }
}

/// Scrolls only once the content is taller than `maxHeight`; shorter content takes its own height.
struct BoundedScroll<Content: View>: View {
    let maxHeight: CGFloat
    var anchor: UnitPoint?
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        if rendering {
            content
        } else {
            ScrollView {
                content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(anchor)
            .frame(height: min(max(height, 1), maxHeight))
        }
    }
}

extension EnvironmentValues {
    /// True while `HeadroomApp --render` draws the popover offscreen.
    @Entry public var isSnapshotRender = false
}

// MARK: - State colours

extension Severity {
    var color: Color {
        switch self {
        case .ok, .info: Lun.safe
        case .warning: Lun.unsafe
        case .critical: Lun.danger
        }
    }

    var word: String {
        switch self {
        case .ok, .info: "All good"
        case .warning: "Under strain"
        case .critical: "Overloaded"
        }
    }
}
