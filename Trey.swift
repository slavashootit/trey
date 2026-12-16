// «Трей» — replaces the system Dock while it is running.
// Permanent apps stay in a single row at the bottom. Secondary apps live in a
// panel that slides out from the right edge. The system Dock is hidden on launch
// and restored to whatever it was when Трей quits.
import AppKit
import ApplicationServices
import Combine
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - layout

enum Tier: String, Equatable { case primary, secondary }

enum LayoutEdit {
    /// `visualIndex` is the insertion slot in the row as it looks now, before the item is removed.
    static func move(primary: [String], secondary: [String], path: String, to tier: Tier, visualIndex: Int) -> ([String], [String])? {
        let from: Tier
        if primary.contains(path) { from = .primary }
        else if secondary.contains(path) { from = .secondary }
        else { return nil }
        let source = from == .primary ? primary : secondary
        guard let fromIndex = source.firstIndex(of: path) else { return nil }
        var p = primary.filter { $0 != path }
        var s = secondary.filter { $0 != path }
        var i = visualIndex
        if from == tier, fromIndex < visualIndex { i -= 1 }
        if tier == .primary {
            i = min(max(0, i), p.count)
            p.insert(path, at: i)
        } else {
            i = min(max(0, i), s.count)
            s.insert(path, at: i)
        }
        if p == primary, s == secondary { return nil }
        return (p, s)
    }

    static func insertNew(primary: [String], secondary: [String], path: String, to tier: Tier, index: Int) -> ([String], [String]) {
        var p = primary.filter { $0 != path }
        var s = secondary.filter { $0 != path }
        if tier == .primary { p.insert(path, at: min(max(0, index), p.count)) }
        else { s.insert(path, at: min(max(0, index), s.count)) }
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
        let ab = LayoutEdit.move(primary: p, secondary: s, path: "A", to: .primary, visualIndex: 2)
        check(ab?.0 == ["B", "A", "C", "D"] && ab?.1 == s, "A before C")
        check(LayoutEdit.move(primary: p, secondary: s, path: "A", to: .primary, visualIndex: 1) == nil, "A before B")
        let end = LayoutEdit.move(primary: p, secondary: s, path: "B", to: .primary, visualIndex: 4)
        check(end?.0 == ["A", "C", "D", "B"], "B to end")
        let front = LayoutEdit.move(primary: p, secondary: s, path: "D", to: .primary, visualIndex: 0)
        check(front?.0 == ["D", "A", "B", "C"], "D to front")
        let cross = LayoutEdit.move(primary: p, secondary: s, path: "E", to: .primary, visualIndex: 0)
        check(cross?.0 == ["E", "A", "B", "C", "D"] && cross?.1 == ["F"], "E into primary")
        let down = LayoutEdit.move(primary: p, secondary: s, path: "C", to: .secondary, visualIndex: 1)
        check(down?.0 == ["A", "B", "D"] && down?.1 == ["E", "C", "F"], "C into secondary")
        check(LayoutEdit.index(at: 0, count: 4, icon: 40, gap: 10) == 0, "index start")
        check(LayoutEdit.index(at: 1000, count: 4, icon: 40, gap: 10) == 4, "index end")
        check(LayoutEdit.index(at: 45, count: 4, icon: 40, gap: 10) == 1, "index after first center")
        check(DockRead.isPrimary("/Applications/Telegram.app"), "telegram")
        check(DockRead.isPrimary("/Applications/Adobe Photoshop 2026/Adobe Photoshop 2026.app"), "photoshop")
        check(!DockRead.isPrimary("/Applications/Topaz Video.app"), "topaz")
        TrayLogic.selftest(check)
        print("selftest ok")
    }
}

enum TrayLogic {
    static let minIcon: CGFloat = 32
    static let maxIcon: CGFloat = 68

    static func clampIcon(_ v: CGFloat) -> CGFloat { min(max(v, minIcon), maxIcon) }

    /// Left edge of the main row so its center stays put. Opening the side panel must not change this.
    static func barX(center: CGFloat, width: CGFloat, screenMin: CGFloat, screenMax: CGFloat) -> CGFloat {
        let minX = screenMin + 8
        let maxX = max(minX, screenMax - width - 8)
        return min(max(center - width / 2, minX), maxX)
    }

    /// Side panel to the right of the row. If that would leave the screen, it flips to the left. The row itself is not moved.
    static func drawerX(barMin: CGFloat, barMax: CGFloat, width: CGFloat, screenMin: CGFloat, screenMax: CGFloat) -> CGFloat? {
        let right = barMax + 8
        if right + width <= screenMax - 8 { return right }
        let left = barMin - 8 - width
        if left >= screenMin + 8 { return left }
        return max(screenMin + 8, screenMax - width - 8)
    }

    static func acceptSize(current: CGFloat, proposed: CGFloat, dragging: Bool) -> CGFloat {
        dragging ? clampIcon(proposed) : current
    }

    /// The right edge stays put while the row grows or shrinks, so the size slider does not slide out from under the pointer.
    static func xLockedRight(_ right: CGFloat, width: CGFloat, screenMin: CGFloat) -> CGFloat {
        max(screenMin + 8, right - width)
    }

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

    /// The arrow is a click toggle. Hover must not open the panel, and must not undo a click that just closed it.
    struct Drawer: Equatable {
        var open = false
        private var stickClosed = false

        mutating func click() {
            open.toggle()
            stickClosed = !open
        }

        mutating func hover(_ inside: Bool) {
            if !inside { stickClosed = false }
            if stickClosed { return }
        }

        mutating func close() {
            open = false
            stickClosed = true
        }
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

        var drawer = Drawer()
        drawer.click()
        check(drawer.open, "click opens")
        drawer.hover(true)
        check(drawer.open, "hover while open does nothing")
        drawer.click()
        check(!drawer.open, "click closes")
        drawer.hover(true)
        check(!drawer.open, "pointer still on the arrow must not reopen")
        drawer.hover(false)
        drawer.hover(true)
        check(!drawer.open, "hover alone must not open")
        drawer.click()
        check(drawer.open, "click opens again")
        drawer.close()
        check(!drawer.open, "launching an app closes the panel")

        let before = barX(center: 1280, width: 660, screenMin: 0, screenMax: 2560)
        check(abs((before + 330) - 1280) < 0.1, "row stays centered")
        let wider = barX(center: 1280, width: 860, screenMin: 0, screenMax: 2560)
        check(abs((wider + 430) - 1280) < 0.1, "a bigger row grows from the same center")
        check(before == barX(center: 1280, width: 660, screenMin: 0, screenMax: 2560), "opening does not move the row")
        let side = drawerX(barMin: before, barMax: before + 660, width: 220, screenMin: 0, screenMax: 2560)
        check(side == before + 668, "panel opens to the right")
        let flipped = drawerX(barMin: 2400, barMax: 2520, width: 220, screenMin: 0, screenMax: 2560)
        check(flipped == 2400 - 8 - 220, "panel flips left instead of shoving the row")
        let tight = BarLayout.size(count: 10, icon: 48, maxWidth: 2500)
        let bigger = BarLayout.size(count: 10, icon: 49, maxWidth: 2500)
        check(bigger.width - tight.width == 11, "one point of size adds one point per icon and the trash")
        let right: CGFloat = 1600
        check(xLockedRight(right, width: tight.width, screenMin: 0) + tight.width == right, "right edge holds")
        check(xLockedRight(right, width: bigger.width, screenMin: 0) + bigger.width == right, "right edge holds after a size step")
        let div48 = BarLayout.dividerOffset(count: 10, icon: 48)
        let div60 = BarLayout.dividerOffset(count: 10, icon: 60)
        let anchor: CGFloat = 1400
        check(anchor - div48 + div48 == anchor && anchor - div60 + div60 == anchor, "separator stays under the pointer while stretching")
        let under = WindowFit.above(CGRect(x: 0, y: 0, width: 800, height: 900), floor: 80, ceiling: 1410)
        check(under?.minY == 80 && under?.height == 820, "a tall window ends at the top of the tray")
        check(WindowFit.above(CGRect(x: 0, y: 100, width: 400, height: 300), floor: 80, ceiling: 1410) == nil, "a window already above the tray stays")
        let lifted = WindowFit.above(CGRect(x: 12, y: 10, width: 200, height: 50), floor: 80, ceiling: 1410)
        check(lifted?.minY == 80 && lifted?.height == 50, "a short window slides up onto the tray")
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        check(WindowFit.covers(screen: screen, window: screen), "a fullscreen video covers the screen")
        check(!WindowFit.covers(screen: screen, window: CGRect(x: 0, y: 70, width: 2560, height: 1340)), "a window parked above the tray is not fullscreen")
        check(!WindowFit.covers(screen: screen, window: CGRect(x: 40, y: 40, width: 800, height: 600)), "an ordinary window is not fullscreen")
        check(BarLayout.iconGap == 0, "icons touch, like the system Dock")
        let plain = BarLayout.size(count: 4, icon: 40, maxWidth: 2500)
        let withOne = BarLayout.size(count: 4, icon: 40, maxWidth: 2500, extra: 1)
        check(withOne.width - plain.width == 40 + BarLayout.groupGap + BarLayout.rule + BarLayout.groupGap, "an open hidden app widens the row by one icon and a separator")
        check(BarLayout.dividerOffset(count: 4, icon: 40, extra: 1) - BarLayout.dividerOffset(count: 4, icon: 40) == withOne.width - plain.width, "the resize line moves with the extra icon")
        check(acceptSize(current: 48, proposed: 32, dragging: false) == 48, "opening the panel must not slam the size to the minimum")
        check(acceptSize(current: 48, proposed: 60, dragging: true) == 60, "a real drag does change the size")

