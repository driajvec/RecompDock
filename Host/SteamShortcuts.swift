import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import UserNotifications

// MARK: - Binary VDF (Steam's shortcuts.vdf format)

/// One value in a binary VDF file. Anything RecompDock doesn't change is kept byte for byte.
indirect enum VDF: Equatable {
    case object([VDFItem])
    case string(String)
    case bytes([UInt8])          // a string that isn't valid UTF-8, kept as it was
    case int32(Int32)
    case raw(UInt8, [UInt8])     // other fixed-size types (float, pointer, colour, 64-bit ints)

    struct BadFile: Error {}

    static func parse(_ data: Data) throws -> [VDFItem] {
        var p = Parser(d: [UInt8](data))
        return try p.object(top: true)
    }

    static func encode(_ root: [VDFItem]) -> Data {
        var out: [UInt8] = []
        write(root, into: &out)
        out.append(0x08)
        return Data(out)
    }

    private static func write(_ items: [VDFItem], into out: inout [UInt8]) {
        for item in items {
            switch item.value {
            case .object(let inner):
                out.append(0x00); cstring(item.key, &out)
                write(inner, into: &out)
                out.append(0x08)
            case .string(let s):
                out.append(0x01); cstring(item.key, &out); cstring(s, &out)
            case .bytes(let b):
                out.append(0x01); cstring(item.key, &out); out += b; out.append(0)
            case .int32(let n):
                out.append(0x02); cstring(item.key, &out)
                let u = UInt32(bitPattern: n)
                out += [UInt8(u & 0xFF), UInt8((u >> 8) & 0xFF), UInt8((u >> 16) & 0xFF), UInt8(u >> 24)]
            case .raw(let type, let b):
                out.append(type); cstring(item.key, &out); out += b
            }
        }
    }

    private static func cstring(_ s: String, _ out: inout [UInt8]) {
        out += Array(s.utf8)
        out.append(0)
    }

    private struct Parser {
        let d: [UInt8]
        var i = 0

        mutating func byte() throws -> UInt8 {
            guard i < d.count else { throw BadFile() }
            let b = d[i]
            i += 1
            return b
        }

        mutating func cstring() throws -> [UInt8] {
            guard i <= d.count, let end = d[i...].firstIndex(of: 0) else { throw BadFile() }
            let s = Array(d[i..<end])
            i = end + 1
            return s
        }

        mutating func take(_ n: Int) throws -> [UInt8] {
            guard i + n <= d.count else { throw BadFile() }
            let b = Array(d[i..<(i + n)])
            i += n
            return b
        }

        mutating func object(top: Bool = false) throws -> [VDFItem] {
            var out: [VDFItem] = []
            while true {
                if top && i >= d.count { return out }
                let type = try byte()
                if type == 0x08 { return out }
                let keyBytes = try cstring()
                guard let key = String(bytes: keyBytes, encoding: .utf8) else { throw BadFile() }
                let value: VDF
                switch type {
                case 0x00:
                    let inner = try object()
                    value = .object(inner)
                case 0x01:
                    let b = try cstring()
                    if let s = String(bytes: b, encoding: .utf8) { value = .string(s) } else { value = .bytes(b) }
                case 0x02:
                    let b = try take(4)
                    let u = UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
                    value = .int32(Int32(bitPattern: u))
                case 0x03, 0x04, 0x06:
                    let b = try take(4)
                    value = .raw(type, b)
                case 0x07, 0x0A:
                    let b = try take(8)
                    value = .raw(type, b)
                default:
                    throw BadFile()
                }
                out.append(VDFItem(key: key, value: value))
            }
        }
    }
}

struct VDFItem: Equatable {
    var key: String
    var value: VDF
}

/// An object's fields, looked up without regard to case (older Steam wrote "appname" and "exe").
struct VDFFields {
    var items: [VDFItem]

    func index(_ key: String) -> Int? {
        items.firstIndex { $0.key.caseInsensitiveCompare(key) == .orderedSame }
    }

