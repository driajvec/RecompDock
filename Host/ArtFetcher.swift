import AppKit
import ImageIO

/// What RecompDock found online for one game, kept in `art/index.json` in the support folder.
struct ArtEntry: Codable {
    var name: String            // the name that was looked up; a renamed game is looked up again
    var box: String?            // file name in the art folder
    var hero: String?
    var background: String?     // wide scene drawn behind the widget
    var meta: String?
    var desc: String?
    var source: String?         // which services the art came from, e.g. "steamgriddb+steam"
    var checked: Date
    var version: Int? = nil     // lookup version; older results are looked up again
}

/// Gets box art, a logo cut-out, a background scene, a short description and a genre line for
/// each game: SteamGridDB first when a key is present (`steamgriddb.key` in the support folder),
/// then Steam's public store endpoints and Wikipedia, which need no key. Runs in the background
/// after each rescan for games without a cached result. Images stay in the support folder.
/// Found art is used by default; a game can be set to keep its own titles.json art instead.
@MainActor
final class ArtFetcher {
    static let shared = ArtFetcher()

    static var artDir: URL { DockPaths.supportDir.appendingPathComponent("found-art", isDirectory: true) }
    private static var indexURL: URL { artDir.appendingPathComponent("index.json") }
    private static let retryMissingAfter: TimeInterval = 3 * 24 * 3600
    private static let retryErrorAfter: TimeInterval = 10 * 60

    private static var keepURL: URL { artDir.appendingPathComponent("keep-custom.json") }

    private var index: [String: ArtEntry] = [:]
    private var keepCustom: Set<String>?
    private var loaded = false
    private var inFlight = Set<String>()
    private var lastError: [String: Date] = [:]

    // MARK: Keeping custom art (hidden: Option-click the menu bar icon)

    func keepsCustomArt(_ id: String) -> Bool { keepSet().contains(id) }

    func setKeepCustomArt(_ id: String, _ keep: Bool) {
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

    /// Forgets games that found nothing, so the next rescan looks again.
    func retryMissing() {
        loadIndex()
        index = index.filter { $0.value.box != nil || $0.value.hero != nil || $0.value.background != nil }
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
        let todo = wanted.filter { w in
            if inFlight.contains(w.id) { return false }
            if let t = lastError[w.id], now.timeIntervalSince(t) < Self.retryErrorAfter { return false }
            guard let e = index[w.id], e.name == w.name else { return true }
            if e.version ?? 1 < ArtLookup.version { return true }               // looked up by an older build
            let found = e.box != nil || e.hero != nil || e.background != nil
            if found { return path(e.box) == nil && path(e.hero) == nil && path(e.background) == nil }   // files deleted
            return now.timeIntervalSince(e.checked) > Self.retryMissingAfter
        }
        guard !todo.isEmpty else { return }
        todo.forEach { inFlight.insert($0.id) }
        let dir = Self.artDir
        Task.detached(priority: .utility) {
            var changed = false
            for w in todo {
                let result = await ArtLookup.find(id: w.id, name: w.name, dir: dir)
                let gotSomething = await MainActor.run { () -> Bool in
                    let fetcher = ArtFetcher.shared
                    fetcher.inFlight.remove(w.id)
                    switch result {
                    case .found(let e), .missing(let e):
                        fetcher.index[w.id] = e
                        fetcher.saveIndex()
                        return e.box != nil || e.hero != nil || e.background != nil || e.desc != nil
                    case .networkError:
                        fetcher.lastError[w.id] = Date()
                        return false
                    }
                }
                if gotSomething { changed = true }
            }
            if changed { await MainActor.run { GameLibrary.shared.rescan() } }
        }
    }
}

/// The network side, kept off the main actor.
enum ArtLookup {
    enum Result { case found(ArtEntry), missing(ArtEntry), networkError }

    // Wikimedia asks every client to say who it is; this names the app, nothing about the user.
    /// Bump when the lookup gains something, so cached results are looked up again once.
    static let version = 2

    static let userAgent = "RecompDock/1.0 (https://github.com/driajvec/RecompDock)"

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.httpAdditionalHeaders = ["User-Agent": userAgent]
        return URLSession(configuration: c)
    }()

