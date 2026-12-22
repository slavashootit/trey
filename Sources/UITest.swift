// `Trey --demo --uitest`: a hand that clicks, drags and stretches the real views with a made-up pointer.
import AppKit

extension Task { func discard() {} }

@MainActor final class UITest {
    private let app: AppDelegate
    private let store: Store
    private let bar: BarView
    private var at = NSPoint.zero
    private var failed = 0

    init(_ app: AppDelegate) {
        self.app = app
        store = app.demoStore
        bar = app.demoBar
        Pointer.at = { [unowned self] in at }
    }

    private func check(_ ok: Bool, _ what: String) {
        print(ok ? "ok    \(what)" : "FAIL  \(what)")
        if !ok { failed += 1 }
    }
    private func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    private func event(_ type: NSEvent.EventType, _ view: NSView, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.window!.convertPoint(fromScreen: at), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    private func click(_ view: NSView, _ p: NSPoint) async {
        at = p
        view.mouseDown(with: event(.leftMouseDown, view))
        await pause(0.03)
        view.mouseUp(with: event(.leftMouseUp, view))
        await pause(0.05)
    }
    private func drag(_ view: NSView, _ from: NSPoint, _ path: [NSPoint], probe: () -> Void = {}) async {
        at = from
        view.mouseDown(with: event(.leftMouseDown, view))
        var last = from
        for stop in path {
            for i in 1...12 {
                at = NSPoint(x: last.x + (stop.x - last.x) * CGFloat(i) / 12, y: last.y + (stop.y - last.y) * CGFloat(i) / 12)
                view.mouseDragged(with: event(.leftMouseDragged, view))
                await pause(0.012)
            }
            last = stop
        }
        probe()
        view.mouseUp(with: event(.leftMouseUp, view))
        await pause(0.6)
    }

    private func spot(_ i: Int) -> NSPoint {
        let r = bar.slots.pinned[i]
        return NSPoint(x: bar.barOnScreen.minX + r.midX, y: bar.barOnScreen.minY + r.midY)
    }
    private func guest(_ i: Int) -> NSPoint {
        let r = bar.slots.guests[i]
        return NSPoint(x: bar.barOnScreen.minX + r.midX, y: bar.barOnScreen.minY + r.midY)
    }
    private func cell(_ i: Int) -> NSPoint {
        let f = app.demoDrawer!.frame
        let c = DrawerView.cell
        return NSPoint(x: f.minX + DrawerView.pad + (CGFloat(i % 5) + 0.5) * c.width, y: f.maxY - DrawerView.head - (CGFloat(i / 5) + 0.4) * c.height)
    }
    private func ghosts() -> Int { NSApp.windows.filter { $0.isVisible && $0.level == Alerts.level }.count }
    private var arrow: NSPoint { NSPoint(x: bar.arrowOnScreen, y: bar.barOnScreen.midY) }
    private var offCenter: CGFloat { abs(bar.barOnScreen.midX - bar.window!.frame.midX) }

    /// Who would really get a click here, according to the window server.
    private func ours(_ p: NSPoint) -> Bool { NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0) == bar.window!.windowNumber }
    private func checkClickThrough(_ when: String) async {
        await pause(0.25)
        let r = bar.barOnScreen
        check(ours(NSPoint(x: r.midX, y: r.midY)) && ours(NSPoint(x: r.midX, y: r.minY - 3 < bar.window!.frame.minY ? r.minY : r.minY - 3)), "clicks reach the bar (\(when))")
        check(!ours(NSPoint(x: r.minX - 60, y: r.midY)) && !ours(NSPoint(x: r.maxX + 60, y: r.midY)) && !ours(NSPoint(x: r.midX, y: r.maxY + 50)), "clicks around the bar go to whoever is there (\(when))")
    }

