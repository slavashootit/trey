// The tray's state: which apps sit where, which are open, and saving it.
import AppKit

@MainActor final class Store {
    private(set) var primary: [String] = []
    private(set) var secondary: [String] = []
    private(set) var iconSize: CGFloat = 48
    private(set) var look = Look.standard
    private(set) var running: Set<String> = []
    /// Open apps that are in neither list (e.g. Viber). They join the end of the row while open.
    private(set) var strangers: [String] = []
    private(set) var frontmost: String?
    private(set) var launching: Set<String> = []
    /// Unread counters by bundle id: the Dock may know the same app under another path.
    private(set) var badges: [String: String] = [:]
    private(set) var trashFull = false
    var drawerOpen = false { didSet { if drawerOpen != oldValue { onChange() } } }

    var onChange: () -> Void = {}
    let keeper: WindowKeeper

    private var ids: [String: String] = [:]
    private var savedStamp: Date?
    /// nil in the demo: nothing is read from or written to the user's tray.
    private let file: URL?

    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Trey")
    static let main = folder.appendingPathComponent("tray.json")

    init(file: URL?, keeper: WindowKeeper) {
        self.file = file
        self.keeper = keeper
        load()
        refreshRunning(quiet: true)
        if learnIDs() { save() }
    }

    /// Demo and snapshots.
    func fake(primary: [String], secondary: [String], icon: CGFloat, look: Look, badges: [String: String], trashFull: Bool) {
        self.primary = primary
        self.secondary = secondary
        self.iconSize = icon
        self.look = look
        self.badges = badges
        self.trashFull = trashFull
        refreshRunning(quiet: true)
        onChange()
    }

    // MARK: file

    private func load() {
        guard let file else { return }
        guard FileManager.default.fileExists(atPath: file.path) else { return seed() }
        if let saved = Self.read(file) {
            take(saved, from: file)
            keepCopy()
            return
        }
        // Present but broken: keep it aside, never overwrite it with a fresh layout.
        setAside(file, "Відновлено попередній склад")
        let backup = Self.backup(of: file)
        if let saved = Self.read(backup) { take(saved, from: backup) } else { seed() }
        save()
    }

    private func setAside(_ file: URL, _ outcome: String) {
        let day = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        let aside = file.deletingLastPathComponent().appendingPathComponent("tray.broken-\(day)-\(Int(Date().timeIntervalSince1970) % 100_000).json")
        try? FileManager.default.copyItem(at: file, to: aside)
        let note = "\(outcome). Файл із помилкою лежить поруч: \(aside.lastPathComponent)"
        DispatchQueue.main.async { Alerts.tell("Файл зі складом трея пошкоджено", note) }
    }

    /// Once per launch and before a wholesale change: the last layout known to be good.
    private func keepCopy() {
        guard let file, let data = try? Data(contentsOf: file) else { return }
        try? data.write(to: Self.backup(of: file), options: .atomic)
    }

