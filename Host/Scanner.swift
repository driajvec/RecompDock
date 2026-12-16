import AppKit
import WidgetKit

/// Finds game apps, writes the catalog the widget reads, and launches games.
@MainActor
final class GameLibrary: ObservableObject {
    static let shared = GameLibrary()

    @Published private(set) var games: [DockGame] = []
    @Published var lastError: String?
    /// Games that have their own art in titles.json, for the hidden "Keep My Custom Art" toggles.
    @Published private(set) var gamesWithCustomArt = Set<String>()

    /// The widget moves through the games by itself unless this is turned off in the menu.
    var widgetRotates: Bool {
        get { UserDefaults.standard.object(forKey: "widgetRotates") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "widgetRotates"); objectWillChange.send(); rescan() }
    }

    /// The Show choice in the menu (All, Switch 2 or Switch). The widget follows it through the catalog.
    var show: GameSystem? {
        get { UserDefaults.standard.string(forKey: "showSystem").flatMap(GameSystem.init(rawValue:)) }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: "showSystem"); objectWillChange.send(); rescan() }
    }

    /// The systems the games are tagged with, Switch 2 first.
    var systems: [GameSystem] { GameSystem.allCases.filter { s in games.contains { $0.system == s } } }

    /// The games in the menu: those of the Show choice, or all when no game has that system.
    var shownGames: [DockGame] {
        guard let s = show, systems.contains(s) else { return games }
        return games.filter { $0.system == s }
    }

    /// The widget's system label was tapped: All, then each system that has games, then All again.
    func cycleShow() {
        let order: [GameSystem?] = [nil] + systems
        guard order.count > 1 else { return }
        let i = order.firstIndex(of: show.flatMap { systems.contains($0) ? $0 : nil }) ?? 0
        show = order[(i + 1) % order.count]
    }

    private var watcher: DispatchSourceFileSystemObject?
    private var customArtSignature = ""
    private var pendingRescan: DispatchWorkItem?

    private static let folderKey = "gamesFolder"

    var gamesFolder: URL {
        get {
            if let p = UserDefaults.standard.string(forKey: Self.folderKey) {
                return URL(fileURLWithPath: p, isDirectory: true)
            }
            return DockPaths.defaultGamesDir
        }
        set {
            UserDefaults.standard.set(newValue.path, forKey: Self.folderKey)
            watchFolder()
            rescan()
        }
    }

    func start() {
        DockStatus.setChecking(nil)   // clear a check left over from a previous run
        watchFolder()
        watchCustomArt()
        ArtFetcher.shared.startRetrying()
        rescan()
        Compiler.shared.refresh()
        Compiler.shared.cleanLeftovers()
    }

    // MARK: Scanning

    func rescan() {
        let folder = gamesFolder
        var problems: [String] = []
        var titles: [TitleOverride] = []
        do { titles = try DockCatalogStore.loadTitles() } catch {
            problems.append("titles.json could not be read: \(error.localizedDescription)")
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: DockPaths.iconsDir, withIntermediateDirectories: true)

        var appURLs: [URL] = []
        if !fm.fileExists(atPath: folder.path) {
            problems.append("Games folder not found: \(DockPaths.display(folder.path))")
        }
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                 options: [.skipsHiddenFiles])) ?? []
        for item in items {
            if item.pathExtension == "app" {
                appURLs.append(item)
            } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                // One level of sub-folders, so games can be grouped.
                let inner = (try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil,
                                                         options: [.skipsHiddenFiles])) ?? []
                appURLs += inner.filter { $0.pathExtension == "app" }
            }
        }
        for t in titles {
            if let extra = t.app {
                let url = URL(fileURLWithPath: DockPaths.resolve(extra))
                if fm.fileExists(atPath: url.path), !appURLs.contains(url) { appURLs.append(url) }
            }
        }

        var found: [DockGame] = []
        var seen = Set<String>()
        var wantArt: [(id: String, name: String)] = []
        var customArtIDs = Set<String>()
        var seeds: [CustomArt.Seed] = []
        let earlierArt = CustomArt.needsSeeding ? CustomArt.earlierArt() : [:]
        let upgrading = CustomArt.needsUpgrade
        for url in appURLs {
            let bundle = Bundle(url: url)
            let info = bundle?.infoDictionary ?? [:]
            let fileName = url.deletingPathExtension().lastPathComponent
            let bundleID = bundle?.bundleIdentifier ?? url.path
            let displayName = (info["CFBundleDisplayName"] as? String)
                ?? (info["CFBundleName"] as? String) ?? fileName
            guard seen.insert(bundleID).inserted else { continue }

            let override = titles.first { t in
                let hay = [bundleID, fileName, displayName].map { $0.lowercased() }
                return t.match.contains { m in hay.contains { $0.contains(m.lowercased()) } }
            }

            func existing(_ p: String?) -> String? {
                guard let p else { return nil }
                let r = DockPaths.resolve(p)
                return fm.fileExists(atPath: r) ? r : nil
            }

            // Art in the Custom Art folder always wins, then your titles.json art, then art found online,
            // each piece on its own. The hidden Option menu ("Use Found Art Instead") switches a game
            // over to found art; "keepArt": true in titles.json overrides that.
            let lookupName = override?.title ?? displayName
            let art = ArtFetcher.shared.entry(for: bundleID, name: lookupName)
            let keepCustom = override?.keepArt == true || !ArtFetcher.shared.prefersFoundArt(bundleID)
            wantArt.append((bundleID, lookupName))
            // Found art from before character art (lookup version 3 and older) kept a title logo in "hero".
            let newLookup = (art?.version ?? 1) >= 4
            let fetched = (box: ArtFetcher.shared.path(art?.box),
                           hero: newLookup ? ArtFetcher.shared.path(art?.hero) : nil,
                           logo: ArtFetcher.shared.path(art?.logo ?? (newLookup ? nil : art?.hero)),
                           background: ArtFetcher.shared.path(art?.background))
            // Your own art in titles.json (the pieces picked by hand, in ~/Games/Art/launcher-art).
            var yours: [String: String] = [:]
            yours["icon"] = existing(override?.icon)
            yours["box"] = existing(override?.box)
            yours["character"] = existing(override?.hero)
            yours["background"] = existing(override?.background)
            if upgrading {
                CustomArt.upgrade(title: override?.title ?? displayName, fileName: fileName, bundleID: bundleID, yours: yours)
            }
            let folderArt = CustomArt.art(title: override?.title ?? displayName, fileName: fileName, bundleID: bundleID)
            let own = (icon: folderArt.icon ?? yours["icon"],
                       box: folderArt.box ?? yours["box"],
                       hero: folderArt.character ?? yours["character"],
                       logo: folderArt.logo,
                       background: folderArt.background ?? yours["background"])
            let hasOwnArt = own.icon != nil || own.box != nil || own.hero != nil || own.logo != nil || own.background != nil
            let useOwn = keepCustom && hasOwnArt
            if CustomArt.needsSeeding {
                // Only your own art goes in, so a better find later still shows; earlier art goes in "Other Art".
                seeds.append(.init(title: override?.title ?? displayName, id: bundleID, shown: yours,
                                   others: (earlierArt[bundleID] ?? []).filter { !yours.values.contains($0) }))
            }

            let fetchedAny = fetched.box != nil || fetched.hero != nil || fetched.logo != nil || fetched.background != nil
            let artSource: String
            if useOwn || (!fetchedAny && hasOwnArt) { artSource = folderArt.isEmpty ? "Your art" : "Custom Art folder" }
            else if fetchedAny { artSource = ArtFetcher.shared.sourceLabel(art?.source) ?? "Found online" }
            else if let a = art { artSource = "No art found online for \u{201C}\(ArtLookup.cleanName(a.name))\u{201D}" }
            else { artSource = "Art not looked up yet" }

            let boxPath = useOwn ? (own.box ?? fetched.box) : (fetched.box ?? own.box)
            // The carousel shows each game's own app icon (or an icon in the Custom Art folder);
            // box art only for an app whose icon can't be read.
            let iconPath = own.icon ?? exportIcon(for: url, id: bundleID) ?? boxPath
            let version = info["CFBundleShortVersionString"] as? String
            // Switch or Switch 2, with nothing to set: nxnative writes the title ID into the app (DMTitleID)
            // and uses it in its default bundle ID (org.nxnative.<title ID>).
            let titleID = (info["DMTitleID"] as? String)
                ?? (bundleID.lowercased().hasPrefix("org.nxnative.") ? String(bundleID.dropFirst("org.nxnative.".count)) : nil)
            let system = override?.system.flatMap(GameSystem.parse) ?? titleID.flatMap(GameSystem.fromTitleID)
            found.append(DockGame(
                id: bundleID,
                title: override?.title ?? displayName,
                appPath: url.path,
                iconPath: iconPath,
                boxPath: boxPath,
                heroPath: useOwn ? (own.hero ?? fetched.hero) : (fetched.hero ?? own.hero),
                logoPath: useOwn ? (own.logo ?? fetched.logo) : (fetched.logo ?? own.logo),
                backgroundPath: useOwn ? (own.background ?? fetched.background) : (fetched.background ?? own.background),
                meta: override?.meta ?? art?.meta ?? (version.map { "VERSION \($0)" } ?? ""),
                desc: override?.desc ?? art?.desc ?? "",
                artSource: artSource,
                system: system))
            if hasOwnArt { customArtIDs.insert(bundleID) }
        }
        found.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        // First run of the Custom Art folder: copy every game's current art into it before any
        // lookup can replace found art, then scan again so the folder's art is used.
        if CustomArt.needsSeeding, !found.isEmpty {
            CustomArt.seed(seeds)
            DispatchQueue.main.async { [weak self] in self?.rescan() }
        }
        if upgrading, !found.isEmpty { CustomArt.finishUpgrade() }

        // Start lookups first, so games being looked up show "Finding art…" in the menu and widget.
        ArtFetcher.shared.fetchMissing(wantArt)
        for i in found.indices where ArtFetcher.shared.isLookingUp(found[i].id) { found[i].findingArt = true }

        do {
            try DockCatalogStore.save(DockCatalog(updated: Date(), gamesFolder: folder.path, games: found,
                                                  rotateSeconds: widgetRotates ? 30 : 0, show: show))
        } catch {
            problems.append("Could not save catalog: \(error.localizedDescription)")
        }
        lastError = problems.isEmpty ? nil : problems.joined(separator: "\n")
        if found != games {
            games = found
        }
        gamesWithCustomArt = customArtIDs
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        SteamSync.shared.gamesChanged(found)
    }

    /// Writes the app's own icon as a 256 px PNG and returns its path.
    /// Standard macOS icons sit inside a transparent margin (and a soft shadow); that margin is
    /// trimmed so app icons fill their tile the same way full-bleed artwork does.
    private func exportIcon(for app: URL, id: String) -> String? {
        let safe = id.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        let dest = DockPaths.iconsDir.appendingPathComponent("\(safe).png")
        let icon = NSWorkspace.shared.icon(forFile: app.path)

        guard let full = bitmap(size: 512, draw: { icon.draw(in: NSRect(x: 0, y: 0, width: 512, height: 512)) }),
              let cg = full.cgImage else { return nil }
        let crop = opaqueSquare(in: full) ?? CGRect(x: 0, y: 0, width: 512, height: 512)
        guard let trimmed = cg.cropping(to: crop),
              let out = bitmap(size: 256, draw: {
                  NSGraphicsContext.current?.cgContext.draw(trimmed, in: CGRect(x: 0, y: 0, width: 256, height: 256))
              }),
              let png = out.representation(using: .png, properties: [:]) else { return nil }
        if (try? Data(contentsOf: dest)) != png {
            try? png.write(to: dest, options: .atomic)
        }
        return dest.path
    }

    private func bitmap(size: Int, draw: () -> Void) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// The square (in image coordinates, top-left origin) around the icon's nearly opaque pixels,
    /// or nil when the icon already fills the canvas.
    private func opaqueSquare(in rep: NSBitmapImageRep) -> CGRect? {
        let w = rep.pixelsWide, h = rep.pixelsHigh
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.97 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        let side = max(maxX - minX + 1, maxY - minY + 1)
        guard side < w - 8 else { return nil }
        let cx = (minX + maxX + 1) / 2, cy = (minY + maxY + 1) / 2
        let x = max(0, min(w - side, cx - side / 2)), y = max(0, min(h - side, cy - side / 2))
        return CGRect(x: x, y: y, width: side, height: side)
    }

    // MARK: Watching

    private func watchFolder() {
        watcher?.cancel()
        watcher = nil
        let fd = open(gamesFolder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                            eventMask: [.write, .rename, .delete],
                                                            queue: .main)
        src.setEventHandler { [weak self] in self?.scheduleRescan() }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    /// Checks the Custom Art folder every 15 seconds and rescans when an image is added, removed or replaced.
    private func watchCustomArt() {
        customArtSignature = CustomArt.signature()
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated {
                let lib = GameLibrary.shared
                let now = CustomArt.signature()
                if now != lib.customArtSignature {
                    lib.customArtSignature = now
                    lib.scheduleRescan()
                }
            }
        }
    }

    private func scheduleRescan() {
        pendingRescan?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rescan() }
        pendingRescan = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    // MARK: Launching

    func launch(id: String) {
        if games.first(where: { $0.id == id }) == nil { rescan() }
        guard let game = games.first(where: { $0.id == id }) else {
            NSSound.beep()
            return
        }
        launch(game)
    }

    func launch(_ game: DockGame) {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: game.appPath), configuration: cfg) { _, error in
            if let error {
                Task { @MainActor in
                    GameLibrary.shared.lastError = "Could not open \(game.title): \(error.localizedDescription)"
                }
            }
        }
    }

    func handle(url: URL) {
        guard url.scheme == DockURL.scheme else { return }
        switch url.host {
        case "launch":
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "id" }?.value
            if let id { launch(id: id) }
        case "update":
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "id" }?.value
            if let id {
                if games.first(where: { $0.id == id }) == nil { rescan() }
                if let game = games.first(where: { $0.id == id }) { UpdateChecker.shared.check(game) }
            }
        case "show":
            cycleShow()
        default:
            rescan()
        }
    }
}
