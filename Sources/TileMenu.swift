// Right-click menus.
import AppKit

final class ActionItem: NSMenuItem {
    private var run: () -> Void = {}
    convenience init(_ title: String, _ run: @escaping () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.run = run
        target = self
    }
    @objc private func fire() { run() }
}

@MainActor enum TileMenu {
    static func build(_ path: String, store: Store) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let name = Apps.name(path)
        let app = store.app(path)
        if let app {
            let windows = store.keeper.titles(app.processIdentifier).prefix(12)
            for w in windows {
                let title = w.title.count > 60 ? String(w.title.prefix(58)) + "…" : w.title
                let item = ActionItem(title) { store.keeper.raise(w.window, pid: app.processIdentifier) }
                item.state = w.main && !w.minimized ? .on : .off
                if w.minimized { item.image = NSImage(systemSymbolName: "minus.square", accessibilityDescription: "згорнуте") }
                menu.addItem(item)
            }
            if !windows.isEmpty { menu.addItem(.separator()) }
        }
        menu.addItem(ActionItem(app == nil ? "Відкрити" : "Показати «\(name)»") { store.open(path) })
        menu.addItem(ActionItem("Показати у Finder") { store.reveal(path) })
        menu.addItem(.separator())
        if store.isStranger(path) {
            menu.addItem(ActionItem("Залишити в основних") { store.place(path, to: .primary) })
            menu.addItem(ActionItem("Залишити в другорядних") { store.place(path, to: .secondary) })
        } else {
            if store.primary.contains(path) {
                menu.addItem(ActionItem("У другорядні") { store.place(path, to: .secondary) })
            } else {
                menu.addItem(ActionItem("В основні") { store.place(path, to: .primary) })
            }
            menu.addItem(ActionItem(app == nil ? "Прибрати з трея" : "Не тримати в треї") { store.remove(path) })
        }
        if app != nil {
            menu.addItem(.separator())
            menu.addItem(ActionItem("Завершити") { store.quit(path, force: false) })
            // Like the Dock: only with Option held, so that unsaved work is not one slip away.
            let force = ActionItem("Примусово завершити") { store.quit(path, force: true) }
            force.isAlternate = true
            force.keyEquivalentModifierMask = .option
            menu.addItem(force)
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Додати програму…") { store.pick(.primary) })
        return menu
    }

    static func trash(_ store: Store) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionItem("Відкрити кошик") { store.openTrash() })
        let empty = ActionItem("Очистити кошик…") { store.emptyTrash() }
        empty.isEnabled = store.trashFull
        menu.addItem(empty)
        return menu
    }
}
