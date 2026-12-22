// Carrying one of our icons between the row, the side panel and «away».
import AppKit

@MainActor final class IconDrag {
    let path: String
    private let store: Store
    private let bar: BarView
    private let drawer: () -> DrawerView?
    private let ghost: NSPanel
    private let picture = NSImageView()
    private let label = NSTextField(labelWithString: L("Прибрати", "Remove"))
    private let plate = NSView()
    private enum Goal: Equatable { case row(Int), side(Int), away, home }
    private var goal = Goal.home
    private var arrowTimer: Timer?
    private let start = Pointer.at()
    private var farthest: CGFloat = 0
    private let guest: Bool
    /// Its place waits for it until it is over another one, so nothing slides away from under the pointer.
    private let homeSlot: Int?
    private let homeCell: Int?
    /// Started in the drawer: that view gets the mouse-up, so the drag cannot outlive it.
    let fromDrawer: Bool
    private static let box = NSSize(width: 120, height: 130)

    init(path: String, image: NSImage?, fromDrawer: Bool, store: Store, bar: BarView, drawer: @escaping () -> DrawerView?) {
        self.path = path
        self.fromDrawer = fromDrawer
        guest = store.promoted.contains(path)
        homeSlot = store.primary.firstIndex(of: path)
        homeCell = store.hidden.firstIndex(of: path)
        self.store = store
        self.bar = bar
        self.drawer = drawer
        ghost = NSPanel(contentRect: NSRect(origin: .zero, size: Self.box), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.hasShadow = false
        ghost.ignoresMouseEvents = true
        ghost.level = Alerts.level
        ghost.isReleasedWhenClosed = false
        ghost.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let side = (image?.size.width ?? 48) * 1.12
        let view = NSView(frame: NSRect(origin: .zero, size: Self.box))
        view.wantsLayer = true
        picture.image = image
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.frame = NSRect(x: (Self.box.width - side) / 2, y: 50 - side / 2, width: side, height: side)
        picture.wantsLayer = true
        picture.shadow = {
            let s = NSShadow()
            s.shadowColor = .black.withAlphaComponent(0.35)
            s.shadowBlurRadius = 10
            s.shadowOffset = NSSize(width: 0, height: -4)
            return s
        }()
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.sizeToFit()
        plate.wantsLayer = true
        plate.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        plate.layer?.cornerRadius = 11
        plate.frame = NSRect(x: (Self.box.width - label.frame.width - 18) / 2, y: 50 + side / 2 + 8, width: label.frame.width + 18, height: 22)
        label.setFrameOrigin(NSPoint(x: 9, y: (22 - label.frame.height) / 2))
        plate.addSubview(label)
        plate.alphaValue = 0
        view.addSubview(picture)
        view.addSubview(plate)
        ghost.contentView = view
        move()
        ghost.orderFrontRegardless()
        bar.lift(path, gap: homeSlot)
        drawer()?.lift(path, gap: homeCell)
        move()
    }

    func move() {
        let at = Pointer.at()
        ghost.setFrameOrigin(NSPoint(x: at.x - Self.box.width / 2, y: at.y - 50))
        farthest = max(farthest, hypot(at.x - start.x, at.y - start.y))
        if !bar.overArrow(at) {
            arrowTimer?.invalidate()
            arrowTimer = nil
        } else if arrowTimer == nil, !store.drawerOpen {
            // A resting pointer sends no events, hence a timer.
            let t = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.bar.overArrow(Pointer.at()) else { return }
                    self.store.drawerOpen = true
                    self.drawer()?.lift(self.path, gap: nil)
                }
            }
            RunLoop.main.add(t, forMode: .common)
            arrowTimer = t
        }

        let next: Goal
        if let slot = drawer()?.slot(at: at, own: true) { next = .side(slot) }
        else if let slot = bar.slot(at: at, own: true, guest: guest) { next = .row(slot) }
        else if !store.isStranger(path), bar.overTrash(at) || at.y > bar.topOnScreen + 90 { next = .away }
        else { next = .home }
        guard next != goal else { return }
        goal = next
        if case .row(let i) = next { bar.setGap(i) } else { bar.setGap(next == .home ? homeSlot : nil) }
        if case .side(let i) = next { drawer()?.setGap(i) } else { drawer()?.setGap(next == .home ? homeCell : nil) }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.12
            plate.animator().alphaValue = next == .away ? 1 : 0
            picture.animator().alphaValue = next == .away ? 0.6 : 1
        }
    }

    func cancel() {
        goal = .home
        farthest = .infinity
        end()
    }

    func end() {
        arrowTimer?.invalidate()
        arrowTimer = nil
        let slip = farthest < 10
        if slip { goal = .home }
        let at = Pointer.at()
        let foot = NSPoint(x: at.x, y: at.y - picture.frame.height / 2)
        let side = drawer()
        let savedAt: Int? = if case .side(let slot) = goal { side?.savedIndex(slot) } else { nil }
        // Put the list in order first, then let both views see the final picture once.
        switch goal {
        case .row(let i): store.place(path, to: .primary, index: i)
        case .side: store.place(path, to: .secondary, index: savedAt)
        case .away: store.remove(path)
        case .home: break
        }
        bar.land(path, from: foot)
        side?.land(path, from: foot)
        bar.finishDrag()
        side?.finishDrag()
        ghost.orderOut(nil)
        // The hand slipped a little while clicking.
        if slip { store.open(path) }
        if goal != .home { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    }
}