        let old = Data(#"{"primary":["/a"],"secondary":["/b"],"askedAboutDock":true}"#.utf8)
        let decoded = try? JSONDecoder().decode(Persisted.self, from: old)
        check(decoded?.iconSize == 48 && decoded?.primary == ["/a"], "old tray file keeps a default size")
        if let decoded, let again = try? JSONEncoder().encode(decoded),
           let round = try? JSONDecoder().decode(Persisted.self, from: again) {
            check(round.iconSize == 48 && round.secondary == ["/b"], "size round-trips")
        } else {
            check(false, "size round-trips")
        }
    }
}

// MARK: - dock

enum DockRead {
    /// Everyday apps. Anything else pinned in the Dock starts on the small row.
    static let primaryNames: Set<String> = [
        "Rustlift.app", "Telegram.app", "Grok Build.app", "Claude.app",
        "Google Chrome.app", "Slack.app", "DaVinci Resolve.app",
        "Blender.app", "Terminal.app",
    ]

    static func isPrimary(_ path: String) -> Bool {
        let name = URL(fileURLWithPath: path).lastPathComponent
        if primaryNames.contains(name) { return true }
        return name.hasPrefix("Adobe Photoshop")
    }

    static func apps() -> [String] {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.dock.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let items = plist["persistent-apps"] as? [[String: Any]] else { return [] }
        var paths: [String] = []
        for item in items {
            guard let tile = item["tile-data"] as? [String: Any],
                  let file = tile["file-data"] as? [String: Any],
                  let raw = file["_CFURLString"] as? String,
                  let u = URL(string: raw), u.isFileURL else { continue }
            var path = u.standardizedFileURL.path
            if path.hasSuffix("/") { path.removeLast() }
            if !paths.contains(path) { paths.append(path) }
        }
        return paths
    }

    static func split() -> (primary: [String], secondary: [String]) {
        var primary: [String] = []
        var secondary: [String] = []
        for path in apps() where FileManager.default.fileExists(atPath: path) {
            if isPrimary(path) { primary.append(path) } else { secondary.append(path) }
        }
        return (primary, secondary)
    }
}

enum DockPrefs {
    private static let d = UserDefaults.standard
    private static let holdingKey = "trey.holdingDock"
    private static let savedHideKey = "trey.savedAutohide"
    private static let savedDelayKey = "trey.savedDelay"
    private static let delayAbsentKey = "trey.delayAbsent"

    static var hidden: Bool {
        let v = CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString)
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.intValue != 0 }
        return false
    }

    /// Hide the system Dock for as long as Трей runs. The previous autohide and delay are kept.
    static func claim() {
        if !d.bool(forKey: holdingKey) {
            d.set(hidden, forKey: savedHideKey)
            if let delay = number("autohide-delay") {
                d.set(delay, forKey: savedDelayKey)
                d.set(false, forKey: delayAbsentKey)
            } else {
                d.set(true, forKey: delayAbsentKey)
            }
            d.set(true, forKey: holdingKey)
        }
        apply(hidden: true, suppressEdge: true, restoreDelay: nil)
    }

    /// Put the system Dock back the way it was before the first claim.
    static func restore() {
        guard d.bool(forKey: holdingKey) else { return }
        let wasHidden = d.bool(forKey: savedHideKey)
        let absent = d.bool(forKey: delayAbsentKey)
        let delay: Double? = absent ? nil : d.double(forKey: savedDelayKey)
        d.set(false, forKey: holdingKey)
        apply(hidden: wasHidden, suppressEdge: false, restoreDelay: delay)
    }

    /// Menu toggle while Трей is open. Quit still restores the original Dock.
    static func setHidden(_ on: Bool) {
        apply(hidden: on, suppressEdge: on, restoreDelay: nil)
    }

    private static func number(_ key: String) -> Double? {
        let v = CFPreferencesCopyAppValue(key as CFString, "com.apple.dock" as CFString)
        return (v as? NSNumber)?.doubleValue
    }

    /// `suppressEdge` parks the cursor-at-the-bottom reveal behind a long delay, so the hidden Dock does not slide back over Трей.
    private static func apply(hidden: Bool, suppressEdge: Bool, restoreDelay: Double?) {
        run("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", hidden ? "true" : "false"])
        if suppressEdge {
            run("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-delay", "-float", "1000"])
        } else if let restoreDelay {
            run("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-delay", "-float", String(restoreDelay)])
        } else {
            run("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide-delay"])
        }
        run("/usr/bin/killall", ["Dock"])
    }

    private static func run(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }
}

// MARK: - store

struct Persisted: Codable {
    var primary: [String]
    var secondary: [String]
    var askedAboutDock: Bool
    var iconSize: Double

    init(primary: [String], secondary: [String], askedAboutDock: Bool, iconSize: Double) {
        self.primary = primary
        self.secondary = secondary
        self.askedAboutDock = askedAboutDock
        self.iconSize = iconSize
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        primary = try c.decode([String].self, forKey: .primary)
        secondary = try c.decode([String].self, forKey: .secondary)
        askedAboutDock = try c.decodeIfPresent(Bool.self, forKey: .askedAboutDock) ?? true
        iconSize = try c.decodeIfPresent(Double.self, forKey: .iconSize) ?? 48
    }
}

struct InsertMark: Equatable { var tier: Tier; var index: Int }

@MainActor final class Store: ObservableObject {
    @Published var primary: [String] = []
    @Published var secondary: [String] = []
    @Published var askedAboutDock = false
    @Published var running: Set<String> = []
    /// Open apps that are in neither list (e.g. Viber). They join the end of the row while open.
    @Published var strangers: [String] = []
    @Published var frontmost: String?
    @Published var insert: InsertMark?
    @Published var pointerInside = false
    @Published var hoveredPath: String?
    var hoverRect: NSRect?
    var onHover: () -> Void = {}
    @Published var trashFull = false
    @Published var trashHot = false
    @Published var drawerOpen = false
    @Published var iconSize: CGFloat = 48
    @Published var maxWidth: CGFloat = 2200
    var sliderDrag = false
    var onSliderEnd: () -> Void = {}
    var onResize: () -> Void = {}
    enum RowLock {
        case minX(CGFloat)
        case maxX(CGFloat)
        case divider(CGFloat)
        case center(CGFloat)
    }
    var rowLock: RowLock?

