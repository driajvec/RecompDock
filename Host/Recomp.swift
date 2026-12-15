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
        try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let logURL = logsDir.appendingPathComponent("\(Self.safe(name))-\(stamp).log")
        fm.createFile(atPath: logURL.path, contents: nil)

        current = name
        startedAt = Date()
        lastLog = logURL
        lastResult = nil

        let tool = settings.toolURL
        let toolIsGit = settings.toolIsGit
        let command = (settings.buildCommand ?? "")
            .replacingOccurrences(of: "{nup}", with: Shell.quote(nup.path))
            .replacingOccurrences(of: "{name}", with: Shell.quote(name))
            .replacingOccurrences(of: "{out}", with: Shell.quote(out.path))
            .replacingOccurrences(of: "{work}", with: Shell.quote(scratch.path))
            .replacingOccurrences(of: "{tool}", with: Shell.quote(tool?.path ?? ""))
        let gamesFolder = GameLibrary.shared.gamesFolder

        // A build can take a long time, so it runs on its own background thread.
        DispatchQueue.global(qos: .utility).async {
            let log = try? FileHandle(forWritingTo: logURL)
            func note(_ s: String) { log?.write(Data("[RecompDock] \(s)\n".utf8)) }

            if updateToolFirst, toolIsGit, let tool {
                note("Updating the recomp tool in \(tool.path)")
                let r = Shell.run("git pull --ff-only", in: tool, log: log)
                if r.status != 0 { note("git pull failed; building with the tool as it is.") }
            }
            let head = toolIsGit ? tool.flatMap(Shell.gitHead) : nil
            if let head { note("Recomp tool at \(head.commit)") }
            note("Building \(nup.lastPathComponent)")
            note("$ \(command)")
            let result = Shell.run(command, in: tool ?? scratch, log: log)
            note("Build finished with exit code \(result.status)")

            // Find the finished app and move it into the games folder. An older app with the same name
            // goes to the Trash (not deleted), so the new build takes its place and the old one can be put back.
            var installed: URL?
            if result.status == 0, let app = Compiler.findApp(in: out) ?? Compiler.findApp(in: scratch) {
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
            } else if result.status == 0 {
                note("The build command finished but left no .app in {out} or {work}.")
            }

            // Only the scratch folder RecompDock made is removed, and only after a good build.
            // The .nup is never touched. A failed build keeps its folder so the logs and files can be checked.
            if installed != nil {
                try? FileManager.default.removeItem(at: work)
                note("Removed temporary build folder \(work.path)")
            }
            try? log?.close()

            let record = installed.map {
                BuildRecord(appPath: $0.path, nupPath: nup.path, toolCommit: head?.commit,
                            toolCommitDate: head?.date, builtAt: Date())
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Compiler.shared.finish(name: name, installed: installed, record: record, work: work)
                }
            }
        }
    }

    private func finish(name: String, installed: URL?, record: BuildRecord?, work: URL) {
        if let record { BuildRecords.add(record) }
        let mins = startedAt.map { max(1, Int(Date().timeIntervalSince($0) / 60)) } ?? 0
        if let installed {
            lastResult = "Built \(name) in \(mins) min."
            notify("\(name) is ready", "Built in \(mins) min as \(installed.deletingPathExtension().lastPathComponent).")
        } else {
            lastResult = "\(name) didn't build. See the log."
            notify("\(name) didn't build", "The log is in ~/Library/Logs/RecompDock. Build files kept in \(DockPaths.display(work.path)).")
        }
        current = nil
        startedAt = nil
        GameLibrary.shared.rescan()
        if !queue.isEmpty {
            let next = queue.removeFirst()
            start(next, settings: RecompSettings.load(), updateToolFirst: false)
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
