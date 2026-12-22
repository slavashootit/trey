// How the bar is drawn. Geometry of the row is shared (BarLayout), a look only dresses it.
import AppKit

enum Look: String, CaseIterable {
    case capsule, glass, shelf
    static let standard = Look.glass

    var title: String {
        switch self {
        case .capsule: L("Капсула", "Capsule")
        case .glass: L("Скло", "Glass")
        case .shelf: L("Полиця", "Shelf")
        }
    }

    /// Gap between the bar and the bottom of the display.
    var lift: CGFloat { self == .shelf ? 0 : 6 }
    var fullWidth: Bool { self == .shelf }

    func radius(_ height: CGFloat) -> CGFloat {
        switch self {
        case .capsule: height / 2
        case .glass: min(height * 0.42, 24)
        case .shelf: 0
        }
    }
}

/// The background of the bar and of the drawer.
@MainActor final class Surface: NSView {
    private var effect: NSView?
    private let edge = CALayer()
    private let shade = CALayer()
    private(set) var look: Look?
    private var plain = false
    var radius: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        shade.zPosition = -1
        layer?.addSublayer(shade)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func dress(_ next: Look) {
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        guard next != look || solid != plain else { return paint() }
        look = next
        plain = solid
        effect?.removeFromSuperview()
        if next == .glass, !solid, #available(macOS 26.0, *) {
            let g = NSGlassEffectView(frame: bounds)
            g.style = .regular
            effect = g
        } else {
            let e = NSVisualEffectView(frame: bounds)
            e.material = next == .shelf ? .underWindowBackground : .hudWindow
            e.blendingMode = .behindWindow
            e.state = .active
            e.wantsLayer = true
            e.layer?.masksToBounds = true
            e.layer?.cornerCurve = .continuous
            effect = e
        }
        addSubview(effect!)
        edge.removeFromSuperlayer()
        layer?.addSublayer(edge)
        edge.zPosition = 1
        paint()
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() { paint() }

    private func paint() {
        let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            Motion.quietly {
                let line = strong ? NSColor.labelColor.withAlphaComponent(0.6) : (dark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.10))
                if look == .shelf {
                    edge.backgroundColor = (dark ? NSColor.white.withAlphaComponent(strong ? 0.7 : 0.30) : NSColor.white.withAlphaComponent(0.85)).cgColor
                    edge.borderWidth = 0
                } else {
                    edge.backgroundColor = nil
                    edge.borderColor = line.cgColor
                    // Liquid Glass brings its own rim.
                    edge.borderWidth = look == .glass && !strong && !plain ? 0 : 0.5
                }
                shade.shadowColor = NSColor.black.cgColor
                shade.shadowOpacity = look == .glass && !plain ? 0 : (dark ? 0.38 : 0.20)
                shade.shadowRadius = look == .shelf ? 7 : 9
                shade.shadowOffset = CGSize(width: 0, height: look == .shelf ? 1 : -2)
            }
        }
    }

    override func layout() {
        super.layout()
        arrange()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        arrange()
    }

    private func arrange() {
        guard let effect else { return }
        Motion.quietly {
            effect.frame = bounds
            if #available(macOS 26.0, *), let g = effect as? NSGlassEffectView { g.cornerRadius = radius } else { effect.layer?.cornerRadius = radius }
            edge.cornerCurve = .continuous
            if look == .shelf {
                edge.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
                edge.cornerRadius = 0
            } else {
                edge.frame = bounds
                edge.cornerRadius = radius
            }
            shade.frame = bounds
            // Shadow only outside the shape, or it would darken the see-through material from below.
            let ring = CGMutablePath()
            ring.addPath(CGPath(roundedRect: bounds, cornerWidth: min(radius, bounds.width / 2), cornerHeight: min(radius, bounds.height / 2), transform: nil))
            shade.shadowPath = ring
            let mask = shade.mask as? CAShapeLayer ?? CAShapeLayer()
            let hole = CGMutablePath()
            hole.addRect(bounds.insetBy(dx: -40, dy: -40))
            hole.addPath(ring)
            mask.path = hole
            mask.fillRule = .evenOdd
            shade.mask = mask
        }
    }
}