    func string(_ key: String) -> String? {
        guard let i = index(key), case .string(let s) = items[i].value else { return nil }
        return s
    }

    func int(_ key: String) -> Int32? {
        guard let i = index(key), case .int32(let n) = items[i].value else { return nil }
        return n
    }

    mutating func set(_ key: String, _ value: VDF) {
        if let i = index(key) { items[i].value = value } else { items.append(VDFItem(key: key, value: value)) }
    }
}

// MARK: - Where Steam keeps things

enum SteamPaths {
    static let bundleID = "com.valvesoftware.steam"

    static var root: URL {
        URL(fileURLWithPath: DockPaths.realHome + "/Library/Application Support/Steam", isDirectory: true)
    }
    static var userdata: URL { root.appendingPathComponent("userdata", isDirectory: true) }

    /// Every Steam account that has signed in on this Mac (folders named by account number).
    static func accounts() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: userdata.path)) ?? []
        return items.filter { !$0.isEmpty && $0 != "0" && $0.allSatisfy { $0.isASCII && $0.isNumber } }.sorted()
    }

    static var installed: Bool { !accounts().isEmpty }

    static var running: Bool {
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: { !$0.isTerminated }) {
            return true
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-x", "steam_osx"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    static var backups: URL { DockPaths.supportDir.appendingPathComponent("steam-backups", isDirectory: true) }
}

// MARK: - What gets written

/// One game as Steam will get it, with the artwork RecompDock has chosen for it.
struct SteamGame {
    var title: String
    var appPath: String
    var iconPath: String?
    var boxPath: String?           // portrait cover
    var logoPath: String?          // transparent logo (the widget's cut-out)
    var backgroundPath: String?    // wide background, when RecompDock has one

    init(_ g: DockGame) {
        title = g.title
        appPath = g.appPath
        iconPath = g.iconPath
        boxPath = g.boxPath
        logoPath = g.logoPath
        backgroundPath = g.backgroundPath
    }
}

struct SteamError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

/// Writes non-Steam game shortcuts and their artwork for every Steam account on this Mac.
/// Only ever called while Steam is closed: Steam reads shortcuts.vdf when it starts and writes
/// its own copy back when it quits, so a change made while it runs would be lost.
enum SteamExport {
    struct Outcome {
        var added = 0
        var updated = 0
        var accounts = 0
        var problems: [String] = []
    }

    static func apply(_ games: [SteamGame]) -> Outcome {
        var o = Outcome()
        for account in SteamPaths.accounts() {
            do {
                let r = try apply(games, account: account)
                o.added += r.added
                o.updated += r.updated
                o.accounts += 1
            } catch {
                o.problems.append("Steam account \(account): \(error.localizedDescription)")
            }
        }
        return o
    }

