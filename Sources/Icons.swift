// What we know about an app on disk: its icon at the size we draw, name and bundle id.
import AppKit

@MainActor enum Apps {
    private struct Info { var stamp: Date; var bid: String?; var name: String }
    private static var infos: [String: Info] = [:]
    private static var images: [String: (px: Int, image: CGImage)] = [:]

    /// Another app can be installed over the same path (Telegram from the App Store replaced by
    /// Telegram Desktop), so what we know holds only while the bundle on disk is the same.
    /// Called when an app starts or quits, when the drawer opens and once a minute, not on every draw.
    /// Returns true when something changed.
    @discardableResult
    static func revalidate(_ paths: [String]) -> Bool {
        var changed = false
        for path in paths {
            let now = stamp(path)
            guard let known = infos[path], known.stamp != now else { continue }
            infos[path] = nil
            images[path] = nil
            changed = true
        }
        return changed
    }

    /// iPhone and iPad apps keep theirs in a wrapper.
    private static func plist(_ path: String) -> String {
        let places = ["/Contents/Info.plist", "/WrappedBundle/Info.plist", "/Info.plist"].map { path + $0 }
        return places.first { FileManager.default.fileExists(atPath: $0) } ?? places[0]
    }

    private static func stamp(_ path: String) -> Date {
        let attrs = try? FileManager.default.attributesOfItem(atPath: plist(path))
        let made = attrs?[.creationDate] as? Date ?? .distantPast
        let edited = attrs?[.modificationDate] as? Date ?? .distantPast
        return max(made, edited)
    }

    private static func info(_ path: String) -> Info {
        if let hit = infos[path] { return hit }
        // Read the plist ourselves: Bundle keeps the first one it saw for a path.
        let made: Info = autoreleasepool {
            let id = NSDictionary(contentsOfFile: plist(path))?["CFBundleIdentifier"] as? String ?? Bundle(path: path)?.bundleIdentifier
            var name = FileManager.default.displayName(atPath: path)
            if name.lowercased().hasSuffix(".app") { name.removeLast(4) }
            return Info(stamp: stamp(path), bid: id, name: name)
        }
        // A bundle that is missing now (disk not mounted, update in progress) is asked again next time.
        if made.bid != nil { infos[path] = made }
        return made
    }

    static func bid(_ path: String) -> String? { info(path).bid }
    static func name(_ path: String) -> String { info(path).name }
    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// Pixel sizes we keep, so that a small resize does not redraw every icon.
    static func pixels(for points: CGFloat, scale: CGFloat) -> Int {
        let need = points * scale * 1.12
        return [64, 96, 128, 160, 192].first { CGFloat($0) >= need } ?? 192
    }

    static func image(_ path: String, points: CGFloat, scale: CGFloat) -> CGImage? {
        let px = pixels(for: points, scale: scale)
        if let hit = images[path], hit.px == px { return hit.image }
        guard exists(path), let img = draw(px, { NSWorkspace.shared.icon(forFile: path) }) else { return nil }
        images[path] = (px, img)
        return img
    }

    static func forget(except keep: Set<String>) {
        for key in images.keys where !keep.contains(key) { images[key] = nil }
    }

    static func trash(full: Bool, points: CGFloat, scale: CGFloat) -> CGImage? {
        let key = full ? "trash.full" : "trash.empty"
        let px = pixels(for: points, scale: scale)
        if let hit = images[key], hit.px == px { return hit.image }
        let file = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/\(full ? "FullTrashIcon" : "TrashIcon").icns"
        guard let img = draw(px, {
            NSImage(contentsOfFile: file) ?? NSImage(named: full ? NSImage.trashFullName : NSImage.trashEmptyName)
        }) else { return nil }
        images[key] = (px, img)
        return img
    }

    static func missing(points: CGFloat, scale: CGFloat) -> CGImage? {
        draw(pixels(for: points, scale: scale)) {
            NSImage(systemSymbolName: "questionmark.app.dashed", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 40, weight: .light).applying(.init(paletteColors: [.secondaryLabelColor])))
        }
    }

    /// A line of text as a picture. A text layer would leave a new copy of its font in the system's cache every time.
    static func words(_ text: String, font: NSFont, color: NSColor, maxWidth: CGFloat, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
        autoreleasepool {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.alignment = .center
            let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
            let need = line.size()
            let size = CGSize(width: min(need.width.rounded(.up) + 1, maxWidth), height: need.height.rounded(.up))
            guard size.width > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            ctx.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            line.draw(with: CGRect(origin: .zero, size: size), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            NSGraphicsContext.restoreGraphicsState()
            return ctx.makeImage().map { ($0, size) }
        }
    }

    /// Icons follow the system's light, dark or tinted style.
    static func forgetImages() { images = [:] }

    /// One flat bitmap of the needed size. An NSImage would keep every representation of the icon alive.
    private static func draw(_ px: Int, _ source: () -> NSImage?) -> CGImage? {
        autoreleasepool {
            guard let img = source(),
                  let space = CGColorSpace(name: CGColorSpace.displayP3),
                  let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            ctx.interpolationQuality = .high
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let box = CGFloat(px)
            let fit = min(box / max(img.size.width, 1), box / max(img.size.height, 1))
            let size = NSSize(width: img.size.width * fit, height: img.size.height * fit)
            img.draw(in: NSRect(x: (box - size.width) / 2, y: (box - size.height) / 2, width: size.width, height: size.height))
            NSGraphicsContext.restoreGraphicsState()
            return ctx.makeImage()
        }
    }
}
