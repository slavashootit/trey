// The app icon and the menu bar glyph, drawn in code.
import AppKit

enum AppIcon {
    static func image(size: CGFloat = 1024) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            let inset = r.insetBy(dx: size * 0.08, dy: size * 0.08)
            let path = NSBezierPath(roundedRect: inset, xRadius: size * 0.22, yRadius: size * 0.22)
            NSGradient(colors: [
                NSColor(calibratedRed: 0.23, green: 0.25, blue: 0.29, alpha: 1),
                NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.12, alpha: 1),
            ])?.draw(in: path, angle: -90)
            path.addClip()
            func dots(y: CGFloat, count: Int, diameter: CGFloat, alpha: CGFloat) {
                let gap = diameter * 0.42
                let total = CGFloat(count) * diameter + CGFloat(count - 1) * gap
                var x = r.midX - total / 2
                NSColor.white.withAlphaComponent(alpha).setFill()
                for _ in 0..<count {
                    NSBezierPath(ovalIn: NSRect(x: x, y: y, width: diameter, height: diameter)).fill()
                    x += diameter + gap
                }
            }
            dots(y: size * 0.30, count: 4, diameter: size * 0.12, alpha: 1)
            dots(y: size * 0.54, count: 6, diameter: size * 0.068, alpha: 0.5)
            return true
        }
    }

    static func menuImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.black.setFill()
        NSBezierPath(roundedRect: NSRect(x: 1, y: 2, width: 16, height: 6), xRadius: 1.6, yRadius: 1.6).fill()
        NSBezierPath(roundedRect: NSRect(x: 2.2, y: 10.2, width: 13.6, height: 4.4), xRadius: 1.3, yRadius: 1.3).fill()
        img.unlockFocus()
        img.isTemplate = true
        return img
    }
}
