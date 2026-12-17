import WidgetKit
import SwiftUI
import AppIntents
import AppKit
import ImageIO

// MARK: - Data

private let selectedIDKey = "selectedGameID"
private let lastTapKey = "lastTapAt"
/// After an arrow or icon tap, the widget holds still this long before rotating again.
private let holdAfterTap: TimeInterval = 60
/// Where the rotation is: the game shown before the next step, when that step comes, and the tap and
/// speed it was worked out from (so a refresh continues the rotation instead of restarting it).
private let rotationBaseKey = "rotationBaseID"
private let rotationStepKey = "rotationNextStepAt"
private let rotationTapKey = "rotationTapAt"
private let rotationEveryKey = "rotationEvery"
/// Rotation steps per timeline: few right after a tap so the tap shows fast, more otherwise.
private let stepsAfterTap = 3
private let stepsPerTimeline = 20

/// The games for the menu's Show choice (All, Switch 2 or Switch).
private func loadGames() -> [DockGame] {
    DockCatalogStore.load()?.shownGames ?? []
}

private func selectedIndex(in games: [DockGame]) -> Int {
    guard !games.isEmpty else { return 0 }
    if let id = UserDefaults.standard.string(forKey: selectedIDKey),
       let i = games.firstIndex(where: { $0.id == id }) {
        return i
    }
    return 0
}

private func select(_ index: Int, in games: [DockGame]) {
    guard !games.isEmpty else { return }
    let n = games.count
    let i = ((index % n) + n) % n
    UserDefaults.standard.set(games[i].id, forKey: selectedIDKey)
    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastTapKey)
}

// MARK: - Images (downsampled so the extension stays well under its memory limit)

private let imageCache: NSCache<NSString, NSImage> = {
    let c = NSCache<NSString, NSImage>()
    c.countLimit = 40
    return c
}()

private func downsampled(_ url: URL, maxPixels: Int) -> NSImage? {
    let key = "\(url.path)#\(maxPixels)" as NSString
    if let hit = imageCache.object(forKey: key) { return hit }
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixels,
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    imageCache.setObject(img, forKey: key)
    return img
}

private func image(at path: String?, maxPixels: Int) -> NSImage? {
    // The menu bar app makes small copies of the art; a large original is never opened here.
    guard let path, let url = WidgetArt.fileForWidget(path, maxPixels: maxPixels) else { return nil }
    return downsampled(url, maxPixels: maxPixels)
}

extension DockGame {
    func icon() -> NSImage? { image(at: iconPath, maxPixels: WidgetArt.iconPixels) }
    func boxArt() -> NSImage? { image(at: boxPath, maxPixels: WidgetArt.boxPixels) }
    func heroArt() -> NSImage? { image(at: heroPath, maxPixels: WidgetArt.heroPixels) }
    func backgroundArt() -> NSImage? { image(at: backgroundPath, maxPixels: WidgetArt.backgroundPixels) }
}

// MARK: - Intents

struct SelectGameIntent: AppIntent {
    static var title: LocalizedStringResource = "Select Game"
    static var isDiscoverable: Bool = false
    @Parameter(title: "Index") var index: Int

    init() { self.index = 0 }
    init(index: Int) { self.index = index }

    func perform() async throws -> some IntentResult {
        select(index, in: loadGames())
        return .result()
    }
}

struct CycleGameIntent: AppIntent {
    static var title: LocalizedStringResource = "Cycle Game"
    static var isDiscoverable: Bool = false
    @Parameter(title: "Delta") var delta: Int

    init() { self.delta = 1 }
    init(delta: Int) { self.delta = delta }

    func perform() async throws -> some IntentResult {
        let games = loadGames()
        select(selectedIndex(in: games) + delta, in: games)
        return .result()
    }
}

// MARK: - Timeline