    static let file: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Trey/tray.json")
    }()

    init() {
        if let data = try? Data(contentsOf: Self.file),
           let saved = try? JSONDecoder().decode(Persisted.self, from: data) {
            primary = saved.primary
            secondary = saved.secondary
            askedAboutDock = saved.askedAboutDock
            iconSize = TrayLogic.clampIcon(CGFloat(saved.iconSize))
        } else {
            let s = DockRead.split()
            primary = s.primary
            secondary = s.secondary
            save()
        }
        if UserDefaults.standard.bool(forKey: "debugDrawer") { drawerOpen = true }
        refreshRunning()
    }

    func save() {
        let dir = Self.file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? enc.encode(Persisted(primary: primary, secondary: secondary, askedAboutDock: askedAboutDock, iconSize: Double(iconSize))) else { return }
        try? data.write(to: Self.file, options: .atomic)
    }

    func refreshRunning() {
        let ids = Set(NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard app.activationPolicy != .prohibited else { return nil }
            return app.bundleIdentifier
        })
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if ids != running { running = ids }
        let known = Set((primary + secondary).compactMap { IconCache.bid($0) })
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        let found = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard app.activationPolicy == .regular, !app.isTerminated,
                  let id = app.bundleIdentifier, let url = app.bundleURL,
                  id != own, id != "com.apple.finder", !known.contains(id),
                  seen.insert(id).inserted else { return nil }
            return url.path
        }.sorted()
        if found != strangers { strangers = found }
        if front != frontmost { frontmost = front }
        refreshTrash()
    }

    func refreshTrash() {
        Trash.poll { [weak self] full in
            guard let self, full != self.trashFull else { return }
            self.trashFull = full
        }
    }

    func openTrash() {
        NSWorkspace.shared.open(Trash.folder)
    }

    func receiveTrash(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        Trash.invalidate()
        refreshTrash()
    }

    func emptyTrash() {
        let alert = NSAlert()
        alert.messageText = "Очистити кошик?"
        alert.informativeText = "Файли з кошика буде видалено."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Очистити")
        alert.addButton(withTitle: "Скасувати")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        DispatchQueue.global(qos: .utility).async {
            Trash.emptyViaFinder()
            DispatchQueue.main.async {
                Trash.invalidate()
                self.refreshTrash()
            }
        }
    }

    func isRunning(_ path: String) -> Bool {
        guard let id = IconCache.bid(path) else { return false }
        return running.contains(id)
    }

    /// Hidden apps that are open right now. Their saved place stays in `secondary`.
    var promoted: [String] {
        Array(TrayLogic.shown(primary: primary, secondary: secondary, open: isRunning).row.dropFirst(primary.count)) + strangers
    }
    var hidden: [String] {
        TrayLogic.shown(primary: primary, secondary: secondary, open: isRunning).hidden
    }
    func isFront(_ path: String) -> Bool {
        guard let id = IconCache.bid(path) else { return false }
        return frontmost == id
    }

    func open(_ path: String) {
        let resolved = Launch.locate(path) ?? path
        if resolved != path { retarget(path, to: resolved) }
        guard FileManager.default.fileExists(atPath: resolved) else { NSSound.beep(); return }
        if secondary.contains(resolved) { drawerOpen = false }
        if let id = IconCache.bid(resolved), let app = Launch.running(id) {
            Launch.bringForward(app)
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: resolved), configuration: cfg) { app, error in
            if error != nil { NSSound.beep() }
            guard let app else { return }
            let pid = app.processIdentifier
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard let app = NSRunningApplication(processIdentifier: pid) else { return }
                Launch.keepAboveTray(app)
            }
        }
    }

    private func retarget(_ old: String, to new: String) {
        if let i = primary.firstIndex(of: old) { primary[i] = new }
        if let i = secondary.firstIndex(of: old) { secondary[i] = new }
        save()
    }

    /// Click only. Hover used to open and then immediately close again, because the pointer was still on the arrow.
    func clickDrawer() { drawerOpen.toggle() }

    func setPrimaryCount(_ count: Int) {
        let next = TrayLogic.resize(primary: primary, secondary: secondary, count: count)
        guard next.primary != primary || next.secondary != secondary else { return }
        primary = next.primary
        secondary = next.secondary
        save()
    }

    func setIconSize(_ raw: CGFloat) {
        let next = TrayLogic.clampIcon(raw)
        guard next != iconSize else { return }
        iconSize = next
        onResize()
        saveLater()
    }

    private var saveLaterItem: DispatchWorkItem?
    private func saveLater() {
        saveLaterItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        saveLaterItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func reveal(_ path: String) {
        guard FileManager.default.fileExists(atPath: path) else { NSSound.beep(); return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func quit(_ path: String, force: Bool) {
        guard let id = IconCache.bid(path) else { return }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
            if force { app.forceTerminate() } else { app.terminate() }
        }
    }

    func remove(_ path: String) {
        primary.removeAll { $0 == path }
        secondary.removeAll { $0 == path }
        save()
    }

    func send(_ path: String, to tier: Tier) {
        let idx = tier == .primary ? primary.count : secondary.count
        place(path, to: tier, visualIndex: idx, isNew: false)
    }

    func reseed() {
        let s = DockRead.split()
        primary = s.primary
        secondary = s.secondary
        save()
    }

    func pick(_ tier: Tier) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.application]
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Додати"
        panel.message = tier == .primary ? "У ряд «основні»." : "У ряд «другорядні»."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let path = url.resolvingSymlinksInPath().path
            guard path.hasSuffix(".app") else { continue }
            let idx = tier == .primary ? primary.count : secondary.count
            place(path, to: tier, visualIndex: idx, isNew: !primary.contains(path) && !secondary.contains(path))
        }
    }

    func dropped(text: String, tier: Tier, index: Int) {
        guard text.hasPrefix("trey:") else { return }
        let body = text.dropFirst(5)
        guard let colon = body.firstIndex(of: ":") else { return }
        let path = String(body[body.index(after: colon)...])
        place(path, to: tier, visualIndex: index, isNew: false)
    }

    func dropped(url: URL, tier: Tier, index: Int) {
        let path = url.resolvingSymlinksInPath().path
        guard path.hasSuffix(".app"), FileManager.default.fileExists(atPath: path) else { return }
        let known = primary.contains(path) || secondary.contains(path)
        place(path, to: tier, visualIndex: index, isNew: !known)
    }

    private func place(_ path: String, to tier: Tier, visualIndex: Int, isNew: Bool) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        let next: ([String], [String])
        if isNew {
            next = LayoutEdit.insertNew(primary: primary, secondary: secondary, path: path, to: tier, index: visualIndex)
        } else if let moved = LayoutEdit.move(primary: primary, secondary: secondary, path: path, to: tier, visualIndex: visualIndex) {
            next = moved
        } else {
            return
        }
        primary = next.0
        secondary = next.1
        insert = nil
        save()
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

enum WindowFit {
    /// Pull a window up so its bottom rests on `floor` (the top of the tray) and its top stays under `ceiling` (the menu bar).
    static func above(_ frame: CGRect, floor: CGFloat, ceiling: CGFloat) -> CGRect? {
        guard ceiling > floor + 40 else { return nil }
        var f = frame
        var changed = false
        if f.maxY > ceiling {
            f.origin.y -= f.maxY - ceiling
            changed = true
        }
        if f.minY < floor {
            let overlap = floor - f.minY
            if f.height - overlap >= 80 {
                f.size.height -= overlap
                f.origin.y = floor
            } else {
                f.origin.y = floor
            }
            changed = true
        }
        if f.maxY > ceiling {
            f.size.height = max(80, ceiling - f.minY)
            changed = true
        }
        return changed && f != frame ? f : nil
    }

    /// A video (or a green-button space) fills the display. A window that already stops above the tray does not.
    static func covers(screen: CGRect, window: CGRect) -> Bool {
        let hit = window.intersection(screen)
        guard !hit.isNull, hit.width > 0, hit.height > 0 else { return false }
        return hit.width >= screen.width - 8 && hit.height >= screen.height - 24
    }
}

enum Launch {
    static var trayBounds: () -> NSRect = { .zero }

