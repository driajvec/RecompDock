import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Small copies of each game's art for the widget.
///
/// The widget runs under a tight memory limit. Opening a full-size picture there (a 4K Steam
/// background, say) can push it over that limit, and macOS then shows the widget's gray placeholder
/// for good. So the menu bar app, which has no such limit, makes widget-sized copies whenever it
/// scans, and the widget draws those. The widget never opens a large original itself.
enum WidgetArt {
    static var dir: URL { DockPaths.supportDir.appendingPathComponent("widget-art", isDirectory: true) }

    /// Longest side of each kind of art in the widget.
    static let iconPixels = 256
    static let boxPixels = 300
    static let heroPixels = 620
    static let backgroundPixels = 900

    /// Largest original (in pixels) the widget may open itself when no small copy exists yet.
    static let maxPixelsForWidget = 1_600_000

    /// Where the small copy of an original lives. The name changes when the original changes.
    static func copyURL(for path: String, maxPixels: Int) -> URL? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let size = (a[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(size)|\(Int64(mtime * 1000))|\(maxPixels)"
        return dir.appendingPathComponent(String(format: "%016llx", fnv1a(key)) + ".png")
    }

    /// Pixel count of a picture, read from its header without decoding it.
    static func pixelCount(_ url: URL) -> Int? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int,
              let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return w * h
    }

    /// Makes the small copy if it isn't there yet (menu bar app only). Returns its file name.
    @discardableResult
    static func make(for path: String, maxPixels: Int) -> String? {
        guard let dest = copyURL(for: path, maxPixels: maxPixels) else { return nil }
        if FileManager.default.fileExists(atPath: dest.path) { return dest.lastPathComponent }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(UUID().uuidString).png")
        guard let out = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(out, cg, nil)
        guard CGImageDestinationFinalize(out) else { try? FileManager.default.removeItem(at: tmp); return nil }
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.moveItem(at: tmp, to: dest) } catch {
            try? FileManager.default.removeItem(at: tmp)
            return nil
        }
        return dest.lastPathComponent
    }

    /// Makes every small copy the widget needs for these games, and removes copies no game uses.
    static func prepare(_ games: [DockGame]) {
        var keep = Set<String>()
        for g in games {
            let wanted: [(String?, Int)] = [(g.iconPath, iconPixels), (g.boxPath, boxPixels),
                                            (g.heroPath, heroPixels), (g.backgroundPath, backgroundPixels)]
            for case let (path?, px) in wanted {
                if let name = make(for: path, maxPixels: px) { keep.insert(name) }
            }
        }
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !keep.contains(name) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// The file the widget should open for this art: the small copy, or a small original.
    /// nil when only a large original exists, so the widget never opens one.
    static func fileForWidget(_ path: String, maxPixels: Int) -> URL? {
        if let copy = copyURL(for: path, maxPixels: maxPixels),
           FileManager.default.fileExists(atPath: copy.path) { return copy }
        let url = URL(fileURLWithPath: path)
        guard let n = pixelCount(url), n <= maxPixelsForWidget else { return nil }
        return url
    }

    private static func fnv1a(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }
}
