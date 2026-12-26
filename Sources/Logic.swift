// Pure layout and list logic. No windows, no system calls: everything here is covered by `--selftest`.
import Foundation
import CoreGraphics

// MARK: - layout

enum Tier: String, Equatable { case primary, secondary }

enum LayoutEdit {
    /// Puts an app into a list at `index`, counted without the app itself, wherever it was before.
    static func place(primary: [String], secondary: [String], path: String, to tier: Tier, index: Int) -> ([String], [String]) {
        var p = primary.filter { $0 != path }
        var s = secondary.filter { $0 != path }
        if tier == .primary { p.insert(path, at: min(max(0, index), p.count)) }
        else { s.insert(path, at: min(max(0, index), s.count)) }
        return (p, s)
    }

    /// Several apps dropped at a slot of the list as it looks now. Those already in it before the slot do not count.
    static func place(primary: [String], secondary: [String], paths: [String], to tier: Tier, slot: Int) -> ([String], [String]) {
        var seen = Set<String>()
        let fresh = paths.filter { seen.insert($0).inserted }
        let list = tier == .primary ? primary : secondary
        let at = min(max(0, slot), list.count)
        let index = at - list.prefix(at).filter(seen.contains).count
        var p = primary.filter { !seen.contains($0) }
        var s = secondary.filter { !seen.contains($0) }
        if tier == .primary { p.insert(contentsOf: fresh, at: index) } else { s.insert(contentsOf: fresh, at: index) }
        return (p, s)
    }

    static func index(at x: CGFloat, count: Int, icon: CGFloat, gap: CGFloat) -> Int {
        guard count > 0 else { return 0 }
        let stride = icon + gap
        for i in 0..<count {
            let center = CGFloat(i) * stride + icon / 2
            if x < center { return i }
        }
        return count
    }

    static func selftest() {
        func check(_ ok: Bool, _ msg: String) {
            if !ok { fputs("FAIL \(msg)\n", stderr); exit(1) }
        }
        let p = ["A", "B", "C", "D"]
        let s = ["E", "F"]
        func put(_ path: String, _ tier: Tier, _ index: Int) -> ([String], [String]) {
            LayoutEdit.place(primary: p, secondary: s, path: path, to: tier, index: index)
        }
        check(put("A", .primary, 1) == (["B", "A", "C", "D"], s), "A before C")
        check(put("A", .primary, 0) == (p, s), "A stays first")
        check(put("B", .primary, 3) == (["A", "C", "D", "B"], s), "B to end")
        check(put("D", .primary, 0) == (["D", "A", "B", "C"], s), "D to front")
        check(put("E", .primary, 0) == (["E", "A", "B", "C", "D"], ["F"]), "E into primary")
        check(put("C", .secondary, 1) == (["A", "B", "D"], ["E", "C", "F"]), "C into secondary")
        check(put("X", .primary, 99) == (["A", "B", "C", "D", "X"], s), "an unlisted app can be kept")
        check(LayoutEdit.place(primary: p, secondary: s, paths: ["B"], to: .primary, slot: 3) == (["A", "C", "B", "D"], s), "an app dropped from Finder that is already here")
        check(LayoutEdit.place(primary: p, secondary: s, paths: ["E", "A", "X"], to: .primary, slot: 2) == (["B", "E", "A", "X", "C", "D"], ["F"]), "a batch lands together and in order")
        check(LayoutEdit.index(at: 0, count: 4, icon: 40, gap: 10) == 0, "index start")
        check(LayoutEdit.index(at: 1000, count: 4, icon: 40, gap: 10) == 4, "index end")
        check(LayoutEdit.index(at: 45, count: 4, icon: 40, gap: 10) == 1, "index after first center")
        TrayLogic.selftest(check)
        check(AppControl.resolve(trusted: true, allApps: false) == .chosenApps, "a grant for chosen apps is not a full one")
        check(AppControl.resolve(trusted: true, allApps: nil) == .allApps, "before 27.3 the permission covers every app")
        check(AppControl.resolve(trusted: false, allApps: nil) == .none, "no permission")
        print("selftest ok")
    }
}

