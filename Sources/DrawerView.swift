// The side panel with the apps that are not in the row. Built when it opens, gone when it closes.
import AppKit

@MainActor final class DrawerView: NSView {
    private let store: Store
    private let surface = Surface()
    private let stage = NSView()
    private let title = NSTextField(labelWithString: L("Другорядні", "Drawer"))
    private let hint = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let stepper = NSStepper()
    private let plus = NSButton()
    private let foot = CALayer()
    private var tiles: [String: Tile] = [:]
    private var names: [String: CALayer] = [:]
    private var shown: [String] = []
    private var hovered: String?
    private var gap: Int?
    private var dragged: String?
    private var landing: [String: NSPoint] = [:]
    private var columns = 5
    private lazy var ticker = Ticker(view: self) { [weak self] dt in self?.step(dt) ?? false }
    private var placed = false

    static let icon: CGFloat = 40
    private var ink: NSColor {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .black
    }
    private static let nameFont = NSFont.systemFont(ofSize: 10.5)
    static let cell = CGSize(width: 82, height: 76)
    static let pad: CGFloat = 12
    static let head: CGFloat = 40
    static let footer: CGFloat = 44

    var onDrag: (String, NSImage?, NSEvent) -> Void = { _, _, _ in }
    var onDragMoved: () -> Void = {}
    var onDragEnded: () -> Void = {}
    var onResize: () -> Void = {}
    var maxHeight: CGFloat = 800

    override var isFlipped: Bool { true }

