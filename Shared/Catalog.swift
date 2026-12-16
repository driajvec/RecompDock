import Foundation

/// One launchable game, as discovered by the RecompDock host app.
struct DockGame: Codable, Hashable, Identifiable {
    var id: String          // bundle identifier (or path when the app has none)
    var title: String
    var appPath: String
    var iconPath: String?   // square icon (custom art, or the app's own icon exported by the host)
    var boxPath: String?    // optional cover art shown next to the description
    var heroPath: String?   // optional character cut-out shown on the right of the large widget
    var logoPath: String? = nil   // the game's title logo, for Steam; never drawn as the large art
    var backgroundPath: String?   // optional wide scene drawn behind the widget
    var meta: String
    var desc: String
    var artSource: String? = nil  // where the art came from, shown in the menu: "Steam", "Your art", …
    var findingArt: Bool? = nil   // true while the menu bar app is looking up this game's art
    var system: GameSystem? = nil // Switch or Switch 2, from the app's title ID; nil when it can't be told
}

/// Which console a game was made for. nxnative builds both; the title ID's first byte tells them apart
/// (01… for Switch games, 04… for Switch 2 games and Switch 2 Editions).
enum GameSystem: String, Codable, CaseIterable, Hashable {
    case switch2 = "switch2"
    case switch1 = "switch"

    var label: String { self == .switch2 ? "Switch 2" : "Switch" }

    static func fromTitleID(_ s: String) -> GameSystem? {
        let hex = s.trimmingCharacters(in: .whitespaces).lowercased()
        guard hex.count == 16, let v = UInt64(hex, radix: 16) else { return nil }
        switch v >> 56 {
        case 0x04: return .switch2
        case 0x01: return .switch1
        default: return nil
        }
    }

    /// For titles.json: "switch", "switch1", "switch 2", "switch2", "sw2"…
    static func parse(_ s: String) -> GameSystem? {
        let t = s.lowercased().replacingOccurrences(of: " ", with: "")
        if ["switch2", "sw2", "ns2", "2"].contains(t) { return .switch2 }
        if ["switch", "switch1", "sw1", "ns", "ns1", "1"].contains(t) { return .switch1 }
        return nil
    }
}

struct DockCatalog: Codable {
    var updated: Date
    var gamesFolder: String?
    var games: [DockGame]
    var rotateSeconds: Double? = nil   // the widget moves to the next game this often; 0 turns it off
    var show: GameSystem? = nil         // the Show choice in the menu: one system, or nil for all games
}

extension DockCatalog {
    /// The systems that at least one game is tagged with, Switch 2 first.
    var systems: [GameSystem] { GameSystem.allCases.filter { s in games.contains { $0.system == s } } }
    /// The Show choice in effect: nil (all) when no game is tagged with the chosen system.
    var effectiveShow: GameSystem? { show.flatMap { s in systems.contains(s) ? s : nil } }
    /// The games the widget shows for the Show choice.
    var shownGames: [DockGame] { effectiveShow.map { s in games.filter { $0.system == s } } ?? games }
}

/// Optional local metadata, read from `titles.json` in the support folder.
/// Paths are relative to the support folder unless they start with `/` or `~/`.
struct TitleOverride: Codable {
    var match: [String]     // substrings matched (case-insensitively) against bundle id, file name and display name
    var title: String?
    var meta: String?
    var desc: String?
    var icon: String?
    var box: String?
    var hero: String?
    var background: String?
    var keepArt: Bool?      // true: always use this entry's art, never art found online
    var system: String?     // "switch" or "switch2", only needed for an app RecompDock can't tell by itself
    var app: String?        // an extra app to include even though it lives outside the games folder
}

enum DockPaths {
    /// The real home directory, even inside the widget's sandbox container.
    static var realHome: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }
    static var supportDir: URL {
        URL(fileURLWithPath: realHome).appendingPathComponent("Library/Application Support/RecompDock", isDirectory: true)
    }
    static var catalogURL: URL { supportDir.appendingPathComponent("catalog.json") }
    static var titlesURL: URL { supportDir.appendingPathComponent("titles.json") }
    static var iconsDir: URL { supportDir.appendingPathComponent("icons", isDirectory: true) }
    static var defaultGamesDir: URL {
        URL(fileURLWithPath: realHome).appendingPathComponent("Games/Game Apps", isDirectory: true)
    }

    /// Resolves a path from titles.json.
    static func resolve(_ path: String) -> String {
        if path.hasPrefix("/") { return path }
        if path.hasPrefix("~/") { return realHome + String(path.dropFirst(1)) }
        return supportDir.appendingPathComponent(path).path
    }

    /// Shortens a path under the home folder to ~/... for display.
    static func display(_ path: String) -> String {
        path.hasPrefix(realHome + "/") ? "~" + path.dropFirst(realHome.count) : path
    }
}

enum DockCatalogStore {
    static func load() -> DockCatalog? {
        guard let data = try? Data(contentsOf: DockPaths.catalogURL) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(DockCatalog.self, from: data)
    }

    static func save(_ catalog: DockCatalog) throws {
        try FileManager.default.createDirectory(at: DockPaths.supportDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(catalog).write(to: DockPaths.catalogURL, options: .atomic)
    }

    static func loadTitles() throws -> [TitleOverride] {
        guard FileManager.default.fileExists(atPath: DockPaths.titlesURL.path) else { return [] }
        return try JSONDecoder().decode([TitleOverride].self, from: Data(contentsOf: DockPaths.titlesURL))
    }
}

/// Short-lived state the host shares with the widget, such as which game is being checked for updates.
enum DockStatus {
    static var url: URL { DockPaths.supportDir.appendingPathComponent("status.json") }

    static func checkingID() -> String? {
        guard let data = try? Data(contentsOf: url),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = d["checking"] as? String,
              let since = d["since"] as? Double,
              Date().timeIntervalSince1970 - since < 300 else { return nil }   // stale after 5 min
        return id
    }

    static func setChecking(_ id: String?) {
        try? FileManager.default.createDirectory(at: DockPaths.supportDir, withIntermediateDirectories: true)
        let d: [String: Any] = id.map { ["checking": $0, "since": Date().timeIntervalSince1970] } ?? [:]
        if let data = try? JSONSerialization.data(withJSONObject: d) { try? data.write(to: url, options: .atomic) }
    }
}

enum DockURL {
    static let scheme = "recompdock"
    static func launch(_ game: DockGame) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "launch"
        c.queryItems = [URLQueryItem(name: "id", value: game.id)]
        return c.url ?? open
    }
    /// Asks the menu bar app whether a newer build of the recomp tool is worth rebuilding this game for.
    static func checkUpdate(_ game: DockGame) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "update"
        c.queryItems = [URLQueryItem(name: "id", value: game.id)]
        return c.url ?? open
    }
    static let open = URL(string: "\(scheme)://open")!
    /// The widget's system label: moves Show on to the next system (All, Switch 2, Switch).
    static let nextSystem = URL(string: "\(scheme)://show")!
}

let widgetKind = "RecompDockWidget"
