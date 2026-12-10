import AppKit
import HeadroomCore
import SwiftUI

/// Lun's design system, from the brand book (tokens.css). The rules that shape every view: text in ink,
/// one filled button in a view, one control in a row, one line of explanation. Colour comes from two places only:
/// the menu's tint says how the Mac is doing, the way a Lun space tints its window, and the memory bar
/// gives each app a colour of its own.
enum Lun {
    // Colour.
    static let ground = dynamic(0xFFFFFF, 0x1C1C1C)
    /// The menu while the Mac keeps up, and while it is slow: Lun's green and orange over the frame.
    static let tintCalm = dynamic(0xE4EFE9, 0x17261F)
    static let tintSlow = dynamic(0xF6EAD9, 0x302517)
    /// Cards on the tint: made of the page, lifted off it.
    static let raised = dynamic(0xFFFFFF, 0xFFFFFF, darkAlpha: 0.14)
    /// Fields and notices on the tint.
    static let field = dynamic(0xFFFFFF, 0xFFFFFF, lightAlpha: 0.62, darkAlpha: 0.08)
    static let ink = dynamic(0x171717, 0xEDEDED)
    /// Secondary text and resting symbols.
    static let muted = dynamic(0x5A5A5A, 0xA3A3A3)
    /// Disabled controls and decoration. Never text.
    static let faint = dynamic(0xD4D4D4, 0x525252)
    /// Dividers between rows; Lun has no other borders.
    static let hairline = dynamic(0x171717, 0xEDEDED, lightAlpha: 0.10, darkAlpha: 0.11)
    /// Resting fills: fields, tinted buttons, groups of rows.
    static let wash = dynamic(0x171717, 0xEDEDED, lightAlpha: 0.07, darkAlpha: 0.08)
    /// Under the pointer, on any surface.
    static let hover = dynamic(0x171717, 0xEDEDED, lightAlpha: 0.04, darkAlpha: 0.05)
    /// Something is wrong. Only as text or a dot, and always beside a word.
    static let unsafe = dynamic(0xB5540A, 0xFABF24)
    /// Time the Mac was slow, on the day's chart and beside each moment. Never one of the series.
    static let slow = dynamic(0xF59E33, 0xF59E33)
    /// The memory bar's colours, in a fixed order: blue, green, violet, crimson. Every pair stays apart for
    /// colour-blind readers too, in both appearances; the legend names each one.
    static let series = [dynamic(0x4A90F5, 0x5A9CF7), dynamic(0x35B57E, 0x35B57E), dynamic(0x7A3FE6, 0x8D58EE),
                         dynamic(0xDD2A5F, 0xE23D6B)]
    /// The apps and processes too small to name, counted together.
    static let rest = dynamic(0xB4B4B4, 0x7A7A7A)
    /// macOS itself, beside `rest`: far enough from it and from the bar's empty end to tell all three apart.
    static let system = dynamic(0x7E7E7E, 0xA8A8A8)

    // Type: San Francisco at the Mac's own sizes. Weight before size.
    /// The one number the menu is about.
    static let hero = Font.system(size: 26, weight: .semibold)
    static let title2 = Font.system(size: 17, weight: .semibold)
    static let title3 = Font.system(size: 15, weight: .medium)
    static let button = Font.system(size: 13, weight: .medium)
    static let body = Font.system(size: 13)
    static let callout = Font.system(size: 12)
    static let calloutLabel = Font.system(size: 12, weight: .medium)
    static let subheadline = Font.system(size: 11)

    // Shape and space.
    static let space1: CGFloat = 4
    static let space15: CGFloat = 6
    static let space2: CGFloat = 8
    static let space3: CGFloat = 12
    static let space4: CGFloat = 16
    static let space6: CGFloat = 24
    /// Fields, groups and everything else in the menu's plane.
    static let radius: CGFloat = 10
    /// Fields and notices.
    static let rowHeight: CGFloat = 32

    // Motion: glide between two places, settle for what arrives or leaves, quick for state that changes in place.
    static let glide = Animation.spring(response: 0.34, dampingFraction: 0.82)
    static let settle = Animation.spring(response: 0.30, dampingFraction: 0.86)
    static let quick = Animation.easeOut(duration: 0.14)
    /// Pressing gives a little, the same everywhere.
    static let give: CGFloat = 0.97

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
    /// The one title of a view.
    func lunTitle() -> some View {
        font(Lun.title2).tracking(-0.17).foregroundStyle(Lun.ink)
    }
}

// MARK: - Buttons

/// A pill. Filled is the one thing the view is for, tinted is everything else that needs to look like a button,
/// plain is the way out beside a filled one. Labels are words only.
struct LunButtonStyle: ButtonStyle {
    enum Kind { case filled, tinted, plain }
    var kind = Kind.tinted
    /// 22 tall for the one control at the end of a row; 28 otherwise.
    var small = false

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, kind: kind, small: small)
    }

    private struct Pill: View {
        let configuration: Configuration
        let kind: Kind
        let small: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(small ? Lun.calloutLabel : Lun.button)
                .lineLimit(1)
                .foregroundStyle(label)
                .padding(.horizontal, small ? 10 : 14)
                .frame(height: small ? 22 : 28)
                .background(fill, in: Capsule())
                .overlay { if kind == .tinted && hovering && isEnabled { Capsule().fill(Lun.hover) } }
                .opacity(kind == .filled && hovering && isEnabled ? 0.86 : 1)
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? Lun.give : 1)
                .animation(Lun.quick, value: configuration.isPressed)
                .animation(Lun.quick, value: hovering)
                .onHover { hovering = $0 }
        }

        private var label: Color {
            guard isEnabled else { return Lun.faint }
            switch kind {
            case .filled: return Lun.ground
            case .tinted: return Lun.ink
            case .plain: return hovering ? Lun.ink : Lun.muted
            }
        }

        private var fill: Color {
            guard isEnabled else { return kind == .plain ? .clear : Lun.wash }
            switch kind {
            case .filled: return Lun.ink
            case .tinted: return Lun.wash
            case .plain: return .clear
            }
        }
    }
}