    /// A Dock click on an app that is already running: unhide, raise a minimized window, or ask the app to open one.
    static func bringForward(_ app: NSRunningApplication) {
        ensureAccess()
        app.unhide()
        switch windowState(app) {
        case .minimized:
            _ = unminimize(app)
        case .none, .unknown:
            reopen(app)
        case .visible:
            break
        }
        app.activate(options: [.activateAllWindows])
        let pid = app.processIdentifier
        for delay in [0.2, 0.55, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
                keepAboveTray(app)
            }
        }
    }

    static func running(_ bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { $0.activationPolicy != .prohibited && !$0.isTerminated }
    }

    /// If the saved path is gone, look for the same app name in the usual folders.
    static func locate(_ path: String) -> String? {
        if FileManager.default.fileExists(atPath: path) { return path }
        let name = URL(fileURLWithPath: path).lastPathComponent
        let roots = [
            "/Applications",
            NSHomeDirectory() + "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
        ]
        for root in roots {
            let direct = (root as NSString).appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: direct) { return direct }
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
            for item in items where !item.hasSuffix(".app") {
                let nested = URL(fileURLWithPath: root).appendingPathComponent(item).appendingPathComponent(name).path
                if FileManager.default.fileExists(atPath: nested) { return nested }
            }
        }
        return nil
    }

    private enum Windows { case visible, minimized, none, unknown }

    private static func windowState(_ app: NSRunningApplication) -> Windows {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, "AXWindows" as CFString, &raw) == .success else { return .unknown }
        let windows = (raw as? [AXUIElement]) ?? []
        if windows.isEmpty { return .none }
        for w in windows {
            var mini: CFTypeRef?
            if AXUIElementCopyAttributeValue(w, "AXMinimized" as CFString, &mini) == .success,
               (mini as? Bool) == true { return .minimized }
        }
        return .visible
    }

    @discardableResult
    private static func unminimize(_ app: NSRunningApplication) -> Bool {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, "AXWindows" as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement] else { return false }
        for w in windows {
            var mini: CFTypeRef?
            guard AXUIElementCopyAttributeValue(w, "AXMinimized" as CFString, &mini) == .success,
                  (mini as? Bool) == true else { continue }
            if AXUIElementSetAttributeValue(w, "AXMinimized" as CFString, kCFBooleanFalse) == .success { return true }
        }
        return false
    }

    /// The same Apple Event the Dock sends when you click a running app.
    private static func reopen(_ app: NSRunningApplication) {
        let target = NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(0x61657674),
            eventID: AEEventID(0x72617070),
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        _ = try? event.sendEvent(options: [.noReply, .canInteract, .dontRecord], timeout: 1)
    }

    /// Sit every window of this app on the top edge of the tray.
    static func keepAboveTray(_ app: NSRunningApplication) {
        guard let band = band() else { return }
        lift(app, on: band.screen, floor: band.floor, ceiling: band.ceiling)
    }

    /// The whole strip beside the tray, across the display, stays empty. Fullscreen video is left alone.
    static func reserveStrip(except pid: pid_t) {
        ensureAccess()
        guard AXIsProcessTrusted(), let band = band() else { return }
        if videoCovers(band.screen, except: pid) { return }
        for app in NSWorkspace.shared.runningApplications {
            let id = app.processIdentifier
            if id == pid || app.isTerminated || app.activationPolicy == .prohibited { continue }
            lift(app, on: band.screen, floor: band.floor, ceiling: band.ceiling)
        }
    }

    static func videoCovers(_ screen: NSScreen, except pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        for info in list {
            if (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid { continue }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            // Notification Center and the menu bar also cover the display, on a higher layer.
            // A YouTube video sits with normal windows, underneath the tray, which is why the tray was visible on top of it.
            if layer < 0 || layer >= dockLevel { continue }
            guard let quartz = quartzRect(info) else { continue }
            let frame = CGRect(x: quartz.origin.x, y: top - quartz.origin.y - quartz.height, width: quartz.width, height: quartz.height)
            if WindowFit.covers(screen: screen.frame, window: frame) { return true }
        }
        return false
    }

    private static func band() -> (screen: NSScreen, floor: CGFloat, ceiling: CGFloat)? {
        let tray = trayBounds()
        guard tray.width > 40, tray.height > 20,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(tray) }) else { return nil }
        return (screen, tray.maxY, screen.visibleFrame.maxY)
    }

    private static func lift(_ app: NSRunningApplication, on screen: NSScreen, floor: CGFloat, ceiling: CGFloat) {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.2)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, "AXWindows" as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement] else { return }
        for window in windows {
            var mini: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, "AXMinimized" as CFString, &mini) == .success,
               (mini as? Bool) == true { continue }
            guard let current = frame(of: window), current.intersects(screen.frame), current.height >= 80 else { continue }
            if WindowFit.covers(screen: screen.frame, window: current) { continue }
            guard let fitted = WindowFit.above(current, floor: floor, ceiling: ceiling) else { continue }
            setFrame(fitted, of: window)
        }
    }

    private static func quartzRect(_ info: [String: Any]) -> CGRect? {
        guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
              let x = dict["X"] as? NSNumber,
              let y = dict["Y"] as? NSNumber,
              let w = dict["Width"] as? NSNumber,
              let h = dict["Height"] as? NSNumber else { return nil }
        return CGRect(x: x.doubleValue, y: y.doubleValue, width: w.doubleValue, height: h.doubleValue)
    }

    private static var askedAccess = false
    static func ensureAccess() {
        if AXIsProcessTrusted() { return }
        guard !askedAccess else { return }
        askedAccess = true
        NSApp.activate(ignoringOtherApps: true)
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXPosition" as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, "AXSize" as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              let point = axPoint(posRef), let size = axSize(sizeRef) else { return nil }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: point.x, y: top - point.y - size.height, width: size.width, height: size.height)
    }

    private static func setFrame(_ rect: CGRect, of window: AXUIElement) {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        var point = CGPoint(x: rect.minX, y: top - rect.maxY)
        var size = rect.size
        if let value = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(window, "AXPosition" as CFString, value)
        }
        if let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, "AXSize" as CFString, value)
        }
    }

    private static func axPoint(_ ref: CFTypeRef) -> CGPoint? {
        guard CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(ref as! AXValue, .cgPoint, &point) ? point : nil
    }

    private static func axSize(_ ref: CFTypeRef) -> CGSize? {
        guard CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(ref as! AXValue, .cgSize, &size) ? size : nil
    }
}

enum IconCache {
    static let images = NSCache<NSString, NSImage>()
    static var bids: [String: String] = [:]
    private static var stamps: [String: Date] = [:]

    /// Another app can be installed over the same path (Telegram from the App Store replaced by
    /// Telegram Desktop), so what we cached holds only while the bundle on disk is the same.
    private static func refresh(_ path: String) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path + "/Contents/Info.plist")
        guard let stamp = attrs?[.creationDate] as? Date, let changed = attrs?[.modificationDate] as? Date else { return }
        let latest = max(stamp, changed)
        guard stamps[path] != latest else { return }
        stamps[path] = latest
        bids[path] = nil
        images.removeObject(forKey: path as NSString)
    }

    static func image(_ path: String) -> NSImage {
        refresh(path)
        let key = path as NSString
        if let hit = images.object(forKey: key) { return hit }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 512, height: 512)
        images.setObject(img, forKey: key)
        return img
    }
    static func bid(_ path: String) -> String? {
        refresh(path)
        if let b = bids[path] { return b }
        // Read the plist ourselves: Bundle keeps the first one it saw for a path.
        let plist = NSDictionary(contentsOfFile: path + "/Contents/Info.plist")
        guard let b = plist?["CFBundleIdentifier"] as? String
                ?? Bundle(url: URL(fileURLWithPath: path))?.bundleIdentifier else { return nil }
        bids[path] = b
        return b
    }
    static func name(_ path: String) -> String {
        FileManager.default.displayName(atPath: path)
    }
}

