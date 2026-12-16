import AppKit
import WidgetKit

/// Answers "is a newer build of the recomp tool worth rebuilding this game for?"
/// It compares the tool version a game was built with against the latest in the tool's repo,
/// reads what changed, and gives a short recommendation.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    @Published private(set) var checking: String?

    struct Commit {
        var sha: String
        var date: Date?
        var subject: String
    }

    struct Findings {
        var baseLabel: String           // what the game was built with
        var commits: [Commit]
        var total: Int                  // may be more than commits.count when the API caps the list
        var changesURL: URL?
        var localToolBehind: Int?       // how far the local tool checkout trails the repo
        var problem: String?
    }

    func check(_ game: DockGame) {
        guard checking == nil else { return }
        checking = game.title
        DockStatus.setChecking(game.id)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        let settings = RecompSettings.load()
        let record = BuildRecords.latest(for: game.appPath)
        let appDate = (try? URL(fileURLWithPath: game.appPath)
            .resourceValues(forKeys: [.creationDateKey]).creationDate) ?? nil
        let crashes = Self.recentCrashes(appPath: game.appPath)

        DispatchQueue.global(qos: .userInitiated).async {
            let f = Self.findings(settings: settings, record: record, appDate: appDate)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                UpdateChecker.shared.checking = nil
                DockStatus.setChecking(nil)
                WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
                UpdateChecker.shared.present(game: game, record: record, settings: settings,
                                             findings: f, crashes: crashes)
            } }
        }
    }

    // MARK: Gathering

    nonisolated private static func findings(settings: RecompSettings, record: BuildRecord?, appDate: Date?) -> Findings {
        let baseCommit = record?.toolCommit
        let baseDate = record?.toolCommitDate ?? record?.builtAt ?? appDate
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        var label = "the tool as of \(baseDate.map { df.string(from: $0) } ?? "an unknown date")"
        if let c = baseCommit { label += " (\(c.prefix(7)))" }
        if baseCommit == nil { label += ", judged by when the app was built" }

        if settings.toolIsGit, let tool = settings.toolURL {
            return fromGit(tool: tool, branch: settings.branch, baseCommit: baseCommit, baseDate: baseDate,
                           label: label, repo: settings.repo)
        }
        if let repo = settings.repo {
            return fromGitHub(repo: repo, branch: settings.branch, baseCommit: baseCommit, baseDate: baseDate, label: label)
        }
        return Findings(baseLabel: label, commits: [], total: 0, changesURL: nil, localToolBehind: nil,
                        problem: "RecompDock doesn't know where the recomp tool lives yet. Set toolFolder or updateRepo in recomp.json.")
    }

    nonisolated private static func parseLog(_ out: String) -> [Commit] {
        let iso = ISO8601DateFormatter()
        return out.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 2).map(String.init)
            guard parts.count == 3 else { return nil }
            return Commit(sha: parts[0], date: iso.date(from: parts[1]), subject: parts[2])
        }
    }

    nonisolated private static func fromGit(tool: URL, branch: String?, baseCommit: String?, baseDate: Date?,
                                            label: String, repo: String?) -> Findings {
        let fetch = Shell.run("git fetch --quiet", in: tool)
        let target = branch.map { "origin/\($0)" } ?? "@{u}"
        let q = Shell.quote
        let range: String
        if let baseCommit, Shell.run("git cat-file -e \(q(baseCommit))^{commit}", in: tool).status == 0 {
            range = "\(q(baseCommit))..\(q(target))"
        } else if let baseDate {
            range = "--since=\(q(ISO8601DateFormatter().string(from: baseDate))) \(q(target))"
        } else {
            range = q(target)
        }
        let log = Shell.run("git log --no-merges --format='%H%x09%cI%x09%s' \(range)", in: tool)
        let behind = Int(Shell.run("git rev-list --count HEAD..\(q(target))", in: tool).output)
        var problem: String?
        if log.status != 0 { problem = "Couldn't read the tool's history: \(log.output.prefix(200))" }
        else if fetch.status != 0 { problem = "Couldn't reach the tool's repo, so this uses what was last downloaded." }
        let commits = parseLog(log.output)
        var url: URL?
        if let repo = repo ?? githubRepo(remote: Shell.run("git remote get-url origin", in: tool).output) {
            if let baseCommit { url = URL(string: "https://github.com/\(repo)/compare/\(baseCommit)...\(branch ?? "HEAD")") }
            else { url = URL(string: "https://github.com/\(repo)/commits") }
        }
        return Findings(baseLabel: label, commits: commits, total: commits.count, changesURL: url,
                        localToolBehind: behind, problem: problem)
    }

    nonisolated private static func githubRepo(remote: String) -> String? {
        // git@github.com:owner/name.git or https://github.com/owner/name(.git)
        guard let r = remote.range(of: "github.com[:/]", options: .regularExpression) else { return nil }
        var s = String(remote[r.upperBound...])
        if s.hasSuffix(".git") { s.removeLast(4) }
        return s.split(separator: "/").count == 2 ? s : nil
    }

    nonisolated private static func fromGitHub(repo: String, branch: String?, baseCommit: String?, baseDate: Date?,
                                               label: String) -> Findings {
        func get(_ path: String) -> Any? {
            guard let url = URL(string: "https://api.github.com/\(path)") else { return nil }
            var req = URLRequest(url: url)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("RecompDock", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 20
            let sem = DispatchSemaphore(value: 0)
            var result: Any?
            URLSession.shared.dataTask(with: req) { data, resp, _ in
                if let data, (resp as? HTTPURLResponse)?.statusCode == 200 {
                    result = try? JSONSerialization.jsonObject(with: data)
                }
                sem.signal()
            }.resume()
            sem.wait()
            return result
        }
        func commit(_ o: Any) -> Commit? {
            guard let d = o as? [String: Any], let sha = d["sha"] as? String,
                  let c = d["commit"] as? [String: Any] else { return nil }
            let msg = (c["message"] as? String) ?? ""
            let date = ((c["committer"] as? [String: Any])?["date"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
            return Commit(sha: sha, date: date, subject: String(msg.split(separator: "\n").first ?? ""))
        }

        let br = branch ?? ((get("repos/\(repo)") as? [String: Any])?["default_branch"] as? String) ?? "main"
        if let baseCommit,
           let cmp = get("repos/\(repo)/compare/\(baseCommit)...\(br)") as? [String: Any] {
            let commits = ((cmp["commits"] as? [Any]) ?? []).compactMap(commit).reversed()
            let total = (cmp["ahead_by"] as? Int) ?? commits.count
            return Findings(baseLabel: label, commits: Array(commits), total: total,
                            changesURL: URL(string: "https://github.com/\(repo)/compare/\(baseCommit)...\(br)"),
                            localToolBehind: nil, problem: nil)
        }
        var commits: [Commit] = []
        let since = baseDate.map { "&since=\(ISO8601DateFormatter().string(from: $0))" } ?? ""
        var reached = false
        for page in 1...3 {
            guard let list = get("repos/\(repo)/commits?sha=\(br)&per_page=100&page=\(page)\(since)") as? [Any] else { break }
            reached = true
            commits += list.compactMap(commit)
            if list.count < 100 { break }
        }
        return Findings(baseLabel: label, commits: commits, total: commits.count,
                        changesURL: URL(string: "https://github.com/\(repo)/commits/\(br)"), localToolBehind: nil,
                        problem: reached ? nil : "Couldn't reach GitHub for \(repo). Check the name in recomp.json or try again later.")
    }

    /// Crash reports macOS kept for this app in the last 30 days.
    private static func recentCrashes(appPath: String) -> Int {
        guard let exe = Bundle(url: URL(fileURLWithPath: appPath))?.executableURL?.lastPathComponent else { return 0 }
        let dirs = [DockPaths.realHome + "/Library/Logs/DiagnosticReports", "/Library/Logs/DiagnosticReports"]
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        var n = 0
        for d in dirs {
            let items = (try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: d), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for u in items where u.lastPathComponent.hasPrefix(exe + "-") || u.lastPathComponent.hasPrefix(exe + "_") {
                let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil
                if let m, m > cutoff { n += 1 }
            }
        }
        return n
    }

    // MARK: Judging

    struct Verdict {
        var headline: String
        var detail: [String]
        var rebuild: Bool
    }

    nonisolated static func keywords(for title: String) -> [String] {
        let stop: Set = ["the", "and", "with", "edition", "game", "games", "legend", "super", "remake",
                         "update", "deluxe", "version", "world", "time", "from", "into", "beyond", "switch"]
        return title.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count >= 4 && !stop.contains($0) }
    }

    nonisolated static func judge(title: String, findings f: Findings, crashes: Int) -> Verdict {
        let words = keywords(for: title)
        func has(_ s: String, _ pattern: String) -> Bool {
            s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let fixPattern = #"\b(fix|fixes|fixed|crash|hang|freeze|lock ?up|deadlock|gpu|metal|shader|leak|oom|memory)"#
        let perfPattern = #"\b(perf|faster|speed|optimi[sz]|fps|stutter|frame ?pacing)"#
        let riskPattern = #"\b(revert|regress|breaking|wip|experimental)"#

        let mine = f.commits.filter { c in words.contains { c.subject.lowercased().contains($0) } }
        let mineFixes = mine.filter { has($0.subject, fixPattern) }
        let fixes = f.commits.filter { has($0.subject, fixPattern) }
        let perf = f.commits.filter { has($0.subject, perfPattern) }
        let risky = mine.filter { has($0.subject, riskPattern) }

        var detail: [String] = ["Built with \(f.baseLabel)."]
        if f.total == 0 {
            if let p = f.problem { return Verdict(headline: "Couldn't check", detail: detail + [p], rebuild: false) }
            return Verdict(headline: "Up to date", detail: detail + ["The tool has no newer changes. Nothing to do."], rebuild: false)
        }
        let capped = f.total > f.commits.count ? " (\(f.commits.count) read)" : ""
        detail.append("\(f.total) newer change\(f.total == 1 ? "" : "s") since then\(capped): \(fixes.count) look like fixes, \(perf.count) like speed-ups, \(mine.count) mention \(title).")
        if crashes > 0 { detail.append("macOS logged \(crashes) crash\(crashes == 1 ? "" : "es") of this game in the last 30 days.") }
        if !risky.isEmpty { detail.append("\(risky.count) of the changes for this game look like reverts or work in progress.") }
        if let p = f.problem { detail.append(p) }

        let headline: String
        var rebuild = true
        if !mineFixes.isEmpty || (crashes > 0 && !fixes.isEmpty) {
            headline = "Worth updating"
            detail.append(crashes > 0 && mineFixes.isEmpty
                          ? "It has been crashing and the newer tool carries general fixes, so a rebuild is worth a try."
                          : "There are fixes aimed at this game, so I'd rebuild.")
        } else if !mine.isEmpty || fixes.count >= 5 || perf.count >= 3 {
            headline = "Probably worth it"
            detail.append("Nothing is clearly broken for you, but enough has improved that a rebuild should help.")
        } else if f.total >= 100 {
            headline = "Optional"
            detail.append("Lots of general changes, none aimed at this game. Rebuild when it suits you.")
        } else {
            headline = "Not worth it yet"
            detail.append("The changes are small and none are aimed at this game. I'd wait.")
            rebuild = false
        }

        let notable = (mine + fixes.filter { c in !mine.contains { $0.sha == c.sha } } + perf).prefix(5)
        if !notable.isEmpty {
            detail.append("Notable:\n" + notable.map { "• \($0.subject.prefix(90))" }.joined(separator: "\n"))
        }
        return Verdict(headline: headline, detail: detail, rebuild: rebuild)
    }

    // MARK: Showing

    private func present(game: DockGame, record: BuildRecord?, settings: RecompSettings, findings: Findings, crashes: Int) {
        let v = Self.judge(title: game.title, findings: findings, crashes: crashes)
        var detail = v.detail

        // Which game files a rebuild would use: the ones it was built from, else ones whose name matches the game
        // (a .nup for Switch 2, .nsp/.xci files for Switch).
        let nup: URL? = {
            if let p = record?.nupPath, FileManager.default.fileExists(atPath: p) { return URL(fileURLWithPath: p) }
            Compiler.shared.refresh()
            let words = Self.keywords(for: game.title)
            return Compiler.shared.inputs.first { i in
                let n = i.name.lowercased()
                return (game.system == nil || i.system == game.system) && !words.isEmpty && words.allSatisfy { n.contains($0) }
            }?.url
        }()
        let canBuild = nup != nil && !(settings.buildCommand ?? "").isEmpty
        if v.rebuild && findings.total > 0 {
            if nup == nil { detail.append("I couldn't find this game's files (.nup, .nsp or .xci) in your game files folder, so a rebuild needs them first.") }
            else if (settings.buildCommand ?? "").isEmpty { detail.append("Set buildCommand in recomp.json to rebuild from here.") }
            else { detail.append("A rebuild replaces this app once it builds; the current one goes to the Trash, so you can put it back.") }
        }

        let alert = NSAlert()
        alert.messageText = "\(game.title): \(v.headline)"
        alert.informativeText = detail.joined(separator: "\n\n")
        alert.icon = game.iconPath.flatMap { NSImage(contentsOfFile: $0) }
        alert.addButton(withTitle: "Close")
        let showChanges = findings.changesURL != nil && findings.total > 0
        if showChanges { alert.addButton(withTitle: "Show Changes") }
        let offerRebuild = v.rebuild && canBuild && findings.total > 0
        if offerRebuild { alert.addButton(withTitle: settings.toolIsGit ? "Update Tool & Rebuild" : "Rebuild") }

        NSApp.activate(ignoringOtherApps: true)
        let r = alert.runModal()
        if showChanges && r == .alertSecondButtonReturn, let url = findings.changesURL {
            NSWorkspace.shared.open(url)
        } else if offerRebuild,
                  r == (showChanges ? .alertThirdButtonReturn : .alertSecondButtonReturn), let nup {
            Compiler.shared.compile(nup, updateToolFirst: settings.toolIsGit)
        }
    }
}
