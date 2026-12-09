import AppKit
import HeadroomCore
import SwiftUI

/// Who holds the memory: one bar as wide as the Mac's RAM, and the names under it.
struct MemoryCard: View {
    let breakdown: MemoryBreakdown
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let bytes: UInt64
        let share: Double
        let color: Color
    }

    var body: some View {
        let entries = entries
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { proxy in
                // A 2 point gap of the card's own colour keeps neighbours apart without an outline.
                HStack(spacing: 2) {
                    ForEach(entries) { entry in
                        Rectangle()
                            .fill(entry.color)
                            .frame(width: max(2, proxy.size.width * entry.share - 2))
                            .help("\(entry.title) · \(Format.bytes(entry.bytes))")
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 14)
            .background(Lun.wash)
            .clipShape(Capsule())
            Flow(spacing: 14, lineSpacing: Lun.space15) {
                ForEach(entries) { entry in
                    HStack(spacing: Lun.space15) {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(entry.color)
                            .frame(width: 8, height: 8)
                        Text(entry.title).foregroundStyle(Lun.ink)
                        Text(Format.bytes(entry.bytes)).foregroundStyle(Lun.muted).monospacedDigit()
                    }
                    .font(Lun.callout)
                    .lineLimit(1)
                }
            }
        }
        .padding(.vertical, Lun.space3)
        .padding(.horizontal, Lun.space4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lunCard()
        .animation(reduceMotion ? nil : Lun.glide, value: breakdown.shares)
    }

    private var entries: [Entry] {
        let colors = HolderColours.assign(breakdown.holders)
        var entries = zip(breakdown.holders, zip(breakdown.shares, colors)).map { holder, rest in
            Entry(id: holder.id, title: holder.title, bytes: holder.bytes, share: rest.0, color: rest.1)
        }
        if breakdown.restShare >= 0.01 {
            entries.append(Entry(id: "rest", title: entries.isEmpty ? "In use" : "Other", bytes: breakdown.restBytes,
                                 share: breakdown.restShare, color: Lun.rest))
        }
        return entries
    }
}

/// Gives each holder one of the four series colours and lets it keep it. An app asks for the colour nearest
/// its icon; if a bigger holder already has that one, it takes the next free colour in the fixed order.
@MainActor
enum HolderColours {
    private static var assigned: [String: Int] = [:]
    private static var iconHues: [String: Double] = [:]
    /// The hues of `Lun.series`, in degrees.
    private static let hues: [Double] = [215, 154, 261, 342]

    static func assign(_ holders: [MemoryHolder]) -> [Color] {
        var used = Set<Int>()
        return holders.map { holder in
            var index = assigned[holder.id] ?? preferred(holder)
            if used.contains(index) { index = hues.indices.first { !used.contains($0) } ?? index }
            used.insert(index)
            assigned[holder.id] = index
            return Lun.series[index % Lun.series.count]
        }
    }

    private static func preferred(_ holder: MemoryHolder) -> Int {
        switch holder.kind {
        case .build: return 2
        case .agent: return 0
        case .languageServer: return 1
        default: break
        }
        if let path = holder.appPath, let hue = iconHue(path) {
            func distance(_ index: Int) -> Double {
                let d = abs(hues[index] - hue)
                return min(d, 360 - d)
            }
            return hues.indices.min { distance($0) < distance($1) } ?? 0
        }
        // No icon to go by: a colour that is at least the same every time.
        return Int(holder.id.utf8.reduce(UInt32(0)) { ($0 &* 31) &+ UInt32($1) } % UInt32(hues.count))
    }

    /// The hue most of the icon's coloured pixels share, or nil for an icon that is mostly grey.
    private static func iconHue(_ path: String) -> Double? {
        if let known = iconHues[path] { return known < 0 ? nil : known }
        let hue = measureHue(of: NSWorkspace.shared.icon(forFile: path))
        iconHues[path] = hue ?? -1
        return hue
    }

    private static func measureHue(of icon: NSImage) -> Double? {
        let size = 32
        var rect = CGRect(x: 0, y: 0, width: size, height: size)
        guard let image = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: rect)
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: size * size * 4)
        var bins = [Double](repeating: 0, count: 12)
        var coloured = 0
        for index in 0..<(size * size) {
            let alpha = Double(pixels[index * 4 + 3]) / 255
            guard alpha > 0.5 else { continue }
            let r = Double(pixels[index * 4]) / 255 / alpha
            let g = Double(pixels[index * 4 + 1]) / 255 / alpha
            let b = Double(pixels[index * 4 + 2]) / 255 / alpha
            let high = max(r, g, b), delta = high - min(r, g, b)
            // Grey, white and black say nothing about the icon's colour.
            guard high > 0.2, delta / high > 0.3 else { continue }
            var hue = high == r ? (g - b) / delta : high == g ? 2 + (b - r) / delta : 4 + (r - g) / delta
            hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
            bins[Int(hue / 30) % 12] += delta
            coloured += 1
        }
        guard coloured * 20 >= size * size, let top = bins.indices.max(by: { bins[$0] < bins[$1] }) else { return nil }
        return Double(top) * 30 + 15
    }
}
