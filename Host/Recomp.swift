import AppKit
import UserNotifications

// MARK: - Settings

/// How RecompDock builds a game from a .nup, read from `recomp.json` in the settings folder.
/// RecompDock doesn't ship a recompiler; it runs the one you already use.
struct RecompSettings: Codable {
    /// Where your .nup files are. Default: ~/Games/Game Files
    var gameFilesFolder: String?
    /// Shell command (run with zsh -l) that builds one game. Placeholders, each passed already quoted:
    /// {nup} the .nup file, {name} its name without extension, {out} an empty folder the finished .app
    /// must end up in, {work} a scratch folder for temporary files, {tool} the toolFolder below.
    var buildCommand: String?
    /// A local copy of the recomp tool. If it is a git checkout, each build records the tool's commit,
    /// and Check for update compares against it.
    var toolFolder: String?
    /// The tool's GitHub repo ("owner/name"), used by Check for update when toolFolder isn't a git checkout.
    var updateRepo: String?
    /// Branch to compare against. Default: the checkout's upstream, or "main".
    var updateBranch: String?
    /// Where scratch folders go. Default: ~/Games/Build
    var buildFolder: String?
    /// Your prod.keys, which Switch (not Switch 2) games need. Optional: RecompDock looks in the usual
    /// places by itself (the game files folder, ~/.switch, emulator folders, ~/Games).
    var keysFile: String?

    static var url: URL { DockPaths.supportDir.appendingPathComponent("recomp.json") }

    static func load() -> RecompSettings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(RecompSettings.self, from: data) else { return RecompSettings() }
        return s
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return s
    }
    var repo: String? { Self.nonEmpty(updateRepo) }
    var branch: String? { Self.nonEmpty(updateBranch) }

    var gameFilesURL: URL {
        URL(fileURLWithPath: Self.nonEmpty(gameFilesFolder).map(DockPaths.resolve) ?? DockPaths.realHome + "/Games/Game Files",
            isDirectory: true)
    }
    var buildURL: URL {
        URL(fileURLWithPath: Self.nonEmpty(buildFolder).map(DockPaths.resolve) ?? DockPaths.realHome + "/Games/Build", isDirectory: true)
    }
    var toolURL: URL? { Self.nonEmpty(toolFolder).map { URL(fileURLWithPath: DockPaths.resolve($0), isDirectory: true) } }
    /// prod.keys for Switch games: keysFile if set, else the first one found in the usual places.
    func keysURL(near game: URL? = nil) -> URL? {
        let h = DockPaths.realHome
        let support = h + "/Library/Application Support"
        var paths: [String] = []
        if let k = Self.nonEmpty(keysFile) { paths.append(DockPaths.resolve(k)) }
        if let game {
            let isDir = (try? game.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            let dir = isDir ? game : game.deletingLastPathComponent()
            paths.append(dir.appendingPathComponent("prod.keys").path)
        }
        paths += [gameFilesURL.appendingPathComponent("prod.keys").path,
                  gameFilesURL.appendingPathComponent("keys/prod.keys").path]
        if let t = toolURL { paths += [t.appendingPathComponent("prod.keys").path, t.appendingPathComponent("keys/prod.keys").path] }
        paths += [h + "/.switch/prod.keys",
                  support + "/Ryujinx/system/prod.keys",
                  support + "/yuzu/keys/prod.keys", support + "/eden/keys/prod.keys",
                  support + "/citron/keys/prod.keys", support + "/sudachi/keys/prod.keys",
                  support + "/suyu/keys/prod.keys", support + "/torzu/keys/prod.keys",
                  h + "/Games/prod.keys", h + "/Games/keys/prod.keys", h + "/keys/prod.keys",
                  h + "/Documents/prod.keys", h + "/Downloads/prod.keys"]
        return paths.first { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    var toolIsGit: Bool {
        guard let t = toolURL else { return false }
        return FileManager.default.fileExists(atPath: t.appendingPathComponent(".git").path)
    }
}

/// What RecompDock knows about a build it made, kept in `builds.json`.
struct BuildRecord: Codable {
    var appPath: String
    var nupPath: String
    var toolCommit: String?
    var toolCommitDate: Date?
    var builtAt: Date
    /// "switch2" or "switch": the system of the files it was built from.
    var system: String? = nil
}

enum BuildRecords {
    static var url: URL { DockPaths.supportDir.appendingPathComponent("builds.json") }

    static func load() -> [BuildRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([BuildRecord].self, from: data)) ?? []
    }

    static func add(_ r: BuildRecord) {
        var all = load().filter { $0.appPath != r.appPath }
        all.append(r)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: DockPaths.supportDir, withIntermediateDirectories: true)
        try? enc.encode(all).write(to: url, options: .atomic)
    }

    static func latest(for appPath: String) -> BuildRecord? {
        load().filter { $0.appPath == appPath }.max { $0.builtAt < $1.builtAt }
    }
}

// MARK: - Shell helper

enum Shell {
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Runs a command with a login zsh (so Homebrew tools are on PATH) and returns its exit code and output.
    /// Blocks, so call it off the main thread.
    @discardableResult
    static func run(_ command: String, in dir: URL? = nil, log: FileHandle? = nil) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", command]
        if let dir { p.currentDirectoryURL = dir }
        let pipe = Pipe()
        if let log {
            p.standardOutput = log
            p.standardError = log
        } else {
            p.standardOutput = pipe
            p.standardError = pipe
        }
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        var out = ""
        if log == nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            out = String(decoding: data, as: UTF8.self)
        }
        p.waitUntilExit()
        return (p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func gitHead(_ tool: URL) -> (commit: String, date: Date?)? {
        let r = run("git rev-parse HEAD && git log -1 --format=%cI HEAD", in: tool)
        guard r.status == 0 else { return nil }
        let lines = r.output.split(separator: "\n").map(String.init)
        guard let sha = lines.first, !sha.isEmpty else { return nil }
        return (sha, lines.count > 1 ? ISO8601DateFormatter().date(from: lines[1]) : nil)
    }
}

