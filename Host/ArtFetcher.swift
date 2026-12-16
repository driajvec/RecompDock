import AppKit
import ImageIO

/// What RecompDock found online for one game, kept in `art/index.json` in the support folder.
struct ArtEntry: Codable {
    var name: String            // the name that was looked up; a renamed game is looked up again
    var box: String?            // file name in the art folder
    var hero: String?           // the character cut-out for the widget's large art (from version 4 on)
    var logo: String? = nil     // the game's title logo (Steam's logo spot); never used as large art
    var background: String?     // wide scene drawn behind the widget
    var meta: String?
    var desc: String?
    var source: String?         // which services the art came from, e.g. "steamgriddb+steam"
    var checked: Date
    var version: Int? = nil     // lookup version; older results are looked up again
    var gridKey: Bool? = nil    // looked up with a SteamGridDB key; adding a key later looks the game up again
}

/// Gets box art, a title logo, a background scene, a short description and a genre line for each
/// game: LaunchBox first (Switch 2 editions, no key), then Steam's public store endpoints,
/// SteamGridDB when a key is present, and Wikipedia. Then cuts the main character out of that art
/// on this Mac for the widget's large art. Runs in the background after each rescan for games
/// without a cached result. Images stay in the support folder.
/// Found art is used by default; a game can be set to keep its own titles.json art instead.
@MainActor
final class ArtFetcher: ObservableObject {
    static let shared = ArtFetcher()

    nonisolated static var artDir: URL { DockPaths.supportDir.appendingPathComponent("found-art", isDirectory: true) }
    private static var indexURL: URL { artDir.appendingPathComponent("index.json") }
    fileprivate static let retryMissingAfter: TimeInterval = 6 * 3600
    private static let retryErrorAfter: TimeInterval = 10 * 60

    private static var keepURL: URL { artDir.appendingPathComponent("use-found-art.json") }

    private var index: [String: ArtEntry] = [:]
    private var keepCustom: Set<String>?
    private var loaded = false
    private var inFlight = Set<String>()
    private var lastError: [String: Date] = [:]

    /// Names of the games being looked up right now (shown in the menu and on the widget).
    @Published private(set) var lookingUp: [String] = []
    /// What the last lookup found, e.g. "Art found for 2 games; none for Mario Tennis Fever".
    @Published private(set) var summary: String?

    func isLookingUp(_ id: String) -> Bool { inFlight.contains(id) }

    /// Where a game's art came from, for the menu: "SteamGridDB", "Steam + Wikipedia", ….
    func sourceLabel(_ source: String?) -> String? {
        guard let source, !source.isEmpty else { return nil }
        let names = ["launchbox": "LaunchBox", "steamgriddb": "SteamGridDB", "steam": "Steam", "wikipedia": "Wikipedia"]
        return source.split(separator: "+").map { names[String($0)] ?? String($0) }.joined(separator: " + ")
    }

    // MARK: Using found art over your own (hidden: Option-click the menu bar icon)

    func prefersFoundArt(_ id: String) -> Bool { keepSet().contains(id) }

