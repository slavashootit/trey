// The main row. The window is a fixed, see-through canvas along the bottom of the display (clicks fall
// through where nothing is drawn). Only what is inside moves, so the bar never lags behind its icons.
import AppKit

@MainActor final class BarView: NSView {
    enum Hit: Equatable { case tile(String), arrow, handle, trash, empty }
    /// What stays put on screen while the bar changes its width.
    enum Anchor: Equatable { case center, left(CGFloat), right(CGFloat), handle(CGFloat) }

    static let headroom: CGFloat = 96

    private let store: Store
    private let surface = Surface()
    private let stage = NSView()
    private let catcher = CALayer()
    private let tip = TipView()
    private var tiles: [String: Tile] = [:]
    private var pinned: [String] = []
    private var guests: [String] = []
    private(set) var slots = BarLayout.slots(pinned: 0, guests: 0, icon: 48, maxWidth: 2000)

    private var left = Spring(0)
    private var width = Spring(100)
    private var tall = Spring(60)
    private var ruleX = Spring(0), ruleA = Spring(0, response: 0.2, damping: 1)
    private var handleX = Spring(0), handleA = Spring(0.55, response: 0.2, damping: 1)
    private var arrowX = Spring(0), arrowTurn = Spring(0, response: 0.34, damping: 0.8), arrowA = Spring(0, response: 0.2, damping: 1)
    private let rule = CALayer(), handle = CALayer(), arrowPlate = CALayer()
    private let arrow = CAShapeLayer()
    private lazy var ticker = Ticker(view: self) { [weak self] dt in self?.step(dt) ?? false }
    private var placed = false

    private var hover: Hit?
    private var gap: Int?
    private var dragged: String?
    private var landing: [String: NSPoint] = [:]
    private var dropHot: String?
    private(set) var anchor = Anchor.center

    /// Screen rect of the bar where it is heading, without animation. The strip and the drawer use this.
    var onSettled: () -> Void = {}
    var onDrag: (String, NSImage?, NSEvent) -> Void = { _, _, _ in }
    var onDragMoved: () -> Void = {}
    var onDragEnded: () -> Void = {}
    var barMenu: () -> NSMenu = { NSMenu() }

