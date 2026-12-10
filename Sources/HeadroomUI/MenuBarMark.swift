import AppKit

/// The app's own mark in the menu bar: the icon's H, with its crossbar as high as the memory is full. What is
/// left above the crossbar is the headroom.
@MainActor
enum MenuBarMark {
    static let size = NSSize(width: 14, height: 14)
    private static let stroke: CGFloat = 2.5
    /// Half points are whole pixels on a Retina screen, so the crossbar stays sharp and only moves when it
    /// would move a pixel.
    private static let step: CGFloat = 0.5
    /// Where the crossbar leaves the bottom. A Mac in use is never below this, and starting here leaves the
    /// posts' length for the range that matters.
    private static let floor = 0.4
    private static var drawn: [Int: NSImage] = [:]

    /// How many steps up the crossbar sits: none up to `floor`, all the way up when everything is used.
    static func steps(_ usedFraction: Double) -> Int {
        let height = min(max((usedFraction - floor) / (1 - floor), 0), 1)
        return Int((height * (size.height - stroke) / step).rounded())
    }

    /// The same image for the same step, so the menu bar is not redrawn with every sample.
    static func image(usedFraction: Double) -> NSImage {
        let steps = steps(usedFraction)
        if let image = drawn[steps] { return image }
        let image = NSImage(size: size, flipped: false) { bounds in
            NSColor.black.setFill()
            let posts = [bounds.minX + 1, bounds.maxX - 1 - stroke]
            for x in posts {
                NSBezierPath(roundedRect: NSRect(x: x, y: 0, width: stroke, height: bounds.height),
                             xRadius: stroke / 2, yRadius: stroke / 2).fill()
            }
            // From the middle of one post to the middle of the other, so their round ends leave no gap.
            NSRect(x: posts[0] + stroke / 2, y: CGFloat(steps) * step, width: posts[1] - posts[0], height: stroke).fill()
            return true
        }
        // The menu bar colours it: dark, light or tinted.
        image.isTemplate = true
        drawn[steps] = image
        return image
    }
}
