import AppKit

/// The Custom Art folder: `~/Library/Application Support/RecompDock/Custom Art`.
///
/// One sub-folder per game, named like the game. Images in it always win over art found online.
/// RecompDock only reads this folder, with two one-time exceptions: the very first run, when it copies
/// your own art (titles.json and any earlier art still on this Mac) into it, and the update that
/// added character art, which moves copies of found art out to "Other Art" and brings your own
/// art in. It never deletes anything here.
enum CustomArt {
    static var dir: URL { DockPaths.supportDir.appendingPathComponent("Custom Art", isDirectory: true) }
    private static let seededKey = "customArtSeeded"
    private static let upgradedKey = "customArtCharacterUpgrade"

    /// The art kinds and the file names (without extension) that count for each.
    static let kinds: [(kind: String, names: [String])] = [
        ("icon", ["icon"]),
        ("box", ["box", "cover", "grid"]),
        ("character", ["character", "hero", "art"]),
        ("logo", ["logo"]),
        ("background", ["background", "backdrop"]),
    ]
    static let imageExtensions = ["png", "jpg", "jpeg", "webp", "heic", "img"]

    struct Art: Equatable {
        var icon: String?
        var box: String?
        var character: String?     // the widget's large art
        var logo: String?          // the title logo (Steam's logo spot)
        var background: String?
        var isEmpty: Bool { icon == nil && box == nil && character == nil && logo == nil && background == nil }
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
            case "character": a.character = p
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

    /// Copies each game's own art into its own folder, once. A game that already has a folder is left alone.
    /// Your art goes in as icon/box/character/background; any other art for it still on this Mac goes
    /// in "Other Art", which RecompDock doesn't use, so you can swap pieces by hand. Found art isn't
    /// copied, so a better find later still shows.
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
        UserDefaults.standard.set(true, forKey: upgradedKey)
        ArtLookup.log("Custom Art folder set up: copied \(copied) images for \(games.count) games")
    }

    // MARK: Character art update (once)

    /// True until the folder has been brought up to date for character art.
    static var needsUpgrade: Bool { !needsSeeding && !UserDefaults.standard.bool(forKey: upgradedKey) }

    static func finishUpgrade() { UserDefaults.standard.set(true, forKey: upgradedKey) }

    /// The images in the found-art folder, to spot copies of them.
    private static var foundArtData: Set<Data> = {
        let dir = DockPaths.supportDir.appendingPathComponent("found-art", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return Set(files.filter { imageExtensions.contains($0.pathExtension.lowercased()) }
            .compactMap { try? Data(contentsOf: $0) })
    }()

    /// For one game, once: copies of found art the first run put here go to "Other Art" (so found art
    /// can be looked up again), a "logo" that is really your character art becomes "character", and
    /// your own art from titles.json comes in where the folder has none of that kind. `yours` is
    /// kind → file. Nothing is deleted. Returns how many files were moved or copied.
    @discardableResult
    static func upgrade(title: String, fileName: String, bundleID: String, yours: [String: String]) -> Int {
        let fm = FileManager.default
        var gameDir = folder(title: title, fileName: fileName, bundleID: bundleID)
        if gameDir == nil {
            guard !yours.isEmpty else { return 0 }
            let d = dir.appendingPathComponent(folderName(title), isDirectory: true)
            guard (try? fm.createDirectory(at: d, withIntermediateDirectories: true)) != nil else { return 0 }
            gameDir = d
        }
        guard let gameDir else { return 0 }
        var changed = 0
        func images() -> [URL] {
            ((try? fm.contentsOfDirectory(at: gameDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
        }
        func kindOf(_ f: URL) -> String? {
            let base = f.deletingPathExtension().lastPathComponent.lowercased()
            return kinds.first { $0.names.contains(base) }?.kind
        }
        func moveToOther(_ f: URL, note: String) {
            let other = gameDir.appendingPathComponent("Other Art", isDirectory: true)
            try? fm.createDirectory(at: other, withIntermediateDirectories: true)
            let base = f.deletingPathExtension().lastPathComponent, ext = f.pathExtension
            var dest = other.appendingPathComponent("\(base) (\(note)).\(ext)")
            var n = 2
            while fm.fileExists(atPath: dest.path) {
                dest = other.appendingPathComponent("\(base) (\(note)) \(n).\(ext)")
                n += 1
            }
            if (try? fm.moveItem(at: f, to: dest)) != nil { changed += 1 }
        }
        let yourData = yours.compactMapValues { fm.contents(atPath: $0) }

        for f in images() {
            guard let data = try? Data(contentsOf: f) else { continue }
            if yourData.values.contains(where: { $0 == data }) {
                // Your own art. A "logo" that is your character art gets its new name.
                if kindOf(f) == "logo", yourData["character"] == data,
                   !images().contains(where: { kindOf($0) == "character" }) {
                    let dest = gameDir.appendingPathComponent("character.\(f.pathExtension)")
                    if (try? fm.moveItem(at: f, to: dest)) != nil { changed += 1 }
                }
                continue
            }
            if foundArtData.contains(data) { moveToOther(f, note: "found online") }
        }
        let have = Set(images().compactMap(kindOf))
        for (kind, src) in yours where !have.contains(kind) && fm.fileExists(atPath: src) {
            let ext = (src as NSString).pathExtension.isEmpty ? "png" : (src as NSString).pathExtension
            if (try? fm.copyItem(atPath: src, toPath: gameDir.appendingPathComponent("\(kind).\(ext)").path)) != nil {
                changed += 1
            }
        }
        if changed > 0 { ArtLookup.log("Custom Art: \(title): \(changed) files set up for character art") }
        return changed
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

      box         portrait cover (cover.png works too)
      character   the large character art on the right of the big widget (hero.png or art.png work too)
      logo        the game's title logo, used by Steam
      background  wide scene behind the widget (backdrop.png works too)
      icon        the carousel icon, if you want something other than the game's own app icon

    Anything you leave out is filled in with found art. To go back to found art for a game,
    move its files (or its folder) out of here. The "Other Art" folders hold earlier art that
    RecompDock doesn't use; move a file up a level and rename it to use it.

    Changes show in the widget within about 15 seconds.
    """
}
