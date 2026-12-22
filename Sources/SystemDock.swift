// The system Dock: what is pinned in it, and hiding it while Трей runs.
import AppKit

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

/// Hides the system Dock while Трей runs and puts it back exactly as it was.
/// If Трей dies without a chance to clean up, the small `dock-guard` helper does the same (see Guard/dock-guard.c).
enum DockPrefs {
    private static let d = UserDefaults.standard
    private static let holdingKey = "trey.holdingDock"
    private static let savedHideKey = "trey.savedAutohide"
    private static let savedDelayKey = "trey.savedDelay"
    private static let delayAbsentKey = "trey.delayAbsent"
    /// Our signature. Keeps the cursor at the bottom edge from pulling the hidden Dock over Трей.
    private static let parked = 1000.0
    private static let app = "com.apple.dock" as CFString
    private static let q = DispatchQueue(label: "ua.slava.trey.dock", qos: .userInitiated)

    static var hidden: Bool { (value("autohide") as? NSNumber)?.boolValue ?? false }
    private static var delay: Double? { (value("autohide-delay") as? NSNumber)?.doubleValue }

    private static func value(_ key: String) -> CFPropertyList? {
        CFPreferencesAppSynchronize(app)
        return CFPreferencesCopyAppValue(key as CFString, app)
    }

    static func claim() {
        q.async {
            // After a crash the Dock still carries our own settings: never remember those as the user's.
            if !d.bool(forKey: holdingKey), (delay ?? 0) < parked {
                d.set(hidden, forKey: savedHideKey)
                d.set(delay ?? 0, forKey: savedDelayKey)
                d.set(delay == nil, forKey: delayAbsentKey)
            }
            d.set(true, forKey: holdingKey)
            apply(hidden: true, delay: parked)
        }
    }

    /// Waits for the result: called on the way out.
    static func restore() {
        q.sync {
            guard d.bool(forKey: holdingKey) else { return }
            let known = d.object(forKey: savedHideKey) != nil
            let absent = !known || d.bool(forKey: delayAbsentKey)
            if apply(hidden: known && d.bool(forKey: savedHideKey), delay: absent ? nil : d.double(forKey: savedDelayKey)) {
                d.set(false, forKey: holdingKey)
            }
        }
    }

    /// Menu toggle while Трей is open. Quit still restores the original Dock.
    static func setHidden(_ on: Bool) {
        q.async { apply(hidden: on, delay: on ? parked : nil) }
    }

    /// Restarts the Dock only if something really changes. Returns whether the settings took.
    @discardableResult
    private static func apply(hidden want: Bool, delay wanted: Double?) -> Bool {
        if hidden == want, delay == wanted { return true }
        CFPreferencesSetAppValue("autohide" as CFString, want as CFBoolean, app)
        CFPreferencesSetAppValue("autohide-delay" as CFString, wanted.map { $0 as CFNumber }, app)
        guard CFPreferencesAppSynchronize(app) else { return false }
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").forEach { kill($0.processIdentifier, SIGTERM) }
        return hidden == want && delay == wanted
    }
}