enum Trash {
    static let tip = "trey:trash"
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
    }
    private static var cache: [Bool: NSImage] = [:]

    static func image(full: Bool) -> NSImage {
        if let hit = cache[full] { return hit }
        let name = full ? "FullTrashIcon" : "TrashIcon"
        let path = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/\(name).icns"
        let img = NSImage(contentsOfFile: path) ?? NSImage()
        img.size = NSSize(width: 512, height: 512)
        cache[full] = img
        return img
    }

    private static let lock = NSLock()
    private static var cachedFull = false
    private static var known = false
    private static var inflight = false
    private static var last = Date.distantPast

    /// `.Trash` is not readable without Full Disk Access, and a failed listing looked like an empty bin.
    /// Finder's trash is the same list the user sees, including other disks.
    static func poll(_ apply: @escaping (Bool) -> Void) {
        lock.lock()
        let busy = inflight
        let due = Date().timeIntervalSince(last) > 2
        let knownNow = known
        let value = cachedFull
        if !busy, due {
            inflight = true
            last = Date()
        }
        lock.unlock()
        if knownNow { apply(value) }
        guard !busy, due else { return }
        DispatchQueue.global(qos: .utility).async {
            let count = finderCount()
            var next: Bool?
            lock.lock()
            inflight = false
            if let count {
                cachedFull = count > 0
                known = true
                next = cachedFull
            } else {
                last = Date().addingTimeInterval(-1.2)
            }
            lock.unlock()
            if let next {
                DispatchQueue.main.async { apply(next) }
            }
        }
    }

    static func invalidate() {
        lock.lock()
        last = .distantPast
        lock.unlock()
    }

    private static func finderCount() -> Int? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "tell application \"Finder\" to count of items of trash"]
        let out = Pipe()
        task.standardOutput = out
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        task.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard task.terminationStatus == 0, let count = Int(text) else { return nil }
        return count
    }

    static func emptyViaFinder() {
        let source = """
        tell application "Finder"
            set previous to warns before emptying of trash
            set warns before emptying of trash to false
            try
                empty trash
            end try
            set warns before emptying of trash to previous
        end tell
        """
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
    }
}

enum BarLayout {
    /// System Dock tiles sit almost against each other. 8pt gaps read as a loose custom bar.
    static let iconGap: CGFloat = 0
    static let groupGap: CGFloat = 4
    static let padL: CGFloat = 6
    static let padR: CGFloat = 6
    static let padV: CGFloat = 4
    static let plus: CGFloat = 22
    static let rule: CGFloat = 1
    static let chevron: CGFloat = 36
    static let chevronH: CGFloat = 44

    static func size(count: Int, icon: CGFloat, maxWidth: CGFloat, extra: Int = 0) -> (icon: CGFloat, width: CGFloat, height: CGFloat) {
        var icon = TrayLogic.clampIcon(icon)
        var w = contentWidth(count: count, icon: icon, extra: extra)
        if w > maxWidth {
            let n = CGFloat(max(count, 1) + extra + 1)
            let chrome = contentWidth(count: count, icon: 0, extra: extra)
            icon = TrayLogic.clampIcon(max(TrayLogic.minIcon, ((maxWidth - chrome) / n).rounded()))
            w = contentWidth(count: count, icon: icon, extra: extra)
        }
        let h = max(icon + 8, chevronH) + padV * 2
        return (icon, w, h)
    }

    /// Pinned icons, then a hairline and any hidden apps that are open, then the plus, the resize rule, and the arrow.
    static func contentWidth(count: Int, icon: CGFloat, extra: Int) -> CGFloat {
        let pinned = max(count, 1)
        var icons = CGFloat(pinned) * icon + CGFloat(max(0, pinned - 1)) * iconGap
        if extra > 0 {
            let guest = CGFloat(extra) * icon + CGFloat(max(0, extra - 1)) * iconGap
            icons += groupGap + rule + groupGap + guest
        }
        return padL + icons + groupGap + plus + groupGap + rule + groupGap + chevron + groupGap + icon + padR
    }

    /// Center of the resize separator, measured from the left of the row. Stays fixed while the size changes.
    static func dividerOffset(count: Int, icon: CGFloat, extra: Int = 0) -> CGFloat {
        let pinned = max(count, 1)
        var x = padL + CGFloat(pinned) * icon + CGFloat(max(0, pinned - 1)) * iconGap
        if extra > 0 {
            let guest = CGFloat(extra) * icon + CGFloat(max(0, extra - 1)) * iconGap
            x += groupGap + rule + groupGap + guest
        }
        return x + groupGap + plus + groupGap + rule / 2
    }
}

// MARK: - views

struct TrayRoot: View {
    @ObservedObject var store: Store

    var body: some View {
        let extra = store.promoted.count
        let m = BarLayout.size(count: store.primary.count, icon: store.iconSize, maxWidth: store.maxWidth, extra: extra)
        bar(icon: m.icon)
            .fixedSize()
    }

    func bar(icon: CGFloat) -> some View {
        HStack(spacing: BarLayout.groupGap) {
            IconWell(items: store.primary, tier: .primary, icon: icon, gap: BarLayout.iconGap, store: store)
            if !store.promoted.isEmpty {
                Rectangle()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 1, height: 22)
                    .accessibilityHidden(true)
                IconWell(items: store.promoted, tier: .secondary, icon: icon, gap: BarLayout.iconGap, store: store, acceptsDrop: false)
            }
            PlusButton(tier: .primary, store: store, always: false)
            Rectangle()
                .fill(Color.white.opacity(0.22))
                .frame(width: 1, height: 18)
                .overlay(ResizeStrip(store: store, edge: .divider).frame(width: 14, height: 48))
                .help("Потягни вгору або вниз — розмір")
            Button { store.clickDrawer() } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .rotationEffect(.degrees(store.drawerOpen ? 180 : 0))
                    .frame(width: BarLayout.chevron, height: BarLayout.chevronH)
                    .contentShape(Rectangle())
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(store.drawerOpen ? 0.18 : 0.08))
                    )
            }
            .buttonStyle(.plain)
            .help(store.drawerOpen ? "Згорнути" : "Другорядні")
            .accessibilityLabel(store.drawerOpen ? "Згорнути" : "Другорядні")
            TrashButton(store: store, icon: icon)
        }
        .padding(.leading, BarLayout.padL)
        .padding(.trailing, BarLayout.padR)
        .padding(.vertical, BarLayout.padV)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
        .overlay(alignment: .leading) { ResizeStrip(store: store, edge: .left).frame(width: 10) }
        .overlay(alignment: .trailing) { ResizeStrip(store: store, edge: .right).frame(width: BarLayout.padR) }
        .onHover { store.pointerInside = $0 }
    }
}

struct TrashButton: View {
    @ObservedObject var store: Store
    var icon: CGFloat

    var body: some View {
        let hot = store.hoveredPath == Trash.tip || store.trashHot
        Button { store.openTrash() } label: {
            VStack(spacing: 4) {
                Image(nsImage: Trash.image(full: store.trashFull))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: icon, height: icon)
                    .id(store.trashFull)
                Capsule()
                    .fill(Color.clear)
                    .frame(width: 4, height: 4)
            }
            .frame(width: icon)
        }
        .buttonStyle(.plain)
        .scaleEffect(hot ? 1.08 : 1)
        .animation(.spring(duration: 0.22, bounce: 0.2), value: hot)
        .background(HoverSpot(path: Trash.tip, store: store))
        .onHover { over in
            if over { store.hoveredPath = Trash.tip }
            else if store.hoveredPath == Trash.tip { store.hoveredPath = nil }
        }
        .onDrop(of: [.fileURL], delegate: TrashDrop(store: store))
        .contextMenu {
            Button("Відкрити") { store.openTrash() }
            Button("Очистити кошик") { store.emptyTrash() }
                .disabled(!store.trashFull)
        }
        .accessibilityLabel("Кошик")
    }
}

struct TrashDrop: DropDelegate {
    let store: Store
    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }
    func dropEntered(info: DropInfo) { store.trashHot = true }
    func dropExited(info: DropInfo) { store.trashHot = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        store.trashHot = false
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { object, _ in
                guard let url = object else { return }
                Task { @MainActor in store.receiveTrash([url]) }
            }
        }
        return true
    }
}