    func setPrefersFoundArt(_ id: String, _ keep: Bool) {
        var s = keepSet()
        if keep { s.insert(id) } else { s.remove(id) }
        keepCustom = s
        try? FileManager.default.createDirectory(at: Self.artDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(s.sorted()) { try? data.write(to: Self.keepURL, options: .atomic) }
        GameLibrary.shared.rescan()
    }

    private func keepSet() -> Set<String> {
        if let k = keepCustom { return k }
        let k = (try? Data(contentsOf: Self.keepURL)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        keepCustom = Set(k)
        return Set(k)
    }

    // MARK: Cache

    func entry(for id: String, name: String) -> ArtEntry? {
        loadIndex()
        guard let e = index[id], e.name == name else { return nil }
        return e
    }

    /// Full path of a cached image, if the file is still there.
    func path(_ file: String?) -> String? {
        guard let file else { return nil }
        let p = Self.artDir.appendingPathComponent(file).path
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }

    /// At launch: games that found nothing are looked up again, and every hour after that
    /// any miss older than the retry time is looked up again, with no action from you.
    func startRetrying() {
        loadIndex()
        index = index.filter { $0.value.box != nil || $0.value.hero != nil || $0.value.logo != nil || $0.value.background != nil }
        saveIndex()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            MainActor.assumeIsolated {
                let f = ArtFetcher.shared
                let stale = f.index.values.contains { e in
                    e.box == nil && e.hero == nil && e.logo == nil && e.background == nil
                        && Date().timeIntervalSince(e.checked) > ArtFetcher.retryMissingAfter
                }
                if stale { GameLibrary.shared.rescan() }
            }
        }
    }

    // MARK: SteamGridDB key (menu: Artwork → SteamGridDB Key…)

    var hasSteamGridDBKey: Bool { ArtLookup.steamGridDBKey() != nil }

    /// Asks for the key in a small window with a paste field, saves it and looks the games up again.
    func askForSteamGridDBKey() {
        let page = URL(string: "https://www.steamgriddb.com/profile/preferences/api")!
        while true {
            let alert = NSAlert()
            alert.messageText = "SteamGridDB Key"
            alert.informativeText = "Optional. RecompDock gets art from LaunchBox and Steam first; SteamGridDB, a fan art "
                + "library, only fills in what they don't have. "
                + "Its key is free: sign in at steamgriddb.com, open Preferences → API, copy the key and paste it here. "
                + "Leave the box empty and save to remove a key."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            field.placeholderString = "Paste your key"
            field.stringValue = ArtLookup.steamGridDBKey() ?? ""
            alert.accessoryView = field
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Get a Free Key…")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            NSApp.activate(ignoringOtherApps: true)
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                saveSteamGridDBKey(field.stringValue)
                return
            case .alertSecondButtonReturn:
                NSWorkspace.shared.open(page)   // then show the window again for the paste
            default:
                return
            }
        }
    }

