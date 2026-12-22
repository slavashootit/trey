// Other apps' windows, through Accessibility. Every call into another app can hang while that app is busy,
// so all of it lives on one background queue and the tray itself never waits for anybody.
import AppKit
import ApplicationServices

/// A snapshot of where the tray stands, made on the main thread. Cocoa coordinates.
struct Band: Equatable, Sendable {
    var screen: CGRect
    var others: [CGRect]
    /// Top edge of the strip that stays empty, and the bottom edge of the menu bar.
    var floor: CGFloat
    var ceiling: CGFloat
    /// Height hidden by the camera housing.
    var notch: CGFloat
    /// Top of the primary screen, to flip between Cocoa and Quartz coordinates.
    var flip: CGFloat
}

struct AXWindow: Hashable {
    let element: AXUIElement
    static func == (a: AXWindow, b: AXWindow) -> Bool { CFEqual(a.element, b.element) }
    func hash(into h: inout Hasher) { h.combine(CFHash(element)) }
}

struct WindowTitle { var title: String; var minimized: Bool; var main: Bool; var window: AXWindow }

final class WindowKeeper: @unchecked Sendable {
    private struct Facts {
        var frame: CGRect
        var subrole: String
        var minimized: Bool
        var fullscreen: Bool
        var modal: Bool
    }
    /// What the window looked like before we touched it, and what it became.
    private struct Touched { var pid: pid_t; var original: CGRect; var result: CGRect; var floor: CGFloat }

    private let q = DispatchQueue(label: "ua.slava.trey.windows", qos: .utility)
    /// A click must not wait behind a sweep over all windows.
    private let clicks = DispatchQueue(label: "ua.slava.trey.clicks", qos: .userInitiated)
    /// The answer about fullscreen must not wait for a busy app either.
    private let screens = DispatchQueue(label: "ua.slava.trey.fullscreen", qos: .userInitiated)
    // Everything below is touched only on `q`.
    private var band: Band?
    private var watched: [pid_t: AXObserver] = [:]
    private var touched: [AXWindow: Touched] = [:]
    private var due: Set<pid_t> = []
    private var scheduled = false

    /// Main thread: windows moved somewhere, worth looking at fullscreen again.
    var onActivity: @Sendable () -> Void = {}

    static let settle: TimeInterval = 0.12
    /// Tests: leave every other app alone.
    var only: pid_t?

    init() {
        // Documented as process-wide when set on the system element.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
    }

    // MARK: from the main thread

    /// nil: the tray is hidden or quitting, so the strip is free and shortened windows get their height back.
    func setBand(_ next: Band?) {
        q.async {
            guard next != self.band else { return }
            self.band = next
            if let next { self.lastFlip = next.flip }
            self.giveBack()
            if next != nil { self.sweepAll() }
        }
    }

    func sweep() { q.async { self.sweepAll() } }

    /// Before quitting: hand the height back, but never hold the exit for long.
    func releaseAll(wait: TimeInterval) {
        let done = DispatchSemaphore(value: 0)
        q.async {
            self.band = nil
            self.giveBack()
            done.signal()
        }
        _ = done.wait(timeout: .now() + wait)
    }

    func watch(_ pid: pid_t, attempt: Int = 0) {
        q.async {
            // One chain of attempts per app, however often it is asked for.
            guard AXIsProcessTrusted(), self.watched[pid] == nil, attempt > 0 || !self.trying.contains(pid),
                  let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
            var made: AXObserver?
            let callback: AXObserverCallback = { _, _, _, info in
                guard let info else { return }
                let box = Unmanaged<Watch>.fromOpaque(info).takeUnretainedValue()
                box.keeper?.moved(box.pid)
            }
            guard AXObserverCreate(pid, callback, &made) == .success, let observer = made else { return }
            let box = Watch(keeper: self, pid: pid)
            let info = Unmanaged.passUnretained(box).toOpaque()
            let element = AXUIElementCreateApplication(pid)
            var ok = false
            for name in [kAXWindowCreatedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification,
                         kAXWindowDeminiaturizedNotification, kAXFocusedWindowChangedNotification, kAXApplicationShownNotification] {
                let answer = AXObserverAddNotification(observer, element, name as CFString, info)
                // Busy: each further name would wait out its timeout too, and half a set is worse than another attempt.
                if answer == .cannotComplete { ok = false; break }
                if answer == .success { ok = true }
            }
            guard ok else {
                // A launching app does not answer yet.
                self.trying.remove(pid)
                if attempt < 4 {
                    self.trying.insert(pid)
                    self.q.asyncAfter(deadline: .now() + 0.5 * pow(2, Double(attempt))) { self.watch(pid, attempt: attempt + 1) }
                }
                return
            }
            self.trying.remove(pid)
            self.boxes[pid] = box
            self.watched[pid] = observer
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            self.queue(pid)
        }
    }