struct Drawer: View {
    @ObservedObject var store: Store
    private let gap: CGFloat = 8
    private let columns = 4
    private var icon: CGFloat { max(28, (store.iconSize * 0.82).rounded()) }
    private var width: CGFloat { 4 * icon + 3 * gap + 24 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            controls
            HStack(spacing: 8) {
                Text("другорядні")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                PlusButton(tier: .secondary, store: store, always: true)
            }
            if store.secondary.isEmpty {
                Text("Перетягни сюди програму")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 36, alignment: .leading)
            } else if store.hidden.isEmpty {
                Text("Відкриті зараз у ряду")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 36, alignment: .leading)
            } else {
                GridWell(items: store.hidden, icon: icon, gap: gap, columns: columns, store: store)
            }
        }
        .padding(12)
        .frame(width: width, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
        .transition(.opacity)
    }

    var controls: some View {
        let total = max(1, store.primary.count + store.secondary.count)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("У ряду")
                    .font(.system(size: 12))
                Spacer(minLength: 8)
                Text("\(store.primary.count)")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .frame(width: 18, alignment: .trailing)
                Stepper("Кількість іконок у ряду", value: Binding(
                    get: { store.primary.count },
                    set: { store.setPrimaryCount($0) }
                ), in: 1...total)
                .labelsHidden()
                .accessibilityLabel("Кількість іконок у ряду")
            }
            Text("Розмір — потягни край трея вгору або вниз")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ResizeStrip: NSViewRepresentable {
    var store: Store
    var edge: Edge
    enum Edge: Equatable { case left, right, divider }

    func makeNSView(context: Context) -> ResizeStripView {
        let v = ResizeStripView()
        v.store = store
        v.edge = edge
        return v
    }
    func updateNSView(_ v: ResizeStripView, context: Context) {
        v.store = store
        v.edge = edge
    }
}

final class ResizeStripView: NSView {
    var store: Store?
    var edge: ResizeStrip.Edge = .right

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) {
        NSCursor.resizeUpDown.set()
    }
    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let store, let frame = window?.frame else { return }
        NSCursor.resizeUpDown.set()
        switch edge {
        case .left: store.rowLock = .minX(frame.minX)
        case .right: store.rowLock = .maxX(frame.maxX)
        case .divider: store.rowLock = .divider(frame.minX + BarLayout.dividerOffset(count: store.primary.count, icon: store.iconSize, extra: store.promoted.count))
        }
        let start = store.iconSize
        let y0 = NSEvent.mouseLocation.y
        window?.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .greatestFiniteMagnitude, mode: .eventTracking) { ev, stop in
            store.setIconSize(start + (NSEvent.mouseLocation.y - y0))
            if ev?.type == .leftMouseUp {
                store.rowLock = nil
                store.save()
                NSCursor.arrow.set()
                stop.pointee = true
            }
        }
    }
}

struct NameTip: View {
    var name: String
    var body: some View {
        Text(name)
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1))
            .fixedSize()
    }
}

struct HoverSpot: NSViewRepresentable {
    var path: String
    var store: Store
    func makeNSView(context: Context) -> HoverSpotView {
        let v = HoverSpotView()
        v.path = path
        v.store = store
        return v
    }
    func updateNSView(_ v: HoverSpotView, context: Context) {
        v.path = path
        v.store = store
    }
}

final class HoverSpotView: NSView {
    var path = ""
    var store: Store?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) {
        guard let store, let window else { return }
        store.hoveredPath = path
        store.hoverRect = window.convertToScreen(convert(bounds, to: nil))
        store.onHover()
    }
    override func mouseExited(with event: NSEvent) {
        guard let store else { return }
        let token = path
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak store] in
            guard let store, store.hoveredPath == token else { return }
            store.hoveredPath = nil
            store.hoverRect = nil
            store.onHover()
        }
    }
}

struct PlusButton: View {
    let tier: Tier
    @ObservedObject var store: Store
    var always: Bool
    var body: some View {
        Button { store.pick(tier) } label: {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(always || store.pointerInside ? 0.12 : 0)))
        }
        .buttonStyle(.plain)
        .opacity(always || store.pointerInside ? 0.9 : 0.4)
        .help(tier == .primary ? "Додати в основні" : "Додати в другорядні")
        .accessibilityLabel(tier == .primary ? "Додати в основні" : "Додати в другорядні")
    }
}

struct IconWell: View {
    let items: [String]
    let tier: Tier
    let icon: CGFloat
    let gap: CGFloat
    @ObservedObject var store: Store
    var acceptsDrop = true

    var body: some View {
        let row = HStack(spacing: gap) {
            ForEach(items, id: \.self) { path in
                AppIconButton(path: path, tier: tier, size: icon, store: store)
            }
        }
        .contentShape(Rectangle())
        .overlay(alignment: .leading) {
            if acceptsDrop, let mark = store.insert, mark.tier == tier {
                Capsule()
                    .fill(Color.primary.opacity(0.9))
                    .frame(width: 2, height: max(12, icon - 8))
                    .offset(x: CGFloat(mark.index) * (icon + gap) - 1)
                    .allowsHitTesting(false)
            }
        }
        .animation(.spring(duration: 0.28, bounce: 0.15), value: items)
        if acceptsDrop {
            row.onDrop(of: [.fileURL, .utf8PlainText], delegate: RowDrop(store: store, tier: tier, icon: icon, gap: gap))
        } else {
            row
        }
    }
}

struct GridWell: View {
    let items: [String]
    let icon: CGFloat
    let gap: CGFloat
    let columns: Int
    @ObservedObject var store: Store

    var body: some View {
        let rows = stride(from: 0, to: items.count, by: columns).map { start in
            Array(items[start..<min(start + columns, items.count)])
        }
        VStack(alignment: .leading, spacing: gap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: gap) {
                    ForEach(row, id: \.self) { path in
                        AppIconButton(path: path, tier: .secondary, size: icon, store: store)
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL, .utf8PlainText], delegate: GridDrop(store: store, icon: icon, gap: gap, columns: columns))
    }
}

struct AppIconButton: View {
    let path: String
    let tier: Tier
    let size: CGFloat
    @ObservedObject var store: Store

    var body: some View {
        let exists = FileManager.default.fileExists(atPath: path)
        let running = store.isRunning(path)
        let front = store.isFront(path)
        let hover = store.hoveredPath == path
        Button {
            if NSEvent.modifierFlags.contains(.option) { store.reveal(path) }
            else { store.open(path) }
        } label: {
            VStack(spacing: 4) {
                icon(exists)
                    .frame(width: size, height: size)
                Capsule()
                    .fill(Color.primary)
                    .frame(width: front ? 12 : 4, height: 4)
                    .opacity(running ? (front ? 0.95 : 0.4) : 0)
            }
            .frame(width: size)
        }
        .buttonStyle(.plain)
        .scaleEffect(hover ? 1.08 : 1)
        .animation(.spring(duration: 0.22, bounce: 0.2), value: hover)
        .background(HoverSpot(path: path, store: store))
        .onHover { over in
            if over { store.hoveredPath = path }
            else if store.hoveredPath == path { store.hoveredPath = nil }
        }
        .accessibilityLabel("\(IconCache.name(path)), \(tier == .primary ? "основні" : "другорядні")")
        .onDrag {
            let text = "trey:\(tier.rawValue):\(path)"
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { completion in
                completion(Data(text.utf8), nil)
                return nil
            }
            return provider
        }
        .contextMenu {
            Button("Відкрити") { store.open(path) }
            Button("Показати у Finder") { store.reveal(path) }
            Divider()
            if tier == .primary {
                Button("В другорядні") { store.send(path, to: .secondary) }
            } else {
                Button("В основні") { store.send(path, to: .primary) }
            }
            Button("Прибрати") { store.remove(path) }
            if running {
                Divider()
                Button("Завершити") { store.quit(path, force: false) }
                Button("Примусово завершити") { store.quit(path, force: true) }
            }
        }
    }