    static func apply(_ games: [SteamGame], account: String) throws -> (added: Int, updated: Int) {
        let fm = FileManager.default
        let config = SteamPaths.userdata.appendingPathComponent(account, isDirectory: true)
            .appendingPathComponent("config", isDirectory: true)
        let grid = config.appendingPathComponent("grid", isDirectory: true)
        try fm.createDirectory(at: grid, withIntermediateDirectories: true)
        let file = config.appendingPathComponent("shortcuts.vdf")
        let stamp = Compiler.stamp()
        let backupDir = SteamPaths.backups.appendingPathComponent(account, isDirectory: true)

        let oldData = try? Data(contentsOf: file)
        var root: [VDFItem] = []
        if let oldData, !oldData.isEmpty {
            do { root = try VDF.parse(oldData) } catch {
                throw SteamError("its shortcuts file is in a format RecompDock doesn't know, so it was left as it was.")
            }
        }

        var top = VDFFields(items: root)
        var list: [VDFFields] = []
        if let i = top.index("shortcuts"), case .object(let entries) = top.items[i].value {
            for e in entries { if case .object(let m) = e.value { list.append(VDFFields(items: m)) } }
        }

        var added = 0, updated = 0
        for g in games {
            let exe = "\"\(g.appPath)\""
            let folder = URL(fileURLWithPath: g.appPath).deletingLastPathComponent().path
            let startDir = "\"\(folder)/\""
            // The same game is never added twice: match by app path first, then by name.
            let existing = list.firstIndex { unquote($0.string("Exe")) == g.appPath }
                ?? list.firstIndex { ($0.string("AppName") ?? "").caseInsensitiveCompare(g.title) == .orderedSame }

            var e = existing.map { list[$0] } ?? VDFFields(items: [])
            let appid: UInt32 = e.int("appid").flatMap { $0 == 0 ? nil : UInt32(bitPattern: $0) }
                ?? (crc32(exe + g.title) | 0x8000_0000)
            let n = String(appid)

            let iconInSteam = writeArt(g, id: n, grid: grid, backupDir: backupDir.appendingPathComponent("grid-\(stamp)"))

            if existing == nil {
                e = VDFFields(items: [
                    VDFItem(key: "appid", value: .int32(Int32(bitPattern: appid))),
                    VDFItem(key: "AppName", value: .string(g.title)),
                    VDFItem(key: "Exe", value: .string(exe)),
                    VDFItem(key: "StartDir", value: .string(startDir)),
                    VDFItem(key: "icon", value: .string(iconInSteam ?? "")),
                    VDFItem(key: "ShortcutPath", value: .string("")),
                    VDFItem(key: "LaunchOptions", value: .string("")),
                    VDFItem(key: "IsHidden", value: .int32(0)),
                    VDFItem(key: "AllowDesktopConfig", value: .int32(1)),
                    VDFItem(key: "AllowOverlay", value: .int32(1)),
                    VDFItem(key: "OpenVR", value: .int32(0)),
                    VDFItem(key: "Devkit", value: .int32(0)),
                    VDFItem(key: "DevkitGameID", value: .string("")),
                    VDFItem(key: "DevkitOverrideAppID", value: .int32(0)),
                    VDFItem(key: "LastPlayTime", value: .int32(0)),
                    VDFItem(key: "FlatpakAppID", value: .string("")),
                    VDFItem(key: "tags", value: .object([VDFItem(key: "0", value: .string("RecompDock"))])),
                ])
                list.append(e)
                added += 1
            } else if let idx = existing {
                e.set("appid", .int32(Int32(bitPattern: appid)))
                e.set("AppName", .string(g.title))
                e.set("Exe", .string(exe))
                e.set("StartDir", .string(startDir))
                if let icon = iconInSteam { e.set("icon", .string(icon)) }
                list[idx] = e
                updated += 1
            }
        }

        let entries = list.enumerated().map { VDFItem(key: String($0.offset), value: .object($0.element.items)) }
        top.set("shortcuts", .object(entries))
        let newData = VDF.encode(top.items)
        if newData != oldData {
            if let oldData, !oldData.isEmpty {
                try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
                let copy = backupDir.appendingPathComponent("shortcuts-\(stamp).vdf")
                if !fm.fileExists(atPath: copy.path) { try oldData.write(to: copy) }
                prune(backupDir, keep: 20)
            }
            try newData.write(to: file, options: .atomic)
        }
        return (added, updated)
    }

    // MARK: Artwork

