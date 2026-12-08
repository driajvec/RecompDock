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
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        if library.games.isEmpty {
            Text("No games in \(DockPaths.display(library.gamesFolder.path))")
        } else {
            ForEach(library.games) { game in
                Button(game.title) { library.launch(game) }
            }
        }
        if let err = library.lastError {
            Divider()
            Text(err)
        }
        Divider()
        Button("Rescan") { library.rescan() }
            .keyboardShortcut("r")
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