    init(store: Store) {
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        stage.wantsLayer = true
        surface.radius = 20
        addSubview(surface)
        addSubview(stage)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center
        countLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        stepper.minValue = 1
        stepper.increment = 1
        stepper.valueWraps = false
        stepper.controlSize = .small
        stepper.target = self
        stepper.action = #selector(stepped)
        stepper.setAccessibilityLabel(L("Кількість програм в основному ряду", "Number of apps in the main row"))
        plus.isBordered = false
        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: L("Додати програму", "Add app"))?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        plus.contentTintColor = .labelColor
        plus.target = self
        plus.action = #selector(add)
        plus.setAccessibilityLabel(L("Додати програму", "Add app"))
        [title, hint, countLabel, stepper, plus].forEach(addSubview)
        stage.layer?.addSublayer(foot)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Другорядні програми", "Apps in the drawer"))
    }
    required init?(coder: NSCoder) { fatalError() }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    /// Size for the current list. A carried icon has its cell reserved from the start, so the panel does not breathe during a drag.
    func fittingContent() -> CGSize {
        let others = store.hidden.filter { $0 != dragged }.count
        let n = max(1, store.hidden.count, others + (dragged != nil || gap != nil ? 1 : 0))
        columns = DrawerLayout.columns(count: n, cell: Self.cell, maxHeight: maxHeight - Self.head - Self.footer)
        let rows = DrawerLayout.rows(n, columns: columns)
        return CGSize(width: CGFloat(columns) * Self.cell.width + Self.pad * 2,
                      height: Self.head + CGFloat(rows) * Self.cell.height + Self.footer)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        surface.frame = bounds
        stage.frame = bounds
        title.frame = CGRect(x: Self.pad + 6, y: 13, width: 200, height: 18)
        plus.frame = CGRect(x: size.width - Self.pad - 28, y: 8, width: 28, height: 28)
        hint.frame = CGRect(x: Self.pad, y: Self.head + 26, width: size.width - Self.pad * 2, height: 18)
        stepper.sizeToFit()
        stepper.setFrameOrigin(NSPoint(x: size.width - Self.pad - stepper.frame.width - 4, y: size.height - Self.footer + 13))
        countLabel.frame = CGRect(x: Self.pad + 6, y: size.height - Self.footer + 15, width: size.width - 80, height: 16)
        Motion.quietly { foot.frame = CGRect(x: Self.pad + 6, y: Self.footer - 3, width: size.width - Self.pad * 2 - 12, height: 0.5) }
        if placed {
            apply()
            refreshAccessibility()
        }
    }

    func update(animated: Bool) {
        shown = store.hidden.filter { $0 != dragged }
        surface.dress(store.look == .shelf ? .capsule : store.look)
        let total = max(1, store.primary.count + store.secondary.count)
        stepper.maxValue = Double(total)
        stepper.integerValue = store.primary.count
        countLabel.stringValue = L("В основному ряду: \(store.primary.count)", "In the row: \(store.primary.count)")
        hint.stringValue = store.secondary.isEmpty ? L("Перетягни сюди програму", "Drag an app here") : L("Усі відкриті й стоять у ряду", "All of them are open, in the row")
        hint.isHidden = !shown.isEmpty || gap != nil
        effectiveAppearance.performAsCurrentDrawingAppearance {
            Motion.quietly { foot.backgroundColor = NSColor.separatorColor.cgColor }
        }
        for (i, path) in shown.enumerated() { place(path, gap.map { i >= $0 ? i + 1 : i } ?? i) }
        let alive = Set(shown)
        for (id, tile) in tiles where !alive.contains(id) {
            tile.leaving = true
            tile.alpha.target = 0
            tile.scale.target = 0.6
            if id == dragged { tile.alpha.snap(0) }
        }
        landing = [:]
        if !placed || !animated || Motion.reduced { tiles.values.forEach { $0.snap() } }
        placed = true
        emphasize()
        apply()
        ticker.start()
        refreshAccessibility()
        onResize()
    }

    private func rect(_ slot: Int) -> CGRect {
        CGRect(x: Self.pad + CGFloat(slot % columns) * Self.cell.width, y: Self.head + CGFloat(slot / columns) * Self.cell.height,
               width: Self.cell.width, height: Self.cell.height)
    }

    private func place(_ path: String, _ slot: Int) {
        let cell = rect(slot)
        // Layers count y upwards. Measured from the top edge, so a taller panel does not move the icons.
        let at = CGPoint(x: cell.midX, y: -(cell.minY + 6 + Self.icon))
        let tile: Tile
        if let old = tiles[path], !old.leaving { tile = old } else {
            tiles[path]?.root.removeFromSuperlayer()
            tile = Tile(id: path, x: at.x, y: at.y, size: Self.icon)
            if let from = landing[path], let window {
                let p = convert(window.convertPoint(fromScreen: from), from: nil)
                tile.x.value = p.x
                tile.y.value = -p.y
                tile.scale.snap(1)
                tile.alpha.snap(1)
            }
            tiles[path] = tile
            stage.layer?.addSublayer(tile.root)
            names[path]?.removeFromSuperlayer()
            let name = CALayer()
            if let words = Apps.words(Apps.name(path), font: Self.nameFont, color: ink, maxWidth: Self.cell.width - 4, scale: scale) {
                name.contents = words.image
                name.bounds = CGRect(origin: .zero, size: words.size)
            }
            stage.layer?.addSublayer(name)
            names[path] = name
        }
        tile.x.target = at.x
        tile.y.target = at.y
        tile.show(Apps.image(path, points: Self.icon, scale: scale) ?? Apps.missing(points: Self.icon, scale: scale))
        tile.state(running: false, front: false, color: .white)
        tile.badge(store.badge(path), scale: scale)
        tile.hop(store.launching.contains(path))
    }

    private func step(_ dt: CGFloat) -> Bool {
        var moving = false
        for tile in tiles.values { moving = tile.step(dt) || moving }
        apply()
        if !moving {
            for (id, tile) in tiles where tile.leaving {
                tile.root.removeFromSuperlayer()
                names[id]?.removeFromSuperlayer()
                tiles[id] = nil
                names[id] = nil
            }
        }
        return moving
    }

    private func apply() {
        Motion.quietly {
            for (id, tile) in tiles {
                tile.apply(dy: bounds.height)
                guard let name = names[id] else { continue }
                name.position = CGPoint(x: tile.x.value, y: bounds.height + tile.y.value - 13)
                name.opacity = Float(max(0, min(1, tile.alpha.value))) * (hovered == id ? 1 : 0.78)
            }
        }
    }

    /// The display link holds on to the ticker, and the ticker to us.
    override func viewWillMove(toWindow next: NSWindow?) {
        super.viewWillMove(toWindow: next)
        if next == nil { ticker.stop() }
    }

    // MARK: controls

    @objc private func stepped() { store.setPrimaryCount(stepper.integerValue) }
    @objc private func add() { store.pick(.secondary) }

    // MARK: pointer

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        names.values.forEach { $0.removeFromSuperlayer() }
        tiles.values.forEach { $0.root.removeFromSuperlayer() }
        names = [:]
        tiles = [:]
        if placed { update(animated: false) }
    }

    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v is NSControl && !(v is NSTextField) ? v : (v == nil ? nil : self)
    }

    private func tile(at p: CGPoint) -> String? {
        for (i, path) in shown.enumerated() where rect(gap.map { i >= $0 ? i + 1 : i } ?? i).insetBy(dx: 3, dy: 2).contains(p) { return path }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        guard press == nil else { return }
        setHover(tile(at: convert(event.locationInWindow, from: nil)))
    }
    override func mouseEntered(with event: NSEvent) { NSCursor.arrow.set(); mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { if press == nil { setHover(nil) } }

    private func setHover(_ next: String?) {
        guard next != hovered else { return }
        hovered = next
        emphasize()
        ticker.start()
    }
    private func emphasize() {
        for (id, tile) in tiles where !tile.leaving {
            tile.scale.target = press?.path == id && press?.moved == false ? 0.94 : hovered == id ? (Motion.reduced ? 1.04 : 1.10) : 1
        }
    }

    private var press: (path: String?, start: NSPoint, moved: Bool)?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        press = (tile(at: convert(event.locationInWindow, from: nil)), Pointer.at(), false)
        emphasize()
        ticker.start()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let now = press, let path = now.path else { return }
        let at = Pointer.at()
        if now.moved { return onDragMoved() }
        guard hypot(at.x - now.start.x, at.y - now.start.y) > 4 else { return }
        press?.moved = true
        hovered = nil
        let side = Self.icon
        onDrag(path, Apps.image(path, points: side, scale: scale).map { NSImage(cgImage: $0, size: NSSize(width: side, height: side)) }, event)
    }
    override func mouseUp(with event: NSEvent) {
        guard let was = press else { return }
        press = nil
        emphasize()
        ticker.start()
        if was.moved { return onDragEnded() }
        guard let path = was.path, tile(at: convert(event.locationInWindow, from: nil)) == path else { return }
        event.modifierFlags.contains(.option) ? store.reveal(path) : store.open(path)
    }
    override func rightMouseDown(with event: NSEvent) {
        guard dragged == nil, let path = tile(at: convert(event.locationInWindow, from: nil)) else { return }
        NSMenu.popUpContextMenu(TileMenu.build(path, store: store), with: event, for: self)
        press = nil
    }

    // MARK: drags

    func slot(at screen: NSPoint, own: Bool) -> Int? {
        guard let window, window.isVisible else { return nil }
        let p = convert(window.convertPoint(fromScreen: screen), from: nil)
        guard bounds.contains(p) else { return nil }
        let count = shown.count + (gap == nil ? 0 : 1)
        let at = CGPoint(x: p.x - Self.pad, y: p.y - Self.head)
        return min(shown.count, own ? DrawerLayout.cell(at: at, count: count, columns: columns, cell: Self.cell)
                                    : DrawerLayout.insertion(at: at, count: count, columns: columns, cell: Self.cell))
    }
    /// The visible slot translated to a place in the saved list.
    func savedIndex(_ slot: Int) -> Int {
        DrawerLayout.saved(slot: slot, visible: shown, all: store.secondary.filter { $0 != dragged })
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

    private func apps(_ info: NSDraggingInfo) -> [URL] {
        let list = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return list.allSatisfy { $0.pathExtension == "app" } ? list : []
    }
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { draggingUpdated(info) }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let window, !apps(info).isEmpty else { return [] }
        setGap(slot(at: window.convertPoint(toScreen: info.draggingLocation), own: false))
        return gap == nil ? [] : .link
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { setGap(nil) }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        guard let slot = gap else { return false }
        let at = savedIndex(slot)
        setGap(nil)
        store.drop(apps(info), to: .secondary, slot: at)
        return true
    }

    // MARK: VoiceOver

    private func refreshAccessibility() {
        let icons: [Any] = shown.enumerated().map { i, path in
            let e = TileElement()
            let r = rect(gap.map { i >= $0 ? i + 1 : i } ?? i)
            e.setAccessibilityRole(.button)
            e.setAccessibilityLabel(Apps.name(path))
            e.setAccessibilityParent(self)
            // Accessibility counts from the bottom even in a flipped view.
            e.setAccessibilityFrameInParentSpace(CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height))
            e.press = { [weak self] in self?.store.open(path) }
            e.menu = { [weak self] in
                guard let self else { return }
                TileMenu.build(path, store: store).popUp(positioning: nil, at: NSPoint(x: r.minX, y: r.maxY), in: self)
            }
            return e
        }
        setAccessibilityChildren(icons + [plus, stepper])
    }
}