/// A plain word that lines up with the edge of the text around it: Rescan, Select all, Clear.
struct LunLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Link(configuration: configuration)
    }

    private struct Link: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(Lun.calloutLabel)
                .foregroundStyle(!isEnabled ? Lun.faint : hovering || configuration.isPressed ? Lun.ink : Lun.muted)
                .contentShape(Rectangle())
                .animation(Lun.quick, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// A button that is only a symbol, for actions everyone knows by shape. Always carries a tooltip.
struct IconButton: View {
    let symbol: String
    let help: String
    var small = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { IconLabel(symbol: symbol, small: small) }
            .buttonStyle(IconButtonStyle())
            .help(help)
    }
}

/// The symbol alone, for places that bring their own button (a menu).
struct IconLabel: View {
    let symbol: String
    var small = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: small ? 12 : 16, weight: .regular))
            .frame(width: small ? 20 : 26, height: small ? 20 : 26)
    }
}

struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Icon(configuration: configuration)
    }

    private struct Icon: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(hovering ? Lun.ink : Lun.muted)
                .background(hovering ? Lun.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
                .scaleEffect(configuration.isPressed ? Lun.give : 1)
                .animation(Lun.quick, value: hovering)
                .animation(Lun.quick, value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Rows and groups

/// A group of rows: a raised card with hairlines between the rows.
struct RowGroup<Data: RandomAccessCollection, Row: View>: View where Data.Element: Identifiable {
    let data: Data
    @ViewBuilder let row: (Data.Element) -> Row

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(data.enumerated()), id: \.element.id) { index, element in
                if index > 0 { Hairline().padding(.horizontal, Lun.space4) }
                row(element)
            }
        }
        .lunCard()
    }
}

extension View {
    /// The raised card a group sits on: the page's own colour, lifted a little off the tint.
    func lunCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: Lun.radius, style: .continuous)
        return clipShape(shape)
            .background(Lun.raised, in: shape)
            .overlay { shape.strokeBorder(.black.opacity(0.05), lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
    }

    /// A row's padding in a group.
    func lunRow() -> some View {
        padding(.vertical, Lun.space3)
            .padding(.horizontal, Lun.space4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row: its title, one line under it, and one quiet thing at the end.
struct RowText: View {
    let title: String
    var line: String?
    var lineLimit = 1
    var dim = false

    var body: some View {
        VStack(alignment: .leading, spacing: Lun.space1) {
            FadingLine(text: title, color: dim ? Lun.muted : Lun.ink)
            if let line {
                Text(line)
                    .font(Lun.callout)
                    .foregroundStyle(Lun.muted)
                    .lineLimit(lineLimit)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The label above a group: sentence case, with at most one plain thing at its end.
struct GroupLabel<Trailing: View>: View {
    let text: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text)
                .font(Lun.calloutLabel)
                .foregroundStyle(Lun.muted)
                .monospacedDigit()
            Spacer(minLength: Lun.space2)
            trailing
        }
        .padding(.horizontal, Lun.space4)
    }
}

extension GroupLabel where Trailing == EmptyView {
    init(_ text: String) {
        self.init(text: text) { EmptyView() }
    }
}

/// One line that fades out over its last 16 points when it doesn't fit, instead of ending in an ellipsis.
struct FadingLine: View {
    let text: String
    var font = Lun.body
    var color = Lun.ink

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line.frame(maxWidth: .infinity, alignment: .leading)
            line.fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
                .mask {
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 16)
                    }
                }
        }
    }

    private var line: some View {
        Text(text).font(font).foregroundStyle(color).lineLimit(1)
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Lun.hairline).frame(height: 1)
    }
}

/// Progress: a 3 point bar, wash track, ink fill. Never a colour.
struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Lun.wash)
                .overlay(alignment: .leading) {
                    Capsule().fill(Lun.ink).frame(width: proxy.size.width * min(max(fraction, 0), 1))
                }
        }
        .frame(height: 3)
    }
}

// MARK: - Notice and toast

/// One line for something that is going on and can be stopped, with the one way out at its end.
struct Notice: View {
    let text: String
    let answer: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: Lun.space2) {
            FadingLine(text: text, font: Lun.callout)
            Button(answer, action: action)
                .buttonStyle(LunButtonStyle(small: true))
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: Lun.rowHeight)
        .background(Lun.field, in: RoundedRectangle(cornerRadius: Lun.radius, style: .continuous))
    }
}

/// Two or three words that confirm what just happened, then leave.
struct Toast: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Lun.calloutLabel)
            .foregroundStyle(Lun.ink)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(Lun.ground, in: Capsule())
            .overlay { Capsule().strokeBorder(Lun.hairline, lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.04), radius: 3, y: 2)
            .shadow(color: .black.opacity(0.12), radius: 18, y: 12)
    }
}

// MARK: - Layout

/// Wraps pills onto as many lines as they need.
struct Flow: Layout {
    var spacing: CGFloat = Lun.space15
    /// Between lines; the same as `spacing` unless set.
    var lineSpacing: CGFloat?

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
                y += rowHeight + (lineSpacing ?? spacing)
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