    /// Puts the game's art in Steam's grid folder under the shortcut's id:
    /// `<id>p` cover, `<id>` wide capsule, `<id>_hero` background, `<id>_logo` logo, `<id>_icon` icon.
    /// Art Steam already has for the game is moved to the backup folder before it's replaced.
    static func writeArt(_ g: SteamGame, id: String, grid: URL, backupDir: URL) -> String? {
        let box = load(g.boxPath), logo = load(g.logoPath), icon = load(g.iconPath), bg = load(g.backgroundPath)

        // Cover (600×900).
        if let p = g.boxPath, box != nil {
            copy(p, to: grid, base: "\(id)p", backupDir: backupDir)
        } else if let icon, let data = render(w: 600, h: 900, fill: icon, center: icon, scale: 0.6) {
            put(data, ext: "png", to: grid, base: "\(id)p", backupDir: backupDir)
        }

        // Wide capsule (920×430): the background or cover, softened, with the logo or cover on top.
        let wideFill = bg ?? box ?? icon
        let wideCenter = logo ?? box ?? icon
        if let wideFill, let data = render(w: 920, h: 430, fill: wideFill, center: wideCenter,
                                           scale: logo != nil ? 0.7 : 0.9, blurFill: bg == nil) {
            put(data, ext: "png", to: grid, base: id, backupDir: backupDir)
        }

        // Background (hero) behind the game's page.
        if let p = g.backgroundPath, bg != nil {
            copy(p, to: grid, base: "\(id)_hero", backupDir: backupDir)
        } else if let fill = box ?? icon, let data = render(w: 1920, h: 620, fill: fill, center: nil, scale: 0) {
            put(data, ext: "png", to: grid, base: "\(id)_hero", backupDir: backupDir)
        }

        // Logo over the background.
        if let p = g.logoPath, logo != nil {
            copy(p, to: grid, base: "\(id)_logo", backupDir: backupDir)
        }

        // Icon: the box art, fitted into a square over a softened copy of itself, so Steam's list
        // shows the same cover as the library. The app's own icon only when there's no box art.
        // Kept in Steam's own folder so it doesn't depend on RecompDock's.
        var iconPath: String?
        if let box, let data = render(w: 512, h: 512, fill: box, center: box, scale: 1.0) {
            iconPath = put(data, ext: "png", to: grid, base: "\(id)_icon", backupDir: backupDir)
        } else if let p = g.iconPath, icon != nil {
            iconPath = copy(p, to: grid, base: "\(id)_icon", backupDir: backupDir)
        }
        return iconPath
    }

    @discardableResult
    static func copy(_ path: String, to grid: URL, base: String, backupDir: URL) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        var ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        if !["png", "jpg", "jpeg"].contains(ext) {
            // Steam reads PNG and JPEG only, so anything else is converted.
            guard let img = load(path), let png = png(img) else { return nil }
            return put(png, ext: "png", to: grid, base: base, backupDir: backupDir)
        }
        if ext == "jpeg" { ext = "jpg" }
        return put(data, ext: ext, to: grid, base: base, backupDir: backupDir)
    }

    /// Writes one grid image, removing other copies with another extension. Returns its path.
    @discardableResult
    static func put(_ data: Data, ext: String, to grid: URL, base: String, backupDir: URL) -> String? {
        let fm = FileManager.default
        let dest = grid.appendingPathComponent("\(base).\(ext)")
        for other in ["png", "jpg", "jpeg"] {
            let u = grid.appendingPathComponent("\(base).\(other)")
            guard fm.fileExists(atPath: u.path) else { continue }
            if other == ext, (try? Data(contentsOf: u)) == data { return dest.path }   // unchanged
            // Earlier art (perhaps chosen by hand in Steam) is kept, not deleted.
            try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            let saved = backupDir.appendingPathComponent(u.lastPathComponent)
            if fm.fileExists(atPath: saved.path) { try? fm.removeItem(at: u) } else { try? fm.moveItem(at: u, to: saved) }
        }
        guard (try? data.write(to: dest, options: .atomic)) != nil else { return nil }
        return dest.path
    }

    static let ciContext = CIContext()

    static func load(_ path: String?) -> CGImage? {
        guard let path, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// Fills the canvas with `fill` (blurred and darkened unless `blurFill` is false) and centres `center` on it.
    static func render(w: Int, h: Int, fill: CGImage, center: CGImage?, scale: CGFloat, blurFill: Bool = true) -> Data? {
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
        ctx.fill(canvas)
        let back = blurFill ? (blur(fill) ?? fill) : fill
        ctx.draw(back, in: aspect(back, in: canvas, fill: true))
        if blurFill {
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.35))
            ctx.fill(canvas)
        }
        if let center {
            let area = canvas.insetBy(dx: canvas.width * (1 - scale) / 2, dy: canvas.height * (1 - scale) / 2)
            ctx.draw(center, in: aspect(center, in: area, fill: false))
        }
        guard let img = ctx.makeImage() else { return nil }
        return png(img)
    }

    static func aspect(_ img: CGImage, in rect: CGRect, fill: Bool) -> CGRect {
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        guard iw > 0, ih > 0 else { return rect }
        let s = fill ? max(rect.width / iw, rect.height / ih) : min(rect.width / iw, rect.height / ih)
        let w = iw * s, h = ih * s
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    static func blur(_ img: CGImage) -> CGImage? {
        let input = CIImage(cgImage: img)
        let sigma = Double(max(img.width, img.height)) / 25
        let out = input.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent)
        return ciContext.createCGImage(out, from: input.extent)
    }

    static func png(_ img: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    // MARK: Helpers

    static func unquote(_ s: String?) -> String {
        (s ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
    }

    /// Steam's id for a non-Steam shortcut: CRC-32 of the quoted path and the name, top bit set.
    static func crc32(_ s: String) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in s.utf8 {
            c ^= UInt32(b)
            for _ in 0..<8 { c = (c >> 1) ^ (0xEDB8_8320 & (0 &- (c & 1))) }
        }
        return ~c
    }

    static func prune(_ dir: URL, keep: Int) {
        let fm = FileManager.default
        let items = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        let shortcuts = items.filter { $0.lastPathComponent.hasPrefix("shortcuts-") }
        let grids = items.filter { $0.lastPathComponent.hasPrefix("grid-") }
        for u in shortcuts.dropFirst(keep) + grids.dropFirst(keep) { try? fm.removeItem(at: u) }
    }
}