// MARK: - What can be built

/// One game in the game files folder that can be built: a Switch 2 .nup (or a folder holding one), a folder of
/// Switch .nsp/.xci files, or loose Switch files in the folder itself, grouped by title ID (base, update and DLC).
struct BuildInput: Hashable, Identifiable {
    var name: String
    /// The .nup or folder, or for loose Switch files the base game's file.
    var url: URL
    var system: GameSystem
    /// Loose Switch files built together; empty for a .nup or a folder.
    var files: [URL] = []

    var id: String { url.path }
    func matches(_ u: URL) -> Bool {
        let p = u.standardizedFileURL.path
        return p == url.standardizedFileURL.path || files.contains { $0.path == p }
    }

    static let packageExtensions: Set<String> = ["nsp", "xci", "nsz", "xcz"]

    /// Everything buildable in a folder, sorted by name.
    static func find(in folder: URL) -> [BuildInput] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        var found: [BuildInput] = []
        var loose: [URL] = []
        for item in items {
            let ext = item.pathExtension.lowercased()
            if ext == "nup" {
                found.append(BuildInput(name: item.deletingPathExtension().lastPathComponent, url: item, system: .switch2))
            } else if packageExtensions.contains(ext) {
                loose.append(item.standardizedFileURL)
            } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true, ext != "app" {
                let inner = ((try? fm.contentsOfDirectory(atPath: item.path)) ?? []).map { ($0 as NSString).pathExtension.lowercased() }
                if inner.contains("nup") {
                    found.append(BuildInput(name: item.lastPathComponent, url: item, system: .switch2))
                } else if inner.contains(where: packageExtensions.contains) {
                    found.append(BuildInput(name: item.lastPathComponent, url: item, system: .switch1))
                }
            }
        }
        // Loose Switch files: one game per title ID family. A file whose name has no [title ID] is a game of its own.
        var groups: [String: [URL]] = [:]
        for f in loose {
            let key = titleID(f).map { String($0 & ~UInt64(0x1FFF), radix: 16) } ?? f.path
            groups[key, default: []].append(f)
        }
        for files in groups.values {
            let sorted = files.sorted { (titleID($0) ?? .max, $0.lastPathComponent) < (titleID($1) ?? .max, $1.lastPathComponent) }
            found.append(BuildInput(name: cleanName(sorted[0]), url: sorted[0], system: .switch1, files: sorted))
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The title ID in a file name such as "Game [010015100B514000][v0].nsp".
    static func titleID(_ url: URL) -> UInt64? {
        let n = url.lastPathComponent
        guard let r = n.range(of: #"\[[0-9A-Fa-f]{16}\]"#, options: .regularExpression) else { return nil }
        return UInt64(n[r].dropFirst().dropLast(), radix: 16)
    }

    /// "Super Mario Bros. Wonder [010015100B514000][v0]" → "Super Mario Bros. Wonder"
    static func cleanName(_ url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        let clean = stem.replacingOccurrences(of: #"\s*[\[\(][^\]\)]*[\]\)]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? stem : clean
    }
}

// MARK: - Compiler

/// Builds games from .nup files one at a time, with nothing to answer along the way.
@MainActor
final class Compiler: ObservableObject {
    static let shared = Compiler()

    @Published private(set) var inputs: [BuildInput] = []
    @Published private(set) var current: String?        // name of the game being built
    @Published private(set) var queue: [BuildInput] = []
    @Published private(set) var lastResult: String?
    @Published private(set) var lastLog: URL?
    /// Why a game in the list can't build yet (an incomplete .nup), by input id.
    @Published private(set) var incomplete: [String: String] = [:]
    @Published fileprivate(set) var phase: String?       // a setup step running before the build itself

    private var startedAt: Date?

    var logsDir: URL {
        URL(fileURLWithPath: DockPaths.realHome + "/Library/Logs/RecompDock", isDirectory: true)
    }

    func refresh() {
        inputs = BuildInput.find(in: RecompSettings.load().gameFilesURL)
        var bad: [String: String] = [:]
        for i in inputs { if let why = Self.incompleteInput(i) { bad[i.id] = why } }
        incomplete = bad
    }

    /// The game a file or folder belongs to (a rebuild passes the path it was built from).
    func input(for url: URL) -> BuildInput? {
        if let i = inputs.first(where: { $0.matches(url) }) { return i }
        refresh()
        return inputs.first { $0.matches(url) }
    }

    var statusLine: String? {
        if let current {
            let mins = startedAt.map { Int(Date().timeIntervalSince($0) / 60) } ?? 0
            let more = queue.isEmpty ? "" : ", \(queue.count) waiting"
            if let phase { return "Building \(current): \(phase)…\(more)" }
            return "Building \(current)… \(mins) min\(more)"
        }
        return lastResult
    }

    /// A rebuild names the file or folder a game was built from.
    func compile(_ url: URL, updateToolFirst: Bool = true) {
        guard let input = input(for: url) else {
            lastResult = "\(url.deletingPathExtension().lastPathComponent) isn't in your game files folder any more."
            return
        }
        compile(input, updateToolFirst: updateToolFirst)
    }

    /// Picking a game from the menu lands here; the build starts straight away (or after the one running).
    /// The recomp tool is brought up to date first (nxnative fixes build problems almost daily); a copy with
    /// your own changes is left as it is.
    func compile(_ input: BuildInput, updateToolFirst: Bool = true) {
        let settings = RecompSettings.load()
        guard let cmd = settings.buildCommand, !cmd.isEmpty else {
            writeStarterSettings()
            lastResult = "Set buildCommand in recomp.json first (opened in the settings folder)."
            NSWorkspace.shared.activateFileViewerSelecting([RecompSettings.url])
            return
        }
        var problem = Self.incompleteInput(input)
        // Switch games (not Switch 2) need prod.keys. RecompDock finds it by itself in the usual places;
        // only when there is none anywhere does it ask for one.
        if problem == nil, input.system == .switch1, Self.takesKeys(cmd), !Self.hasKeysArgument(cmd),
           settings.keysURL(near: input.url) == nil {
            problem = "Switch games need your prod.keys. Put it in \(DockPaths.display(settings.gameFilesURL.path)) and pick the game again."
            NSWorkspace.shared.open(settings.gameFilesURL)
        }
        if let problem {
            lastResult = problem
            writeNote("\(input.name) can't be built yet.\n\n\(problem)\n\nNothing was built and nothing was changed.", name: input.name)
            notify("\(input.name) can't be built yet", problem)
            if current == nil, !queue.isEmpty { compile(queue.removeFirst()) }
            return
        }
        if current == nil {
            makeRoomThenStart(input, settings: settings, updateToolFirst: updateToolFirst)
        } else if !queue.contains(input) {
            queue.append(input)
        }
    }

    /// The command runs nxnative's packing script, or has a {keys} placeholder.
    nonisolated static func takesKeys(_ cmd: String) -> Bool {
        cmd.contains("build_ipa_from_nsp.py") || cmd.contains("{keys}")
    }

    /// The command already names prod.keys itself.
    nonisolated static func hasKeysArgument(_ cmd: String) -> Bool {
        !cmd.contains("{keys}") && cmd.range(of: #"(^|\s)(-k|--keys)(\s|=)"#, options: .regularExpression) != nil
    }

    /// Checks there's room for the build first (nxnative needs about twice the game's size plus 10 GB).
    /// When there isn't, it clears build leftovers that are safe to lose, and only if that's still not
    /// enough does it stop, saying how much to free, before anything is written.
    private func makeRoomThenStart(_ input: BuildInput, settings: RecompSettings, updateToolFirst: Bool) {
        let volume = settings.buildURL
        let resuming = FileManager.default.fileExists(atPath: Self.keptWork(for: input.name, in: volume).path)
        let need = resuming ? 10 * DiskSpace.gigabyte : DiskSpace.needed(for: input)
        guard let free = DiskSpace.free(at: volume), free < need else {
            start(input, settings: settings, updateToolFirst: updateToolFirst)
            return
        }
        current = input.name
        phase = "making room on the disk"
        let gameFiles = settings.gameFilesURL
        let gameRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier?.lowercased().hasPrefix("org.nxnative.") == true
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let cleared = DiskSpace.clearLeftovers(buildRoot: volume, gameFiles: gameFiles, gameRunning: gameRunning)
            let now = DiskSpace.free(at: volume) ?? free
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let c = Compiler.shared
                    c.current = nil
                    c.phase = nil
                    if now >= need {
                        c.start(input, settings: settings, updateToolFirst: updateToolFirst,
                                notes: cleared.isEmpty ? [] : ["Made room first: " + cleared.joined(separator: "; ")])
                        return
                    }
                    let gb = DiskSpace.gb
                    let problem = "\(input.name) needs about \(gb(need)) GB free to build, and your Mac has \(gb(now)) GB. "
                        + "Free up about \(gb(need - now)) GB, then pick it again."
                        + (cleared.isEmpty ? "" : " (RecompDock already cleared \(cleared.joined(separator: "; ")).)")
                    c.lastResult = problem
                    c.writeNote("\(input.name) can't be built yet.\n\n\(problem)\n\nNothing was built and nothing was changed.", name: input.name)
                    c.notify("Not enough disk space for \(input.name)", problem)
                    if !c.queue.isEmpty { c.compile(c.queue.removeFirst()) }
                }
            }
        }
    }

    private func start(_ input: BuildInput, settings: RecompSettings, updateToolFirst: Bool, notes startNotes: [String] = []) {
        let fm = FileManager.default
        let name = input.name
        let nup = input.url
        let stamp = Self.stamp()
        let work = settings.buildURL.appendingPathComponent("\(Self.safe(name))-\(stamp)", isDirectory: true)
        let out = work.appendingPathComponent("output", isDirectory: true)
        // The recomp tool's work folder (unpacked game files, rewritten code, shader caches) is kept per game
        // until a build of it succeeds, so a build that stops near the end picks up where it stopped.
        let scratch = Self.keptWork(for: name, in: settings.buildURL)
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        fm.createFile(atPath: scratch.appendingPathComponent(Self.keepMarker).path, contents: Data(nup.path.utf8))
        let resuming = ((try? fm.contentsOfDirectory(atPath: scratch.path)) ?? []).contains { !$0.hasPrefix(".") }
        // nxnative takes one folder per Switch game. Loose files are linked into one (no copying, nothing moved);
        // the links go when the temporary folder does.
        var gameArg = nup
        var linkedDir: URL?
        if !input.files.isEmpty {
            let dir = work.appendingPathComponent("input", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for f in input.files {
                let dest = dir.appendingPathComponent(f.lastPathComponent)
                if (try? fm.linkItem(at: f, to: dest)) == nil { try? fm.createSymbolicLink(at: dest, withDestinationURL: f) }
            }
            gameArg = dir
            linkedDir = dir
        }
        let keys = input.system == .switch1 ? settings.keysURL(near: input.url) : nil
        // Marks the folder as RecompDock's, so leftovers can be cleaned up safely later.
        fm.createFile(atPath: work.appendingPathComponent(Self.marker).path, contents: Data(nup.path.utf8))
        try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let logURL = logsDir.appendingPathComponent("\(Self.safe(name))-\(stamp).log")
        fm.createFile(atPath: logURL.path, contents: nil)

        current = name
        phase = nil
        startedAt = Date()
        lastLog = logURL
        lastResult = nil

        let tool = settings.toolURL
        let toolIsGit = settings.toolIsGit
        let branch = settings.branch ?? "main"
        let template = settings.buildCommand ?? ""
        var withKeys = template
            .replacingOccurrences(of: "{nup}", with: Shell.quote(gameArg.path))
            .replacingOccurrences(of: "{keys}", with: Shell.quote(keys?.path ?? ""))
            .replacingOccurrences(of: "{name}", with: Shell.quote(name))
            .replacingOccurrences(of: "{out}", with: Shell.quote(out.path))
            .replacingOccurrences(of: "{work}", with: Shell.quote(scratch.path))
            .replacingOccurrences(of: "{tool}", with: Shell.quote(tool?.path ?? ""))
        // nxnative stops when the Mac's Metal compiler isn't the one it was tested with. Building anyway is
        // what you'd choose almost every time, so RecompDock asks for it unless the command already does.
        let usesNxnative = withKeys.contains("build_ipa_from_nsp.py")
        // A Switch game also needs prod.keys; nxnative takes it as -k.
        if usesNxnative, let keys, !template.contains("{keys}"), !Self.hasKeysArgument(template) {
            withKeys = withKeys.replacingOccurrences(
                of: #"build_ipa_from_nsp\.py(?=\s|$)"#,
                with: NSRegularExpression.escapedTemplate(for: "build_ipa_from_nsp.py -k " + Shell.quote(keys.path)),
                options: .regularExpression)
        }
        let plainCommand = withKeys
        let command = usesNxnative && !plainCommand.contains("--allow-other-metal")
            ? plainCommand.replacingOccurrences(of: #"build_ipa_from_nsp\.py(?=\s|$)"#,
                                                with: "build_ipa_from_nsp.py --allow-other-metal",
                                                options: .regularExpression)
            : plainCommand
        let gamesFolder = GameLibrary.shared.gamesFolder
        let linked = linkedDir

        // A build can take a long time, so it runs on its own background thread.
        DispatchQueue.global(qos: .utility).async {
            let log = try? FileHandle(forWritingTo: logURL)
            func note(_ s: String) { log?.write(Data("[RecompDock] \(s)\n".utf8)) }
            var notes: [String] = startNotes
            for n in startNotes { note(n) }

            if updateToolFirst, toolIsGit, let tool {
                Compiler.setPhase("updating the recomp tool")
                note("Updating the recomp tool in \(tool.path) to origin/\(branch)")
                switch Compiler.updateTool(tool, branch: branch, log: log) {
                case .updated: note("Recomp tool updated.")
                case .localChanges:
                    note("The recomp tool has local changes, so it was left as it is.")
                    notes.append("The recomp tool has your own changes in it, so it wasn't updated.")
                case .failed:
                    note("Couldn't update the recomp tool; building with it as it is.")
                    notes.append("The recomp tool couldn't be updated, so this build used it as it was.")
                }
            }

            // The Metal compiler is a separate download since Xcode 26. Get it now if it's missing.
            var metal = Compiler.metalVersion()
            if usesNxnative, metal == nil {
                Compiler.setPhase("downloading the Metal Toolchain")
                note("The Metal compiler doesn't run, so RecompDock is downloading the Metal Toolchain.")
                if Compiler.downloadMetalToolchain(log: log) { metal = Compiler.metalVersion() }
            }
            let tested = tool.flatMap(Compiler.testedMetal)
            let otherMetal = usesNxnative && metal != nil && tested != nil && metal != tested
            note("Game: \(input.system.label), from \(nup.path)" + (input.files.count > 1 ? " and \(input.files.count - 1) more file(s)" : ""))
            if let keys { note("prod.keys: \(keys.path)") }
            if let metal { note("Metal compiler: \(metal)" + (tested.map { ", nxnative tested with \($0)" } ?? "")) }

            var head = toolIsGit ? tool.flatMap(Shell.gitHead) : nil
            if let head { note("Recomp tool at \(head.commit)") }
            if resuming { note("Using the work folder kept from the last try (\(scratch.path)), so finished steps aren't done again.") }

            // Keeps the tool's work folder (its caches make a retry quick); only a half-made app is cleared.
            func freshScratch() {
                for a in ((try? FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)) ?? [])
                where a.pathExtension == "app" { try? FileManager.default.removeItem(at: a) }
            }
            freshScratch()
            func build(_ cmd: String) -> Int32 {
                Compiler.setPhase(nil)
                note("Building \(nup.lastPathComponent)")
                note("$ \(cmd)")
                let r = Shell.run(cmd, in: tool ?? scratch, log: log)
                note("Build finished with exit code \(r.status)")
                return r.status
            }
            var used = command
            var status = build(used)

            // An older nxnative copy that doesn't know --allow-other-metal: build again without it.
            if status != 0, command != plainCommand,
               Compiler.logTail(logURL).contains("unrecognized arguments: --allow-other-metal") {
                note("This copy of nxnative doesn't take --allow-other-metal; building without it.")
                freshScratch()
                used = plainCommand
                status = build(used)
            }

            // A toolchain that went missing or broke mid-way: fetch it and try once more.
            if status != 0, usesNxnative, Compiler.logMentionsMissingMetal(logURL) {
                Compiler.setPhase("downloading the Metal Toolchain")
                note("The build needs the Metal Toolchain; downloading it and building again.")
                if Compiler.downloadMetalToolchain(log: log) {
                    freshScratch()
                    status = build(used)
                }
            }

            // The recomp tool itself may be what failed (an older copy missing a fix or a game's profile).
            // If a newer version is out, update to it and build once more.
            if status != 0, Compiler.ranOutOfSpace(logURL) {
                note("The Mac ran out of disk space; no point updating the recomp tool or building again.")
            } else if status != 0, !updateToolFirst, toolIsGit, let tool {
                Compiler.setPhase("updating the recomp tool")
                note("The build failed; updating the recomp tool to origin/\(branch) and building again.")
                if Compiler.updateTool(tool, branch: branch, log: log) == .updated,
                   let newHead = Shell.gitHead(tool), newHead.commit != head?.commit {
                    note("Recomp tool now at \(newHead.commit)")
                    head = newHead
                    freshScratch()
                    status = build(used)
                    if status == 0 { notes.append("The recomp tool was out of date, so RecompDock updated it and built again.") }
                } else {
                    note("No newer recomp tool to try.")
                }
            }

            // Find the finished app and move it into the games folder. An older app with the same name
            // goes to the Trash (not deleted), so the new build takes its place and the old one can be put back.
            var installed: URL?
            if status == 0, let app = Compiler.findApp(in: out) ?? Compiler.topApp(in: scratch)
                ?? linked.flatMap(Compiler.findApp) {
                installed = Compiler.installApp(app, into: gamesFolder, stamp: stamp, note: note)
            } else if status == 0 {
                note("The build command finished but left no .app in {out} or {work}.")
            }
            if installed != nil, otherMetal {
                notes.append("Built with a newer Metal compiler than nxnative was tested with, so small graphics glitches are possible.")
            }

            // The temporary folder RecompDock made is always removed; the log stays in ~/Library/Logs/RecompDock.
            // The .nup is never touched.
            let reason = installed == nil ? Compiler.failureReason(logURL) : nil
            try? FileManager.default.removeItem(at: work)
            note("Removed temporary build folder \(work.path)")
            if installed != nil {
                try? FileManager.default.removeItem(at: scratch)
            } else {
                note("Kept the recomp tool's work folder \(scratch.path), so the next build of \(name) starts where this one stopped.")
            }
            try? log?.close()

            let record = installed.map {
                BuildRecord(appPath: $0.path, nupPath: nup.path, toolCommit: head?.commit,
                            toolCommitDate: head?.date, builtAt: Date(), system: input.system.rawValue)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Compiler.shared.finish(name: name, installed: installed, record: record,
                                           notes: notes, reason: reason)
                }
            }
        }
    }

