// One icon: picture, running dot, unread badge. Plain layers moved by springs.
import AppKit

@MainActor final class Tile {
    let id: String
    let root = CALayer()
    private let icon = CALayer()
    private let dot = CALayer()
    private var badge: CALayer?
    private var badgeText: CALayer?
    private var label = ""
    private var picture: CGImage?
    private var hopping = false

    /// Bottom center of the icon, in the container.
    var x: Spring
    var y: Spring
    var size: Spring
    var scale = Spring(1, response: 0.26, damping: 0.72)
    var alpha = Spring(0, response: 0.22, damping: 1)
    private var dotWidth = Spring(4, response: 0.30, damping: 0.8)
    private var dotAlpha = Spring(0, response: 0.25, damping: 1)
    var leaving = false

    static let dotGap: CGFloat = 4

    init(id: String, x: CGFloat, y: CGFloat, size: CGFloat) {
        self.id = id
        self.x = Spring(x)
        self.y = Spring(y)
        self.size = Spring(size)
        icon.anchorPoint = CGPoint(x: 0.5, y: 0)
        icon.contentsGravity = .resizeAspect
        icon.minificationFilter = .trilinear
        dot.cornerCurve = .continuous
        root.addSublayer(dot)
        root.addSublayer(icon)
        scale.snap(0.6)
        scale.target = 1
        alpha.target = 1
    }

    func show(_ image: CGImage?) {
        guard image !== picture else { return }
        picture = image
        Motion.quietly { icon.contents = image }
    }

    func state(running: Bool, front: Bool, color: NSColor) {
        dotAlpha.target = running ? (front ? 0.95 : 0.45) : 0
        dotWidth.target = front ? 12 : 4
        Motion.quietly { dot.backgroundColor = color.cgColor }
    }

    func hop(_ on: Bool) {
        guard on != hopping else { return }
        hopping = on
        if on {
            if Motion.reduced {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1
                pulse.toValue = 0.45
                pulse.duration = 0.6
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                icon.add(pulse, forKey: "hop")
            } else {
                icon.add(Motion.hop(height: size.target * 0.38), forKey: "hop")
            }
        } else {
            icon.removeAnimation(forKey: "hop")
        }
    }

    func badge(_ text: String?, scale contents: CGFloat) {
        let next = text ?? ""
        guard next != label else { return }
        label = next
        guard !next.isEmpty else {
            badge?.removeFromSuperlayer()
            badge = nil
            badgeText = nil
            return
        }
        let pill = badge ?? CALayer()
        let words = badgeText ?? CALayer()
        Motion.quietly {
            if badge == nil {
                pill.backgroundColor = NSColor.systemRed.cgColor
                pill.anchorPoint = CGPoint(x: 1, y: 1)
                pill.addSublayer(words)
                icon.addSublayer(pill)
            }
            badgeScale = contents
        }
        badge = pill
        badgeText = words
        badgeSide = 0
        placeBadge(size.value)
    }

    private var badgeSide: CGFloat = 0
    private var badgeScale: CGFloat = 2

    private func placeBadge(_ side: CGFloat) {
        guard let badge, let badgeText else { return }
        let h = max(12, (side * 0.32).rounded())
        // Hangs over the corner: a long counter must not hide the icon.
        badge.position = CGPoint(x: side + min(6, side * 0.13), y: side + min(4, side * 0.09))
        guard h != badgeSide else { return }
        badgeSide = h
        let text = label.count > 4 ? String(label.prefix(3)) + "…" : label
        // Drawn a little larger than shown: the icon under it grows on hover.
        guard let words = Apps.words(text, font: .systemFont(ofSize: h * 0.70, weight: .semibold), color: .white, maxWidth: 80, scale: badgeScale * 1.25) else { return }
        let w = max(h, (words.size.width + h * 0.52).rounded(.up))
        badgeText.contents = words.image
        badge.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        badge.cornerRadius = h / 2
        badgeText.frame = CGRect(x: (w - words.size.width) / 2, y: (h - words.size.height) / 2, width: words.size.width, height: words.size.height)
    }

    func snap() {
        x.snap(x.target); y.snap(y.target); size.snap(size.target); scale.snap(scale.target)
        alpha.snap(alpha.target); dotWidth.snap(dotWidth.target); dotAlpha.snap(dotAlpha.target)
    }

    func step(_ dt: CGFloat) -> Bool {
        var moving = x.step(dt)
        moving = y.step(dt) || moving
        moving = size.step(dt) || moving
        moving = scale.step(dt, epsilon: 0.002) || moving
        moving = alpha.step(dt, epsilon: 0.004) || moving
        moving = dotWidth.step(dt) || moving
        moving = dotAlpha.step(dt, epsilon: 0.004) || moving
        return moving
    }

    /// Call inside Motion.quietly.
    func apply(dx: CGFloat = 0, dy: CGFloat = 0) {
        let s = size.value
        root.position = CGPoint(x: x.value + dx, y: y.value + dy)
        root.opacity = Float(min(max(alpha.value, 0), 1))
        if icon.bounds.width != s {
            icon.bounds = CGRect(x: 0, y: 0, width: s, height: s)
            placeBadge(s)
        }
        icon.position = .zero
        icon.setAffineTransform(CGAffineTransform(scaleX: scale.value, y: scale.value))
        let w = max(3, dotWidth.value)
        dot.frame = CGRect(x: -w / 2, y: -Self.dotGap - 4, width: w, height: 4)
        dot.cornerRadius = 2
        dot.opacity = Float(min(max(dotAlpha.value, 0), 1))
    }
}

/// VoiceOver sees each icon as a button.
final class TileElement: NSAccessibilityElement {
    var press: () -> Void = {}
    var menu: () -> Void = {}
    override func accessibilityPerformPress() -> Bool { press(); return true }
    override func accessibilityPerformShowMenu() -> Bool { menu(); return true }
}