    private final class Watch {
        weak var keeper: WindowKeeper?
        let pid: pid_t
        init(keeper: WindowKeeper, pid: pid_t) { self.keeper = keeper; self.pid = pid }
    }
    private var boxes: [pid_t: Watch] = [:]
    private var trying: Set<pid_t> = []

    func unwatch(_ pid: pid_t) {
        q.async {
            if let observer = self.watched.removeValue(forKey: pid) {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
                // The callback runs on the main thread: drop its context only after the source is gone there too.
                let box = self.boxes.removeValue(forKey: pid)
                DispatchQueue.main.async { withExtendedLifetime(box) {} }
            }
            self.touched = self.touched.filter { $0.value.pid != pid }
            self.due.remove(pid)
            self.trying.remove(pid)
        }
    }

    // MARK: strip

    private func moved(_ pid: pid_t) {
        onActivity()
        q.async { self.queue(pid) }
    }

    private func queue(_ pid: pid_t) {
        due.insert(pid)
        guard !scheduled else { return }
        scheduled = true
        q.asyncAfter(deadline: .now() + Self.settle) { self.flush() }
    }

    private static var mouseHeld: Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left)
    }

    private func flush() {
        // Never pull a window out of the user's hand. Look again shortly after.
        if Self.mouseHeld {
            q.asyncAfter(deadline: .now() + 0.15) { self.flush() }
            return
        }
        scheduled = false
        let pids = due
        due = []
        for pid in pids { lift(pid) }
    }

    private func sweepAll() {
        guard band != nil, AXIsProcessTrusted() else { return }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated && !app.isHidden {
            if let only, only != app.processIdentifier { continue }
            queue(app.processIdentifier)
        }
    }

    private func lift(_ pid: pid_t) {
        guard let band, pid != getpid(), let windows = Self.windows(pid) else { return }
        // Windows on other desktops are missing from the list but still exist.
        let listed = Set(windows)
        touched = touched.filter { $0.value.pid != pid || listed.contains($0.key) || !Self.gone($0.key) }
        for window in windows {
            guard let now = facts(window, flip: band.flip), !now.minimized, !now.fullscreen, !now.modal else { continue }
            let resizable: Bool
            switch now.subrole {
            case kAXStandardWindowSubrole: resizable = true
            case kAXDialogSubrole: resizable = false
            default: continue   // palettes, picture in picture, widgets: not ours to move
            }
            // It refused last time and has not moved since: do not argue.
            if let last = touched[window], Self.same(last.result, now.frame), last.floor == band.floor { continue }
            guard WindowFit.home(of: now.frame, main: band.screen, others: band.others),
                  !WindowFit.covers(screen: band.screen, notch: 0, window: now.frame),
                  now.frame.minY < band.floor - 2 else { continue }
            // Keep the frame it had before the first time we shortened it, and count from that one.
            let original = touched[window].flatMap { Self.same($0.result, now.frame) ? $0.original : nil } ?? now.frame
            guard let target = WindowFit.above(original, bottom: band.screen.minY, floor: band.floor, ceiling: band.ceiling, resizable: resizable) else { continue }
            if Self.mouseHeld { queue(pid); return }
            let result = write(target, over: now.frame, to: window, flip: band.flip)
            touched[window] = Touched(pid: pid, original: original, result: result, floor: band.floor)
        }
    }

    /// The tray got lower, hid or quits: windows still standing exactly where we put them grow back.
    private func giveBack() {
        for (window, mark) in touched {
            let floor = band?.floor ?? 0
            guard band == nil || floor < mark.floor else { continue }
            let flip = band?.flip ?? lastFlip
            guard let now = facts(window, flip: flip), Self.same(now.frame, mark.result), !now.fullscreen, !now.minimized else {
                touched[window] = nil
                continue
            }
            var target = mark.original
            if let band, let fitted = WindowFit.above(mark.original, bottom: band.screen.minY, floor: band.floor, ceiling: band.ceiling, resizable: true) { target = fitted }
            let result = write(target, over: now.frame, to: window, flip: flip)
            if let band, !Self.same(target, mark.original) {
                touched[window] = Touched(pid: mark.pid, original: mark.original, result: result, floor: band.floor)
            } else {
                touched[window] = nil
            }
        }
    }
    private var lastFlip: CGFloat = 0

    // MARK: a click on an icon

    private enum Shown { case visible, minimized(AXWindow), none, unknown }

    /// Like the Dock: a visible window comes forward, a lone minimized one is restored, no windows means «open one».
    @MainActor func bringForward(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        app.unhide()
        app.activate(options: [.activateAllWindows])
        clicks.async {
            switch Self.shown(pid) {
            case .visible: return
            case .minimized(let window):
                AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            case .none:
                Self.reopen(pid)
            case .unknown:
                // No permission to look: do what the Dock does. Merely busy: coming forward is enough.
                if AXIsProcessTrusted() { return }
                Self.reopen(pid)
            }
            DispatchQueue.main.async {
                NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
            }
        }
    }

    private static func shown(_ pid: pid_t) -> Shown {
        guard let windows = windows(pid) else { return .unknown }
        var first: AXWindow?
        var main: AXWindow?
        for window in windows {
            let v = values(window, [kAXSubroleAttribute, kAXMinimizedAttribute, kAXMainAttribute])
            let subrole = v[0] as? String ?? ""
            guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { continue }
            guard v[1] as? Bool == true else { return .visible }
            if first == nil { first = window }
            if v[2] as? Bool == true { main = window }
        }
        guard let pick = main ?? first else { return .none }
        return .minimized(pick)
    }

    /// The same Apple Event the Dock sends when you click a running app.
    private static func reopen(_ pid: pid_t) {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        _ = try? event.sendEvent(options: [.noReply, .canInteract, .dontRecord], timeout: 1)
    }

    /// Titles for the context menu. Gives up after `wait` if the app is busy.
    func titles(_ pid: pid_t, wait: TimeInterval = 0.2) -> [WindowTitle] {
        final class Box: @unchecked Sendable { var list: [WindowTitle] = [] }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        clicks.async {
            var list: [WindowTitle] = []
            for window in Self.windows(pid) ?? [] {
                let v = Self.values(window, [kAXTitleAttribute, kAXMinimizedAttribute, kAXMainAttribute, kAXSubroleAttribute])
                guard let title = v[0] as? String, !title.isEmpty, v[3] as? String == kAXStandardWindowSubrole else { continue }
                list.append(WindowTitle(title: title, minimized: v[1] as? Bool == true, main: v[2] as? Bool == true, window: window))
            }
            box.list = list
            done.signal()
        }
        return done.wait(timeout: .now() + wait) == .success ? box.list : []
    }

    @MainActor func raise(_ window: AXWindow, pid: pid_t) {
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        clicks.async {
            AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        }
    }

    // MARK: fullscreen

    /// A fullscreen video, a green-button space or a split view owns the display: the tray leaves, the way the Dock does.
    func checkFullscreen(_ band: Band, _ answer: @escaping @MainActor (Bool) -> Void) {
        screens.async {
            let covered = Self.covered(band)
            DispatchQueue.main.async { MainActor.assumeIsolated { answer(covered) } }
        }
    }

    private static func covered(_ band: Band) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        let own = getpid()
        var ask: [pid_t] = []
        for info in list {
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != own else { continue }
            // Notification Center and the menu bar also cover the display, on a higher layer.
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer >= 0, layer < dockLevel, (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0.05,
                  let raw = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartz = CGRect(dictionaryRepresentation: raw) else { continue }
            let frame = CGRect(x: quartz.minX, y: band.flip - quartz.maxY, width: quartz.width, height: quartz.height)
            if WindowFit.covers(screen: band.screen, notch: 0, window: frame) { return true }
            // Under a camera housing a zoomed window is just as tall, and a split view is only half as wide: ask the app itself.
            if WindowFit.reachesBottom(screen: band.screen, notch: band.notch, window: frame), !ask.contains(pid) { ask.append(pid) }
        }
        guard AXIsProcessTrusted() else { return false }
        for pid in ask {
            for window in windows(pid) ?? [] {
                guard let now = facts(window, band.flip), now.fullscreen, now.frame.intersects(band.screen) else { continue }
                return true
            }
        }
        return false
    }

    // MARK: Accessibility plumbing

    private static func windows(_ pid: pid_t) -> [AXWindow]? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &raw) == .success,
              let list = raw as? [AXUIElement] else { return nil }
        return list.map(AXWindow.init)
    }

    private static func gone(_ window: AXWindow) -> Bool {
        var raw: CFTypeRef?
        return AXUIElementCopyAttributeValue(window.element, kAXRoleAttribute as CFString, &raw) == .invalidUIElement
    }

    /// Several attributes in one round trip. A missing one comes back as an AXValue error, which no cast below accepts.
    private static func values(_ window: AXWindow, _ names: [String]) -> [Any?] {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(window.element, names as CFArray, [], &raw) == .success,
              let list = raw as? [Any], list.count == names.count else { return Array(repeating: nil, count: names.count) }
        return list
    }

    private func facts(_ window: AXWindow, flip: CGFloat) -> Facts? { Self.facts(window, flip) }

    private static func facts(_ window: AXWindow, _ flip: CGFloat) -> Facts? {
        let v = values(window, [kAXPositionAttribute, kAXSizeAttribute, kAXSubroleAttribute, kAXMinimizedAttribute, "AXFullScreen", kAXModalAttribute])
        guard let p = v[0], let s = v[1], CFGetTypeID(p as CFTypeRef) == AXValueGetTypeID(), CFGetTypeID(s as CFTypeRef) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return Facts(frame: CGRect(x: point.x, y: flip - point.y - size.height, width: size.width, height: size.height),
                     subrole: v[2] as? String ?? "", minimized: v[3] as? Bool == true,
                     fullscreen: v[4] as? Bool == true, modal: v[5] as? Bool == true)
    }

    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    /// Writes only what changed and returns where the window really ended up.
    private func write(_ target: CGRect, over now: CGRect, to window: AXWindow, flip: CGFloat) -> CGRect {
        if abs(target.height - now.height) > 0.5 || abs(target.width - now.width) > 0.5 {
            var size = target.size
            if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window.element, kAXSizeAttribute as CFString, value) }
        }
        let height = facts(window, flip: flip)?.frame.height ?? target.height
        if abs(target.maxY - now.maxY) > 0.5 || abs(target.minX - now.minX) > 0.5 || abs(height - target.height) > 1 {
            // An app with a minimum height stays taller than asked: stand it on the floor anyway if there is room above.
            var point = CGPoint(x: target.minX, y: flip - max(target.maxY, min(target.minY + height, band?.ceiling ?? .greatestFiniteMagnitude)))
            if let value = AXValueCreate(.cgPoint, &point) { AXUIElementSetAttributeValue(window.element, kAXPositionAttribute as CFString, value) }
        }
        return facts(window, flip: flip)?.frame ?? target
    }
}