// MARK: - Menu side

/// Adds the games to Steam, with nothing to set up. Steam has to be closed while its shortcuts
/// file changes, so RecompDock asks before restarting it, or waits until it's quit.
@MainActor
final class SteamSync: ObservableObject {
    static let shared = SteamSync()

    @Published private(set) var keepUpdated: Bool
    @Published private(set) var status: String?

    private static let keepKey = "steamKeepUpdated"
    private static let sigKey = "steamSyncedSignature"
    private var waitingForQuit = false
    private var working = false
    private var observer: NSObjectProtocol?

    private init() {
        keepUpdated = UserDefaults.standard.bool(forKey: Self.keepKey)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            guard id == SteamPaths.bundleID else { return }
            MainActor.assumeIsolated { SteamSync.shared.steamQuit() }
        }
    }

    /// The menu's Add Games to Steam.
    func addAll() {
        let games = GameLibrary.shared.games
        guard SteamPaths.installed else {
            alert("Steam isn't set up on this Mac", "Install Steam and sign in once, then choose Add Games to Steam again.")
            return
        }
        guard !games.isEmpty else {
            status = "No games to add to Steam yet"
            return
        }
        setKeepUpdated(true, sync: false)
        if !SteamPaths.running {
            export(games, thenOpenSteam: false)
            return
        }
        let a = NSAlert()
        a.messageText = "Restart Steam to add your games?"
        a.informativeText = "Steam only picks up new games when it starts. RecompDock will close Steam, add "
            + "\(games.count == 1 ? "1 game" : "\(games.count) games") with their artwork, and open Steam again. "
            + "Anything running in Steam will close."
        a.addButton(withTitle: "Restart Steam")
        a.addButton(withTitle: "When I Quit Steam")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn {
            restartAndExport()
        } else {
            waitingForQuit = true
            status = "Games will be added when you quit Steam"
        }
    }

    func setKeepUpdated(_ on: Bool, sync: Bool = true) {
        keepUpdated = on
        UserDefaults.standard.set(on, forKey: Self.keepKey)
        if !on {
            waitingForQuit = false
            status = nil
        } else if sync {
            gamesChanged(GameLibrary.shared.games)
        }
    }

    /// Called after every rescan. Once games have been added to Steam, new builds and new art
    /// follow on their own: straight away when Steam is closed, otherwise when it quits.
    func gamesChanged(_ games: [DockGame]) {
        guard keepUpdated, !working, !games.isEmpty, SteamPaths.installed else { return }
        guard Self.signature(games) != UserDefaults.standard.string(forKey: Self.sigKey) else { return }
        if SteamPaths.running {
            waitingForQuit = true
        } else {
            export(games, thenOpenSteam: false, quiet: true)
        }
    }

    private func steamQuit() {
        guard waitingForQuit, !working else { return }
        Task {
            guard await waitForSteamToQuit(seconds: 30) else { return }
            waitingForQuit = false
            export(GameLibrary.shared.games, thenOpenSteam: false)
        }
    }

    private func restartAndExport() {
        working = true
        status = "Closing Steam…"
        if let url = URL(string: "steam://exit") { NSWorkspace.shared.open(url) }
        Task {
            var closed = await waitForSteamToQuit(seconds: 45)
            if !closed {
                NSRunningApplication.runningApplications(withBundleIdentifier: SteamPaths.bundleID).forEach { $0.terminate() }
                closed = await waitForSteamToQuit(seconds: 20)
            }
            working = false
            guard closed else {
                waitingForQuit = true
                status = "Games will be added when you quit Steam"
                alert("Steam didn't close", "Your games will be added to Steam as soon as you quit it.")
                return
            }
            export(GameLibrary.shared.games, thenOpenSteam: true)
        }
    }

    private func waitForSteamToQuit(seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if !SteamPaths.running {
                // Give Steam a moment to finish writing its own files on the way out.
                try? await Task.sleep(for: .seconds(2))
                if !SteamPaths.running { return true }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return !SteamPaths.running
    }

    private func export(_ games: [DockGame], thenOpenSteam: Bool, quiet: Bool = false) {
        guard !games.isEmpty else { return }
        working = true
        status = "Adding games to Steam…"
        let list = games.map(SteamGame.init)
        let sig = Self.signature(games)
        Task.detached(priority: .userInitiated) {
            // Last check: never write while Steam is open.
            let outcome: SteamExport.Outcome? = SteamPaths.running ? nil : SteamExport.apply(list)
            await MainActor.run { SteamSync.shared.finish(outcome, sig: sig, openSteam: thenOpenSteam, quiet: quiet) }
        }
    }

    private func finish(_ outcome: SteamExport.Outcome?, sig: String, openSteam: Bool, quiet: Bool) {
        working = false
        guard let o = outcome else {
            waitingForQuit = true
            status = "Games will be added when you quit Steam"
            return
        }
        if o.problems.isEmpty && o.accounts > 0 {
            UserDefaults.standard.set(sig, forKey: Self.sigKey)
        }
        if o.accounts > 0 {
            var parts: [String] = []
            if o.added > 0 { parts.append("\(o.added) added") }
            if o.updated > 0 { parts.append("\(o.updated) updated") }
            status = "Steam: " + (parts.isEmpty ? "up to date" : parts.joined(separator: ", "))
            if !quiet || o.added > 0 {
                let where_ = o.accounts > 1 ? " for \(o.accounts) Steam accounts" : ""
                notify("Your games are in Steam", "\(parts.isEmpty ? "Everything was already there" : parts.joined(separator: ", ").capitalizedFirst)\(where_), with their artwork.")
            }
        }
        if !o.problems.isEmpty {
            alert("Some games couldn't be added to Steam", o.problems.joined(separator: "\n"))
        }
        if openSteam, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: SteamPaths.bundleID) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in }
        }
    }

    /// Changes when a game, its app path or any of its art changes.
    static func signature(_ games: [DockGame]) -> String {
        func stamp(_ p: String?) -> String {
            guard let p, let d = (try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date else { return "" }
            return p + "@" + String(Int(d.timeIntervalSince1970))
        }
        return games.map { g in
            [g.id, g.title, g.appPath, stamp(g.iconPath), stamp(g.boxPath), stamp(g.logoPath), stamp(g.heroPath),
             stamp(g.backgroundPath)]
                .joined(separator: "|")
        }.sorted().joined(separator: "\n")
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        _ = a.runModal()
    }

    private func notify(_ title: String, _ body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