    func run() async {
        await pause(0.5)
        let first = store.primary
        check(offCenter < 1, "the row starts in the middle")
        check(bar.hitTest(NSPoint(x: 40, y: 20)) == nil, "empty space beside the row is not ours")

        await checkClickThrough("at start")
        await click(bar, spot(1))
        check(store.opened == [first[1]], "a click opens the app")
        await click(bar, NSPoint(x: spot(2).x, y: bar.window!.frame.minY + 1))
        check(store.opened.last == first[2], "the very edge of the display counts as the icon")
        await click(bar, NSPoint(x: spot(3).x, y: bar.barOnScreen.maxY - 1))
        check(store.opened.last == first[3], "a click on the top rim is still a click")

        await drag(bar, spot(0), [spot(2)])
        check(store.primary.first != first[0] && Set(store.primary) == Set(first), "reorder inside the row")
        await drag(bar, spot(store.primary.firstIndex(of: first[0])!), [NSPoint(x: spot(0).x - 14, y: spot(0).y)])
        check(store.primary == first, "and back")

        let half = bar.slots.icon * 0.3
        await drag(bar, NSPoint(x: spot(1).x + half, y: spot(1).y), [NSPoint(x: spot(1).x + half + 6, y: spot(1).y)])
        check(store.primary == first && store.opened.last == first[1], "a click that slips is still a click")
        if !store.promoted.isEmpty {
            let lone = store.promoted[0]
            await drag(bar, NSPoint(x: guest(0).x, y: guest(0).y), [NSPoint(x: guest(0).x + 7, y: guest(0).y)])
            check(store.primary == first && store.opened.last == lone, "a slip on a guest does not pin it")
            await drag(bar, guest(0), [NSPoint(x: guest(0).x + 14, y: guest(0).y)])
            check(store.primary == first, "nor does a short pull")
        }

        await drag(bar, spot(1), [NSPoint(x: spot(1).x, y: spot(1).y + 60)])
        check(store.primary == first, "a short slip upwards changes nothing")

        if !store.strangers.isEmpty {
            let lone = store.strangers[0]
            await drag(bar, guest(store.promoted.firstIndex(of: lone)!), [spot(1)])
            check(store.primary.contains(lone) && !store.strangers.contains(lone), "an open unlisted app can be kept by dragging")
            await drag(bar, spot(store.primary.firstIndex(of: lone)!), [NSPoint(x: spot(1).x, y: bar.topOnScreen + 200)])
            check(store.primary == first && store.promoted.contains(lone), "dragged away it stays only while it is open")
        }

        await click(bar, arrow)
        await pause(0.35)
        check(store.drawerOpen && app.demoDrawer?.isVisible == true, "the arrow opens the drawer")
        check(app.demoDrawer.map { !$0.frame.intersects(bar.barOnScreen) } == true, "the drawer does not cover the row")
        let right = bar.barOnScreen.maxX
        store.setPrimaryCount(first.count + 2)
        await pause(0.4)
        check(abs(bar.barOnScreen.maxX - right) < 1.5, "the arrow stays put while the row grows")
        store.setPrimaryCount(first.count)
        await pause(0.4)

        let hidden = store.hidden
        if hidden.count > 7, let view = app.demoDrawer?.contentView as? DrawerView {
            await drag(view, cell(6), [NSPoint(x: cell(1).x - 20, y: cell(1).y)])
            check(store.hidden.firstIndex(of: hidden[6]) == 1, "reorder inside the drawer lands where it was dropped")
            await drag(view, cell(0), [spot(1)])
            check(store.primary.contains(hidden[0]) && !store.secondary.contains(hidden[0]), "drawer to row")
            let i = store.primary.firstIndex(of: hidden[0])!
            await drag(bar, spot(i), [cell(2)])
            check(store.secondary.contains(hidden[0]) || store.isRunning(hidden[0]), "row to drawer")
        }
        if hidden.count > 7, let view = app.demoDrawer?.contentView as? DrawerView {
            // Escape in the middle of a drag.
            let lists = (store.primary, store.secondary)
            at = cell(3)
            view.mouseDown(with: event(.leftMouseDown, view))
            for i in 1...10 { at.y += CGFloat(i) * 2; view.mouseDragged(with: event(.leftMouseDragged, view)); await pause(0.01) }
            check(ghosts() == 1, "a carried icon follows the pointer")
            store.drawerOpen = false
            await pause(0.5)
            check(ghosts() == 0 && (store.primary, store.secondary) == lists, "Escape during a drag leaves nothing behind")
            await click(bar, arrow)
            await pause(0.3)
            // Held still on the arrow, the drawer opens by itself.
            await click(bar, arrow)
            await pause(0.5)
            at = spot(1)
            bar.mouseDown(with: event(.leftMouseDown, bar))
            for target in [spot(2), arrow, arrow] { at = target; bar.mouseDragged(with: event(.leftMouseDragged, bar)); await pause(0.05) }
            await pause(0.6)
            check(store.drawerOpen, "an icon resting on the arrow opens the drawer")
            bar.mouseUp(with: event(.leftMouseUp, bar))
            await pause(0.5)
            check(store.primary == first, "and letting go there changes nothing")
            // Two quick clicks: closed and open again before it has faded.
            await click(bar, arrow)
            await click(bar, arrow)
            await pause(0.5)
            check(store.drawerOpen && app.demoDrawer?.alphaValue == 1, "quick double toggle leaves it open")
        }
        await click(bar, arrow)
        await pause(0.5)
        check(!store.drawerOpen && app.demoDrawer == nil, "the drawer closes and lets its memory go")
        check(offCenter < 1, "the row returns to the middle")

        for (name, x) in [("left edge", bar.barOnScreen.minX + 3), ("right edge", bar.barOnScreen.maxX - 3), ("line", bar.barOnScreen.minX + bar.slots.handle)] {
            let before = store.iconSize
            var held: CGFloat = 0
            await drag(bar, NSPoint(x: x, y: bar.barOnScreen.midY), [NSPoint(x: x, y: bar.barOnScreen.midY + 14)]) {
                let r = bar.barOnScreen
                held = name == "left edge" ? r.minX + 3 : name == "right edge" ? r.maxX - 3 : r.minX + bar.slots.handle
            }
            check(store.iconSize == before + 14 && abs(held - x) < 1.5, "stretching by the \(name) stays under the pointer")
            check(offCenter < 1, "and settles in the middle")
            let big = store.iconSize
            await click(bar, spot(0))
            check(store.iconSize == big, "the next click does not change the size")
            store.setIconSize(before)
            await pause(0.4)
        }

        let look = store.look
        store.setLook(.shelf)
        await pause(0.2)
        check(bar.barOnScreen.minY == bar.window!.frame.minY, "the shelf stands on the edge")
        store.setLook(look)

        for i in 0..<60 { store.place(first[i % first.count], to: i % 2 == 0 ? .primary : .secondary, index: i % 4) }
        await pause(0.8)
        check(Set(store.primary + store.secondary).count == store.primary.count + store.secondary.count, "nothing is doubled after a storm of changes")

        await checkClickThrough("after everything")
        app.demoPanel.orderOut(nil)
        await pause(0.2)
        app.demoPanel.orderFrontRegardless()
        await checkClickThrough("after hiding and showing")

        print(failed == 0 ? "uitest ok" : "uitest: \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