/// Unread counters. The hidden system Dock still knows them. It does not announce changes, so we ask, off the main thread.
final class Badges: @unchecked Sendable {
    private let q = DispatchQueue(label: "ua.slava.trey.badges", qos: .utility)
    private var dock: pid_t = 0
    private var items: [(path: String, element: AXUIElement)] = []
    private var age = 0

    /// path → label
    func read(_ answer: @escaping @MainActor ([String: String]) -> Void) {
        q.async {
            guard let found = self.now() else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { answer(found) } }
        }
    }

    func now() -> [String: String]? {
        guard AXIsProcessTrusted(), let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return nil }
        // The Dock restarted, or its icons may have changed: collect them anew. In between a read is a fraction of a millisecond.
        age += 1
        if pid != dock || items.isEmpty || age % 5 == 0 { collect(pid) }
        var found: [String: String] = [:]
        for item in items {
            var raw: CFTypeRef?
            switch AXUIElementCopyAttributeValue(item.element, "AXStatusLabel" as CFString, &raw) {
            case .success: if let label = raw as? String, !label.isEmpty { found[item.path] = label }
            case .invalidUIElement, .cannotComplete:
                items = []
                return nil
            default: break
            }
        }
        return found
    }

    private func collect(_ pid: pid_t) {
        dock = pid
        items = []
        for list in Self.children(AXUIElementCreateApplication(pid)) {
            for item in Self.children(list) {
                var raw: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(item, [kAXURLAttribute, "AXIsApplicationRunning"] as CFArray, [], &raw) == .success,
                      let pair = raw as? [Any], pair.count == 2, pair[1] as? Bool == true, let url = pair[0] as? URL else { continue }
                items.append((url.resolvingSymlinksInPath().path, item))
            }
        }
    }

    private static func children(_ e: AXUIElement) -> [AXUIElement] {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &raw) == .success else { return [] }
        return raw as? [AXUIElement] ?? []
    }
}
