// `Trey --demo …`: the real tray with made-up state, for screenshots and measurements.
// Touches neither the system Dock, nor other windows, nor the user's saved tray.
//   --look capsule|glass|shelf  --icon-size 44  --shot out.png  --drawer  --hover 2  --seconds 6
//   --neutral  apps every Mac has, for public pictures
//   --lang uk|en   --welcome  the first-launch note
//   --light  light appearance
//   --uitest  presses, drags and stretches everything and checks the result
//   --screen 1 (index)  --script churn (keeps changing the row, for the memory test)
import AppKit

@MainActor final class Demo {
    let raise: CGFloat
    let screen: NSScreen?
    private let look: Look
    private let size: CGFloat
    private let shot: String?
    private let drawer: Bool
    private let hover: Int?
    private let seconds: Double
    private let script: String?
    private let uitest: Bool

    init?(_ args: [String]) {
        guard args.contains("--demo") else { return nil }
        func value(_ key: String) -> String? {
            guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        look = value("--look").flatMap(Look.init(rawValue:)) ?? .standard
        size = value("--icon-size").flatMap(Double.init).map { CGFloat($0) } ?? 44
        shot = value("--shot")
        drawer = args.contains("--drawer")
        hover = value("--hover").flatMap(Int.init)
        seconds = value("--seconds").flatMap(Double.init) ?? 3
        script = value("--script")
        uitest = args.contains("--uitest")
        raise = value("--raise").flatMap(Double.init).map { CGFloat($0) } ?? 0
        let screens = NSScreen.screens
        screen = value("--screen").flatMap(Int.init).flatMap { screens.indices.contains($0) ? screens[$0] : nil }
    }

    private var neutral: Bool { CommandLine.arguments.contains("--neutral") }

    func fill(_ store: Store) {
        if neutral {
            func system(_ names: [String]) -> [String] { names.map { "/System/Applications/\($0).app" }.filter(Apps.exists) }
            let row = system(["Mail", "Messages", "Calendar", "Notes", "Photos", "Music", "Utilities/Terminal"])
            let rest = system(["Maps", "Reminders", "Weather", "Podcasts", "Books", "Freeform", "Preview", "Calculator", "VoiceMemos", "Stickies", "Contacts",
                               "TV", "Clock", "FaceTime", "TextEdit"])
            let open = Set((Array(row.prefix(5)) + rest.filter { $0.hasSuffix("Maps.app") }).compactMap(Apps.bid))
            store.fake(primary: row, secondary: rest, icon: size, look: look, badges: ["com.apple.mail": "12", "com.apple.MobileSMS": "3"], trashFull: false, running: open)
            return
        }
        let saved = (try? Data(contentsOf: Store.main)).flatMap { try? JSONDecoder().decode(Persisted.self, from: $0) }
        store.fake(primary: saved?.primary ?? ["/System/Applications/Utilities/Terminal.app"], secondary: saved?.secondary ?? [],
                   icon: size, look: look, badges: [:], trashFull: false)
    }

    func run(_ app: AppDelegate) {
        if CommandLine.arguments.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
        app.demoPanel.alphaValue = 1
        app.demoPanel.orderFrontRegardless()
        let store = app.demoStore
        if !neutral, let raw = Badges().now() {
            var byID: [String: String] = [:]
            for (path, label) in raw { if let id = Apps.bid(path) { byID[id] = label } }
            store.setBadges(byID)
        }
        if CommandLine.arguments.contains("--welcome") { app.welcome() }
        if CommandLine.arguments.contains("--access") { app.guideToAccess(again: false) }
        if uitest { return Task { await UITest(app).run() }.discard() }
        if drawer { store.drawerOpen = true }
        if let hover, store.primary.indices.contains(hover) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { app.demoBar.setHover(.tile(store.primary[hover])) }
        }
        if script == "churn" { churn(store, 0) }
        if let shot {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                var area = app.demoBar.barOnScreen.insetBy(dx: -40, dy: -10)
                area.size.height += 40
                if let d = app.demoDrawer { area = area.union(d.frame.insetBy(dx: -16, dy: -16)) }
                let top = NSScreen.screens[0].frame.maxY
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-R", "\(Int(area.minX)),\(Int(top - area.maxY)),\(Int(area.width)),\(Int(area.height))", shot]
                try? p.run()
                p.waitUntilExit()
                exit(0)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) }
    }

    /// Same work the tray does in a day, squeezed into seconds.
    private func churn(_ store: Store, _ n: Int) {
        let apps = store.primary + store.secondary
        switch n % 4 {
        case 0: store.place(apps[n % apps.count], to: .primary, index: 0)
        case 1: store.drawerOpen.toggle()
        case 2: store.place(apps[(n * 7) % apps.count], to: .secondary)
        default: store.setBadges(n % 8 == 3 ? [:] : Dictionary(uniqueKeysWithValues: apps.compactMap(Apps.bid).reduce(into: Set<String>()) { $0.insert($1) }.map { ($0, "\(n % 99)") }))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self.churn(store, n + 1) }
    }
}