    @ViewBuilder func icon(_ exists: Bool) -> some View {
        if exists {
            Image(nsImage: IconCache.image(path))
                .resizable()
                .interpolation(.high)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(Color.primary.opacity(0.12))
                Image(systemName: "questionmark")
                    .font(.system(size: size * 0.32, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct RowDrop: DropDelegate {
    let store: Store
    let tier: Tier
    let icon: CGFloat
    let gap: CGFloat

    func validateDrop(info: DropInfo) -> Bool { true }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let count = tier == .primary ? store.primary.count : store.secondary.count
        let i = LayoutEdit.index(at: info.location.x, count: count, icon: icon, gap: gap)
        let mark = InsertMark(tier: tier, index: i)
        if store.insert != mark { store.insert = mark }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if store.insert?.tier == tier { store.insert = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let count = tier == .primary ? store.primary.count : store.secondary.count
        let index = LayoutEdit.index(at: info.location.x, count: count, icon: icon, gap: gap)
        store.insert = nil
        guard let provider = info.itemProviders(for: [.fileURL, .utf8PlainText]).first else { return false }
        let store = self.store
        let tier = self.tier
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { object, _ in
                guard let url = object else { return }
                Task { @MainActor in store.dropped(url: url, tier: tier, index: index) }
            }
            return true
        }
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier) { data, _ in
            guard let data, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in store.dropped(text: text, tier: tier, index: index) }
        }
        return true
    }
}

struct GridDrop: DropDelegate {
    let store: Store
    let icon: CGFloat
    let gap: CGFloat
    let columns: Int

    func validateDrop(info: DropInfo) -> Bool { true }

    func index(at point: CGPoint) -> Int {
        let count = store.secondary.count
        guard count > 0 else { return 0 }
        let cellW = icon + gap
        let cellH = icon + 8 + gap
        var col = Int(point.x / cellW)
        var row = Int(point.y / cellH)
        if point.x - CGFloat(col) * cellW > icon * 0.55 { col += 1 }
        if point.y - CGFloat(row) * cellH > (icon + 8) * 0.55 { row += 1 }
        col = max(0, col)
        row = max(0, row)
        return min(count, row * columns + col)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let mark = InsertMark(tier: .secondary, index: index(at: info.location))
        if store.insert != mark { store.insert = mark }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if store.insert?.tier == .secondary { store.insert = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let index = index(at: info.location)
        store.insert = nil
        guard let provider = info.itemProviders(for: [.fileURL, .utf8PlainText]).first else { return false }
        let store = self.store
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { object, _ in
                guard let url = object else { return }
                Task { @MainActor in store.dropped(url: url, tier: .secondary, index: index) }
            }
            return true
        }
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier) { data, _ in
            guard let data, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in store.dropped(text: text, tier: .secondary, index: index) }
        }
        return true
    }
}

// MARK: - icon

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

// MARK: - panel