    private static func read(_ url: URL) -> Persisted? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Persisted.self, from: data)
    }
    private static func backup(of file: URL) -> URL { file.deletingLastPathComponent().appendingPathComponent("tray.backup.json") }
    private static func stamp(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func take(_ saved: Persisted, from url: URL) {
        primary = saved.primary
        secondary = saved.secondary
        if saveLaterItem == nil { iconSize = TrayLogic.clampIcon(CGFloat(saved.iconSize)) }   // else a newer size waits to be saved
        look = saved.look.flatMap(Look.init(rawValue:)) ?? .standard
        ids = saved.ids ?? [:]
        savedStamp = Self.stamp(url)
    }

    private func seed() {
        let s = DockRead.split()
        primary = s.primary
        secondary = s.secondary
        save()
    }

    /// tray.json is also edited by hand. Pick such an edit up instead of writing over it: called before every change.
    func reloadIfEdited() {
        guard let file, let now = Self.stamp(file), now != savedStamp else { return }
        savedStamp = now
        guard let saved = Self.read(file) else { return setAside(file, "Трей лишив свій попередній склад") }
        take(saved, from: file)
        refreshRunning(quiet: true)
        onChange()
    }

    private func learnIDs() -> Bool {
        let before = ids
        for path in primary + secondary { if let id = Apps.bid(path) { ids[path] = id } }
        return ids != before
    }

    /// Everything but the icon size is saved at once.
    func flush() { if saveLaterItem != nil { save() } }

    func save() {
        saveLaterItem?.cancel()
        saveLaterItem = nil
        guard let file else { return }
        _ = learnIDs()
        let keep = Set(primary + secondary)
        let next = Persisted(primary: primary, secondary: secondary, iconSize: Double(iconSize), look: look.rawValue, ids: ids.filter { keep.contains($0.key) })
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        guard let data = try? enc.encode(next) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        savedStamp = Self.stamp(file)
    }

    private var saveLaterItem: DispatchWorkItem?
    private func saveLater() {
        saveLaterItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        saveLaterItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    // MARK: what is open

    func refreshRunning(quiet: Bool = false) {
        let apps = NSWorkspace.shared.runningApplications
        var open = Set<String>()
        for app in apps where app.activationPolicy != .prohibited { if let id = app.bundleIdentifier { open.insert(id) } }
        let known = Set((primary + secondary).compactMap(Apps.bid))
        let own = "ua.slava.trey"
        var seen = Set<String>()
        var found: [String] = []
        for app in apps where app.activationPolicy == .regular && !app.isTerminated {
            guard let id = app.bundleIdentifier, let path = app.bundleURL?.path, id != own, id != "com.apple.finder",
                  !known.contains(id), seen.insert(id).inserted else { continue }
            found.append(path)
        }
        // Whoever is already in the row keeps its place, newcomers go to the end.
        let ordered = strangers.filter(found.contains) + found.filter { !strangers.contains($0) }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let ready = launching.filter { path in !apps.contains { $0.bundleIdentifier == Apps.bid(path) && $0.isFinishedLaunching } }
        guard open != running || ordered != strangers || front != frontmost || ready != launching else { return }
        running = open
        strangers = ordered
        frontmost = front
        launching = ready
        if !quiet { onChange() }
    }

    func isRunning(_ path: String) -> Bool { Apps.bid(path).map(running.contains) ?? false }
    func isFront(_ path: String) -> Bool { frontmost != nil && Apps.bid(path) == frontmost }
    func isStranger(_ path: String) -> Bool { !primary.contains(path) && !secondary.contains(path) }

    /// Hidden apps that are open right now. Their saved place stays in `secondary`.
    var promoted: [String] { secondary.filter(inRow) + strangers }
    /// A hidden app joins the row the moment it is clicked, so that its start is visible.
    private func inRow(_ path: String) -> Bool { isRunning(path) || launching.contains(path) }
    var hidden: [String] { TrayLogic.shown(primary: primary, secondary: secondary, open: inRow).hidden }

    func app(_ path: String) -> NSRunningApplication? {
        guard let id = Apps.bid(path) else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first { $0.activationPolicy != .prohibited && !$0.isTerminated }
    }

    func badge(_ path: String) -> String? { Apps.bid(path).flatMap { badges[$0] } }

    func setBadges(_ next: [String: String]) {
        guard next != badges else { return }
        badges = next
        onChange()
    }

    func setTrash(full: Bool) {
        guard full != trashFull else { return }
        trashFull = full
        onChange()
    }

    // MARK: actions

    /// What the interface test pressed. In the demo nothing is really launched.
    private(set) var opened: [String] = []

    func open(_ path: String) {
        guard file != nil else { opened.append(path); drawerOpen = false; return }
        guard let found = locate(path) else { return askAboutMissing(path) }
        if found != path { retarget(path, to: found) }
        drawerOpen = false
        if let app = app(found) { return keeper.bringForward(app) }
        guard launching.insert(found).inserted else { return }   // a second click while it starts
        onChange()
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: found), configuration: cfg) { _, error in
            let reason = error?.localizedDescription
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.refreshRunning()
                    guard let reason else { return }
                    self.landed(found)
                    Alerts.tell("Не вдалося відкрити «\(Apps.name(found))»", reason)
                }
            }
        }
        // An app that never reports in must not hop forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self.landed(found) }
    }

    private func landed(_ path: String) {
        guard launching.remove(path) != nil else { return }
        onChange()
    }

    /// Files dropped on an icon.
    func open(_ files: [URL], with path: String) {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.open(files, withApplicationAt: URL(fileURLWithPath: path), configuration: cfg) { _, error in
            guard let reason = error?.localizedDescription else { return }
            DispatchQueue.main.async { Alerts.tell("«\(Apps.name(path))» не відкриває це", reason) }
        }
    }

    /// The saved path, or where the app is now: the same file name elsewhere, then the same bundle id.
    private func locate(_ path: String) -> String? {
        if Apps.exists(path) { return path }
        let name = (path as NSString).lastPathComponent
        let home = NSHomeDirectory() + "/Applications"
        for root in ["/Applications", home, "/System/Applications", "/System/Applications/Utilities"] {
            let direct = (root as NSString).appendingPathComponent(name)
            if Apps.exists(direct) { return direct }
            for item in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] where !item.hasSuffix(".app") {
                let nested = "\(root)/\(item)/\(name)"
                if Apps.exists(nested) { return nested }
            }
        }
        // Renamed or updated to a new file name. A copy in the Trash or on a disk image is not the app.
        if let id = ids[path], let found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path,
           !found.hasPrefix("/Volumes/"), !found.contains("/.Trash/") { return found }
        return nil
    }

    private func askAboutMissing(_ path: String) {
        drawerOpen = false
        Alerts.ask("«\(Apps.name(path))» не знайдено", "Програму видалено або перейменовано.", ["Прибрати з трея", "Вказати де…", "Скасувати"]) { pick in
            if pick == 0 { self.remove(path) }
            if pick == 1 { self.pick(.primary, replacing: path) }
        }
    }

    private func retarget(_ old: String, to new: String) {
        guard old != new else { return changed() }
        reloadIfEdited()
        // The same app may already be here under its new path.
        let duplicate = primary.contains(new) || secondary.contains(new)
        primary = primary.compactMap { $0 == old ? (duplicate ? nil : new) : $0 }
        secondary = secondary.compactMap { $0 == old ? (duplicate ? nil : new) : $0 }
        changed()
    }

    private func changed() {
        refreshRunning(quiet: true)
        save()
        onChange()
    }

    func setPrimaryCount(_ count: Int) {
        reloadIfEdited()
        let next = TrayLogic.resize(primary: primary, secondary: secondary, count: count)
        guard next.primary != primary else { return }
        (primary, secondary) = (next.primary, next.secondary)
        changed()
    }

    func setIconSize(_ raw: CGFloat) {
        reloadIfEdited()
        let next = TrayLogic.clampIcon(raw.rounded())
        guard next != iconSize else { return }
        iconSize = next
        onChange()
        saveLater()
    }

    func setLook(_ next: Look) {
        reloadIfEdited()
        guard next != look else { return }
        look = next
        save()
        onChange()
    }

    func reveal(_ path: String) {
        guard Apps.exists(path) else { return askAboutMissing(path) }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func quit(_ path: String, force: Bool) {
        guard let id = Apps.bid(path) else { return }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
            if force { app.forceTerminate() } else { app.terminate() }
        }
    }

    func remove(_ path: String) {
        reloadIfEdited()
        primary.removeAll { $0 == path }
        secondary.removeAll { $0 == path }
        changed()
    }

    /// `index` counts the list without this app in it. nil: to the end.
    func place(_ path: String, to tier: Tier, index: Int? = nil) {
        reloadIfEdited()
        let next = LayoutEdit.place(primary: primary, secondary: secondary, path: path, to: tier, index: index ?? .max)
        guard next != (primary, secondary) else { return }
        (primary, secondary) = next
        changed()
    }

    /// Apps from Finder. `slot` counts the list as it looks now.
    func drop(_ urls: [URL], to tier: Tier, slot: Int) {
        let paths = urls.map { $0.resolvingSymlinksInPath().path }.filter { $0.hasSuffix(".app") }
        reloadIfEdited()
        let next = LayoutEdit.place(primary: primary, secondary: secondary, paths: paths, to: tier, slot: slot)
        guard next != (primary, secondary) else { return }
        (primary, secondary) = next
        changed()
    }

    func reseed() {
        reloadIfEdited()
        let s = DockRead.split()
        guard !s.primary.isEmpty || !s.secondary.isEmpty else { return Alerts.tell("У Dock порожньо", "Склад трея лишився як був.") }
        save()
        keepCopy()
        (primary, secondary) = s
        changed()
    }

    func pick(_ tier: Tier, replacing old: String? = nil) {
        drawerOpen = false
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = old == nil
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = old == nil ? "Додати" : "Вибрати"
        panel.message = tier == .primary ? "Програми для основного ряду" : "Програми для бічної панелі"
        panel.level = Alerts.level
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { answer in
            guard answer == .OK else { return }
            let paths = panel.urls.map { $0.resolvingSymlinksInPath().path }.filter { $0.hasSuffix(".app") }
            if let old, let new = paths.first { return self.retarget(old, to: new) }
            for path in paths { self.place(path, to: tier) }
        }
    }

    // MARK: trash

    func openTrash() {
        guard file != nil else { return opened.append(Trash.id) }
        NSWorkspace.shared.open(Trash.folder)
    }

    private var trashStamp: [Int]?
    /// Cheap enough for every heartbeat: asks Finder only when the folder has changed.
    func checkTrashIfTouched() { if Trash.stamp() != trashStamp { checkTrash() } }

    private var emptying = false

    func checkTrash() {
        guard !emptying else { return }
        trashStamp = Trash.stamp()
        Trash.count { [weak self] n in if let n { self?.setTrash(full: n > 0) } }
    }

    func throwAway(_ urls: [URL]) {
        Trash.take(urls) { failed in
            self.checkTrash()
            if !failed.isEmpty { Alerts.tell("Не вдалося перенести в кошик", failed.prefix(5).joined(separator: "\n")) }
        }
    }

    func emptyTrash() {
        Alerts.ask("Очистити кошик?", "Файли з кошика буде видалено назавжди.", ["Очистити", "Скасувати"]) { pick in
            guard pick == 0 else { return }
            self.emptying = true
            Trash.empty {
                self.emptying = false
                self.checkTrash()
            }
        }
    }
}