struct DockEntry: TimelineEntry {
    let date: Date
    let games: [DockGame]
    let selectedIndex: Int
    var checkingID: String? = nil
    /// The corner label: "All", "Switch" or "Switch 2"; nil when no game is tagged with a system.
    var systemLabel: String? = nil
    /// True when games of both systems are installed, so a tap on the label switches between them.
    var canSwitchSystem = false
    var shownSystem: GameSystem? = nil
    var selected: DockGame? { games.indices.contains(selectedIndex) ? games[selectedIndex] : nil }
}

struct DockProvider: TimelineProvider {
    func placeholder(in context: Context) -> DockEntry {
        DockEntry(date: Date(), games: [], selectedIndex: 0)
    }

    private func current(_ catalog: DockCatalog?) -> DockEntry {
        let games = catalog?.shownGames ?? []
        let systems = catalog?.systems ?? []
        let shown = catalog?.effectiveShow
        return DockEntry(date: Date(), games: games, selectedIndex: selectedIndex(in: games),
                         checkingID: DockStatus.checkingID(),
                         systemLabel: systems.isEmpty ? nil : (shown?.label ?? (systems.count == 1 ? systems[0].label : "All")),
                         canSwitchSystem: systems.count > 1, shownSystem: shown)
    }

    func getSnapshot(in context: Context, completion: @escaping (DockEntry) -> Void) {
        completion(current(DockCatalogStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DockEntry>) -> Void) {
        // Remember the size macOS gives each family (handy when tuning the layout).
        let defaults = UserDefaults.standard
        defaults.set("\(Int(context.displaySize.width))x\(Int(context.displaySize.height))",
                     forKey: "displaySize.\(context.family)")
        let catalog = DockCatalogStore.load()
        let now = current(catalog)
        // Rotation: step through the games on a timer, starting from the one picked last.
        // Turned off from the menu ("Rotate Games in Widget"), which writes 0.
        // A tap on an arrow or icon holds the widget on that game for a while, so taps never fight it.
        let every = max(catalog?.rotateSeconds ?? 30, 0)
        let n = now.games.count
        guard every > 0, n > 1 else {
            // The host app reloads timelines whenever the games folder changes; hourly refresh is a safety net.
            // With no games read (say, right after the Mac starts), look again in a minute instead.
            let wait: TimeInterval = n == 0 ? 60 : 3600
            completion(Timeline(entries: [now], policy: .after(Date().addingTimeInterval(wait))))
            return
        }
        let tapAt = defaults.double(forKey: lastTapKey)
        let lastTap = Date(timeIntervalSince1970: tapAt)
        var start = now.selectedIndex
        var firstStep = max(now.date.addingTimeInterval(every), lastTap.addingTimeInterval(holdAfterTap))
        // Carry on with the rotation already under way (same tap, same speed), so a refresh keeps its
        // place and its timing instead of starting over from the tapped game.
        let savedStep = Date(timeIntervalSince1970: defaults.double(forKey: rotationStepKey))
        if defaults.double(forKey: rotationTapKey) == tapAt,
           defaults.double(forKey: rotationEveryKey) == every,
           let baseID = defaults.string(forKey: rotationBaseKey),
           let base = now.games.firstIndex(where: { $0.id == baseID }) {
            if now.date >= savedStep {
                let done = Int(now.date.timeIntervalSince(savedStep) / every) + 1
                start = base + done
                firstStep = savedStep.addingTimeInterval(Double(done) * every)
            } else {
                start = base
                firstStep = savedStep
            }
        }
        start %= n
        defaults.set(now.games[start].id, forKey: rotationBaseKey)
        defaults.set(firstStep.timeIntervalSince1970, forKey: rotationStepKey)
        defaults.set(tapAt, forKey: rotationTapKey)
        defaults.set(every, forKey: rotationEveryKey)
        // Right after a tap, WidgetKit draws every entry of the new timeline before the tap shows, so a
        // short timeline makes the tap quick. Taps are rare, so the extra refreshes this asks for are few.
        let justTapped = abs(now.date.timeIntervalSince(lastTap)) < 10
        let steps = justTapped ? stepsAfterTap : stepsPerTimeline
        var entries = [DockEntry(date: now.date, games: now.games, selectedIndex: start,
                                 checkingID: now.checkingID, systemLabel: now.systemLabel,
                                 canSwitchSystem: now.canSwitchSystem, shownSystem: now.shownSystem)]
        for k in 1...steps {
            entries.append(DockEntry(date: firstStep.addingTimeInterval(Double(k - 1) * every), games: now.games,
                                     selectedIndex: (start + k) % n,
                                     checkingID: now.checkingID, systemLabel: now.systemLabel,
                                     canSwitchSystem: now.canSwitchSystem, shownSystem: now.shownSystem))
        }
        // Ask again after the last step; the next timeline picks up where this one ends.
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

// MARK: - Views

private struct Pill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color.black.opacity(0.32), in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.2), lineWidth: 1))
    }
}