    init(store: Store) {
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        stage.wantsLayer = true
        addSubview(surface)
        addSubview(stage)
        addSubview(tip)
        // Almost nothing, but enough for the system to give us clicks between the bar and the edge of the display.
        catcher.backgroundColor = NSColor.black.withAlphaComponent(0.004).cgColor
        layer?.insertSublayer(catcher, at: 0)
        rule.cornerRadius = 0.5
        handle.cornerRadius = 0.5
        arrowPlate.cornerCurve = .continuous
        arrow.fillColor = nil
        arrow.lineWidth = 2
        arrow.lineCap = .round
        arrow.lineJoin = .round
        for l in [rule, handle, arrowPlate, arrow] { stage.layer?.addSublayer(l) }
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L("Трей", "Tray"))
    }
    required init?(coder: NSCoder) { fatalError() }

    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }
    private var lift: CGFloat { store.look.lift }

    // MARK: layout

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        stage.frame = bounds
        update(animated: false)
    }

    private var maxWidth: CGFloat { max(320, bounds.width - 24) }

    /// Where the bar will stand, in this view. The shelf spans the display, its icons still sit in the middle.
    private var goal: CGRect { CGRect(x: left.target, y: lift, width: width.target, height: tall.target) }
    var barOnScreen: CGRect { window.map { $0.convertToScreen(goal) } ?? goal }
    var topOnScreen: CGFloat { barOnScreen.maxY }
    var arrowOnScreen: CGFloat { barOnScreen.minX + slots.arrow.midX }

    func setAnchor(_ next: Anchor) {
        guard next != anchor else { return }
        anchor = next
        update(animated: true)
    }

    /// Keep an edge where it is right now (the drawer hangs on the right one).
    func holdRight() { setAnchor(.right(goal.maxX)) }

    func update(animated: Bool) {
        guard bounds.width > 100 else { return }
        pinned = store.primary.filter { $0 != dragged }
        // A guest being carried leaves a pale copy behind until it is over the pinned icons.
        guests = store.promoted.filter { $0 != dragged || gap == nil }
        slots = BarLayout.slots(pinned: pinned.count + (gap == nil ? 0 : 1), guests: guests.count, icon: store.iconSize, maxWidth: maxWidth)

        width.target = slots.width
        tall.target = slots.height
        var x = bounds.midX - slots.width / 2
        switch anchor {
        case .center: break
        case .left(let v): x = v
        case .right(let v): x = v - slots.width
        case .handle(let v): x = v - slots.handle
        }
        left.target = min(max(x, 12), bounds.width - 12 - slots.width).rounded()

        ruleX.target = slots.rule ?? slots.handle
        ruleA.target = slots.rule == nil ? 0 : 1
        handleX.target = slots.handle
        arrowX.target = slots.arrow.midX
        arrowTurn.target = store.drawerOpen ? 1 : 0

        surface.dress(store.look)
        let ink = inkColors()
        var alive: Set<String> = [Trash.id]
        for (i, path) in pinned.enumerated() {
            let cell = slots.pinned[gap.map { i >= $0 ? i + 1 : i } ?? i]
            place(path, cell, ink.dot)
            alive.insert(path)
        }
        for (i, path) in guests.enumerated() where !alive.contains(path) {
            place(path, slots.guests[i], ink.dot)
            tiles[path]?.alpha.target = path == dragged ? 0.35 : 1
            alive.insert(path)
        }
        place(Trash.id, slots.trash, ink.dot)
        for (id, tile) in tiles where !alive.contains(id) {
            tile.leaving = true
            tile.alpha.target = 0
            tile.scale.target = 0.6
            if id == dragged { tile.alpha.snap(0) }   // it is under the pointer now
        }
        landing = [:]
        refreshHover()
        if !placed || !animated || Motion.reduced { snap() }
        placed = true
        apply()
        ticker.start()
        refreshTracking()
        refreshAccessibility()
    }

    private func place(_ id: String, _ cell: CGRect, _ dot: NSColor) {
        let tile: Tile
        if let old = tiles[id], !old.leaving { tile = old } else {
            tiles[id]?.root.removeFromSuperlayer()
            tile = Tile(id: id, x: cell.midX, y: lift + cell.minY, size: cell.width)
            if let from = landing[id], let window {
                let p = convert(window.convertPoint(fromScreen: from), from: nil)
                tile.x.value = p.x - left.value
                tile.y.value = p.y
                tile.scale.snap(1)
                tile.alpha.snap(1)
            }
            tiles[id] = tile
            stage.layer?.addSublayer(tile.root)
        }
        tile.x.target = cell.midX
        tile.y.target = lift + cell.minY
        tile.size.target = cell.width
        if id == Trash.id {
            tile.show(Apps.trash(full: store.trashFull, points: cell.width, scale: scale))
        } else {
            tile.show(Apps.image(id, points: cell.width, scale: scale) ?? Apps.missing(points: cell.width, scale: scale))
            tile.state(running: store.isRunning(id), front: store.isFront(id), color: dot)
            tile.badge(store.badge(id), scale: scale)
            tile.hop(store.launching.contains(id))
        }
    }

    private func inkColors() -> (dot: NSColor, line: NSColor, plate: NSColor) {
        var out = (dot: NSColor.white, line: NSColor.white, plate: NSColor.white)
        let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let ink = NSColor.labelColor.usingColorSpace(.deviceRGB) ?? .white
            out = (ink.withAlphaComponent(1), ink.withAlphaComponent(strong ? 0.7 : 0.26), ink.withAlphaComponent(0.13))
        }
        return out
    }

    override func viewDidChangeEffectiveAppearance() {
        Apps.forgetImages()
        update(animated: true)
    }

    // MARK: motion

    private func snap() {
        left.snap(left.target); width.snap(width.target); tall.snap(tall.target)
        ruleX.snap(ruleX.target); ruleA.snap(ruleA.target); handleX.snap(handleX.target)
        arrowX.snap(arrowX.target); arrowTurn.snap(arrowTurn.target)
        tiles.values.forEach { $0.snap() }
    }

    private func step(_ dt: CGFloat) -> Bool {
        var moving = left.step(dt)
        moving = width.step(dt) || moving
        moving = tall.step(dt) || moving
        moving = ruleX.step(dt) || moving
        moving = ruleA.step(dt, epsilon: 0.004) || moving
        moving = handleX.step(dt) || moving
        moving = handleA.step(dt, epsilon: 0.004) || moving
        moving = arrowX.step(dt) || moving
        moving = arrowTurn.step(dt, epsilon: 0.002) || moving
        moving = arrowA.step(dt, epsilon: 0.004) || moving
        for tile in tiles.values { moving = tile.step(dt) || moving }
        moving = tip.step(dt) || moving
        apply()
        if !moving {
            for (id, tile) in tiles where tile.leaving {
                tile.root.removeFromSuperlayer()
                tiles[id] = nil
            }
        }
        return moving
    }

    private func apply() {
        let ink = inkColors()
        Motion.quietly {
            let bar = CGRect(x: left.value, y: lift, width: width.value, height: tall.value)
            surface.radius = store.look.radius(tall.value)
            surface.frame = store.look.fullWidth ? CGRect(x: 0, y: 0, width: bounds.width, height: tall.value) : bar
            catcher.frame = CGRect(x: bar.minX, y: 0, width: bar.width, height: lift)
            let dx = left.value
            for tile in tiles.values { tile.apply(dx: dx) }
            let mid = lift + BarLayout.below + slots.icon / 2
            let line = (slots.icon * 0.62).rounded()
            rule.backgroundColor = ink.line.cgColor
            rule.opacity = Float(max(0, min(1, ruleA.value)))
            rule.frame = CGRect(x: dx + ruleX.value - 0.5, y: mid - line / 2, width: 1, height: line)
            handle.backgroundColor = ink.line.cgColor
            handle.opacity = Float(max(0, min(1, handleA.value)))
            handle.frame = CGRect(x: dx + handleX.value - 0.5, y: mid - line / 2, width: 1, height: line)
            let plate = CGRect(x: dx + arrowX.value - slots.arrow.width / 2, y: mid - 16, width: slots.arrow.width, height: 32)
            arrowPlate.frame = plate
            arrowPlate.cornerRadius = 9
            arrowPlate.backgroundColor = ink.plate.cgColor
            arrowPlate.opacity = Float(max(0, min(1, arrowA.value)))
            arrow.strokeColor = ink.dot.withAlphaComponent(0.85).cgColor
            arrow.bounds = CGRect(x: 0, y: 0, width: 6, height: 11)
            arrow.position = CGPoint(x: plate.midX, y: mid)
            if arrow.path == nil {
                let p = CGMutablePath()
                p.move(to: CGPoint(x: 0.5, y: 10.5))
                p.addLine(to: CGPoint(x: 5.5, y: 5.5))
                p.addLine(to: CGPoint(x: 0.5, y: 0.5))
                arrow.path = p
            }
            arrow.setAffineTransform(CGAffineTransform(rotationAngle: arrowTurn.value * .pi))
            tip.apply()
        }
    }

    // MARK: pointer

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// From the bar's top down to the edge of the display: throwing the pointer down is enough.
    private var touchArea: CGRect { CGRect(x: goal.minX, y: 0, width: goal.width, height: goal.maxY) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        if store.look.fullWidth, p.y <= goal.maxY { return self }
        return touchArea.contains(p) ? self : nil
    }

    private var tracking: NSTrackingArea?
    private func refreshTracking() {
        let area = touchArea
        if let tracking, tracking.rect == area { return }
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: area, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    private func hit(_ p: CGPoint) -> Hit {
        guard touchArea.contains(p) else { return .empty }
        let x = p.x - goal.minX
        func inside(_ r: CGRect) -> Bool { x >= r.minX && x < r.maxX }
        for (i, path) in pinned.enumerated() where i < slots.pinned.count {
            if inside(slots.pinned[gap.map { i >= $0 ? i + 1 : i } ?? i]) { return .tile(path) }
        }
        for (i, path) in guests.enumerated() where inside(slots.guests[i]) { return .tile(path) }
        if x >= slots.trash.minX - 2 { return .trash }
        if inside(slots.arrow.insetBy(dx: -2, dy: 0)) { return .arrow }
        if abs(x - slots.handle) <= BarLayout.group / 2 { return .handle }
        return .empty
    }

    /// Edges, the line and the top rim stretch the bar.
    private func resizeAnchor(_ p: CGPoint) -> Anchor? {
        guard touchArea.contains(p), p.y >= lift else { return nil }
        let x = p.x - goal.minX
        if x <= 7 { return .left(goal.minX) }
        if x >= goal.width - 7 { return .right(goal.maxX) }
        if abs(x - slots.handle) <= BarLayout.group / 2 { return .handle(goal.minX + slots.handle) }
        if p.y >= goal.maxY - 4 { return .center }
        return nil
    }

    override func mouseEntered(with event: NSEvent) { track(event) }
    override func mouseMoved(with event: NSEvent) { track(event) }
    override func mouseExited(with event: NSEvent) { if press == nil { setHover(nil) } }

    private func track(_ event: NSEvent) {
        guard press == nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        if resizeAnchor(p) != nil { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() }
        let h = hit(p)
        setHover(h == .empty ? nil : h)
        if h == .trash { onTrashHover() }
    }
    var onTrashHover: () -> Void = {}

    /// The icons under a resting pointer may have changed.
    private func refreshHover() {
        guard hover != nil, press == nil, let window else { return }
        let p = convert(window.convertPoint(fromScreen: Pointer.at()), from: nil)
        let h = hit(p)
        let next: Hit? = h == .empty ? nil : h
        if next == hover { emphasize() } else { setHover(next) }
    }

    func setHover(_ next: Hit?) {
        guard next != hover else { return }
        hover = next
        emphasize()
        ticker.start()
    }

    private func emphasize() {
        for (id, tile) in tiles where !tile.leaving {
            let on = hover == .tile(id) || (id == Trash.id && hover == .trash) || dropHot == id
            let down = on && press?.moved == false && press?.hit == hover
            tile.scale.target = down ? 0.94 : on ? (Motion.reduced ? 1.05 : 1.13) : 1
        }
        arrowA.target = hover == .arrow || store.drawerOpen ? 1 : 0
        handleA.target = hover == .handle ? 1 : 0.55
        let top = goal.maxY + 7
        switch hover {
        case .tile(let id): if let tile = tiles[id] { tip.show(Apps.name(id), x: goal.minX + tile.x.target, y: top, within: bounds) }
        case .trash: tip.show(L("Кошик", "Trash"), x: goal.minX + slots.trash.midX, y: top, within: bounds)
        case .arrow: if store.drawerOpen { tip.hide() } else { tip.show(L("Другорядні", "Drawer"), x: goal.minX + slots.arrow.midX, y: top, within: bounds) }
        case .handle: tip.show(L("Потягни вгору або вниз, щоб змінити розмір", "Drag up or down to resize"), x: goal.minX + slots.handle, y: top, within: bounds)
        default: tip.hide()
        }
        if dragged != nil { tip.hide() }
    }

    private struct Press { var hit: Hit; var start: NSPoint; var resize: Anchor?; var size: CGFloat; var moved = false; var dragging = false }
    private var press: Press?
    var resizing: Bool { press?.resize != nil && press?.moved == true }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        let p = convert(event.locationInWindow, from: nil)
        press = Press(hit: hit(p), start: Pointer.at(), resize: resizeAnchor(p), size: slots.icon)
        emphasize()
        ticker.start()
    }

    override func mouseDragged(with event: NSEvent) {
        guard var now = press else { return }
        let at = Pointer.at()
        if !now.moved {
            guard hypot(at.x - now.start.x, at.y - now.start.y) > 4 else { return }
            now.moved = true
            press = now
            if let side = now.resize {
                tip.hide()
                if side != .center { anchor = side }
            } else if case .tile(let path) = now.hit {
                press?.dragging = true
                setHover(nil)
                let picture = Apps.image(path, points: slots.icon, scale: scale).map { NSImage(cgImage: $0, size: NSSize(width: slots.icon, height: slots.icon)) }
                onDrag(path, picture, event)
                return
            }
        }
        if now.resize != nil {
            NSCursor.resizeUpDown.set()
            store.setIconSize(now.size + at.y - now.start.y)
        } else if press?.dragging == true {
            onDragMoved()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let was = press else { return }
        press = nil
        defer { refreshAfterPress() }
        if was.moved {
            if was.resize != nil {
                NSCursor.arrow.set()
                store.save()
                if !store.drawerOpen { anchor = .center } else { anchor = .right(goal.maxX) }
                update(animated: true)
                onSettled()
            } else if was.dragging {
                onDragEnded()
            }
            return
        }
        // A press on a rim that did not move is an ordinary click on what is under it.
        let p = convert(event.locationInWindow, from: nil)
        guard hit(p) == was.hit else { return }
        switch was.hit {
        case .tile(let path): event.modifierFlags.contains(.option) ? store.reveal(path) : store.open(path)
        case .arrow: store.drawerOpen.toggle()
        case .trash: store.openTrash()
        case .handle, .empty: break
        }
    }

    private func refreshAfterPress() {
        if let window {
            let h = hit(convert(window.convertPoint(fromScreen: Pointer.at()), from: nil))
            hover = h == .empty ? nil : h
        }
        emphasize()
        ticker.start()
    }

    override func rightMouseDown(with event: NSEvent) {
        guard dragged == nil, !resizing else { return }   // a menu would swallow the mouse-up that ends the drag
        let h = hit(convert(event.locationInWindow, from: nil))
        tip.hide()
        ticker.start()
        let menu: NSMenu
        switch h {
        case .tile(let path): menu = TileMenu.build(path, store: store)
        case .trash: menu = TileMenu.trash(store)
        default: menu = barMenu()
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        press = nil
        refreshAfterPress()
    }

    // MARK: dragging our own icons

    /// Insertion slot under a screen point, or nil when the point is elsewhere. `guest`: an open app from outside
    /// the list, which joins it only when carried over the pinned icons.
    func slot(at screen: NSPoint, own: Bool, guest: Bool = false) -> Int? {
        guard let window else { return nil }
        let p = convert(window.convertPoint(fromScreen: screen), from: nil)
        // A little above the bar still counts, so that the row does not flicker shut on the way.
        guard p.x >= goal.minX - 12, p.x < goal.minX + slots.arrow.minX - 4, p.y <= goal.maxY + slots.icon * 0.6 else { return nil }
        let cells = pinned.count + (gap == nil ? 0 : 1)
        let x = p.x - goal.minX
        if guest, x > BarLayout.padH + CGFloat(max(cells, 1)) * slots.icon { return nil }
        let at = own ? BarLayout.cell(at: x, count: cells, icon: slots.icon) : BarLayout.insertion(at: x, count: cells, icon: slots.icon)
        return at.clamped(to: 0...pinned.count)
    }
    func overTrash(_ screen: NSPoint) -> Bool {
        guard let window else { return false }
        return hit(convert(window.convertPoint(fromScreen: screen), from: nil)) == .trash
    }
    func overArrow(_ screen: NSPoint) -> Bool {
        guard let window else { return false }
        return hit(convert(window.convertPoint(fromScreen: screen), from: nil)) == .arrow
    }

    func setGap(_ index: Int?) {
        guard index != gap else { return }
        gap = index
        update(animated: true)
    }
    /// The icon is in the user's hand now. `gap`: the place it left.
    func lift(_ path: String, gap: Int?) {
        dragged = path
        self.gap = gap
        update(animated: true)
    }
    func land(_ path: String, from screen: NSPoint) { landing[path] = screen }
    /// The gap closes and the icon appears in the same step.
    func finishDrag() {
        gap = nil
        dragged = nil
        update(animated: true)
    }

    // MARK: files from Finder

    private var dropped: (number: Int, urls: [URL], apps: Bool) = (-1, [], false)
    private var arrowSince: Date?

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        if dropped.number != info.draggingSequenceNumber {
            let list = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            dropped = (info.draggingSequenceNumber, list, !list.isEmpty && list.allSatisfy { $0.pathExtension == "app" })
        }
        return dropped.urls
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { draggingUpdated(info) }

    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        guard !urls(info).isEmpty else { return [] }
        let p = convert(info.draggingLocation, from: nil)
        let h = hit(p)
        var next: String?
        var slot: Int?
        var answer: NSDragOperation = []
        if h == .arrow {
            // Resting on the arrow opens the drawer for the drop.
            let since = arrowSince ?? Date()
            arrowSince = since
            if Date().timeIntervalSince(since) > 0.45, !store.drawerOpen { store.drawerOpen = true }
        } else { arrowSince = nil }
        if h == .trash {
            next = Trash.id
            answer = info.draggingSourceOperationMask.contains(.move) ? .move : .generic
        } else if dropped.apps {
            slot = window.flatMap { self.slot(at: $0.convertPoint(toScreen: info.draggingLocation), own: false) }
            answer = slot == nil ? [] : .link
        } else if case .tile(let path) = h {
            next = path
            answer = info.draggingSourceOperationMask.contains(.copy) ? .copy : .generic
        }
        if next != dropHot {
            dropHot = next
            emphasize()
            ticker.start()
        }
        setGap(slot)
        return answer
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { endDrop() }
    override func draggingEnded(_ sender: NSDraggingInfo) { endDrop() }
    private func endDrop() {
        arrowSince = nil
        dropHot = nil
        emphasize()
        setGap(nil)
    }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let list = urls(info)
        let slot = gap
        let target = dropHot
        endDrop()
        if target == Trash.id { store.throwAway(list); return true }
        if let target { store.open(list, with: target); return true }
        guard let slot else { return false }
        store.drop(list, to: .primary, slot: slot)
        return true
    }

    // MARK: VoiceOver

    private func refreshAccessibility() {
        var list: [TileElement] = []
        func add(_ name: String, _ value: String?, _ r: CGRect, _ press: @escaping () -> Void, menu: @escaping () -> NSMenu?) {
            let e = TileElement()
            e.setAccessibilityRole(.button)
            e.setAccessibilityLabel(name)
            e.setAccessibilityValue(value)
            e.setAccessibilityParent(self)
            e.setAccessibilityFrameInParentSpace(CGRect(x: goal.minX + r.minX, y: lift, width: r.width, height: goal.height))
            e.press = press
            e.menu = { [weak self] in
                guard let self, let m = menu() else { return }
                m.popUp(positioning: nil, at: NSPoint(x: goal.minX + r.minX, y: goal.maxY + 6), in: self)
            }
            list.append(e)
        }
        func state(_ path: String) -> String? {
            let open = store.isFront(path) ? L("активна", "active") : store.isRunning(path) ? L("відкрита", "open") : nil
            let unread = store.badge(path).map { L("непрочитаних: \($0)", "\($0) unread") }
            let parts = [open, unread].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
        for (path, r) in zip(pinned, gap == nil ? slots.pinned : []) + Array(zip(guests, slots.guests)) {
            add(Apps.name(path), state(path), r, { [weak self] in self?.store.open(path) }, menu: { [weak self] in self.map { TileMenu.build(path, store: $0.store) } })
        }
        add(L("Другорядні", "Drawer"), store.drawerOpen ? L("відкрито", "open") : L("закрито", "closed"), slots.arrow, { [weak self] in self?.store.drawerOpen.toggle() }, menu: { [weak self] in self?.barMenu() })
        add(L("Кошик", "Trash"), store.trashFull ? L("повний", "full") : L("порожній", "empty"), slots.trash, { [weak self] in self?.store.openTrash() }, menu: { [weak self] in self.map { TileMenu.trash($0.store) } })
        setAccessibilityChildren(list)
    }
}

extension Comparable {
    func clamped(to r: ClosedRange<Self>) -> Self { min(max(self, r.lowerBound), r.upperBound) }
}

/// The name above an icon.
@MainActor final class TipView: NSView {
    private let back = NSVisualEffectView()
    private let text = NSTextField(labelWithString: "")
    private var x = Spring(0, response: 0.22, damping: 0.95)
    private var alpha = Spring(0, response: 0.16, damping: 1)
    private var y: CGFloat = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        alphaValue = 0
        back.material = .hudWindow
        back.state = .active
        back.blendingMode = .behindWindow
        back.wantsLayer = true
        back.layer?.masksToBounds = true
        back.layer?.borderWidth = 0.5
        back.layer?.borderColor = NSColor.gray.withAlphaComponent(0.45).cgColor
        text.font = .systemFont(ofSize: 12, weight: .medium)
        text.lineBreakMode = .byTruncatingTail
        text.setAccessibilityElement(false)
        addSubview(back)
        addSubview(text)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ name: String, x at: CGFloat, y: CGFloat, within: CGRect) {
        if text.stringValue != name || bounds.isEmpty {
            text.stringValue = name
            let size = text.intrinsicContentSize
            let w = min(size.width.rounded(.up) + 4, 420) + 20
            setFrameSize(NSSize(width: w, height: 24))
            back.frame = bounds
            back.layer?.cornerRadius = 12
            text.frame = CGRect(x: 10, y: (24 - size.height) / 2, width: w - 20, height: size.height)
        }
        self.y = y
        x.target = min(max(at, bounds.width / 2 + 4), within.width - bounds.width / 2 - 4)
        // Slides between neighbours, but appears in place.
        if alpha.value < 0.05 || Motion.reduced { x.snap(x.target) }
        alpha.target = 1
    }

    func hide() { alpha.target = 0 }

    func step(_ dt: CGFloat) -> Bool {
        let a = x.step(dt)
        return alpha.step(dt, epsilon: 0.004) || a
    }

    func apply() {
        setFrameOrigin(NSPoint(x: (x.value - bounds.width / 2).rounded(), y: y))
        alphaValue = min(max(alpha.value, 0), 1)
        isHidden = alpha.value < 0.004 && alpha.target == 0
    }
}