/// Dialogs that do not stop the tray while they are open, and stand above it.
@MainActor enum Alerts {
    static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 3)
    private static var open: [NSAlert] = []

    static func tell(_ title: String, _ text: String) { ask(title, text, ["Гаразд"]) { _ in } }

    static func ask(_ title: String, _ text: String, _ buttons: [String], _ answer: @escaping @MainActor (Int) -> Void) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        for (i, name) in buttons.enumerated() {
            let b = a.addButton(withTitle: name)
            b.tag = i
            b.target = Relay.shared
            b.action = #selector(Relay.press(_:))
            if name == "Скасувати" { b.keyEquivalent = "\u{1b}" }
        }
        a.layout()
        Relay.shared.answers[ObjectIdentifier(a.window)] = { pick in
            a.window.orderOut(nil)
            open.removeAll { $0 === a }
            answer(pick)
        }
        open.append(a)
        a.window.level = level
        a.window.center()
        NSApp.activate(ignoringOtherApps: true)
        a.window.makeKeyAndOrderFront(nil)
    }

    private final class Relay: NSObject {
        static let shared = Relay()
        var answers: [ObjectIdentifier: (Int) -> Void] = [:]
        @MainActor @objc func press(_ b: NSButton) {
            guard let w = b.window else { return }
            answers.removeValue(forKey: ObjectIdentifier(w))?(b.tag)
        }
    }
}