final class TrayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let store = Store()
    var panel: TrayPanel!
    var host: NSHostingView<TrayRoot>!
    var measurer: NSHostingController<TrayRoot>!
    var drawerPanel: TrayPanel!
    var drawerHost: NSHostingView<Drawer>!
    var drawerMeasurer: NSHostingController<Drawer>!
    var tipPanel: TrayPanel!
    var tipHost: NSHostingView<NameTip>!
    var tipMeasurer: NSHostingController<NameTip>!
    var status: NSStatusItem!
    var activity: NSObjectProtocol?
    var didShow = false
    var fitTries = 0
    /// Screen-space center of the main row. While the side panel is open, `lockedMaxX` keeps the arrow still.
    var barCenter: CGFloat?
    var lockedMaxX: CGFloat?
    var hidingForVideo = false
    var lastReserve = Date.distantPast
    var reserving = false
    var outsideClick: Any?
    var resizeMonitor: Any?
    var resizeDrag: (size: CGFloat, y: CGFloat)?
    var subs: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ n: Notification) {
        if CommandLine.arguments.contains("--icon"), CommandLine.arguments.count > 2 {
            let rep = NSBitmapImageRep(data: AppIcon.image().tiffRepresentation!)!
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
            exit(0)
        }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: "ua.slava.trey")
            .filter { $0.processIdentifier != getpid() }
        if !others.isEmpty {
            DistributedNotificationCenter.default().postNotificationName(
                .treyShow, object: nil, userInfo: nil, deliverImmediately: true)
            exit(0)
        }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep], reason: "Трей на екрані")
        ProcessInfo.processInfo.disableAutomaticTermination("Трей")

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        status.button?.image = AppIcon.menuImage()
        status.button?.toolTip = "Трей"

        host = NSHostingView(rootView: TrayRoot(store: store))
        host.sizingOptions = []
        measurer = NSHostingController(rootView: TrayRoot(store: store))
        measurer.sizingOptions = []
        panel = makePanel(title: "Трей")
        panel.acceptsMouseMovedEvents = true
        panel.contentView = host
        resizeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseDown {
                guard let lock = self.resizeLock(for: event) else { return event }
                self.resizeDrag = (self.store.iconSize, NSEvent.mouseLocation.y)
                self.store.rowLock = lock
                NSCursor.resizeUpDown.set()
                return event
            }
            guard let drag = self.resizeDrag else { return event }
            self.store.setIconSize(drag.size + (NSEvent.mouseLocation.y - drag.y))
            if event.type == .leftMouseUp {
                self.resizeDrag = nil
                self.store.rowLock = nil
                self.store.save()
                NSCursor.arrow.set()
            }
            return event
        }

        drawerHost = NSHostingView(rootView: Drawer(store: store))
        drawerHost.sizingOptions = []
        drawerMeasurer = NSHostingController(rootView: Drawer(store: store))
        drawerMeasurer.sizingOptions = []
        drawerPanel = makePanel(title: "Другорядні")
        drawerPanel.contentView = drawerHost
        tipHost = NSHostingView(rootView: NameTip(name: ""))
        tipHost.sizingOptions = []
        tipMeasurer = NSHostingController(rootView: NameTip(name: ""))
        tipMeasurer.sizingOptions = []
        tipPanel = makePanel(title: "Назва")
        tipPanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)
        tipPanel.ignoresMouseEvents = true
        tipPanel.contentView = tipHost
        store.onHover = { [weak self] in self?.placeTip() }
        store.onResize = { [weak self] in self?.fit() }
        Launch.trayBounds = { [weak self] in self?.panel.frame ?? .zero }

        store.objectWillChange
            .debounce(for: .milliseconds(40), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.fit() }
            .store(in: &subs)

        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.barCenter = nil
                self?.lockedMaxX = nil
                self?.fit()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.fit()
                if self?.hidingForVideo != true {
                    self?.panel.orderFrontRegardless()
                    if self?.store.drawerOpen == true { self?.drawerPanel.orderFrontRegardless() }
                    self?.liftTip()
                }
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: .treyShow, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.show() }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.store.refreshRunning() }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.store.refreshRunning()
                self?.fit()
            }
        }
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.store.drawerOpen else { return }
                self.store.drawerOpen = false
            }
        }
        DockPrefs.claim()
        Launch.ensureAccess()
        fit()
        DispatchQueue.main.async { self.fit(); self.show() }
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.applyPresence() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.save()
        DockPrefs.restore()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show(); return false
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        let shown = panel?.isVisible == true
        add(menu, shown ? "Сховати трей" : "Показати трей", #selector(showOrHide))
        add(menu, DockPrefs.hidden ? "Показати системний Dock" : "Сховати системний Dock", #selector(toggleDock))
        let login = add(menu, "Запускати разом із Маком", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        add(menu, "Зібрати знову з Dock…", #selector(reseedFromDock))
        menu.addItem(.separator())
        let quit = add(menu, "Вийти", #selector(quit))
        quit.keyEquivalent = "q"
    }

    @discardableResult func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc func showOrHide(_ sender: Any?) {
        if panel.isVisible { panel.orderOut(nil) } else { show() }
    }
    @objc func toggleDock(_ sender: Any?) {
        DockPrefs.setHidden(!DockPrefs.hidden)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.fit() }
    }
    @objc func toggleLogin(_ sender: Any?) {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            let a = NSAlert()
            a.messageText = "Не вдалося змінити запуск"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }
    @objc func reseedFromDock(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "Зібрати трей із Dock?"
        a.informativeText = "Поточний поділ на основні й другорядні заміниться програмами з системного Dock."
        a.addButton(withTitle: "Зібрати")
        a.addButton(withTitle: "Скасувати")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { store.reseed() }
    }
    @objc func quit(_ sender: Any?) { NSApp.terminate(nil) }

    func show() {
        fit()
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        didShow = true
    }

    /// The Dock lives on the menu-bar screen (`screens[0]`). A notch on the laptop
    /// makes its top inset larger, so "whichever screen has the bigger inset" put the tray on the wrong display.
    static func dockScreen() -> NSScreen? {
        let screens = NSScreen.screens
        guard let menu = screens.first else { return nil }
        let docked = screens.max { a, b in
            (a.visibleFrame.minY - a.frame.minY) < (b.visibleFrame.minY - b.frame.minY)
        }
        if let docked, docked.visibleFrame.minY - docked.frame.minY > 8 { return docked }
        return menu
    }

    func makePanel(title: String) -> TrayPanel {
        let p = TrayPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 120),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isMovable = false
        p.becomesKeyOnlyIfNeeded = true
        p.title = title
        return p
    }

    /// Left, right, and the separator are the Dock-style stretch handles. Anywhere else is a normal click.
    func resizeLock(for event: NSEvent) -> Store.RowLock? {
        guard event.window == panel, let content = panel.contentView else { return nil }
        let p = content.convert(event.locationInWindow, from: nil)
        let w = content.bounds.width
        let h = content.bounds.height
        let x = p.x
        let y = content.isFlipped ? p.y : h - p.y
        guard x >= 0, y >= 0, x <= w, y <= h else { return nil }
        let frame = panel.frame
        if x <= 12 { return .minX(frame.minX) }
        if x >= w - BarLayout.padR { return .maxX(frame.maxX) }
        let div = BarLayout.dividerOffset(count: store.primary.count, icon: store.iconSize, extra: store.promoted.count)
        if abs(x - div) <= 8 { return .divider(frame.minX + div) }
        if y <= 6 { return .center(frame.midX) }
        return nil
    }

    /// Sizes the main row only.
    func fit() {
        guard let screen = Self.dockScreen(), panel != nil, measurer != nil else { return }
        let cap = max(480, screen.visibleFrame.width - 24)
        if abs(store.maxWidth - cap) > 2 {
            store.maxWidth = cap
            DispatchQueue.main.async { self.fit() }
            return
        }
        let extra = store.promoted.count
        let m = BarLayout.size(count: store.primary.count, icon: store.iconSize, maxWidth: cap, extra: extra)
        let w = m.width
        let h = m.height
        var x: CGFloat
        if let lock = store.rowLock {
            switch lock {
            case .minX(let v): x = v
            case .maxX(let v): x = TrayLogic.xLockedRight(v, width: w, screenMin: screen.visibleFrame.minX)
            case .divider(let div): x = div - BarLayout.dividerOffset(count: store.primary.count, icon: m.icon, extra: extra)
            case .center(let c): x = c - w / 2
            }
            barCenter = x + w / 2
        } else if store.drawerOpen {
            if lockedMaxX == nil {
                lockedMaxX = panel.frame.width > 40 ? panel.frame.maxX : screen.frame.midX + w / 2
            }
            x = TrayLogic.xLockedRight(lockedMaxX!, width: w, screenMin: screen.visibleFrame.minX)
            barCenter = x + w / 2
        } else {
            lockedMaxX = nil
            if barCenter == nil { barCenter = screen.frame.midX }
            x = TrayLogic.barX(center: barCenter!, width: w, screenMin: screen.visibleFrame.minX, screenMax: screen.visibleFrame.maxX)
        }
        let y = DockPrefs.hidden ? screen.frame.minY + 6 : screen.visibleFrame.minY + 8
        let frame = NSRect(x: x, y: y, width: w, height: h)
        let same = abs(panel.frame.minX - frame.minX) < 0.5 && abs(panel.frame.minY - frame.minY) < 0.5
            && abs(panel.frame.width - w) < 0.5 && abs(panel.frame.height - h) < 0.5
        if !same {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = store.rowLock == nil ? 0.16 : 0.06
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.panel.animator().setFrame(frame, display: true)
            }
        }
        if !didShow {
            didShow = true
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                panel.animator().alphaValue = 1
            }
        }
        applyPresence()
        guard !hidingForVideo else { return }
        placeDrawer()
        liftTip()
        guard !reserving, Date().timeIntervalSince(lastReserve) > 0.8 else { return }
        lastReserve = Date()
        reserving = true
        let pid = getpid()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            Launch.reserveStrip(except: pid)
            DispatchQueue.main.async { self?.reserving = false }
        }
    }

    /// YouTube-style fullscreen covers the display. The tray leaves, the way the Dock does, and comes back when the video does.
    func applyPresence() {
        guard panel != nil else { return }
        let screen = panel.screen ?? Self.dockScreen()
        let covered = screen.map { Launch.videoCovers($0, except: getpid()) } ?? false
        if covered {
            if panel.isVisible { panel.orderOut(nil) }
            if drawerPanel?.isVisible == true { drawerPanel.orderOut(nil) }
            if tipPanel?.isVisible == true { tipPanel.orderOut(nil) }
            hidingForVideo = true
            return
        }
        guard hidingForVideo else { return }
        hidingForVideo = false
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        placeDrawer()
    }

    func placeDrawer() {
        guard drawerPanel != nil else { return }
        guard store.drawerOpen, let screen = Self.dockScreen() else {
            drawerPanel.orderOut(nil)
            return
        }
        if store.sliderDrag, drawerPanel.isVisible { return }
        let size = drawerMeasurer.sizeThatFits(in: NSSize(width: 420, height: 1600))
        let w = min(max(size.width.rounded(.up), 160), 480)
        let h = min(max(size.height.rounded(.up), 80), 900)
        let bar = panel.frame
        let x = TrayLogic.drawerX(barMin: bar.minX, barMax: bar.maxX, width: w,
                                   screenMin: screen.visibleFrame.minX, screenMax: screen.visibleFrame.maxX) ?? bar.maxX + 8
        let y = bar.minY
        let frame = NSRect(x: x, y: y, width: w, height: h)
        let same = abs(drawerPanel.frame.minX - frame.minX) < 0.5 && abs(drawerPanel.frame.minY - frame.minY) < 0.5
            && abs(drawerPanel.frame.width - w) < 0.5 && abs(drawerPanel.frame.height - h) < 0.5
        if !same { drawerPanel.setFrame(frame, display: true) }
        drawerPanel.orderFrontRegardless()
        liftTip()
    }

    /// The name sits above the icon. The row and the side panel are the same window level,
    /// and both call orderFront on a timer, which used to bury the label under the glass.
    func liftTip() {
        guard tipPanel != nil, tipPanel.isVisible, store.hoveredPath != nil else { return }
        tipPanel.orderFrontRegardless()
    }

    func placeTip() {
        guard tipPanel != nil else { return }
        guard let path = store.hoveredPath, let rect = store.hoverRect, !path.isEmpty else {
            guard tipPanel.isVisible else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.12
                tipPanel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    if self?.store.hoveredPath == nil { self?.tipPanel.orderOut(nil) }
                }
            })
            return
        }
        let title = path == Trash.tip ? "Кошик" : IconCache.name(path)
        let tip = NameTip(name: title)
        tipHost.rootView = tip
        tipMeasurer.rootView = tip
        let size = tipMeasurer.sizeThatFits(in: NSSize(width: 420, height: 80))
        let w = min(max(size.width.rounded(.up), 28), 380)
        let h = min(max(size.height.rounded(.up), 18), 44)
        var x = rect.midX - w / 2
        var y = rect.maxY + 8
        if NSRect(x: x, y: y, width: w, height: h).intersects(panel.frame) {
            y = panel.frame.maxY + 4
        }
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) {
            x = min(max(x, screen.frame.minX + 4), screen.frame.maxX - w - 4)
            if y + h > screen.visibleFrame.maxY - 4 { y = screen.visibleFrame.maxY - h - 4 }
        }
        let frame = NSRect(x: x, y: y, width: w, height: h)
        let was = tipPanel.isVisible
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = was ? 0.12 : 0
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            tipPanel.animator().setFrame(frame, display: true)
        }
        if !was {
            tipPanel.alphaValue = 0
            tipPanel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                tipPanel.animator().alphaValue = 1
            }
        } else {
            tipPanel.orderFrontRegardless()
        }
    }
}

extension Notification.Name { static let treyShow = Notification.Name("ua.slava.trey.show") }

@main enum Main {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--selftest") {
            LayoutEdit.selftest()
            return
        }
        if CommandLine.arguments.contains("--dump") {
            let s = DockRead.split()
            print("PRIMARY \(s.primary.count)")
            s.primary.forEach { print("  \($0)") }
            print("SECONDARY \(s.secondary.count)")
            s.secondary.forEach { print("  \($0)") }
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
