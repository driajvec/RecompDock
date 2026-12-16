import AppKit

/// Box art, logos and backgrounds from the LaunchBox Games Database (gamesdb.launchbox-app.com).
///
/// No account or key. The site's robots.txt lets ordinary clients read game pages but asks them not
/// to use its search pages or bulk downloads, so RecompDock never searches LaunchBox: it opens only
/// the page of a game it already knows the LaunchBox number of. Those numbers come from the list
/// below (Switch 2 editions where there is one), or from Artwork → Set LaunchBox Page… in the menu.
/// LaunchBox's images are uploaded by its users; the art itself belongs to each game's publisher.
enum LaunchBox {
    /// Game name (as `ArtLookup.norm` writes it) → LaunchBox game number. Switch 2 pages where they exist.
    static let known: [String: Int] = [
        "mariotennisfever": 433402,
        "mariokartworld": 423668,
        "donkeykongbananza": 424483,
        "metroidprime4beyond": 429993,                              // Nintendo Switch 2 Edition
        "metroidprime4beyondnintendoswitch2edition": 429993,
        "hyrulewarriorsageofimprisonment": 428102,
        "kirbyandtheforgottenland": 424485,                         // Nintendo Switch 2 Edition + Star-Crossed World
        "kirbyandtheforgottenlandnintendoswitch2editionstarcrossedworld": 424485,
    ]

    /// Numbers set in the menu, by game ID. Win over the list above.
    static var artDir: URL { DockPaths.supportDir.appendingPathComponent("found-art", isDirectory: true) }
    static var chosenURL: URL { artDir.appendingPathComponent("launchbox-pages.json") }

    static func chosen() -> [String: Int] {
        guard let data = try? Data(contentsOf: chosenURL),
              let d = try? JSONDecoder().decode([String: Int].self, from: data) else { return [:] }
        return d
    }