enum TrayLogic {
    static let minIcon: CGFloat = 32
    static let maxIcon: CGFloat = 68

    static func clampIcon(_ v: CGFloat) -> CGFloat { min(max(v, minIcon), maxIcon) }

    /// A hidden app keeps its place, but while it is open it joins the row. Closing it puts it back.
    static func shown(primary: [String], secondary: [String], open: (String) -> Bool) -> (row: [String], hidden: [String]) {
        let visiting = secondary.filter(open)
        return (primary + visiting, secondary.filter { !open($0) })
    }

    /// First `count` apps stay in the main row, in the same order. The rest go to the side panel.
    static func resize(primary: [String], secondary: [String], count: Int) -> (primary: [String], secondary: [String]) {
        let all = primary + secondary
        guard !all.isEmpty else { return ([], []) }
        let n = min(max(count, 1), all.count)
        return (Array(all.prefix(n)), Array(all.dropFirst(n)))
    }

    static func selftest(_ check: (Bool, String) -> Void) {
        let shrunk = resize(primary: ["A", "B", "C", "D"], secondary: ["E", "F"], count: 2)
        check(shrunk.primary == ["A", "B"] && shrunk.secondary == ["C", "D", "E", "F"], "fewer icons keep order")
        let grown = resize(primary: ["A", "B"], secondary: ["C", "D"], count: 3)
        check(grown.primary == ["A", "B", "C"] && grown.secondary == ["D"], "more icons keep order")
        let capped = resize(primary: ["A"], secondary: ["B"], count: 9)
        check(capped.primary == ["A", "B"] && capped.secondary.isEmpty, "count clamps to how many apps there are")
        let floor = resize(primary: ["A", "B"], secondary: [], count: 0)
        check(floor.primary == ["A"] && floor.secondary == ["B"], "at least one icon stays in the row")
        let joined = shown(primary: ["A", "B"], secondary: ["C", "D", "E"], open: { $0 == "D" })
        check(joined.row == ["A", "B", "D"] && joined.hidden == ["C", "E"], "an open hidden app joins the row and leaves the drawer")
        let shut = shown(primary: ["A"], secondary: ["C"], open: { _ in false })
        check(shut.row == ["A"] && shut.hidden == ["C"], "a closed app stays hidden")
        let pinned = shown(primary: ["A"], secondary: ["B"], open: { $0 == "A" })
        check(pinned.row == ["A"] && pinned.hidden == ["B"], "an open pinned app is not duplicated")
        check(clampIcon(10) == minIcon && clampIcon(200) == maxIcon && clampIcon(48) == 48, "icon size clamps")

        let row = BarLayout.slots(pinned: 6, guests: 0, icon: 32, maxWidth: 2500)
        check(row.height == 52, "the bar keeps its height at the smallest size")
        check(row.pinned.count == 6 && row.pinned[1].minX - row.pinned[0].minX == 32, "icons touch, like the system Dock")
        check(row.trash.maxX + BarLayout.padH == row.width, "the trash closes the row")
        let guest = BarLayout.slots(pinned: 6, guests: 1, icon: 32, maxWidth: 2500)
        check(guest.width - row.width == 32 + BarLayout.group, "an open hidden app widens the row by one icon and a separator")
        check(guest.pinned == row.pinned, "a guest does not move the pinned icons")
        let empty = BarLayout.slots(pinned: 0, guests: 0, icon: 32, maxWidth: 2500)
        check(empty.pinned.isEmpty && empty.arrow.minX > 32, "an empty row still has a place to drop")
        let many = BarLayout.slots(pinned: 30, guests: 12, icon: 68, maxWidth: 1488)
        check(many.width <= 1488 && many.icon < 68, "a crowded row shrinks to fit the display")
        check(BarLayout.insertion(at: BarLayout.padH + 40, count: 6, icon: 32) == 1, "insertion follows icon centers")
        check(BarLayout.insertion(at: 5000, count: 6, icon: 32) == 6, "insertion ends after the last pinned icon")

        check(BarLayout.cell(at: BarLayout.padH + 60, count: 6, icon: 32) == 1 && BarLayout.cell(at: 900, count: 6, icon: 32) == 6, "the right half of an icon is still that icon")

        let cell = CGSize(width: 50, height: 60)
        check(DrawerLayout.cell(at: CGPoint(x: 95, y: 70), count: 12, columns: 5, cell: cell) == 6, "the cell under the pointer in the drawer")
        check(DrawerLayout.insertion(at: CGPoint(x: 60, y: 55), count: 12, columns: 5, cell: cell) == 1, "the lower half of a cell is still its own row")
        check(DrawerLayout.insertion(at: CGPoint(x: 10, y: 65), count: 12, columns: 5, cell: cell) == 5, "second row")
        check(DrawerLayout.insertion(at: CGPoint(x: 900, y: 900), count: 12, columns: 5, cell: cell) == 12, "past the end")
        check(DrawerLayout.columns(count: 21, cell: cell, maxHeight: 700) == 5 && DrawerLayout.columns(count: 90, cell: cell, maxHeight: 700) == 9, "a long list gets wider, not taller than the display")
        check(DrawerLayout.saved(slot: 1, visible: ["B", "C", "D"], all: ["A", "B", "C", "D"]) == 2, "an open app does not shift the drop")
        check(DrawerLayout.saved(slot: 3, visible: ["B", "C", "D"], all: ["A", "B", "C", "D", "E"]) == 4, "after the last visible icon")
        check(DrawerLayout.saved(slot: 0, visible: [], all: ["A"]) == 1, "nothing visible: to the end")
        let display = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let wide = DrawerLayout.origin(bar: CGRect(x: 200, y: 6, width: 1400, height: 70), size: CGSize(width: 280, height: 300), screen: display, arrowX: 1500)
        check(wide.y == 84, "a wide row gets the drawer above it, not on top of it")
        let side = DrawerLayout.origin(bar: CGRect(x: 700, y: 6, width: 400, height: 52), size: CGSize(width: 280, height: 300), screen: display, arrowX: 1000)
        check(side.x == 1108 && side.y == 6, "the drawer opens to the right")

        let tall = WindowFit.above(CGRect(x: 0, y: 0, width: 800, height: 1410), bottom: 0, floor: 80, ceiling: 1410, resizable: true)
        check(tall?.minY == 80 && tall?.maxY == 1410, "a zoomed window ends at the top of the tray")
        let half = WindowFit.above(CGRect(x: 0, y: 0, width: 800, height: 700), bottom: 0, floor: 80, ceiling: 1410, resizable: true)
        check(half == CGRect(x: 0, y: 80, width: 800, height: 620), "a window tiled to the bottom half keeps its top")
        let low = WindowFit.above(CGRect(x: 0, y: 10, width: 300, height: 300), bottom: 0, floor: 58, ceiling: 1410, resizable: true)
        check(low == CGRect(x: 0, y: 58, width: 300, height: 300), "a small window near the edge is moved, not squeezed")
        let sunk = WindowFit.above(CGRect(x: 5, y: -350, width: 700, height: 500), bottom: 0, floor: 58, ceiling: 1410, resizable: true)
        check(sunk == CGRect(x: 5, y: 58, width: 700, height: 500), "a lowered window slides up and keeps its size")
        check(WindowFit.above(CGRect(x: 0, y: 100, width: 400, height: 300), bottom: 0, floor: 80, ceiling: 1410, resizable: true) == nil, "a window already above the tray stays")
        check(WindowFit.above(CGRect(x: 0, y: 79, width: 400, height: 300), bottom: 0, floor: 80, ceiling: 1410, resizable: true) == nil, "a hair of overlap is not worth a move")
        check(WindowFit.above(CGRect(x: 0, y: 0, width: 400, height: 1400), bottom: 0, floor: 80, ceiling: 1410, resizable: false) == nil, "a dialog that cannot fit is left alone")
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        check(WindowFit.covers(screen: screen, notch: 0, window: screen), "a fullscreen video covers the screen")
        check(!WindowFit.covers(screen: screen, notch: 0, window: CGRect(x: 0, y: 0, width: 2560, height: 1410)), "a zoomed window is not fullscreen")
        check(!WindowFit.covers(screen: screen, notch: 0, window: CGRect(x: 0, y: 70, width: 2560, height: 1340)), "a window parked above the tray is not fullscreen")
        let zoomed = CGRect(x: 0, y: 0, width: 1800, height: 1131)
        check(!WindowFit.covers(screen: display, notch: 0, window: zoomed) && WindowFit.above(zoomed, bottom: 0, floor: 58, ceiling: 1131, resizable: true)?.height == 1073, "a zoomed window under the camera housing makes room too")
        check(WindowFit.above(CGRect(x: 0, y: 0, width: 800, height: 705), bottom: 0, floor: 76, ceiling: 1410, resizable: true)?.maxY == 705, "a taller tray shortens a tiled window from its original frame")
        check(WindowFit.reachesBottom(screen: display, notch: 38, window: CGRect(x: 0, y: 0, width: 1800, height: 1131)), "fullscreen under the camera housing is noticed")
        check(WindowFit.reachesBottom(screen: screen, notch: 0, window: CGRect(x: 0, y: 0, width: 1275, height: 1440)), "half of a split view is noticed")
        let left = CGRect(x: -1800, y: 271, width: 1800, height: 1169)
        check(!WindowFit.home(of: CGRect(x: -700, y: 300, width: 800, height: 500), main: screen, others: [left]), "a window mostly on the other display is not ours")
        check(WindowFit.home(of: CGRect(x: -100, y: 300, width: 800, height: 500), main: screen, others: [left]), "a window mostly here is ours")

        var spring = Spring(0)
        spring.target = 100
        var frames = 0
        while spring.step(1.0 / 120), frames < 600 { frames += 1 }
        check(spring.value == 100 && frames < 120, "a movement settles within a second")

        let old = Data(#"{"primary":["/a"],"secondary":["/b"],"askedAboutDock":true}"#.utf8)
        let decoded = try? JSONDecoder().decode(Persisted.self, from: old)
        check(decoded?.iconSize == 48 && decoded?.primary == ["/a"], "old tray file keeps a default size")
        if let decoded, let again = try? JSONEncoder().encode(decoded),
           let round = try? JSONDecoder().decode(Persisted.self, from: again) {
            check(round.iconSize == 48 && round.secondary == ["/b"], "size round-trips")
        } else {
            check(false, "size round-trips")
        }
        let twice = try? JSONDecoder().decode(Persisted.self, from: Data(#"{"primary":["/a","/a"],"secondary":["/a","/b"]}"#.utf8))
        check(twice?.primary == ["/a"] && twice?.secondary == ["/b"], "one app, one place")
    }
}

enum WindowFit {
    /// Move a window up onto `floor` (the top of the tray). It is shortened only when it would not fit under `ceiling`.
    /// A window that filled the display down to its bottom edge (zoomed, tiled) keeps its top and ends at the tray instead.
    static func above(_ frame: CGRect, bottom: CGFloat, floor: CGFloat, ceiling: CGFloat, resizable: Bool) -> CGRect? {
        guard ceiling > floor + 120, frame.minY < floor - 2 else { return nil }
        var f = frame
        if resizable, abs(frame.minY - bottom) <= 12, frame.maxY <= ceiling + 1, frame.height >= (ceiling - bottom) * 0.42 {
            f.origin.y = floor
            f.size.height = frame.maxY - floor
            return f
        }
        if resizable { f.size.height = min(f.height, ceiling - floor) }
        // Something taller than the free space that we may not resize: keep its title bar reachable instead.
        guard f.height <= ceiling - floor + 0.5 else { return nil }
        f.origin.y = min(max(f.minY, floor), ceiling - f.height)
        return f == frame ? nil : f
    }

    /// The tray looks after its own display only. A window belongs where most of it is.
    static func home(of window: CGRect, main: CGRect, others: [CGRect]) -> Bool {
        func area(_ s: CGRect) -> CGFloat {
            let hit = window.intersection(s)
            return hit.isNull ? 0 : hit.width * hit.height
        }
        let own = area(main)
        return own > 0 && !others.contains { area($0) > own }
    }

    /// A video (or a green-button space) fills the display. A window that already stops above the tray does not.
    static func covers(screen: CGRect, notch: CGFloat, window: CGRect) -> Bool {
        window.minX <= screen.minX + 4 && window.maxX >= screen.maxX - 4
            && window.minY <= screen.minY + 2 && window.maxY >= screen.maxY - notch - 2
    }

    /// Tall enough to be fullscreen under a camera housing or half of a split view. Needs a second opinion.
    static func reachesBottom(screen: CGRect, notch: CGFloat, window: CGRect) -> Bool {
        let hit = window.intersection(screen)
        return !hit.isNull && hit.width > screen.width * 0.2
            && window.minY <= screen.minY + 2 && window.maxY >= screen.maxY - notch - 2
    }
}

/// Where everything on the bar stands. Coordinates start at the bar's bottom left corner.
struct Slots: Equatable {
    var icon: CGFloat
    var width: CGFloat
    var height: CGFloat
    var pinned: [CGRect]
    var guests: [CGRect]
    /// Hairline before the guests.
    var rule: CGFloat?
    /// Center of the resize line.
    var handle: CGFloat
    var arrow: CGRect
    var trash: CGRect
}

enum BarLayout {
    static let padH: CGFloat = 10
    static let above: CGFloat = 8
    /// Room under the icons for the running dots.
    static let below: CGFloat = 12
    static let group: CGFloat = 15
    static let arrow: CGFloat = 26
    /// When the row does not fit the display, icons shrink below the size the user may pick.
    static let tightest: CGFloat = 20

    static func height(_ icon: CGFloat) -> CGFloat { icon + above + below }

    private static func chrome(guests: Int) -> CGFloat {
        padH * 2 + (guests > 0 ? group : 0) + group + arrow + 4
    }

    static func icon(wanted: CGFloat, pinned: Int, guests: Int, maxWidth: CGFloat) -> CGFloat {
        let n = CGFloat(max(pinned, 1) + guests + 1)
        let fits = ((maxWidth - chrome(guests: guests)) / n).rounded(.down)
        return max(tightest, min(TrayLogic.clampIcon(wanted), fits))
    }

    static func slots(pinned: Int, guests: Int, icon wanted: CGFloat, maxWidth: CGFloat) -> Slots {
        let icon = icon(wanted: wanted, pinned: pinned, guests: guests, maxWidth: maxWidth)
        func row(_ count: Int, from x: CGFloat) -> [CGRect] {
            (0..<count).map { CGRect(x: x + CGFloat($0) * icon, y: below, width: icon, height: icon) }
        }
        var x = padH
        let first = row(pinned, from: x)
        x += CGFloat(max(pinned, 1)) * icon   // an empty row still shows where to drop
        var rule: CGFloat?
        var second: [CGRect] = []
        if guests > 0 {
            rule = x + group / 2
            x += group
            second = row(guests, from: x)
            x += CGFloat(guests) * icon
        }
        let handle = x + group / 2
        x += group
        let arrowRect = CGRect(x: x, y: below, width: arrow, height: icon)
        x += arrow + 4
        let trash = CGRect(x: x, y: below, width: icon, height: icon)
        x += icon + padH
        return Slots(icon: icon, width: x, height: height(icon), pinned: first, guests: second,
                     rule: rule, handle: handle, arrow: arrowRect, trash: trash)
    }

    /// Insertion slot among `count` pinned icons.
    static func insertion(at x: CGFloat, count: Int, icon: CGFloat) -> Int {
        LayoutEdit.index(at: x - padH, count: count, icon: icon, gap: 0)
    }

    /// The cell under the pointer. For our own icons: a click that slips a little must stay in its own cell.
    static func cell(at x: CGFloat, count: Int, icon: CGFloat) -> Int {
        min(max(0, Int(((x - padH) / icon).rounded(.down))), count)
    }
}

enum DrawerLayout {
    /// Five in a row, more only when the display is too low for the list.
    static func columns(count: Int, cell: CGSize, maxHeight: CGFloat) -> Int {
        var n = 5
        while n < 12, CGFloat(rows(count, columns: n)) * cell.height > maxHeight { n += 1 }
        return n
    }

    static func rows(_ count: Int, columns: Int) -> Int { max(1, (count + columns - 1) / columns) }

    /// Insertion slot under a point measured from the grid's top left corner. The row is the one under the pointer.
    static func insertion(at p: CGPoint, count: Int, columns: Int, cell: CGSize) -> Int {
        guard count > 0 else { return 0 }
        let row = min(max(0, Int((p.y / cell.height).rounded(.down))), rows(count, columns: columns) - 1)
        let col = min(max(0, Int((p.x / cell.width + 0.5).rounded(.down))), columns)
        return min(count, row * columns + col)
    }

    static func cell(at p: CGPoint, count: Int, columns: Int, cell: CGSize) -> Int {
        let row = min(max(0, Int((p.y / cell.height).rounded(.down))), rows(count, columns: columns) - 1)
        return min(count, row * columns + min(max(0, Int((p.x / cell.width).rounded(.down))), columns - 1))
    }

    /// The drawer shows only closed apps, the saved list has all of them. Translate the visible slot to the saved one.
    static func saved(slot: Int, visible: [String], all: [String]) -> Int {
        if slot < visible.count, let i = all.firstIndex(of: visible[slot]) { return i }
        guard let last = visible.last, let i = all.firstIndex(of: last) else { return all.count }
        return i + 1
    }

    /// Right of the bar, else left of it, else above it. Never on top of the row.
    static func origin(bar: CGRect, size: CGSize, screen: CGRect, arrowX: CGFloat) -> CGPoint {
        if bar.maxX + 8 + size.width <= screen.maxX - 8 { return CGPoint(x: bar.maxX + 8, y: bar.minY) }
        if bar.minX - 8 - size.width >= screen.minX + 8 { return CGPoint(x: bar.minX - 8 - size.width, y: bar.minY) }
        let x = min(max(screen.minX + 8, arrowX - size.width / 2), screen.maxX - size.width - 8)
        return CGPoint(x: x, y: bar.maxY + 8)
    }
}

struct Persisted: Codable, Equatable {
    var primary: [String]
    var secondary: [String]
    var askedAboutDock: Bool = true
    var iconSize: Double = 48
    var look: String?
    /// Bundle ids by path, to find an app again after it was renamed or updated to a new file name.
    var ids: [String: String]?

    init(primary: [String], secondary: [String], iconSize: Double, look: String?, ids: [String: String]) {
        self.primary = primary
        self.secondary = secondary
        self.iconSize = iconSize
        self.look = look
        self.ids = ids
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        primary = try c.decode([String].self, forKey: .primary)
        secondary = try c.decode([String].self, forKey: .secondary)
        askedAboutDock = try c.decodeIfPresent(Bool.self, forKey: .askedAboutDock) ?? true
        iconSize = try c.decodeIfPresent(Double.self, forKey: .iconSize) ?? 48
        look = try c.decodeIfPresent(String.self, forKey: .look)
        ids = try c.decodeIfPresent([String: String].self, forKey: .ids)
        // One app, one place.
        var seen = Set<String>()
        primary = primary.filter { seen.insert($0).inserted }
        secondary = secondary.filter { seen.insert($0).inserted }
    }
}