    private func finish(name: String, installed: URL?, record: BuildRecord?, notes: [String], reason: String?) {
        if let record { BuildRecords.add(record) }
        let mins = startedAt.map { max(1, Int(Date().timeIntervalSince($0) / 60)) } ?? 0
        let extra = notes.isEmpty ? "" : " " + notes.joined(separator: " ")
        if let installed {
            lastResult = "Built \(name) in \(mins) min." + extra
            notify("\(name) is ready", "Built in \(mins) min as \(installed.deletingPathExtension().lastPathComponent)." + extra)
        } else {
            let why = reason.map { " \($0)" } ?? ""
            lastResult = "\(name) didn't build.\(why) See the log."
            notify("\(name) didn't build", (reason ?? "") + " The log is in ~/Library/Logs/RecompDock." + extra)
        }
        current = nil
        phase = nil
        startedAt = nil
        GameLibrary.shared.rescan()
        if !queue.isEmpty {
            let next = queue.removeFirst()
            compile(next)
        }
    }

    // MARK: Checks and fixes that run without asking

    nonisolated static let marker = ".recompdock-build"

    nonisolated static func setPhase(_ p: String?) {
        DispatchQueue.main.async { MainActor.assumeIsolated { Compiler.shared.phase = p } }
    }

    /// Every .nup an input holds, checked as below. Switch files have no size in a header to check against.
    nonisolated static func incompleteInput(_ input: BuildInput) -> String? {
        guard input.system == .switch2 else { return nil }
        if input.url.pathExtension.lowercased() == "nup" { return incompleteNup(input.url) }
        let inner = (try? FileManager.default.contentsOfDirectory(at: input.url, includingPropertiesForKeys: nil)) ?? []
        return inner.filter { $0.pathExtension.lowercased() == "nup" }.lazy.compactMap(incompleteNup).first
    }

