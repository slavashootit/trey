// The Trash: is it full, put things into it, empty it.
import AppKit

enum Trash {
    static let id = "trey:trash"
    static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash") }
    private static let q = DispatchQueue(label: "ua.slava.trey.trash", qos: .utility)
    /// Emptying may take minutes, new files must not wait for it.
    private static let intake = DispatchQueue(label: "ua.slava.trey.trash.intake", qos: .userInitiated)
    private static let mutedKey = "trey.finderWarningMuted"
    private static let finder = "com.apple.finder"

    /// `.Trash` is not readable without Full Disk Access, and a failed listing looked like an empty bin.
    /// Finder's trash is the same list the user sees, including other disks. nil: Finder did not answer.
    static func count(_ answer: @escaping @MainActor (Int?) -> Void) {
        q.async {
            let n = ask()
            DispatchQueue.main.async { MainActor.assumeIsolated { answer(n) } }
        }
    }

    /// `count every item of trash`, sent from this process: no osascript, no AppleScript component in memory.
    private static func ask() -> Int? {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: finder).isEmpty else { return nil }
        guard let trash = trashSpecifier(),
              let result = send("core", "cnte", ["----": trash, "kocl": NSAppleEventDescriptor(typeCode: code("cobj"))], timeout: 3)?
                .paramDescriptor(forKeyword: code("----")) else { return nil }
        return Int(result.int32Value)
    }

    /// Changes whenever something enters or leaves the Trash of the main disk. Costs microseconds and needs no permission.
    /// It says «look again», not «full»: hidden service files count too. Other disks have their own Trash, hence the slow recheck.
    static func stamp() -> [Int] {
        var st = stat()
        guard lstat(folder.path, &st) == 0 else { return [] }
        return [Int(st.st_nlink), st.st_ctimespec.tv_sec, st.st_ctimespec.tv_nsec]
    }

    private static func trashSpecifier() -> NSAppleEventDescriptor? { property("trsh", of: .null()) }

    private static func property(_ name: String, of owner: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        let r = NSAppleEventDescriptor.record()
        r.setDescriptor(NSAppleEventDescriptor(typeCode: code("prop")), forKeyword: code("want"))
        r.setDescriptor(owner, forKeyword: code("from"))
        r.setDescriptor(NSAppleEventDescriptor(enumCode: code("prop")), forKeyword: code("form"))
        r.setDescriptor(NSAppleEventDescriptor(typeCode: code(name)), forKeyword: code("seld"))
        return r.coerce(toDescriptorType: code("obj "))
    }

    private static func code(_ s: String) -> FourCharCode { s.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }

    /// Moves files to the Trash and ejects disks, like the Dock. Reports what did not work.
    static func take(_ urls: [URL], done: @escaping @MainActor ([String]) -> Void) {
        intake.async {
            var failed: [String] = []
            for url in urls {
                do {
                    let isVolume = (try? url.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true
                    if isVolume { try NSWorkspace.shared.unmountAndEjectDevice(at: url) }
                    else { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                } catch {
                    failed.append("«\(url.lastPathComponent)»: \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(failed) } }
        }
    }

    private static func send(_ suite: String, _ id: String, _ params: [String: NSAppleEventDescriptor], timeout: TimeInterval) -> NSAppleEventDescriptor? {
        let event = NSAppleEventDescriptor(
            eventClass: code(suite), eventID: code(id), targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: finder),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        for (key, value) in params { event.setParam(value, forKeyword: code(key)) }
        guard let reply = try? event.sendEvent(options: [.waitForReply, .canInteract, .dontRecord], timeout: timeout),
              (reply.paramDescriptor(forKeyword: code("errn"))?.int32Value ?? 0) == 0 else { return nil }
        return reply
    }

    static func empty(done: @escaping @MainActor () -> Void) {
        q.async {
            defer { DispatchQueue.main.async { MainActor.assumeIsolated { done() } } }
            guard let trash = trashSpecifier(), let warns = property("warn", of: trash) else { return }
            // The user has just confirmed here. Finder's own question is switched off for the moment and put back.
            let asked = send("core", "getd", ["----": warns], timeout: 5)?.paramDescriptor(forKeyword: code("----"))?.booleanValue ?? false
            if asked { setWarning(false, warns) }
            _ = send("fndr", "empt", ["----": trash], timeout: 600)
            if asked { setWarning(true, warns) }
        }
    }

    private static func setWarning(_ on: Bool, _ warns: NSAppleEventDescriptor) {
        // Remembered first: if we die in between, the next launch puts it back.
        if !on { UserDefaults.standard.set(true, forKey: mutedKey) }
        let done = send("core", "setd", ["----": warns, "data": NSAppleEventDescriptor(boolean: on)], timeout: 5) != nil
        if on, done { UserDefaults.standard.removeObject(forKey: mutedKey) }
    }

    static func repairWarning() {
        guard UserDefaults.standard.bool(forKey: mutedKey) else { return }
        q.async {
            guard let trash = trashSpecifier(), let warns = property("warn", of: trash) else { return }
            setWarning(true, warns)
        }
    }
}