    private func saveSteamGridDBKey(_ raw: String) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let file = DockPaths.supportDir.appendingPathComponent("steamgriddb.key")
        try? FileManager.default.createDirectory(at: DockPaths.supportDir, withIntermediateDirectories: true)
        if key.isEmpty {
            try? FileManager.default.removeItem(at: file)
            summary = "SteamGridDB key removed"
            objectWillChange.send()
            return
        }
        try? key.write(to: file, atomically: true, encoding: .utf8)
        objectWillChange.send()
        summary = "Checking your SteamGridDB key…"
        Task {
            let ok = await ArtLookup.steamGridDBKeyWorks(key)
            self.summary = ok ? "SteamGridDB key saved; looking up art again"
                              : "SteamGridDB didn't accept that key. Check it under Artwork → SteamGridDB Key…"
            if ok { GameLibrary.shared.rescan() }   // games looked up without a key are looked up again
        }
    }

    /// Forgets every result and looks all games up again.
    func lookUpAllAgain() {
        loadIndex()
        index.removeAll()
        lastError.removeAll()
        saveIndex()
        GameLibrary.shared.rescan()
    }

    /// Forgets one game's result, so the next rescan looks it up again (after its LaunchBox page is set).
    func lookUpAgain(_ id: String) {
        loadIndex()
        index[id] = nil
        lastError[id] = nil
        saveIndex()
        GameLibrary.shared.rescan()
    }

    /// Forgets games that found nothing, so the next rescan looks again.
    func retryMissing() {
        loadIndex()
        index = index.filter { $0.value.box != nil || $0.value.hero != nil || $0.value.logo != nil || $0.value.background != nil }
        lastError.removeAll()
        saveIndex()
        GameLibrary.shared.rescan()
    }

    private func loadIndex() {
        guard !loaded else { return }
        loaded = true
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: Self.indexURL),
           let i = try? dec.decode([String: ArtEntry].self, from: data) { index = i }
    }

    private func saveIndex() {
        try? FileManager.default.createDirectory(at: Self.artDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(index) { try? data.write(to: Self.indexURL, options: .atomic) }
    }

    // MARK: Fetching

    /// Looks up every game in `wanted` (id → display name) that has no usable cached result.
    func fetchMissing(_ wanted: [(id: String, name: String)]) {
        loadIndex()
        let now = Date()
        let hasGridKey = ArtLookup.steamGridDBKey() != nil
        let todo = wanted.filter { w in
            if inFlight.contains(w.id) { return false }
            if let t = lastError[w.id], now.timeIntervalSince(t) < Self.retryErrorAfter { return false }
            guard let e = index[w.id], e.name == w.name else { return true }
            if e.version ?? 1 < ArtLookup.version { return true }               // looked up by an older build
            if hasGridKey && e.gridKey != true { return true }                  // a SteamGridDB key was added since
            let found = e.box != nil || e.hero != nil || e.logo != nil || e.background != nil
            if found {   // files deleted
                return path(e.box) == nil && path(e.hero) == nil && path(e.logo) == nil && path(e.background) == nil
            }
            return now.timeIntervalSince(e.checked) > Self.retryMissingAfter
        }
        guard !todo.isEmpty else { return }
        todo.forEach { inFlight.insert($0.id) }
        lookingUp.append(contentsOf: todo.map(\.name))
        summary = nil
        let dir = Self.artDir
        Task.detached(priority: .utility) {
            var foundNames: [String] = [], missedNames: [String] = [], offline = false
            for w in todo {
                let result = await ArtLookup.find(id: w.id, name: w.name, dir: dir)
                let gotSomething = await MainActor.run { () -> Bool in
                    let fetcher = ArtFetcher.shared
                    fetcher.inFlight.remove(w.id)
                    if let i = fetcher.lookingUp.firstIndex(of: w.name) { fetcher.lookingUp.remove(at: i) }
                    switch result {
                    case .found(let e), .missing(let e):
                        fetcher.index[w.id] = e
                        fetcher.saveIndex()
                        return e.box != nil || e.hero != nil || e.logo != nil || e.background != nil
                    case .networkError:
                        fetcher.lastError[w.id] = Date()
                        return false
                    }
                }
                if case .networkError = result { offline = true }
                else if gotSomething { foundNames.append(w.name) } else { missedNames.append(w.name) }
            }
            let (foundList, missedList, wasOffline) = (foundNames, missedNames, offline)
            await MainActor.run {
                let fetcher = ArtFetcher.shared
                let foundNames = foundList, missedNames = missedList, offline = wasOffline
                var parts: [String] = []
                if !foundNames.isEmpty {
                    parts.append(foundNames.count == 1 ? "Art found for \(foundNames[0])"
                                                       : "Art found for \(foundNames.count) games")
                }
                if !missedNames.isEmpty {
                    let list = missedNames.prefix(3).joined(separator: ", ") + (missedNames.count > 3 ? " and more" : "")
                    parts.append("none found for \(list)")
                }
                if offline { parts.append("couldn't reach the art sites, will retry") }
                if !parts.isEmpty {
                    let text = parts.joined(separator: "; ")
                    fetcher.summary = text.prefix(1).uppercased() + text.dropFirst()
                }
                // Always rescan, so the menu and widget drop their "Finding art…" notes.
                GameLibrary.shared.rescan()
            }
        }
    }
}

/// The network side, kept off the main actor.
enum ArtLookup {
    enum Result { case found(ArtEntry), missing(ArtEntry), networkError }

    // Wikimedia asks every client to say who it is; this names the app, nothing about the user.
    /// Bump when the lookup gains something, so cached results are looked up again once.
    static let version = 4