    /// A .nup's header gives its full size (bytes 64–71 of the superblock). A file shorter than that was
    /// copied or downloaded only partly and can't build, so it's caught before a build starts.
    nonisolated static func incompleteNup(_ nup: URL) -> String? {
        guard nup.pathExtension.lowercased() == "nup",
              let h = try? FileHandle(forReadingFrom: nup) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 72), head.count == 72, head.prefix(3) == Data("NUP".utf8) else {
            return "\(nup.lastPathComponent) isn't a complete .nup file. Copy it again from where it came from."
        }
        let want = head.subdata(in: 64..<72).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.littleEndian
        let attrs = try? FileManager.default.attributesOfItem(atPath: nup.path)
        let have = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        guard want > 0, have < want else { return nil }
        let gb = { (n: UInt64) in String(format: "%.1f", Double(n) / 1_000_000_000) }
        return "\(nup.lastPathComponent) is incomplete (\(gb(have)) of \(gb(want)) GB). Copy it again from where it came from."
    }

    /// The Mac's Metal compiler version, e.g. "32023.922", or nil if it doesn't run.
    nonisolated static func metalVersion() -> String? {
        for cmd in ["xcrun -sdk macosx metal --version", "xcrun --kill-cache -sdk macosx metal --version"] {
            let r = Shell.run(cmd)
            if r.status == 0 {
                return r.output.range(of: #"\d+\.\d+"#, options: .regularExpression).map { String(r.output[$0]) } ?? "unknown"
            }
        }
        return nil
    }

    /// The Metal compiler nxnative was tested with, from its dmsh_chain.lock.
    nonisolated static func testedMetal(_ tool: URL) -> String? {
        guard let text = try? String(contentsOf: tool.appendingPathComponent("dm/gfx/tools/dmsh_chain.lock"), encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("metal_macosx") }),
              let r = line.range(of: #"\d+\.\d+"#, options: .regularExpression) else { return nil }
        return String(line[r])
    }

    nonisolated static func downloadMetalToolchain(log: FileHandle?) -> Bool {
        Shell.run("xcodebuild -downloadComponent MetalToolchain", log: log).status == 0
    }

    nonisolated static func logTail(_ url: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 65_536 ? size - 65_536 : 0)
        return String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
    }

    nonisolated static func logMentionsMissingMetal(_ url: URL) -> Bool {
        let t = logTail(url)
        return t.contains("MetalToolchain") || t.contains("missing Metal Toolchain")
    }

    /// One plain line on why a build failed, when the log makes it clear.
    nonisolated static func ranOutOfSpace(_ url: URL) -> Bool {
        let t = logTail(url)
        return t.contains("No space left on device") || t.contains("Errno 28") || t.contains("ENOSPC")
    }

    nonisolated static func failureReason(_ url: URL) -> String? {
        let t = logTail(url)
        if ranOutOfSpace(url) {
            return "Your Mac ran out of disk space during the build. RecompDock removed the build's temporary files; free up some space and pick the game again (it checks how much it needs before starting)."
        }
        if t.contains("MetalToolchain") || t.contains("missing Metal Toolchain") {
            return "The Metal Toolchain couldn't be downloaded; check the internet connection and try again."
        }
        if t.contains("copied or downloaded partly") { return "The .nup is incomplete; copy it again." }
        if t.contains("damaged file") { return "The .nup is damaged; copy it again." }
        if t.contains("is missing modules") || t.contains("tools not found") {
            return "The recomp tool is missing something it needs; the log names it."
        }
        return nil
    }

    enum ToolUpdate { case updated, localChanges, failed }

    /// Brings a git checkout of the recomp tool up to origin/<branch>, also when it sits on a detached commit
    /// or another branch. Anything with your own edits in it is left alone.
    nonisolated static func updateTool(_ tool: URL, branch: String, log: FileHandle?) -> ToolUpdate {
        if !Shell.run("git status --porcelain --untracked-files=no", in: tool).output.isEmpty { return .localChanges }
        let b = Shell.quote(branch)
        let script = """
        git fetch origin \(b) || exit 1
        if [ "$(git symbolic-ref --short -q HEAD)" != \(b) ]; then
          if git show-ref --verify --quiet refs/heads/\(b); then git checkout \(b) || exit 1
          else git checkout -b \(b) --track origin/\(b) || exit 1; fi
        fi
        git merge --ff-only origin/\(b)
        """
        return Shell.run(script, in: tool, log: log).status == 0 ? .updated : .failed
    }

    /// Removes temporary folders that earlier builds left behind (for example after RecompDock quit mid-build).
    /// Only folders RecompDock made are touched: ones with its marker, or older ones holding just output/ and work/.
    /// A build still running from before a restart (installing a new RecompDock quits the old one, but
    /// not the build) is picked back up and finished; it is never removed while it runs. A build that
    /// finished while RecompDock was closed has its game moved into the games folder.
    func cleanLeftovers() {
        guard current == nil else { return }
        let base = RecompSettings.load().buildURL
        let gamesFolder = GameLibrary.shared.gamesFolder
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            let dirs = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
            for d in dirs {
                let items = Set(((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { $0 != ".DS_Store" })
                let ours = items.contains(Compiler.marker)
                    || (d.lastPathComponent.range(of: #"-\d{8}-\d{6}$"#, options: .regularExpression) != nil
                        && !items.isEmpty && items.isSubset(of: ["output", "work", "input"]))
                guard ours else { continue }
                let nupPath = (try? String(contentsOf: d.appendingPathComponent(Compiler.marker), encoding: .utf8)) ?? ""
                if Compiler.inUse(d) {
                    DispatchQueue.main.async { MainActor.assumeIsolated { Compiler.shared.adopt(d, nupPath: nupPath) } }
                    return   // one build runs at a time
                }
                if let app = Compiler.findApp(in: d.appendingPathComponent("output")) {
                    let name = Compiler.buildName(d)
                    let installed = Compiler.installApp(app, into: gamesFolder, stamp: Compiler.stamp(), note: { _ in })
                    if installed != nil { try? fm.removeItem(at: Compiler.keptWork(for: name, in: base)) }
                    if let installed {
                        let record = BuildRecord(appPath: installed.path, nupPath: nupPath, toolCommit: nil,
                                                 toolCommitDate: nil, builtAt: Date())
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                BuildRecords.add(record)
                                Compiler.shared.notify("\(name) is ready", "Its build finished while RecompDock was closed, so it was added now.")
                                GameLibrary.shared.rescan()
                            }
                        }
                    }
                }
                try? fm.removeItem(at: d)
            }
        }
    }

    /// Follows a build that kept running through a RecompDock restart, then finishes it as usual.
    private func adopt(_ dir: URL, nupPath: String) {
        guard current == nil else { return }
        let name = Self.buildName(dir)
        current = name
        phase = "building (picked back up after RecompDock restarted)"
        startedAt = (try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        let gamesFolder = GameLibrary.shared.gamesFolder
        let base = RecompSettings.load().buildURL
        let logs = logsDir
        DispatchQueue.global(qos: .utility).async {
            while Compiler.inUse(dir) { Thread.sleep(forTimeInterval: 15) }
            Thread.sleep(forTimeInterval: 2)   // the build's last step moves the app into output/
            var installed: URL?
            if let app = Compiler.findApp(in: dir.appendingPathComponent("output")) {
                installed = Compiler.installApp(app, into: gamesFolder, stamp: Compiler.stamp(), note: { _ in })
            }
            let log = Compiler.newestLog(in: logs, named: name)
            let reason = installed == nil ? log.flatMap(Compiler.failureReason) : nil
            try? FileManager.default.removeItem(at: dir)
            if installed != nil { try? FileManager.default.removeItem(at: Compiler.keptWork(for: name, in: base)) }
            let record = installed.map {
                BuildRecord(appPath: $0.path, nupPath: nupPath, toolCommit: nil, toolCommitDate: nil, builtAt: Date())
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Compiler.shared.finish(name: name, installed: installed, record: record,
                                           notes: ["RecompDock restarted during the build and picked it back up."], reason: reason)
                }
            }
        }
    }

    /// The game's name from a temporary build folder ("PRAGMATA-20261216-140549" -> "PRAGMATA").
    nonisolated static func buildName(_ dir: URL) -> String {
        dir.lastPathComponent.replacingOccurrences(of: #"-\d{8}-\d{6}$"#, with: "", options: .regularExpression)
    }

    /// Where the recomp tool's work folder for a game is kept between builds.
    nonisolated static func keptWork(for name: String, in buildRoot: URL) -> URL {
        buildRoot.appendingPathComponent("\(safe(name)) (kept for the next build)", isDirectory: true)
    }

    nonisolated static let keepMarker = ".recompdock-kept"

    /// True while any process (the build or one of its tools) has this folder in its command line.
    nonisolated static func inUse(_ dir: URL) -> Bool {
        let pattern = dir.path.replacingOccurrences(of: #"([.^$*+?()\[\]{}|\\])"#, with: #"\\$1"#, options: .regularExpression)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", "--", pattern]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// The newest log for a game in the logs folder.
    nonisolated static func newestLog(in logs: URL, named name: String) -> URL? {
        let prefix = safe(name) + "-"
        return ((try? FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "log" && $0.lastPathComponent.hasPrefix(prefix) }
            .max {
                ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                    < ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }
    }

    /// An .app directly inside a folder (not deeper).
    nonisolated static func topApp(in folder: URL) -> URL? {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .first { $0.pathExtension == "app" }
    }

    /// Moves a finished app into the games folder. An older app with the same name goes to the Trash
    /// (not deleted), so the new build takes its place and the old one can be put back.
    nonisolated static func installApp(_ app: URL, into gamesFolder: URL, stamp: String, note: (String) -> Void) -> URL? {
        var dest = gamesFolder.appendingPathComponent(app.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) {
            do {
                var trashed: NSURL?
                try FileManager.default.trashItem(at: dest, resultingItemURL: &trashed)
                note("Moved the previous \(dest.lastPathComponent) to the Trash")
            } catch {
                let base = app.deletingPathExtension().lastPathComponent
                dest = gamesFolder.appendingPathComponent("\(base) (build \(stamp)).app")
                note("Couldn't move the previous app to the Trash (\(error.localizedDescription)); keeping both")
            }
        }
        do {
            try FileManager.default.moveItem(at: app, to: dest)
            note("Installed \(dest.path)")
            return dest
        } catch {
            note("Could not move the app into the games folder: \(error.localizedDescription)")
            return nil
        }
    }

    /// Opens the latest build's log in Console, which follows it as the build writes, even after
    /// RecompDock was restarted (then the newest log in the logs folder). Finder only when there's no log yet.
    func showLog() {
        let newest = ((try? FileManager.default.contentsOfDirectory(at: logsDir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                                   options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension == "log" }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
        guard let log = lastLog.flatMap({ FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }) ?? newest
                ?? writeNote("No game has been built yet. Pick one under Compile Game, and its log shows here.", name: "RecompDock")
        else { NSWorkspace.shared.open(logsDir); return }
        let console = URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")
        if FileManager.default.fileExists(atPath: console.path) {
            NSWorkspace.shared.open([log], withApplicationAt: console, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if error != nil { DispatchQueue.main.async { NSWorkspace.shared.open(log) } }
            }
        } else {
            NSWorkspace.shared.open(log)
        }
    }

    /// A short log for a build that stopped before it started, so Show Build Log always has text to show.
    @discardableResult
    private func writeNote(_ text: String, name: String) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let url = logsDir.appendingPathComponent("\(Self.safe(name))-\(Self.stamp()).log")
        guard fm.createFile(atPath: url.path, contents: Data((text + "\n").utf8)) else { return nil }
        lastLog = url
        return url
    }

    private func writeStarterSettings() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: RecompSettings.url.path) else { return }
        try? fm.createDirectory(at: DockPaths.supportDir, withIntermediateDirectories: true)
        let starter = """
        {
          "_help": "Fill in buildCommand with the command you use to build one game. RecompDock swaps in {nup} (the game's .nup, or a folder of its Switch files), {name}, {out} (put the .app here), {work} (temporary files), {tool} and {keys} (prod.keys, found by itself for Switch games). See recomp.example.json in the RecompDock repo.",
          "gameFilesFolder": "~/Games/Game Files",
          "toolFolder": "",
          "buildCommand": "",
          "updateRepo": "",
          "buildFolder": "~/Games/Build"
        }

        """
        try? starter.write(to: RecompSettings.url, atomically: true, encoding: .utf8)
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

    nonisolated static func findApp(in folder: URL) -> URL? {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        for case let url as URL in e where url.pathExtension == "app" { return url }
        return nil
    }

    nonisolated static func safe(_ s: String) -> String {
        s.replacingOccurrences(of: "[^A-Za-z0-9._ -]", with: "_", options: .regularExpression)
    }

    nonisolated static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}

// MARK: - Disk space

/// Room for a build, and the leftovers that are safe to clear when there isn't enough.
enum DiskSpace {
    static let gigabyte: Int64 = 1_000_000_000

    static func gb(_ n: Int64) -> String { String(format: "%.0f", max(1, (Double(n) / Double(gigabyte)).rounded(.up))) }

    /// nxnative's own guide: about twice the game's size plus 10 GB (unpacked game files, shaders and the app).
    static func needed(for input: BuildInput) -> Int64 {
        let files = input.files.isEmpty ? [input.url] : input.files
        return 2 * files.reduce(0) { $0 + size(of: $1) } + 10 * gigabyte
    }

    static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return 0 }
        if v.isDirectory != true { return Int64(v.fileSize ?? v.totalFileAllocatedSize ?? 0) }
        var total: Int64 = 0
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: nil)
        while let f = e?.nextObject() as? URL {
            if let r = try? f.resourceValues(forKeys: keys), r.isDirectory != true {
                total += Int64(r.totalFileAllocatedSize ?? r.fileSize ?? 0)
            }
        }
        return total
    }

    /// Free space for a build on the volume of a folder (or its nearest existing parent).
    static func free(at url: URL) -> Int64? {
        var u = url
        while !FileManager.default.fileExists(atPath: u.path), u.path != "/" { u.deleteLastPathComponent() }
        guard let v = try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        else { return nil }
        return v.volumeAvailableCapacityForImportantUsage ?? v.volumeAvailableCapacity.map(Int64.init)
    }

    /// Clears what only a build ever reads, all of it made again when needed:
    /// - RecompDock's own temporary build folders left by a crash or a restart,
    /// - nxnative work folders (`<title ID>_build`, unpacked game files and shader caches) beside the game files,
    /// - Metal's working folders that older nxnative games leave in the cache folder (`gpuarchiver-*`),
    ///   only those more than a day old and only while no nxnative game is running.
    /// Game files, games, saves and art are never touched. Returns what was cleared, for the log.
    static func clearLeftovers(buildRoot: URL, gameFiles: URL, gameRunning: Bool) -> [String] {
        let fm = FileManager.default
        var cleared: [String] = []
        func remove(_ items: [URL], label: String) {
            var freed: Int64 = 0
            for i in items where !Compiler.inUse(i) {
                let s = size(of: i)
                if (try? fm.removeItem(at: i)) != nil { freed += s }
            }
            if freed > 0 { cleared.append("\(gb(freed)) GB of \(label)") }
        }

        let builds = ((try? fm.contentsOfDirectory(at: buildRoot, includingPropertiesForKeys: nil)) ?? []).filter { d in
            let items = Set(((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { $0 != ".DS_Store" })
            return items.contains(Compiler.marker)
                || (d.lastPathComponent.range(of: #"-\d{8}-\d{6}$"#, options: .regularExpression) != nil
                    && !items.isEmpty && items.isSubset(of: ["output", "work", "input"]))
        }
        remove(builds, label: "old RecompDock build folders")
        let kept = ((try? fm.contentsOfDirectory(at: buildRoot, includingPropertiesForKeys: nil)) ?? []).filter {
            fm.fileExists(atPath: $0.appendingPathComponent(Compiler.keepMarker).path)
        }
        remove(kept, label: "work folders kept from builds that didn't finish")

        var nxWork: [URL] = []
        for root in [gameFiles] + ((try? fm.contentsOfDirectory(at: gameFiles, includingPropertiesForKeys: nil)) ?? []) {
            for d in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            where d.lastPathComponent.range(of: #"^[0-9A-Fa-f]{16}_build$"#, options: .regularExpression) != nil {
                nxWork.append(d)
            }
        }
        remove(nxWork, label: "old nxnative work folders")

        if !gameRunning {
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
            if confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count) > 0 {
                let cache = URL(fileURLWithPath: String(cString: buf))
                let dayAgo = Date().addingTimeInterval(-86_400)
                var old: [URL] = []
                let owners = ((try? fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.lastPathComponent.lowercased().hasPrefix("org.nxnative.") }
                for owner in owners {
                    let archiver = owner.appendingPathComponent("com.apple.gpuarchiver")
                    for d in (try? fm.contentsOfDirectory(at: archiver, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                    where d.lastPathComponent.hasPrefix("gpuarchiver-") {
                        let m = (try? d.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture
                        if m < dayAgo { old.append(d) }
                    }
                }
                remove(old, label: "old Metal working folders from games")
            }
        }
        return cleared
    }
}
