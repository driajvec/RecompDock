import AppKit

/// The Custom Art folder: `~/Library/Application Support/RecompDock/Custom Art`.
///
/// One sub-folder per game, named like the game. Images in it always win over art found online.
/// RecompDock only reads this folder. The one exception is the very first run, when it copies the
/// art each game showed at that moment (and any earlier art still on this Mac) into it, so nothing
/// you liked is lost. After that it never writes to or deletes from this folder.
enum CustomArt {
    static var dir: URL { DockPaths.supportDir.appendingPathComponent("Custom Art", isDirectory: true) }
    private static let seededKey = "customArtSeeded"

    /// The art kinds and the file names (without extension) that count for each.
    static let kinds: [(kind: String, names: [String])] = [
        ("icon", ["icon"]),
        ("box", ["box", "cover", "grid"]),
        ("logo", ["logo", "hero"]),
        ("background", ["background", "backdrop"]),
    ]
    static let imageExtensions = ["png", "jpg", "jpeg", "webp", "heic", "img"]

    struct Art: Equatable {
        var icon: String?
        var box: String?
        var logo: String?
        var background: String?
        var isEmpty: Bool { icon == nil && box == nil && logo == nil && background == nil }
    }

    /// A folder name made from a game's name: characters Finder can't use are replaced.
    static func folderName(_ title: String) -> String {
        let cleaned = title.replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Game" : cleaned
    }

    private static func key(_ s: String) -> String {
        folderName(s).lowercased().replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    /// The game's folder: the one named like its title, its app's file name or its bundle ID.
    static func folder(title: String, fileName: String, bundleID: String) -> URL? {
        let fm = FileManager.default
        guard let subs = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsHiddenFiles]) else { return nil }
        let wanted = [title, fileName, bundleID].map(key)
        let folders = subs.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        for w in wanted {
            if let f = folders.first(where: { key($0.lastPathComponent) == w }) { return f }
        }
        return nil
    }

    /// The images in a game's folder, by kind. Only files directly in the folder count.
    static func art(title: String, fileName: String, bundleID: String) -> Art {
        guard let gameFolder = folder(title: title, fileName: fileName, bundleID: bundleID),
              let files = try? FileManager.default.contentsOfDirectory(at: gameFolder, includingPropertiesForKeys: nil,
                                                                       options: [.skipsHiddenFiles]) else { return Art() }
        func find(_ names: [String]) -> String? {
            for name in names {
                if let f = files.first(where: {
                    $0.deletingPathExtension().lastPathComponent.lowercased() == name
                        && imageExtensions.contains($0.pathExtension.lowercased())
                }) { return f.path }
            }
            return nil
        }
        var a = Art()
        for (kind, names) in kinds {
            let p = find(names)
            switch kind {
            case "icon": a.icon = p
            case "box": a.box = p
            case "logo": a.logo = p
            default: a.background = p
            }
        }
        return a
    }

    /// Changes whenever a file in the folder is added, removed or replaced, so a rescan can follow.
    static func signature() -> String {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return "" }
        var parts: [String] = []
        for case let url as URL in e {
            let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?
                .timeIntervalSince1970 ?? 0
            parts.append("\(url.path)|\(d)")
        }
        return parts.sorted().joined(separator: "\n")
    }

    static func open() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    // MARK: First run

    struct Seed {
        var title: String
        var id: String
        var shown: [String: String]      // kind -> the image the game shows right now
        var others: [String]             // other art for this game still on this Mac
    }

    static var needsSeeding: Bool { !UserDefaults.standard.bool(forKey: seededKey) }

    /// Earlier art from the first art build (the `art` folder's index), by game ID.
    static func earlierArt() -> [String: [String]] {
        let old = DockPaths.supportDir.appendingPathComponent("art", isDirectory: true)
        guard let data = try? Data(contentsOf: old.appendingPathComponent("index.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: [String]] = [:]
        for (id, value) in json {
            guard let e = value as? [String: Any] else { continue }
            let files = ["box", "hero", "background"].compactMap { e[$0] as? String }
                .map { old.appendingPathComponent($0).path }
                .filter { FileManager.default.fileExists(atPath: $0) }
            if !files.isEmpty { out[id] = files }
        }
        return out
    }

    /// Copies each game's art into its own folder, once. A game that already has a folder is left alone.
    /// The art the game shows now goes in as icon/box/logo/background; any other art for it still on
    /// this Mac goes in "Other Art", which RecompDock doesn't use, so you can swap pieces by hand.
    static func seed(_ games: [Seed]) {
        guard needsSeeding else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var copied = 0
        for g in games {
            let hasArt = !g.shown.isEmpty || !g.others.isEmpty
            guard hasArt, folder(title: g.title, fileName: g.title, bundleID: g.id) == nil else { continue }
            let gameDir = dir.appendingPathComponent(folderName(g.title), isDirectory: true)
            try? fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
            var used = Set<String>()
            for (kind, _) in kinds {
                guard let src = g.shown[kind] else { continue }
                let ext = (src as NSString).pathExtension.isEmpty ? "png" : (src as NSString).pathExtension
                if (try? fm.copyItem(atPath: src, toPath: gameDir.appendingPathComponent("\(kind).\(ext)").path)) != nil {
                    used.insert(src); copied += 1
                }
            }
            let rest = g.others.filter { !used.contains($0) && !sameFile($0, in: used) }
            if !rest.isEmpty {
                let other = gameDir.appendingPathComponent("Other Art", isDirectory: true)
                try? fm.createDirectory(at: other, withIntermediateDirectories: true)
                for src in rest {
                    var dest = other.appendingPathComponent((src as NSString).lastPathComponent)
                    var n = 2
                    while fm.fileExists(atPath: dest.path) {
                        let base = ((src as NSString).lastPathComponent as NSString).deletingPathExtension
                        dest = other.appendingPathComponent("\(base) \(n).\((src as NSString).pathExtension)")
                        n += 1
                    }
                    if (try? fm.copyItem(atPath: src, toPath: dest.path)) != nil { copied += 1 }
                }
            }
        }
        let readMe = dir.appendingPathComponent("Read Me.txt")
        if !fm.fileExists(atPath: readMe.path) {
            try? readMeText.write(to: readMe, atomically: true, encoding: .utf8)
        }
        UserDefaults.standard.set(true, forKey: seededKey)
        ArtLookup.log("Custom Art folder set up: copied \(copied) images for \(games.count) games")
    }

    private static func sameFile(_ path: String, in others: Set<String>) -> Bool {
        guard let a = FileManager.default.contents(atPath: path) else { return false }
        return others.contains { FileManager.default.contents(atPath: $0) == a }
    }

    static let readMeText = """
    RecompDock Custom Art

    Art in this folder always wins over art found online. RecompDock never changes or deletes anything here.

    One folder per game, named like the game in the RecompDock menu (or its app's file name).
    Put any of these images in it (png, jpg, webp or heic):

      box         portrait cover, also the game's icon in the widget's carousel (cover.png works too)
      logo        transparent logo shown over the art (hero.png works too)
      background  wide scene behind the widget (backdrop.png works too)
      icon        the carousel icon, if you want something other than the box art

    Anything you leave out is filled in with found art. To go back to found art for a game,
    move its files (or its folder) out of here. The "Other Art" folders hold earlier art that
    RecompDock doesn't use; move a file up a level and rename it to use it.

    Changes show in the widget within about 15 seconds.
    """
}