    static func setChosen(_ id: String, _ number: Int?) {
        var d = chosen()
        d[id] = number
        try? FileManager.default.createDirectory(at: artDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(d) { try? data.write(to: chosenURL, options: .atomic) }
    }

    /// The LaunchBox number for a game, if one is known.
    static func number(id: String, name: String) -> Int? {
        chosen()[id] ?? known[ArtLookup.norm(name)]
    }

    /// "433402", "https://gamesdb.launchbox-app.com/games/details/433402-mario-tennis-fever" → 433402.
    static func parseNumber(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let n = Int(t), n > 0 { return n }
        guard let r = t.range(of: "games/details/(\\d+)", options: .regularExpression) else { return nil }
        return Int(t[r].replacingOccurrences(of: "games/details/", with: ""))
    }

    static func pageURL(_ number: Int) -> URL {
        URL(string: "https://gamesdb.launchbox-app.com/games/details/\(number)")!
    }

    struct Images {
        var title: String?
        var platform: String?
        var box: [URL] = []
        var logo: [URL] = []
        var background: [URL] = []
    }

    /// .none: not reached. .some(nil): reached, but the page wasn't a game page.
    static func images(_ number: Int) async -> Images?? {
        guard let (data, resp) = try? await ArtLookup.session.data(from: pageURL(number)) else { return .none }
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { return .some(nil) }
        return .some(parse(html))
    }

    /// Reads the page's pictures from their alt text: "<Game> - Box - Front (North America) - 698x1136".
    static func parse(_ html: String) -> Images {
        var out = Images()
        if let r = html.range(of: "<title>[^<]*</title>", options: .regularExpression) {
            out.title = ArtLookup.plainText(String(html[r]))
                .replacingOccurrences(of: "\\s*-\\s*LaunchBox Games Database\\s*$", with: "", options: .regularExpression)
        }
        if html.contains("Nintendo-Switch-2") || html.contains("Nintendo Switch 2") { out.platform = "Nintendo Switch 2" }

        struct Pic { var url: URL; var type: String; var region: String; var pixels: Int }
        var pics: [Pic] = []
        let imgTag = try! NSRegularExpression(pattern: "<img\\b[^>]*>", options: [.caseInsensitive])
        let ns = html as NSString
        for m in imgTag.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range)
            func attr(_ name: String) -> String? {
                guard let r = tag.range(of: "(?<![-\\w])\(name)=\"[^\"]*\"", options: .regularExpression) else { return nil }
                let v = tag[r].drop(while: { $0 != "\"" }).dropFirst().dropLast()
                return String(v)
            }
            guard let alt = attr("alt").map(ArtLookup.plainText),
                  let src = attr("data-src") ?? attr("src"),
                  let url = URL(string: src.replacingOccurrences(of: "&amp;", with: "&")),
                  url.scheme == "https", url.host?.hasSuffix("launchbox-app.com") == true else { continue }
            let type: String
            if alt.contains(" - Box - Front") { type = "box" }
            else if alt.contains(" - Clear Logo") { type = "logo" }
            else if alt.contains(" - Fanart - Background") { type = "background" }
            else { continue }
            var region = ""
            if let r = alt.range(of: "\\(([^)]*)\\)", options: .regularExpression) {
                region = String(alt[r].dropFirst().dropLast())
            }
            var pixels = 0
            if let r = alt.range(of: "(\\d+)x(\\d+)\\s*$", options: .regularExpression) {
                let p = alt[r].split(separator: "x").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                if p.count == 2 { pixels = p[0] * p[1] }
            }
            pics.append(Pic(url: url, type: type, region: region, pixels: pixels))
        }
        // North America first (English boxes), then World and the US, then the rest; bigger first within each.
        func rank(_ region: String) -> Int {
            switch region.lowercased() {
            case "north america": return 0
            case "world": return 1
            case "united states": return 2
            case "canada": return 3
            case "europe", "united kingdom", "australia": return 4
            default: return 5
            }
        }
        func pick(_ type: String) -> [URL] {
            pics.filter { $0.type == type }
                .sorted { (rank($0.region), -$0.pixels) < (rank($1.region), -$1.pixels) }
                .map(\.url)
        }
        out.box = pick("box")
        out.logo = pick("logo")
        out.background = pick("background")
        return out
    }

    // MARK: Menu: Artwork → Set LaunchBox Page…

    /// Asks which game and which LaunchBox page, saves it and looks that game up again.
    @MainActor
    static func askForPage(games: [DockGame]) {
        guard !games.isEmpty else { return }
        let site = URL(string: "https://gamesdb.launchbox-app.com/")!
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 30, width: 360, height: 26), pullsDown: false)
        popup.addItems(withTitles: games.map(\.title))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = "Paste the game's LaunchBox page address"
        let stack = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 58))
        stack.addSubview(popup)
        stack.addSubview(field)
        func fill() {
            let g = games[max(0, popup.indexOfSelectedItem)]
            field.stringValue = number(id: g.id, name: g.title).map { pageURL($0).absoluteString } ?? ""
        }
        fill()
        let target = PopupTarget(fill)
        popup.target = target
        popup.action = #selector(PopupTarget.changed)
        while true {
            let alert = NSAlert()
            alert.messageText = "Set LaunchBox Page"
            alert.informativeText = "RecompDock gets box art, logos and backgrounds from LaunchBox, and cuts the main "
                + "character out of them for the widget's large art. Find the game on LaunchBox (pick its "
                + "Nintendo Switch 2 page when there is one), copy the page's address and paste it here. "
                + "Leave the box empty and save to go back to finding art without LaunchBox."
            alert.accessoryView = stack
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Open LaunchBox…")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            NSApp.activate(ignoringOtherApps: true)
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                let g = games[max(0, popup.indexOfSelectedItem)]
                let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    setChosen(g.id, nil)
                } else if let n = parseNumber(text) {
                    setChosen(g.id, n)
                } else {
                    let bad = NSAlert()
                    bad.messageText = "That isn't a LaunchBox game page"
                    bad.informativeText = "The address should look like gamesdb.launchbox-app.com/games/details/433402-…"
                    bad.runModal()
                    continue
                }
                ArtFetcher.shared.lookUpAgain(g.id)
                withExtendedLifetime(target) {}
                return
            case .alertSecondButtonReturn:
                NSWorkspace.shared.open(site)   // then show the window again for the paste
            default:
                withExtendedLifetime(target) {}
                return
            }
        }
    }

    private final class PopupTarget: NSObject {
        let onChange: () -> Void
        init(_ f: @escaping () -> Void) { onChange = f }
        @objc func changed() { onChange() }
    }
}