    static let userAgent = "RecompDock/1.0 (https://github.com/driajvec/RecompDock)"

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.httpAdditionalHeaders = ["User-Agent": userAgent]
        return URLSession(configuration: c)
    }()

    static func find(id: String, name: String, dir: URL) async -> Result {
        let query = cleanName(name)
        log("\(name): looking up as \"\(query)\" (id \(id))")
        let safe = id.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var entry = ArtEntry(name: name, checked: Date(), version: version)
        entry.gridKey = steamGridDBKey() != nil
        var sources: [String] = []
        var reachedAnything = false

        // 0. LaunchBox, for games whose LaunchBox page is known: box (Switch 2 edition), logo, background.
        if let number = LaunchBox.number(id: id, name: name) ?? LaunchBox.number(id: id, name: query) {
            switch await LaunchBox.images(number) {
            case .some(let hit):
                reachedAnything = true
                if let lb = hit {
                    log("\(name): LaunchBox page \(number) \"\(lb.title ?? "?")\"\(lb.platform.map { " (\($0))" } ?? ""): "
                        + "\(lb.box.count) box, \(lb.logo.count) logo, \(lb.background.count) background")
                    entry.box = await download(lb.box, to: dir, named: "\(safe)-box")
                    entry.logo = await download(lb.logo, to: dir, named: "\(safe)-logo")
                    entry.background = await download(lb.background, to: dir, named: "\(safe)-background",
                                                      accept: CharacterArt.isPoorBackground)
                    if entry.box != nil || entry.logo != nil || entry.background != nil { sources.append("launchbox") }
                } else {
                    log("\(name): LaunchBox page \(number) didn't open")
                }
            case .none:
                log("\(name): LaunchBox didn't answer")
            }
        } else {
            log("\(name): no LaunchBox page known (set one under Artwork → Set LaunchBox Page…)")
        }

        // 1. Steam: box (600×900 library capsule), logo, background, description, genres and year.
        if let steam = await steamApp(query) {
            reachedAnything = true
            log("\(name): Steam \(steam.appID.map { "app \($0)" } ?? "has no game by this exact name")")
            if let a = steam.appID {
                let had = (entry.box, entry.logo, entry.background)
                let assets = await steamAssets(a)
                if entry.box == nil {
                    let urls = assets.box + legacySteam(a, ["library_600x900_2x.jpg", "library_600x900.jpg"])
                    entry.box = await download(urls, to: dir, named: "\(safe)-box")
                }
                if entry.logo == nil {
                    let urls = assets.logo + legacySteam(a, ["logo_2x.png", "logo.png"])
                    entry.logo = await download(urls, to: dir, named: "\(safe)-logo")
                }
                if entry.background == nil {
                    let urls = assets.background + legacySteam(a, ["library_hero.jpg"])
                    entry.background = await download(urls, to: dir, named: "\(safe)-background",
                                                      accept: CharacterArt.isPoorBackground)
                }
                if let d = await steamDetails(a) {
                    entry.desc = d.desc
                    entry.meta = d.meta
                }
                let added = (had.0 == nil && entry.box != nil) || (had.1 == nil && entry.logo != nil)
                    || (had.2 == nil && entry.background != nil) || entry.desc != nil
                if added { sources.append("steam") }
            }
        } else if await reachable("https://store.steampowered.com/") {
            reachedAnything = true
        }

        // 2. SteamGridDB, when a key is present, only for what's still missing.
        if let key = steamGridDBKey(), entry.box == nil || entry.logo == nil || entry.background == nil {
            switch await steamGridDB(query, key: key) {
            case .some(let hit):
                reachedAnything = true
                if let g = hit {
                    let had = (entry.box, entry.logo, entry.background)
                    if entry.box == nil { entry.box = await download(g.grids, to: dir, named: "\(safe)-box") }
                    if entry.logo == nil { entry.logo = await download(g.logos, to: dir, named: "\(safe)-logo") }
                    if entry.background == nil {
                        entry.background = await download(g.heroes, to: dir, named: "\(safe)-background",
                                                          accept: CharacterArt.isPoorBackground)
                    }
                    if (had.0 == nil && entry.box != nil) || (had.1 == nil && entry.logo != nil)
                        || (had.2 == nil && entry.background != nil) { sources.append("steamgriddb") }
                }
            case .none: break
            }
        }

        // 3. Wikipedia: the cover from the game's article, plus its opening lines.
        if entry.box == nil || entry.desc == nil {
            switch await wikipedia(query) {
            case .some(let hit):
                reachedAnything = true
                log("\(name): Wikipedia \(hit.map { "article found, cover \($0.image?.absoluteString ?? "none")" } ?? "has no article for this game")")
                if let w = hit {
                    if entry.box == nil, let img = w.image,
                       let f = await download([img], to: dir, named: "\(safe)-box") { entry.box = f }
                    if entry.desc == nil { entry.desc = w.extract }
                    if entry.meta == nil { entry.meta = w.description?.uppercased() }
                    sources.append("wikipedia")
                }
            case .none:
                log("\(name): Wikipedia didn't answer")
                if await reachable("https://en.wikipedia.org/") { reachedAnything = true }
            }
        }

        // 4. The character for the widget's large art, cut out on this Mac from the background, then the box.
        let heroFile = "\(safe)-hero.png"
        for old in ["png", "jpg", "jpeg", "webp", "img"] {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(safe)-hero.\(old)"))
        }
        let cutFrom = [entry.background, entry.box].compactMap { $0 }.map { dir.appendingPathComponent($0) }
        if !cutFrom.isEmpty {
            switch CharacterArt.make(from: cutFrom, to: dir.appendingPathComponent(heroFile)) {
            case .made:
                entry.hero = heroFile
                log("\(name): character cut out for the large art")
            case .rejected(let why):
                log("\(name): no character art (\(why)); the widget shows the background instead")
            }
        }

        log("\(name): box \(entry.box ?? "none"), logo \(entry.logo ?? "none"), character \(entry.hero ?? "none"), background \(entry.background ?? "none"), from \(sources.isEmpty ? "nowhere" : sources.joined(separator: "+"))\(reachedAnything ? "" : " (no network)")")
        guard reachedAnything else { return .networkError }
        entry.source = sources.isEmpty ? nil : sources.joined(separator: "+")
        return (entry.box != nil || entry.hero != nil || entry.logo != nil || entry.background != nil)
            ? .found(entry) : .missing(entry)
    }

    // MARK: Log

    /// `found-art/lookup.log`: one line per step, so a miss can be explained. Kept to the last 300 lines.
    static func log(_ line: String) {
        let dir = DockPaths.supportDir.appendingPathComponent("found-art", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("lookup.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        var lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        lines.append("\(stamp) \(line)")
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: Names

    /// "Mario Tennis™ Fever (v1.0)" → "Mario Tennis Fever".
    static func cleanName(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "[™®©]", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s*[\\(\\[][^\\)\\]]*[\\)\\]]", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "[_]+", with: " ", options: .regularExpression)
        // A file-style name with no spaces: "MarioTennisFever" → "Mario Tennis Fever".
        if !t.contains(" ") {
            t = t.replacingOccurrences(of: "([a-z])([A-Z0-9])", with: "$1 $2", options: .regularExpression)
        }
        // Words a build adds to the name: "Mario Tennis Fever Recomp", "… macOS", "… NX".
        t = t.replacingOccurrences(of: "(?i)\\s+(recomp(iled)?|native|port|macos|nx)$", with: "",
                                   options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// Lower-case letters and digits only, with "&" read as "and", for comparing names.
    static func norm(_ s: String) -> String {
        let folded = cleanName(s).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US"))
            .replacingOccurrences(of: "&", with: "and")
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    // MARK: Steam (public store endpoints, no key)

    struct SteamHit { var appID: Int? }

    static func steamApp(_ name: String) async -> SteamHit? {
        var c = URLComponents(string: "https://store.steampowered.com/api/storesearch/")!
        c.queryItems = [.init(name: "term", value: name), .init(name: "cc", value: "us"), .init(name: "l", value: "english")]
        guard let json = await getJSON(c.url!) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return nil }
        let want = norm(name)
        // Exact name only, so a soundtrack, DLC or sequel is never taken for the game.
        let hit = items.first { ($0["type"] as? String ?? "app") == "app" && norm($0["name"] as? String ?? "") == want }
        return SteamHit(appID: hit?["id"] as? Int)
    }

    /// Current asset paths (newer games keep them under a hashed folder).
    static func steamAssets(_ appID: Int) async -> (box: [URL], logo: [URL], background: [URL]) {
        let input = #"{"ids":[{"appid":\#(appID)}],"context":{"language":"english","country_code":"US"},"data_request":{"include_assets":true}}"#
        var c = URLComponents(string: "https://api.steampowered.com/IStoreBrowseService/GetItems/v1/")!
        c.queryItems = [.init(name: "input_json", value: input)]
        guard let json = await getJSON(c.url!) as? [String: Any],
              let resp = json["response"] as? [String: Any],
              let item = (resp["store_items"] as? [[String: Any]])?.first,
              let assets = item["assets"] as? [String: Any],
              let format = assets["asset_url_format"] as? String else { return ([], [], []) }
        func urls(_ keys: [String]) -> [URL] {
            keys.compactMap { assets[$0] as? String }.compactMap {
                URL(string: "https://shared.akamai.steamstatic.com/store_item_assets/"
                    + format.replacingOccurrences(of: "${FILENAME}", with: $0))
            }
        }
        return (urls(["library_capsule_2x", "library_capsule"]), urls(["library_logo_2x", "library_logo"]),
                urls(["library_hero_2x", "library_hero"]))
    }

    /// The older, unhashed paths, which still work for most games.
    static func legacySteam(_ appID: Int, _ files: [String]) -> [URL] {
        ["https://shared.akamai.steamstatic.com/store_item_assets/steam/apps", "https://cdn.akamai.steamstatic.com/steam/apps"]
            .flatMap { base in files.compactMap { URL(string: "\(base)/\(appID)/\($0)") } }
    }

    static func steamDetails(_ appID: Int) async -> (desc: String?, meta: String?)? {
        guard let url = URL(string: "https://store.steampowered.com/api/appdetails?appids=\(appID)&l=english&cc=us"),
              let json = await getJSON(url) as? [String: Any],
              let wrap = json["\(appID)"] as? [String: Any], wrap["success"] as? Bool == true,
              let data = wrap["data"] as? [String: Any] else { return nil }
        let desc = (data["short_description"] as? String).map(plainText).flatMap { $0.isEmpty ? nil : $0 }
        var parts = ((data["genres"] as? [[String: Any]]) ?? []).prefix(2).compactMap { ($0["description"] as? String)?.uppercased() }
        if let date = (data["release_date"] as? [String: Any])?["date"] as? String,
           let year = date.range(of: "(19|20)\\d\\d", options: .regularExpression) {
            parts.append(String(date[year]))
        }
        return (desc, parts.isEmpty ? nil : parts.joined(separator: " • "))
    }

    // MARK: SteamGridDB (free key; looked for, never asked for)

    /// `steamgriddb.key` in the support folder, or the STEAMGRIDDB_API_KEY environment variable.
    static func steamGridDBKey() -> String? {
        let file = DockPaths.supportDir.appendingPathComponent("steamgriddb.key")
        let k = (try? String(contentsOf: file, encoding: .utf8))
            ?? ProcessInfo.processInfo.environment["STEAMGRIDDB_API_KEY"]
        let t = k?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }

    struct GridHit { var grids: [URL]; var logos: [URL]; var heroes: [URL] }

    /// True when SteamGridDB answers a search with this key.
    static func steamGridDBKeyWorks(_ key: String) async -> Bool {
        guard let url = URL(string: "https://www.steamgriddb.com/api/v2/search/autocomplete/mario") else { return false }
        var r = URLRequest(url: url)
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        guard let (_, resp) = try? await session.data(for: r) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    /// .none: not reached. .some(nil): reached, no match.
    static func steamGridDB(_ name: String, key: String) async -> GridHit?? {
        func get(_ path: String) async -> [[String: Any]]? {
            guard let url = URL(string: "https://www.steamgriddb.com/api/v2/" + path) else { return nil }
            var r = URLRequest(url: url)
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            guard let (data, resp) = try? await session.data(for: r),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["success"] as? Bool == true else { return nil }
            return json["data"] as? [[String: Any]]
        }
        guard let term = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/", "?", "#"])),
              let results = await get("search/autocomplete/\(term)") else { return .none }
        let want = norm(name)
        let match = results.first { norm($0["name"] as? String ?? "") == want }
            ?? results.first { norm($0["name"] as? String ?? "").hasPrefix(want) }
        guard let id = match?["id"] as? Int else { return .some(nil) }
        func urls(_ items: [[String: Any]]?) -> [URL] {
            (items ?? []).prefix(3).compactMap { ($0["url"] as? String).flatMap(URL.init(string:)) }
        }
        let grids = urls(await get("grids/game/\(id)?dimensions=600x900&types=static&nsfw=false&humor=false"))
        let logos = urls(await get("logos/game/\(id)?types=static&nsfw=false&humor=false"))
        let heroes = urls(await get("heroes/game/\(id)?types=static&nsfw=false&humor=false"))
        return .some(GridHit(grids: grids, logos: logos, heroes: heroes))
    }

    // MARK: Wikipedia (no key; text is CC BY-SA)

    struct WikiHit { var image: URL?; var extract: String?; var description: String? }

    /// .none: not reached. .some(nil): reached, no article for this game.
    /// Tries the article named exactly like the game first, then a search.
    static func wikipedia(_ name: String) async -> WikiHit?? {
        func query(_ extra: [URLQueryItem]) async -> [[String: Any]]? {
            var c = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
            c.queryItems = [
                .init(name: "action", value: "query"), .init(name: "format", value: "json"),
                .init(name: "formatversion", value: "2"), .init(name: "redirects", value: "1"),
                .init(name: "prop", value: "pageimages|extracts|description"),
                .init(name: "piprop", value: "original|thumbnail"), .init(name: "pithumbsize", value: "900"),
                .init(name: "pilicense", value: "any"),
                .init(name: "exintro", value: "1"), .init(name: "explaintext", value: "1"),
                .init(name: "exsentences", value: "2"), .init(name: "exlimit", value: "max"),
            ] + extra
            guard let json = await getJSON(c.url!) as? [String: Any] else { return nil }
            return ((json["query"] as? [String: Any])?["pages"] as? [[String: Any]] ?? [])
                .filter { $0["missing"] == nil }
                .sorted { ($0["index"] as? Int ?? 99) < ($1["index"] as? Int ?? 99) }
        }
        let want = norm(name)
        func isGame(_ p: [String: Any]) -> Bool {
            let what = ((p["description"] as? String ?? "") + " " + (p["extract"] as? String ?? "")).lowercased()
            return what.contains("game")
        }
        func titleNorm(_ p: [String: Any]) -> String {
            norm((p["title"] as? String ?? "").replacingOccurrences(of: "\\s*\\([^)]*\\)$", with: "", options: .regularExpression))
        }

        // 0. Wikipedia's page summary, which follows redirects and gives the lead image directly.
        for title in ["\(name) (video game)", name] {
            guard let enc = title.replacingOccurrences(of: " ", with: "_")
                    .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/", "?", "#"])),
                  let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(enc)"),
                  let p = await getJSON(url) as? [String: Any], p["type"] as? String == "standard" else { continue }
            let t = norm((p["title"] as? String) ?? "")
            let about = ((p["description"] as? String ?? "") + " " + (p["extract"] as? String ?? "")).lowercased()
            guard t == want, about.contains("game") else { continue }
            let img = ((p["originalimage"] as? [String: Any])?["source"] as? String)
                ?? ((p["thumbnail"] as? [String: Any])?["source"] as? String)
            let extract = (p["extract"] as? String).map { s -> String in
                // First two sentences, like the other path.
                let parts = s.components(separatedBy: ". ")
                return parts.prefix(2).joined(separator: ". ") + (parts.count > 2 ? "." : "")
            }
            let desc = (p["description"] as? String).flatMap { $0.count <= 40 ? $0 : nil }
            return .some(WikiHit(image: img.flatMap { $0.lowercased().hasSuffix(".svg") ? nil : URL(string: $0) },
                                 extract: extract, description: desc))
        }

        // 1. The article titled like the game, or "<name> (video game)".
        guard let direct = await query([.init(name: "titles", value: "\(name) (video game)|\(name)")]) else { return .none }
        var page = direct.first { isGame($0) && titleNorm($0) == want }
        // 2. A search, taking an exact title first, then a close one ("Mario Tennis Fever" vs "Mario Tennis: Fever").
        if page == nil, let found = await query([
            .init(name: "generator", value: "search"), .init(name: "gsrsearch", value: "\(name) video game"),
            .init(name: "gsrlimit", value: "8"),
        ]) {
            page = found.first { isGame($0) && titleNorm($0) == want }
                ?? found.first { p in
                    let t = titleNorm(p)
                    return isGame(p) && t.count >= 6 && (t.hasPrefix(want) || want.hasPrefix(t))
                }
        }
        guard let page else { return .some(nil) }
        var image: URL?
        for key in ["original", "thumbnail"] where image == nil {
            if let src = (page[key] as? [String: Any])?["source"] as? String,
               !src.lowercased().hasSuffix(".svg"), !src.lowercased().hasSuffix(".gif") {
                image = URL(string: src)
            }
        }
        // No lead image: take the first picture in the article that isn't an icon or a logo.
        if image == nil, let title = page["title"] as? String, let files = await query([
            .init(name: "generator", value: "images"), .init(name: "titles", value: title), .init(name: "gimlimit", value: "20"),
            .init(name: "prop", value: "imageinfo"), .init(name: "iiprop", value: "url"),
        ]) {
            let pick = files.first { f in
                let t = (f["title"] as? String ?? "").lowercased()
                return (t.hasSuffix(".jpg") || t.hasSuffix(".jpeg") || t.hasSuffix(".png"))
                    && !["icon", "logo", "symbol", "flag", "commons", "wiki", "edit"].contains { t.contains($0) }
            }
            if let u = ((pick?["imageinfo"] as? [[String: Any]])?.first?["url"] as? String) { image = URL(string: u) }
        }
        let extract = (page["extract"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = (page["description"] as? String).flatMap { $0.count <= 40 ? $0 : nil }
        return .some(WikiHit(image: image, extract: extract?.isEmpty == true ? nil : extract, description: desc))
    }

    // MARK: HTTP

    static func getJSON(_ url: URL) async -> Any? {
        guard let (data, resp) = try? await session.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    static func reachable(_ s: String) async -> Bool {
        guard let url = URL(string: s) else { return false }
        var r = URLRequest(url: url)
        r.httpMethod = "HEAD"
        return (try? await session.data(for: r)) != nil
    }

    /// Saves the first URL that returns a real image, keeping its extension. Returns the file name.
    /// `accept` can turn a picture down after it's saved (it returns why), and the next one is tried.
    static func download(_ urls: [URL], to dir: URL, named base: String,
                         accept: ((URL) -> String?)? = nil) async -> String? {
        for url in urls.prefix(4) {
            guard let (data, resp) = try? await session.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 1024,
                  let src = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(src) > 0 else { continue }
            let ext = url.pathExtension.lowercased()
            let file = "\(base).\(["png", "jpg", "jpeg", "webp"].contains(ext) ? ext : "img")"
            // Drop any earlier copy with another extension.
            for old in ["png", "jpg", "jpeg", "webp", "img"] where old != (file as NSString).pathExtension {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(base).\(old)"))
            }
            let dest = dir.appendingPathComponent(file)
            guard (try? data.write(to: dest, options: .atomic)) != nil else { continue }
            if let why = accept?(dest) {
                log("skipped \(url.lastPathComponent) for \(base): \(why)")
                try? FileManager.default.removeItem(at: dest)
                continue
            }
            return file
        }
        return nil
    }

    static func plainText(_ html: String) -> String {
        var t = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (k, v) in ["&amp;": "&", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        return t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