    static func find(id: String, name: String, dir: URL) async -> Result {
        let query = cleanName(name)
        let safe = id.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var entry = ArtEntry(name: name, checked: Date(), version: version)
        var sources: [String] = []
        var reachedAnything = false

        // 0. SteamGridDB, the community art library, when a key is present: cover, logo, background.
        if let key = steamGridDBKey() {
            switch await steamGridDB(query, key: key) {
            case .some(let hit):
                reachedAnything = true
                if let g = hit {
                    if let f = await download(g.grids, to: dir, named: "\(safe)-box") { entry.box = f }
                    if let f = await download(g.logos, to: dir, named: "\(safe)-hero") { entry.hero = f }
                    if let f = await download(g.heroes, to: dir, named: "\(safe)-background") { entry.background = f }
                    if entry.box != nil || entry.hero != nil || entry.background != nil { sources.append("steamgriddb") }
                }
            case .none: break
            }
        }

        // 1. Steam: box (600×900 library capsule), logo cut-out, description, genres and year.
        if let steam = await steamApp(query) {
            reachedAnything = true
            if let a = steam.appID {
                let had = (entry.box, entry.hero, entry.background)
                let assets = await steamAssets(a)
                if entry.box == nil {
                    let urls = assets.box + legacySteam(a, ["library_600x900_2x.jpg", "library_600x900.jpg"])
                    entry.box = await download(urls, to: dir, named: "\(safe)-box")
                }
                if entry.hero == nil {
                    let urls = assets.logo + legacySteam(a, ["logo_2x.png", "logo.png"])
                    entry.hero = await download(urls, to: dir, named: "\(safe)-hero")
                }
                if entry.background == nil {
                    let urls = assets.background + legacySteam(a, ["library_hero.jpg"])
                    entry.background = await download(urls, to: dir, named: "\(safe)-background")
                }
                if let d = await steamDetails(a) {
                    entry.desc = d.desc
                    entry.meta = d.meta
                }
                let added = (had.0 == nil && entry.box != nil) || (had.1 == nil && entry.hero != nil)
                    || (had.2 == nil && entry.background != nil) || entry.desc != nil
                if added { sources.append("steam") }
            }
        } else if await reachable("https://store.steampowered.com/") {
            reachedAnything = true
        }

        // 2. Wikipedia: the cover from the game's article, plus its opening lines.
        if entry.box == nil || entry.desc == nil {
            switch await wikipedia(query) {
            case .some(let hit):
                reachedAnything = true
                if let w = hit {
                    if entry.box == nil, let img = w.image,
                       let f = await download([img], to: dir, named: "\(safe)-box") { entry.box = f }
                    if entry.desc == nil { entry.desc = w.extract }
                    if entry.meta == nil { entry.meta = w.description?.uppercased() }
                    sources.append("wikipedia")
                }
            case .none:
                if await reachable("https://en.wikipedia.org/") { reachedAnything = true }
            }
        }

        guard reachedAnything else { return .networkError }
        entry.source = sources.isEmpty ? nil : sources.joined(separator: "+")
        return (entry.box != nil || entry.hero != nil || entry.background != nil) ? .found(entry) : .missing(entry)
    }

    // MARK: Names

    /// "Mario Tennis™ Fever (v1.0)" → "Mario Tennis Fever".
    static func cleanName(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "[™®©]", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s*[\\(\\[][^\\)\\]]*[\\)\\]]", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "[_]+", with: " ", options: .regularExpression)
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

    static func wikipedia(_ name: String) async -> WikiHit?? {
        var c = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        c.queryItems = [
            .init(name: "action", value: "query"), .init(name: "format", value: "json"),
            .init(name: "formatversion", value: "2"), .init(name: "redirects", value: "1"),
            .init(name: "generator", value: "search"), .init(name: "gsrsearch", value: "\(name) video game"),
            .init(name: "gsrlimit", value: "6"),
            .init(name: "prop", value: "pageimages|extracts|description"),
            .init(name: "piprop", value: "original"), .init(name: "pilicense", value: "any"),
            .init(name: "exintro", value: "1"), .init(name: "explaintext", value: "1"),
            .init(name: "exsentences", value: "2"), .init(name: "exlimit", value: "max"),
        ]
        guard let json = await getJSON(c.url!) as? [String: Any] else { return .none }   // not reached
        let pages = ((json["query"] as? [String: Any])?["pages"] as? [[String: Any]] ?? [])
            .sorted { ($0["index"] as? Int ?? 99) < ($1["index"] as? Int ?? 99) }
        let want = norm(name)
        let page = pages.first { p in
            let title = (p["title"] as? String ?? "")
                .replacingOccurrences(of: "\\s*\\([^)]*\\)$", with: "", options: .regularExpression)
            let what = (p["description"] as? String ?? "").lowercased()
            return norm(title) == want && what.contains("game")
        }
        guard let page else { return .some(nil) }
        var image: URL?
        if let src = (page["original"] as? [String: Any])?["source"] as? String,
           !src.lowercased().hasSuffix(".svg"), !src.lowercased().hasSuffix(".gif") {
            image = URL(string: src)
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
    static func download(_ urls: [URL], to dir: URL, named base: String) async -> String? {
        for url in urls {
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
            guard (try? data.write(to: dir.appendingPathComponent(file), options: .atomic)) != nil else { continue }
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
