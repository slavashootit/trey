// Springs stepped by one display link. Everything on the bar moves through these, so a change
// in the middle of a movement continues from where things are instead of jumping.
import AppKit

struct Spring {
    var value: CGFloat
    var target: CGFloat
    var velocity: CGFloat = 0
    /// Seconds of one swing, and how much of it is damped away (1 = no overshoot).
    var response: CGFloat = 0.30
    var damping: CGFloat = 0.86

    init(_ v: CGFloat, response: CGFloat = 0.30, damping: CGFloat = 0.86) {
        value = v
        target = v
        self.response = response
        self.damping = damping
    }

    mutating func snap(_ v: CGFloat) { value = v; target = v; velocity = 0 }

    /// Returns true while it is still moving.
    @discardableResult
    mutating func step(_ dt: CGFloat, epsilon: CGFloat = 0.05) -> Bool {
        if value == target, velocity == 0 { return false }
        let w = 2 * CGFloat.pi / response
        var left = min(dt, 1.0 / 20)
        while left > 0 {
            let h = min(left, 1.0 / 240)
            velocity += (-w * w * (value - target) - 2 * damping * w * velocity) * h
            value += velocity * h
            left -= h
        }
        if abs(value - target) < epsilon, abs(velocity) < epsilon * 20 {
            value = target
            velocity = 0
            return false
        }
        return true
    }
}

/// Where the pointer is. The interface test moves its own instead of the user's.
@MainActor enum Pointer { static var at: () -> NSPoint = { NSEvent.mouseLocation } }

enum Motion {
    /// System setting «Зменшити рух»: things appear in place.
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func quietly(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    /// A launching app hops until it is ready. Runs in the render server, so it costs us nothing.
    static func hop(height: CGFloat) -> CAAnimation {
        let a = CAKeyframeAnimation(keyPath: "position.y")
        a.values = [0, height, 0, height * 0.28, 0]
        a.keyTimes = [0, 0.32, 0.64, 0.80, 0.94]
        a.timingFunctions = [.init(name: .easeOut), .init(name: .easeIn), .init(name: .easeOut), .init(name: .easeIn)]
        a.duration = 0.72
        a.isAdditive = true
        a.repeatCount = .infinity
        return a
    }
}

/// Runs only while something moves.
@MainActor final class Ticker: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private weak var view: NSView?
    private let step: (CGFloat) -> Bool

    init(view: NSView, step: @escaping (CGFloat) -> Bool) {
        self.view = view
        self.step = step
    }

    var running: Bool { link != nil }

    func start() {
        guard link == nil, let view else { return }
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        last = 0
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = l.targetTimestamp
        let dt = last == 0 ? 1.0 / 120 : now - last
        last = now
        if !step(CGFloat(max(0, dt))) { stop() }
    }
}
