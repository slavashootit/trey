// «Трей» — replaces the system Dock while it is running.
// Windows, system events and the menu bar item. The row is BarView, the side panel DrawerView,
// other apps' windows WindowKeeper, saved state Store.
import AppKit
import ServiceManagement

final class TrayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static func make(_ title: String, level above: Int) -> TrayPanel {
        let p = TrayPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 120),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + above)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        p.hidesOnDeactivate = false
        p.isMovable = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true
        p.animationBehavior = .none
        p.title = title
        return p
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let demo: Demo?
    private let keeper = WindowKeeper()
    private var store: Store!
    private var panel: TrayPanel!
    private var bar: BarView!
    private var drawerPanel: TrayPanel?
    private var drawer: DrawerView?
    private var drawerClosing = false
    private var status: NSStatusItem?
    private var drag: IconDrag?

    /// The user chose «Сховати трей». Nothing but the user brings it back.
    private var userHidden = false
    private var covered = false
    private var asleep = false
    private var dockShown = false
    private var beat: Timer?
    private var beats = 0
    private var observers: [NSKeyValueObservation] = []
    private var known: Set<pid_t> = []
    private var clickMonitor: Any?
    private var signals: [DispatchSourceSignal] = []
    private var pending: Set<String> = []
    private let badges = Badges()
    private let updater = Updater(.init(repo: "slavashootit/trey", bundleID: "ua.slava.trey",
                                        releaseCertificates: ["0acb1c46de74d11b11da98b935a0464cea574b0b"], assetSuffix: ".zip"))
    private var displays: [NSRect] = []
    private var dragCount = 0
    private var escape: Any?

    init(demo: Demo? = nil) { self.demo = demo }

    // MARK: start and stop

    func applicationDidFinishLaunching(_ n: Notification) {
        store = Store(file: demo == nil ? Store.main : nil, keeper: keeper)
        demo?.fill(store)
        bar = BarView(store: store)
        panel = TrayPanel.make(L("Трей", "Tray"), level: 1)
        panel.contentView = bar
        bar.barMenu = { [weak self] in self?.mainMenu() ?? NSMenu() }
        bar.onSettled = { [weak self] in self?.settle() }
        bar.onTrashHover = { [weak self] in self?.soon("trash", after: 0.1) { self?.store.checkTrash() } }
        bar.onDrag = { [weak self] path, image, _ in self?.beginDrag(path, image) }
        bar.onDragMoved = { [weak self] in self?.drag?.move() }
        bar.onDragEnded = { [weak self] in self?.endDrag() }
        store.onChange = { [weak self] in self?.refresh() }
        placePanel()
        if let demo { return demo.run(self) }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        status?.menu = menu
        status?.button?.image = AppIcon.menuImage()
        status?.button?.toolTip = L("Трей", "Tray")

        show()
        DockPrefs.claim()
        startGuard()
        catchSignals()
        observe()
        if store.firstLaunch { welcome() } else { askForAccess() }
        watchApps()
        Trash.repairWarning()
        store.checkTrash()
        readBadges()
        settle()
        updater.onInstallFailed = { release, reason in
            Alerts.ask(L("Не вдалося оновити Трей", "Couldn’t update Tray"), reason, [L("Сторінка релізу", "Release Page"), L("Закрити", "Close")]) {
                if $0 == 0 { NSWorkspace.shared.open(release.page) }
            }
        }
        updater.start()
    }

    /// The Dock has just disappeared. Say why, and how to get it back, before asking for anything.
    func welcome() {
        Alerts.ask(
            L("Трей став на місце Dock", "Tray has taken the Dock’s place"),
            L("Системний Dock сховано, поки Трей працює. Щоб повернути його, натисни значок трея вгорі екрана й вибери «Вийти».\n\nРешта твоїх програм лежить за стрілкою праворуч.\n\nДалі знадобиться дозвіл macOS: з ним вікна не заходять під трей, а на іконках видно непрочитане.",
              "The system Dock stays hidden while Tray runs. To bring it back, click the tray icon at the top of the screen and choose Quit.\n\nThe rest of your apps are behind the arrow on the right.\n\nNext comes a macOS permission. With it, windows stop above the tray and icons show unread counts."),
            [L("Далі", "Continue")]) { [weak self] _ in if self?.demo == nil { self?.askForAccess() } }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard demo == nil, let store else { return }
        store.flush()
        keeper.releaseAll(wait: 0.8)
        DockPrefs.restore()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if demo == nil { show() }
        return false
    }

    /// `kill` and `pkill` must put the Dock back too, AppKit does not do it by itself.
    private func catchSignals() {
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }
    }

    /// Covers what no code in this process can: a crash or Force Quit.
    private func startGuard() {
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/dock-guard")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { return }
        let p = Process()
        p.executableURL = tool
        p.arguments = [String(getpid()), Bundle.main.bundlePath]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    // MARK: events

    private func observe() {
        let main = NotificationCenter.default
        let work = NSWorkspace.shared.notificationCenter
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ run: @escaping @MainActor (AppDelegate, Notification) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { if let self { run(self, note) } }
            }
        }
        // Docking and waking send several of these in a row.
        on(main, NSApplication.didChangeScreenParametersNotification) { me, _ in
            // Also sent when only the visible area changes, e.g. the system Dock was toggled.
            let now = NSScreen.screens.map(\.frame)
            if now != me.displays { me.store.drawerOpen = false }
            me.displays = now
            me.soon("screens", after: 0.3) { me.placePanel(); me.settle(); me.checkCovered() }
        }
        on(work, NSWorkspace.activeSpaceDidChangeNotification) { me, _ in
            me.store.drawerOpen = false
            me.checkCovered()
            me.soon("space", after: 0.5) { me.checkCovered(); me.keeper.sweep() }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            on(work, name) { me, _ in me.appsChanged() }
        }
        on(work, NSWorkspace.didActivateApplicationNotification) { me, note in
            me.appsChanged()
            me.checkCovered()
            // Reading a chat is when its counter changes.
            me.soon("badges", after: 1.0) { me.readBadges() }
        }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            on(work, name) { me, _ in me.asleep = true; me.schedule() }
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            on(work, name) { me, _ in me.asleep = false; me.schedule(); me.appsChanged(); me.keeper.sweep(); me.checkCovered() }
        }
        on(work, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { me, _ in me.refresh() }
        DistributedNotificationCenter.default().addObserver(forName: .treyShow, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.show() }
        }
        // Menu bar apps without a Dock icon come and go without a launch notification.
        observers.append(NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.appsChanged() } }
        })
        keeper.onActivity = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.soon("covered", after: 0.25) { self?.checkCovered() } } }
        }
        // A click elsewhere closes the drawer. A drag does not: it may be an app on its way into the drawer.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.store.drawerOpen else { return }
                let count = NSPasteboard(name: .drag).changeCount
                switch event.type {
                case .leftMouseDown: self.dragCount = count
                case .rightMouseDown: self.store.drawerOpen = false
                default: if count == self.dragCount { self.store.drawerOpen = false }
                }
            }
        }
        displays = NSScreen.screens.map(\.frame)
        schedule()
    }

    /// Runs once, a little later, however many times it is asked.
    private func soon(_ key: String, after delay: TimeInterval, _ run: @escaping @MainActor () -> Void) {
        guard pending.insert(key).inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.pending.remove(key)
            run()
        }
    }

    private func appsChanged() {
        soon("apps", after: 0.05) { [weak self] in
            guard let self else { return }
            let replaced = Apps.revalidate(store.primary + store.secondary + store.strangers)
            store.refreshRunning()
            if replaced { refresh() }
            watchApps()
        }
    }

    private func watchApps() {
        let apps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        let alive = Set(apps.map(\.processIdentifier))
        // Some apps become ordinary ones only after they start, so look again a little later. Never observe
        // `activationPolicy` instead: AppKit frees the NSRunningApplication when the app quits, the observer
        // outlives it, and the tray crashes (2.0 did, every few minutes).
        if !alive.isSubset(of: known) {
            soon("late", after: 1.5) { [weak self] in self?.appsChanged() }
            soon("later", after: 5) { [weak self] in self?.appsChanged() }
        }
        for pid in known.subtracting(alive) { keeper.unwatch(pid) }
        known = alive
        for app in apps where app.activationPolicy == .regular && app.processIdentifier != getpid() { keeper.watch(app.processIdentifier) }
    }

    // MARK: the slow heartbeat

    /// Events do the work. This only catches what the system does not announce.
    private func schedule() {
        beat?.invalidate()
        beat = nil
        guard !asleep else { return }
        let every: TimeInterval = covered ? 1 : 3
        let t = Timer(timeInterval: every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.pulse() } }
        t.tolerance = every * 0.3
        RunLoop.main.add(t, forMode: .common)
        beat = t
    }

    private func pulse() {
        checkCovered()
        if covered { return }
        beats += 1
        store.checkTrashIfTouched()
        readBadges()
        if beats % 5 == 0 { store.refreshRunning(); watchApps(); keeper.sweep() }
        if beats % 20 == 0 {
            if Apps.revalidate(store.primary + store.secondary) { refresh() }
            store.reloadIfEdited()
            store.checkTrash()
            placePanel()
        }
    }

    private func readBadges() {
        guard !userHidden else { return }
        badges.read { [weak self] raw in
            var byID: [String: String] = [:]
            for (path, label) in raw { if let id = Apps.bid(path) { byID[id] = label } }
            self?.store.setBadges(byID)
        }
    }

    // MARK: windows

    /// The Dock lives on the menu bar's display.
    static func homeScreen() -> NSScreen? { NSScreen.screens.first }

    func placePanel(on wanted: NSScreen? = nil) {
        guard let screen = wanted ?? demo?.screen ?? Self.homeScreen() else { return }
        // The user asked for the system Dock as well: stand on top of it.
        let base = demo != nil ? screen.frame.minY + demo!.raise : dockShown ? screen.visibleFrame.minY : screen.frame.minY
        let height = BarLayout.height(TrayLogic.maxIcon) + 6 + BarView.headroom
        let frame = NSRect(x: screen.frame.minX, y: base, width: screen.frame.width, height: height)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            bar.setAnchor(.center)
        }
        bar.update(animated: false)
    }

    private func refresh() {
        bar.update(animated: !bar.resizing)
        if store.drawerOpen { openDrawer() } else { closeDrawer() }
        if !bar.resizing { settle() }
    }

    /// Tells the window keeper which strip is taken. Not while the bar is being stretched: windows would dance along.
    private func settle() {
        guard demo == nil, let screen = panel.screen ?? Self.homeScreen() else { return }
        guard !userHidden else { return keeper.setBand(nil) }
        keeper.setBand(band(screen))
    }

    private func band(_ screen: NSScreen) -> Band {
        Band(screen: screen.frame, others: NSScreen.screens.filter { $0 != screen }.map(\.frame),
             floor: bar.topOnScreen, ceiling: screen.visibleFrame.maxY, notch: screen.safeAreaInsets.top,
             flip: NSScreen.screens.first?.frame.maxY ?? 0)
    }

    private func checkCovered(always: Bool = false) {
        guard demo == nil, !userHidden, let screen = Self.homeScreen() else { return }
        keeper.checkFullscreen(band(screen)) { [weak self] now in
            guard let self, always || now != self.covered else { return }
            self.covered = now
            if now { self.store.drawerOpen = false }
            self.updateVisibility()
            self.schedule()
            if now { self.soon("covered-again", after: 0.6) { self.checkCovered() } }
        }
    }

    /// The only place that shows or hides the tray.
    private func updateVisibility() {
        let want = !userHidden && !covered
        if want {
            if !panel.isVisible { panel.alphaValue = 0 }
            panel.orderFrontRegardless()
            fade(panel, to: 1)
        } else if panel.isVisible {
            bar.setHover(nil)
            fade(panel, to: 0) { [weak self] in
                guard let self, self.userHidden || self.covered else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    private func fade(_ w: NSWindow, to alpha: CGFloat, _ done: @escaping @MainActor () -> Void = {}) {
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = Motion.reduced ? 0 : 0.16
            w.animator().alphaValue = alpha
        }, completionHandler: { MainActor.assumeIsolated { done() } })
    }

    func show() {
        userHidden = false
        settle()
        checkCovered(always: true)   // look first: starting during a video must not flash over it
    }

    private func hide() {
        userHidden = true
        store.drawerOpen = false
        updateVisibility()
        settle()
    }

    // MARK: drawer

    private func openDrawer() {
        guard let screen = panel.screen ?? Self.homeScreen() else { return }
        let fresh = drawer == nil || drawerClosing
        if drawer == nil {
            store.reloadIfEdited()
            if drawer != nil { return }   // an edit was picked up, and that has already opened it
            Apps.revalidate(store.secondary)
            let view = DrawerView(store: store)
            view.maxHeight = screen.visibleFrame.height * 0.8
            view.onDrag = { [weak self] path, image, _ in self?.beginDrag(path, image, fromDrawer: true) }
            view.onResize = { [weak self] in self?.fitDrawer() }
            view.onDragMoved = { [weak self] in self?.drag?.move() }
            view.onDragEnded = { [weak self] in self?.endDrag() }
            let p = TrayPanel.make(L("Другорядні", "Drawer"), level: 1)
            p.contentView = view
            drawer = view
            drawerPanel = p
        }
        if fresh {
            // The panel never takes the keyboard from the app in front, so Escape is only overheard.
            if escape == nil {
                escape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard event.keyCode == 53 else { return }
                    MainActor.assumeIsolated { self?.store.drawerOpen = false }
                }
            }
            bar.holdRight()
        }
        guard let drawer, let drawerPanel else { return }
        drawerClosing = false
        let frame = drawerFrame(drawer, screen)
        if fresh {
            drawerPanel.alphaValue = 0
            drawerPanel.setFrame(Motion.reduced ? frame : frame.offsetBy(dx: 0, dy: -10), display: true)
            drawer.update(animated: false)
            drawerPanel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { c in
                c.duration = Motion.reduced ? 0 : 0.20
                c.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                drawerPanel.animator().alphaValue = 1
                drawerPanel.animator().setFrame(frame, display: true)
            }
        } else {
            drawer.update(animated: true)   // reports back through fitDrawer
        }
    }

    private func drawerFrame(_ drawer: DrawerView, _ screen: NSScreen) -> NSRect {
        let size = drawer.fittingContent()
        let at = DrawerLayout.origin(bar: bar.barOnScreen, size: size, screen: screen.frame.insetBy(dx: 0, dy: 1), arrowX: bar.arrowOnScreen)
        return NSRect(origin: NSPoint(x: at.x, y: max(at.y, screen.frame.minY + 6)), size: size)
    }

    private func fitDrawer() {
        guard let drawer, let drawerPanel, drawerPanel.isVisible, !drawerClosing, let screen = panel.screen ?? Self.homeScreen() else { return }
        let frame = drawerFrame(drawer, screen)
        if drawerPanel.frame.size != frame.size || drawerPanel.frame.minX != frame.minX { drawerPanel.setFrame(frame, display: true) }
    }

    private func closeDrawer() {
        guard let p = drawerPanel, !drawerClosing else { return }
        if let drag, drag.fromDrawer {
            self.drag = nil
            drag.cancel()
        }
        drawerClosing = true
        if let escape { NSEvent.removeMonitor(escape) }
        escape = nil
        bar.setAnchor(.center)
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = Motion.reduced ? 0 : 0.13
            p.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.drawerClosing else { return }
                p.orderOut(nil)
                p.contentView = nil
                self.drawer = nil
                self.drawerPanel = nil
                self.drawerClosing = false
                Apps.forget(except: Set(self.store.primary + self.store.promoted + ["trash.full", "trash.empty"]))
            }
        })
    }

    // MARK: dragging icons

    private func beginDrag(_ path: String, _ image: NSImage?, fromDrawer: Bool = false) {
        drag?.cancel()
        drag = IconDrag(path: path, image: image, fromDrawer: fromDrawer, store: store, bar: bar, drawer: { [weak self] in self?.drawerClosing == true ? nil : self?.drawer })
    }
    private func endDrag() {
        drag?.end()
        drag = nil
        settle()
    }

    // MARK: menu

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        let fresh = mainMenu()
        for item in fresh.items {
            fresh.removeItem(item)
            menu.addItem(item)
        }
    }

    private func mainMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if case .installing(let step) = updater.phase {
            let item = NSMenuItem(title: step, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            menu.addItem(.separator())
        } else if let release = updater.available {
            menu.addItem(ActionItem(L("Оновити до \(release.version)", "Update to \(release.version)")) { [weak self] in self?.updater.install() })
            menu.addItem(.separator())
        }
        menu.addItem(ActionItem(L("Додати програму…", "Add App…")) { [weak self] in self?.store.pick(.primary) })
        let sizes = NSMenu()
        for (name, size) in [(L("Малі", "Small"), 32), (L("Середні", "Medium"), 44), (L("Великі", "Large"), 56), (L("Найбільші", "Largest"), 68)] as [(String, CGFloat)] {
            let item = ActionItem(name) { [weak self] in self?.store.setIconSize(size) }
            item.state = store.iconSize == size ? .on : .off
            sizes.addItem(item)
        }
        let size = NSMenuItem(title: L("Розмір іконок", "Icon Size"), action: nil, keyEquivalent: "")
        size.submenu = sizes
        menu.addItem(size)
        let looks = NSMenu()
        for look in Look.allCases {
            let item = ActionItem(look.title) { [weak self] in self?.store.setLook(look) }
            item.state = store.look == look ? .on : .off
            looks.addItem(item)
        }
        let look = NSMenuItem(title: L("Вигляд", "Look"), action: nil, keyEquivalent: "")
        look.submenu = looks
        menu.addItem(look)
        menu.addItem(.separator())
        menu.addItem(ActionItem(userHidden ? L("Показати трей", "Show Tray") : L("Сховати трей", "Hide Tray")) { [weak self] in
            guard let self else { return }
            if self.userHidden { self.show() } else { self.hide() }
        })
        let dock = DockPrefs.hidden
        menu.addItem(ActionItem(dock ? L("Показати системний Dock", "Show System Dock") : L("Сховати системний Dock", "Hide System Dock")) { [weak self] in
            self?.dockShown = dock
            DockPrefs.setHidden(!dock)
            self?.soon("dock", after: 1.5) { self?.placePanel(); self?.settle() }
        })
        let login = ActionItem(L("Запускати разом із Маком", "Open at Login")) { [weak self] in self?.toggleLogin() }
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        switch AppControl.access {
        case .none: menu.addItem(ActionItem(L("Дозволити рухати вікна…", "Allow Moving Windows…")) { [weak self] in self?.askForAccess(byHand: true) })
        case .chosenApps: menu.addItem(ActionItem(L("Рухати вікна всіх програм…", "Move Windows of All Apps…")) { [weak self] in self?.askForAccess(byHand: true) })
        case .allApps: break
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem(L("Зібрати знову з Dock…", "Rebuild from Dock…")) { [weak self] in
            Alerts.ask(L("Зібрати трей із Dock?", "Rebuild the tray from the Dock?"), L("Поточний поділ на основні й другорядні заміниться програмами з системного Dock.", "The apps in the row and in the drawer will be replaced with those from the system Dock."), [L("Зібрати", "Rebuild"), L("Скасувати", "Cancel")]) {
                if $0 == 0 { self?.store.reseed() }
            }
        })
        menu.addItem(ActionItem(L("Перевірити оновлення", "Check for Updates")) { [weak self] in self?.checkForUpdates() })
        menu.addItem(.separator())
        let quit = ActionItem(L("Вийти", "Quit")) { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        menu.addItem(quit)
        return menu
    }

    private func checkForUpdates() {
        Task {
            await updater.check()
            let version = "\(L("Трей", "Tray")) \(Updater.current)"
            if let release = updater.available {
                Alerts.ask(L("Є нова версія \(release.version)", "Version \(release.version) is available"), version, [L("Оновити", "Update"), L("Пізніше", "Later")]) {
                    if $0 == 0 { self.updater.install() }
                }
            } else if let reason = updater.checkError {
                Alerts.tell(L("Не вдалося перевірити оновлення", "Couldn’t check for updates"), reason)
            } else {
                Alerts.tell(L("У тебе остання версія", "You have the latest version"), version)
            }
        }
    }

    private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            Alerts.tell(L("Не вдалося змінити запуск", "Couldn’t change the login setting"), error.localizedDescription)
        }
    }

    // MARK: Accessibility permission

    private var waitingForAccess = false

    /// `byHand`: from the menu. On its own the tray explains the 27.3 steps only once, not at every start.
    private func askForAccess(byHand: Bool = false) {
        let access = AppControl.access
        guard access == .none || byHand else { return }
        if access == .none, !waitingForAccess {
            waitingForAccess = true
            waitForAccess()
        }
        guard AppControl.needsGuide else { return byHand ? AppControl.openSettings() : AppControl.prompt() }
        let explained = "explainedAccess"
        guard byHand || !UserDefaults.standard.bool(forKey: explained) else { return }
        UserDefaults.standard.set(true, forKey: explained)
        guideToAccess(again: access == .chosenApps)
    }

    /// macOS 27.3 neither leads to the right list nor puts the app into it: say what to press there.
    func guideToAccess(again: Bool) {
        let name = AppControl.settingName
        let first = again
            ? L("Вибери Трей у списку, прибери його кнопкою «−» і додай знову кнопкою «+».", "Select Трей in the list, remove it with “−” and add it back with “+”.")
            : L("Натисни «+» і вибери Трей.", "Click “+” and pick Трей.")
        Alerts.ask(L("Дозволь Трею рухати вікна", "Let Tray move windows"),
                   L("Відкриється розділ «\(name.uk)».\n\n1. \(first)\n2. Натисни «Обхід системних захистів», а не «Оберіть програми». Якщо вибрати лише окремі програми, вікна решти заходитимуть під трей.\n3. Підтвердь попередження і введи пароль.\n\nmacOS так попереджає про кожну програму, що керує чужими вікнами. Трей лише посуває їх і читає лічильники на іконках.",
                     "This opens “\(name.en)”.\n\n1. \(first)\n2. Click Override System Protections, not Choose Apps. If you pick only some apps, windows of the others will slide under the tray.\n3. Confirm the warnings and enter your password.\n\nmacOS warns like this about every app that controls other apps’ windows. Tray only moves them and reads the counts on icons."),
                   [L("Відкрити параметри", "Open Settings"), L("Пізніше", "Later")]) { if $0 == 0 { AppControl.openSettings() } }
    }

    /// The system does not say when the permission arrives.
    private func waitForAccess() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self else { return }
            guard AXIsProcessTrusted() else { return self.waitForAccess() }
            self.waitingForAccess = false
            self.watchApps()
            self.keeper.sweep()
            self.readBadges()
        }
    }

    // MARK: demo hooks
    var demoStore: Store { store }
    var demoPanel: NSPanel { panel }
    var demoDrawer: NSPanel? { drawerPanel }
    var demoBar: BarView { bar }
}

extension Notification.Name { static let treyShow = Notification.Name("ua.slava.trey.show") }

@main enum Main {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.contains("--selftest") { return LayoutEdit.selftest() }
        if args.contains("--dump") {
            let s = DockRead.split()
            print("PRIMARY \(s.primary.count)")
            s.primary.forEach { print("  \($0)") }
            print("SECONDARY \(s.secondary.count)")
            s.secondary.forEach { print("  \($0)") }
            return
        }
        if let i = args.firstIndex(of: "--icon"), args.count > i + 1 {
            let rep = NSBitmapImageRep(data: AppIcon.image().tiffRepresentation!)!
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
            return
        }
        let demo = Demo(args)
        if demo == nil {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: "ua.slava.trey").filter { $0.processIdentifier != getpid() }
            if !others.isEmpty {
                DistributedNotificationCenter.default().postNotificationName(.treyShow, object: nil, userInfo: nil, deliverImmediately: true)
                return
            }
        }
        let app = NSApplication.shared
        let delegate = AppDelegate(demo: demo)
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
