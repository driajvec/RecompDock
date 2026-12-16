import AppKit
import ServiceManagement
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { GameLibrary.shared.start() }
    }

    // Clicks in the widget arrive here as recompdock:// links.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls { GameLibrary.shared.handle(url: url) }
        }
    }
}

@main
struct RecompDockApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var library = GameLibrary.shared

    var body: some Scene {
        MenuBarExtra("RecompDock", systemImage: "gamecontroller") {
            MenuContent(library: library)
        }
    }
}

struct MenuContent: View {
    @ObservedObject var library: GameLibrary
    @ObservedObject private var compiler = Compiler.shared
    @ObservedObject private var updates = UpdateChecker.shared
    @ObservedObject private var steam = SteamSync.shared
    @ObservedObject private var art = ArtFetcher.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        if library.games.isEmpty {
            Text("No games in \(DockPaths.display(library.gamesFolder.path))")
        } else {
            ForEach(library.games) { game in
                Button { library.launch(game) } label: {
                    Text(game.title)
                    // Second line: where this game's art came from, or that it's being looked up.
                    Text(game.findingArt == true ? "Finding art…" : (game.artSource ?? ""))
                }
            }
        }
        if !art.lookingUp.isEmpty {
            Text(art.lookingUp.count == 1 ? "Looking up art for \(art.lookingUp[0])…"
                                          : "Looking up art for \(art.lookingUp.count) games…")
        } else if let s = art.summary {
            Text(s)
        }
        Divider()
        // Pick a .nup and the build runs on its own; the finished app lands in the games folder.
        Menu("Compile .nup") {
            if compiler.nupFiles.isEmpty {
                Text("No .nup files in \(DockPaths.display(RecompSettings.load().gameFilesURL.path))")
            } else {
                ForEach(compiler.nupFiles, id: \.self) { nup in
                    Button(nup.deletingPathExtension().lastPathComponent) { compiler.compile(nup) }
                }
            }
            Divider()
            Button("Refresh List") { compiler.refresh() }
        }
        .onAppear { compiler.refresh() }
        if !library.games.isEmpty {
            Menu("Check for Update") {
                ForEach(library.games) { game in
                    Button(game.title) { updates.check(game) }
                }
            }
        }
        if let checking = updates.checking {
            Text("Checking \(checking) for updates…")
        }
        Button("Add Games to Steam") { steam.addAll() }
            .disabled(library.games.isEmpty)
        if steam.keepUpdated {
            Toggle("Keep Steam Up to Date", isOn: Binding(get: { steam.keepUpdated }, set: { steam.setKeepUpdated($0) }))
        }
        if let s = steam.status {
            Text(s)
        }
        if let status = compiler.statusLine {
            Text(status)
            Button("Show Build Log") { compiler.showLog() }
        }
        if let err = library.lastError {
            Divider()
            Text(err)
        }
        Divider()
        Button("Rescan") { library.rescan() }
            .keyboardShortcut("r")
        Menu("Artwork") {
            Button { CustomArt.open() } label: {
                Text("Open Custom Art Folder")
                Text("Art you put here always wins")
            }
            Divider()
            Button("Look Up Missing Artwork") { ArtFetcher.shared.retryMissing() }
            Button("Look Up All Artwork Again") { ArtFetcher.shared.lookUpAllAgain() }
            Button { ArtFetcher.shared.askForSteamGridDBKey() } label: {
                Text("SteamGridDB Key…")
                Text(art.hasSteamGridDBKey ? "Key set" : "No key yet: free, gives the best art")
            }
            Divider()
            Toggle("Rotate Games in Widget", isOn: Binding(get: { library.widgetRotates },
                                                           set: { library.widgetRotates = $0 }))
        }
        // Hidden: hold Option while opening the menu (or set the showArtworkMenu default) to switch a
        // game with its own art (Custom Art folder or titles.json) over to the art found online.
        if (NSEvent.modifierFlags.contains(.option) || UserDefaults.standard.bool(forKey: "showArtworkMenu")),
           !library.gamesWithCustomArt.isEmpty {
            Menu("Use Found Art Instead") {
                ForEach(library.games.filter { library.gamesWithCustomArt.contains($0.id) }) { game in
                    Toggle(game.title, isOn: Binding(
                        get: { ArtFetcher.shared.prefersFoundArt(game.id) },
                        set: { ArtFetcher.shared.setPrefersFoundArt(game.id, $0) }))
                }
            }
        }
        Button("Show Games Folder") { NSWorkspace.shared.open(library.gamesFolder) }
        Button("Choose Games Folder…") { chooseFolder() }
        Button("Show Settings Folder") {
            try? FileManager.default.createDirectory(at: DockPaths.supportDir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(DockPaths.supportDir)
        }
        Toggle("Open at Login", isOn: $launchAtLogin)
            .onChange(of: launchAtLogin) { _, on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                }
            }
        Divider()
        Button("Quit RecompDock") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = library.gamesFolder
        panel.prompt = "Use Folder"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            library.gamesFolder = url
        }
    }
}