private struct ArtImage: View {
    let image: NSImage?
    var mode: ContentMode = .fill
    var body: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .widgetAccentedRenderingMode(.fullColor)
                .aspectRatio(contentMode: mode)
        } else {
            Color.gray.opacity(0.3)
        }
    }
}

struct DockWidgetView: View {
    @Environment(\.widgetFamily) var family
    @Environment(\.widgetContentMargins) private var systemMargins
    let entry: DockEntry

    var body: some View {
        Group {
            if let game = entry.selected {
                switch family {
                case .systemSmall: small(game).padding(systemMargins)
                case .systemMedium: medium(game).padding(systemMargins)
                case .systemLarge: large.padding(systemMargins)
                default: extraLarge(game)
                }
            } else {
                empty.padding(systemMargins)
            }
        }
        .containerBackground(for: .widget) { backdrop }
    }

    // The selected game's background scene, darkened so text and art stay readable.
    @ViewBuilder private var backdrop: some View {
        if family != .systemSmall, let bg = entry.selected?.backgroundArt() {
            ZStack {
                ArtImage(image: bg, mode: .fill)
                LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.7)],
                               startPoint: .top, endPoint: .bottom)
            }
            .allowsHitTesting(false)
        } else {
            Color.clear
        }
    }

    // Up to `size` icons, starting with the selected game and wrapping around, so the selection
    // always sits in the first slot and the row scrolls under it.
    private func visibleIndices(_ size: Int) -> [Int] {
        let total = entry.games.count
        guard total > 0 else { return [] }
        return (0..<min(size, total)).map { (entry.selectedIndex + $0) % total }
    }

    private var badge: some View {
        Text("RECOMPDOCK")
            .font(.system(size: 10, weight: .heavy))
            .tracking(0.8)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.primary.opacity(0.18), lineWidth: 1))
    }

    private var countLabel: some View {
        let n = entry.games.count
        let kind = entry.shownSystem.map { " \($0.label)" } ?? ""
        return Text(n == 1 ? "1\(kind) Game Installed" : "\(n)\(kind) Games Installed")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary.opacity(0.85))
    }

    /// The small system label in a corner. With games of both systems installed, a tap moves it on:
    /// All, Switch 2, Switch. The menu's Show submenu does the same.
    @ViewBuilder private var systemTag: some View {
        if let label = entry.systemLabel {
            let tag = HStack(spacing: 4) {
                Text(label.uppercased()).font(.system(size: 9, weight: .heavy)).tracking(0.6)
                if entry.canSwitchSystem {
                    Image(systemName: "arrow.left.arrow.right").font(.system(size: 7, weight: .bold))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .modifier(Pill())
            if entry.canSwitchSystem {
                Link(destination: DockURL.nextSystem) { tag }
                    .help("Switch between All, Switch 2 and Switch")
                    .accessibilityLabel("Showing \(label). Tap to switch.")
            } else {
                tag
            }
        }
    }

    private func arrow(_ delta: Int) -> some View {
        // Steps from the game on screen (the widget may have rotated since the last tap).
        Button(intent: SelectGameIntent(index: entry.selectedIndex + delta)) {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .frame(width: 26, height: 26)
                .background(Color.black.opacity(0.32), in: Circle())
                .overlay(Circle().stroke(Color.primary.opacity(0.18), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func iconRow(size: CGFloat, window: Int, spacing: CGFloat = 10) -> some View {
        HStack(spacing: spacing) {
            ForEach(visibleIndices(window), id: \.self) { idx in
                let game = entry.games[idx]
                let isSelected = idx == entry.selectedIndex
                Button(intent: SelectGameIntent(index: idx)) {
                    VStack(spacing: 4) {
                        ArtImage(image: game.icon())
                            .frame(width: isSelected ? size + 6 : size, height: isSelected ? size + 6 : size)
                            .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
                            .opacity(isSelected ? 1 : 0.8)
                        Capsule()
                            .fill(isSelected ? Color.primary.opacity(0.9) : Color.clear)
                            .frame(width: 22, height: 3)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Play, with a small Check for update button beside it.
    private func playButton(_ game: DockGame) -> some View {
        HStack(spacing: 6) {
            Link(destination: DockURL.launch(game)) {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill").font(.system(size: 10))
                    Text("Play").font(.system(size: 12, weight: .bold))
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 6)
                .modifier(Pill())
            }
            if entry.checkingID == game.id {
                // While the menu bar app checks, show that it's busy and take the button away.
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Checking…").font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .frame(height: 27)
                .modifier(Pill())
                .accessibilityLabel("Checking for update")
            } else {
                Link(destination: DockURL.checkUpdate(game)) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 27, height: 27)
                        .modifier(Pill())
                }
                .help("Check for update")
                .accessibilityLabel("Check for update")
            }
        }
    }

    // Extra large: drawn straight on the system's widget background, with no system margins.
    // Layers, back to front: carousel, character art (full widget height), then arrows and text.
    private func extraLarge(_ game: DockGame) -> some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let top: CGFloat = 16
            let iconSize: CGFloat = 88
            let rowHeight = iconSize + 6 + 7          // selected icon grows by 6, plus the indicator
            let headerHeight: CGFloat = 22
            let infoTop = top + headerHeight + 8 + rowHeight + 10
            let infoHeight = h - infoTop - 14         // room below the carousel, down to the bottom
            let coverHeight: CGFloat = 140
            let coverWidth: CGFloat = 87
            // Text runs from the cover to just short of where the character art can start (half width).
            let textWidth = w * 0.5 - (14 + coverWidth + 14) - 8
            let header = Text("RECOMPDOCK").font(.system(size: 10, weight: .heavy))
            // As many icons as fit between the arrows (6 on a MacBook's extra-large widget):
            // row starts at 14 + 30, the right arrow takes the last 36, the selected icon grows by 6.
            let fits = max(1, Int((w - 44 - 36 - 6 + 14) / (iconSize + 14)))

            ZStack(alignment: .topLeading) {
                // Carousel: the first slot (just right of the left arrow) is always the selected game.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { badge; countLabel }
                        .frame(height: headerHeight)
                    HStack(spacing: 0) {
                        iconRow(size: iconSize, window: min(entry.games.count, fits), spacing: 14)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, entry.games.count > 1 ? 30 : 0)
                    .frame(height: rowHeight)
                }
                .padding(.horizontal, 14)
                .padding(.top, top)

                // Character art: full widget height, centred ~75% across.
                if let hero = game.heroArt() {
                    ArtImage(image: hero, mode: .fit)
                        .frame(maxWidth: w * 0.5, maxHeight: h)
                        .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
                        .position(x: w * 0.75, y: h / 2)
                        .allowsHitTesting(false)   // never cover the carousel's buttons
                } else if game.backgroundPath == nil, let icon = game.icon() {
                    // No character art: the background scene shows on its own; the icon only without one.
                    ArtImage(image: icon, mode: .fit)
                        .frame(width: 160, height: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
                        .position(x: w * 0.75, y: h / 2)
                        .allowsHitTesting(false)
                }

                // System label in the top-right corner.
                systemTag
                    .frame(height: headerHeight)
                    .frame(width: w - 28, alignment: .trailing)
                    .padding(.horizontal, 14)
                    .padding(.top, top)

                // Arrows at the far edges, lined up with the carousel (same spacing, header hidden).
                if entry.games.count > 1 {
                    VStack(spacing: 8) {
                        header.frame(height: headerHeight).hidden()
                        HStack { arrow(-1); Spacer(); arrow(1) }
                            .frame(height: rowHeight)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, top)
                }

                // Cover, then title, info, description and Play using the room below the carousel.
                HStack(alignment: .bottom, spacing: 14) {
                    ArtImage(image: game.boxArt() ?? game.icon(), mode: .fit)
                        .frame(maxWidth: coverWidth, maxHeight: coverHeight, alignment: .bottom)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .frame(width: coverWidth, height: coverHeight, alignment: .bottom)
                    VStack(alignment: .leading, spacing: 4) {
                        Spacer(minLength: 0)
                        Text(game.title).font(.system(size: 18, weight: .bold))
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        if game.findingArt == true { findingArt }
                        Text(game.meta).font(.system(size: 10, weight: .bold)).tracking(0.5)
                            .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                        Text(game.desc).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.88))
                            .lineLimit(4).padding(.bottom, 4)
                        playButton(game)
                    }
                    .frame(width: textWidth, height: infoHeight, alignment: .bottomLeading)
                }
                .padding(.leading, 14)
                .offset(y: infoTop)
            }
            .frame(width: w, height: h, alignment: .topLeading)
        }
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) { badge; systemTag; Spacer(); countLabel }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                ForEach(Array(entry.games.prefix(4).enumerated()), id: \.offset) { _, game in
                    Link(destination: DockURL.launch(game)) {
                        VStack(spacing: 6) {
                            ArtImage(image: game.icon())
                                .frame(width: 96, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            Text(game.findingArt == true ? "Finding art…" : game.title)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1).truncationMode(.tail)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
    }

    private func medium(_ game: DockGame) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                iconRow(size: 62, window: 4)
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(game.title).font(.system(size: 13, weight: .bold)).lineLimit(1)
                    if game.findingArt == true { findingArt }
                    else {
                        HStack(spacing: 6) {
                            systemTag
                            Text(game.meta).font(.system(size: 8.5, weight: .bold)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 6)
                playButton(game)
            }
        }
        .padding(14)
    }

    private func small(_ game: DockGame) -> some View {
        VStack(spacing: 8) {
            ArtImage(image: game.icon())
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            Text(game.title).font(.system(size: 11, weight: .bold)).lineLimit(2).multilineTextAlignment(.center)
            if game.findingArt == true { findingArt }
            HStack(spacing: 8) {
                if entry.games.count > 1 { arrow(-1) }
                if entry.games.count > 1 { arrow(1) }
            }
        }
        .padding(10)
        .widgetURL(DockURL.launch(game))
    }

    /// Shown while the menu bar app looks up a game's art.
    private var findingArt: some View {
        HStack(spacing: 4) {
            ProgressView().controlSize(.mini)
            Text("Finding art…").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "gamecontroller").font(.system(size: 28))
            Text("No games yet").font(.system(size: 13, weight: .bold))
            Text("Put your game apps in ~/Games/Game Apps (or pick a folder from the RecompDock menu).")
                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(16)
        .widgetURL(DockURL.open)
    }
}

@main
struct RecompDockWidget: Widget {

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: widgetKind, provider: DockProvider()) { entry in
            DockWidgetView(entry: entry)
        }
        .configurationDisplayName("RecompDock")
        .description("Launch the game apps you already have, right from the desktop.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}
