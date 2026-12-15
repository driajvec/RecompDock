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

// MARK: - Compiler

/// Builds games from .nup files one at a time, with nothing to answer along the way.
@MainActor
final class Compiler: ObservableObject {
    static let shared = Compiler()

    @Published private(set) var nupFiles: [URL] = []
    @Published private(set) var current: String?        // name of the game being built
    @Published private(set) var queue: [URL] = []
    @Published private(set) var lastResult: String?
    @Published private(set) var lastLog: URL?
    @Published fileprivate(set) var phase: String?       // a setup step running before the build itself

    private var startedAt: Date?

    var logsDir: URL {
        URL(fileURLWithPath: DockPaths.realHome + "/Library/Logs/RecompDock", isDirectory: true)
    }

    func refresh() {
        let folder = RecompSettings.load().gameFilesURL
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                  options: [.skipsHiddenFiles])) ?? []
        nupFiles = items.filter { $0.pathExtension.lowercased() == "nup" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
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

    /// Picking a .nup from the menu lands here; the build starts straight away (or after the one running).
    func compile(_ nup: URL, updateToolFirst: Bool = false) {
        let settings = RecompSettings.load()
        guard let cmd = settings.buildCommand, !cmd.isEmpty else {
            writeStarterSettings()
            lastResult = "Set buildCommand in recomp.json first (opened in the settings folder)."
            NSWorkspace.shared.activateFileViewerSelecting([RecompSettings.url])
            return
        }
        if let problem = Self.incompleteNup(nup) {
            lastResult = problem
            notify("\(nup.deletingPathExtension().lastPathComponent) can't be built yet", problem)
            if current == nil, !queue.isEmpty { compile(queue.removeFirst()) }
            return
        }
        if current == nil {
            start(nup, settings: settings, updateToolFirst: updateToolFirst)
        } else if !queue.contains(nup) {
            queue.append(nup)
        }
    }

    private func start(_ nup: URL, settings: RecompSettings, updateToolFirst: Bool) {
        let fm = FileManager.default
        let name = nup.deletingPathExtension().lastPathComponent
        let stamp = Self.stamp()
        let work = settings.buildURL.appendingPathComponent("\(Self.safe(name))-\(stamp)", isDirectory: true)
        let out = work.appendingPathComponent("output", isDirectory: true)
        let scratch = work.appendingPathComponent("work", isDirectory: true)
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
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
        let plainCommand = (settings.buildCommand ?? "")
            .replacingOccurrences(of: "{nup}", with: Shell.quote(nup.path))
            .replacingOccurrences(of: "{name}", with: Shell.quote(name))
            .replacingOccurrences(of: "{out}", with: Shell.quote(out.path))
            .replacingOccurrences(of: "{work}", with: Shell.quote(scratch.path))
            .replacingOccurrences(of: "{tool}", with: Shell.quote(tool?.path ?? ""))
        // nxnative stops when the Mac's Metal compiler isn't the one it was tested with. Building anyway is
        // what you'd choose almost every time, so RecompDock asks for it unless the command already does.
        let usesNxnative = plainCommand.contains("build_ipa_from_nsp.py")
        let command = usesNxnative && !plainCommand.contains("--allow-other-metal")
            ? plainCommand.replacingOccurrences(of: #"build_ipa_from_nsp\.py(?=\s|$)"#,
                                                with: "build_ipa_from_nsp.py --allow-other-metal",
                                                options: .regularExpression)
            : plainCommand
        let gamesFolder = GameLibrary.shared.gamesFolder

        // A build can take a long time, so it runs on its own background thread.
        DispatchQueue.global(qos: .utility).async {
            let log = try? FileHandle(forWritingTo: logURL)
            func note(_ s: String) { log?.write(Data("[RecompDock] \(s)\n".utf8)) }
            var notes: [String] = []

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
            if let metal { note("Metal compiler: \(metal)" + (tested.map { ", nxnative tested with \($0)" } ?? "")) }

            var head = toolIsGit ? tool.flatMap(Shell.gitHead) : nil
            if let head { note("Recomp tool at \(head.commit)") }

            func freshScratch() {
                try? FileManager.default.removeItem(at: scratch)
                try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            }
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
            if status != 0, !updateToolFirst, toolIsGit, let tool {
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
            if status == 0, let app = Compiler.findApp(in: out) ?? Compiler.findApp(in: scratch) {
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
                    installed = dest
                    note("Installed \(dest.path)")
                } catch {
                    note("Could not move the app into the games folder: \(error.localizedDescription)")
                }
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
            try? log?.close()

            let record = installed.map {
                BuildRecord(appPath: $0.path, nupPath: nup.path, toolCommit: head?.commit,
                            toolCommitDate: head?.date, builtAt: Date())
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
    nonisolated static func failureReason(_ url: URL) -> String? {
        let t = logTail(url)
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
    func cleanLeftovers() {
        guard current == nil else { return }
        let base = RecompSettings.load().buildURL
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            let dirs = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
            for d in dirs {
                let items = Set(((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { $0 != ".DS_Store" })
                let ours = items.contains(Compiler.marker)
                    || (d.lastPathComponent.range(of: #"-\d{8}-\d{6}$"#, options: .regularExpression) != nil
                        && !items.isEmpty && items.isSubset(of: ["output", "work"]))
                if ours { try? fm.removeItem(at: d) }
            }
        }
    }

    func showLog() {
        if let lastLog { NSWorkspace.shared.open(lastLog) } else { NSWorkspace.shared.open(logsDir) }
    }

    private func writeStarterSettings() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: RecompSettings.url.path) else { return }
        try? fm.createDirectory(at: DockPaths.supportDir, withIntermediateDirectories: true)
        let starter = """
        {
          "_help": "Fill in buildCommand with the command you use to build one game. RecompDock swaps in {nup}, {name}, {out} (put the .app here), {work} (temporary files) and {tool}. See recomp.example.json in the RecompDock repo.",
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
