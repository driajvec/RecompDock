<div align="center">

# 🎮 RecompDock User Manual

**Your Mac games, one click away.**
A desktop widget and a small menu bar app that launch the Switch and Switch 2 games already on your Mac, and can build new ones from your own game files.

[Install](#1-install) · [First run](#2-first-run) · [The widget](#3-the-widget) · [The menu](#4-the-menu-bar-app) · [Building games](#5-building-games) · [Updates](#6-check-for-update) · [Artwork](#7-artwork) · [Steam](#8-add-your-games-to-steam) · [Help](#10-troubleshooting) · [FAQ](#11-faq)

</div>

---

## At a glance

| | |
|---|---|
| **Runs on** | macOS 15 (Sequoia) or later |
| **Costs** | Nothing. Open source, MIT license |
| **Includes games?** | No. It launches apps you already have and builds from files you own |
| **Tracks you?** | No. There is no telemetry, analytics or usage ping of any kind |
| **Made of** | A menu bar app (does the work) and a widget (shows your games) |

> [!NOTE]
> Some features in this manual are still being tested. They're marked **🧪 Coming soon** and aren't in the current release yet. Everything without that mark works today.

---

## 1. Install

### Build it yourself (works today)

You'll need three things on your Mac:

- **macOS 15** or later
- **Xcode** (free from the App Store; open it once so it finishes setting up)
- **XcodeGen**: in Terminal, run `brew install xcodegen` (this needs [Homebrew](https://brew.sh))

No Apple developer account is needed. Then, in Terminal:

```sh
git clone https://github.com/driajvec/RecompDock.git
cd RecompDock
./scripts/install.sh
```

The script builds RecompDock, puts it in `/Applications` and starts it. Because you built it yourself, macOS opens it without any warnings.

**To update later**, go back to that folder and run:

```sh
git pull
./scripts/install.sh
```

It replaces the old copy in place and reloads the widget.

### Download a ready-made copy (first release coming soon)

Each release on the [Releases page](https://github.com/driajvec/RecompDock/releases) gets a ready-made `RecompDock-<version>.zip`. The first one isn't published yet; until it is, build it yourself as above. The download isn't notarized by Apple (that needs a paid developer account), so macOS will stop it the first time. Here's how to get past that once:

1. Unzip it and drag **RecompDock.app** into your **Applications** folder.
2. Open it. When macOS says it can't verify the app, click **Done**.
3. Open **System Settings → Privacy & Security**, scroll down, click **Open Anyway** next to RecompDock, and confirm.

If you prefer Terminal, this does the same thing:

```sh
xattr -dr com.apple.quarantine /Applications/RecompDock.app
```

To update a downloaded copy, replace the app with the newer download.

---

## 2. First run

1. **Look for the icon in your menu bar.** That's RecompDock. Everything starts from there.
2. **Put your games in one folder.** RecompDock looks in `~/Games/Game Apps` by default. Drop your game `.app` files there, or pick a different folder with **Choose Games Folder…** in the menu.
3. **Add the widget.** Right-click an empty spot on your desktop, choose **Edit Widgets**, search for **RecompDock**, and drag a size you like onto the desktop.
4. **Optional:** turn on **Open at Login** in the menu so RecompDock is always ready.

RecompDock watches your games folder. Add or remove an app and the widget catches up on its own.

> [!TIP]
> Your settings folder is `~/Library/Application Support/RecompDock`. The menu's **Show Settings Folder** opens it, so you never have to type that path.

---

## 3. The widget

The widget comes in four sizes:

| Size | What it shows |
|---|---|
| **Small** | One game with a **Play** button |
| **Medium** | One game with more room for its art and details |
| **Large** | Your games as icons; click any icon to play it |
| **Extra large** | Step through your games with the arrows |

- **Play** launches the game. (The widget asks the menu bar app to open it, so keep the menu bar app running.)
- **🧪 Coming soon: Switch or Switch 2.** A small label in the corner (top right on the extra large widget, by the game's details on medium, next to the badge on large) says which games you're looking at: **All**, **Switch** or **Switch 2**. If you have games for both, tap it to switch. It follows the menu's **Show** choice, and the menu follows it. Each game is tagged by itself; a Nintendo Switch 2 Edition counts as Switch 2.
- The **circular-arrows button** next to Play checks whether the game has a worthwhile update. While it works, the button reads **Checking…**. See [Check for update](#6-check-for-update).

**🧪 Coming soon: rotation.** The widget moves to the next game every 30 seconds. Click an arrow or an icon and it holds that game for a minute before carrying on. Turn it off under **Artwork → Rotate Games in Widget**.

---

## 4. The menu bar app

Click the RecompDock icon in the menu bar for:

| Menu item | What it does |
|---|---|
| **Your games** | Click any game to launch it. Under each name: Switch or Switch 2, and where its art came from |
| **🧪 Show** | **All**, **Switch 2** or **Switch**. The menu and the widget show only those games |
| **Compile Game** | Pick a game to build: Switch 2 `.nup` files, and Switch `.nsp`/`.xci` files. **Refresh List** looks for new files |
| **Check for Update** | Pick a game to see if a rebuild is worth it |
| **Show Build Log** | Opens the latest build's log in Console, including why a build couldn't start |
| **Rescan** | Reads the games folder again (handy after editing `titles.json`) |
| **Show Games Folder** | Opens your games folder in Finder |
| **Choose Games Folder…** | Points RecompDock at a different folder |
| **Show Settings Folder** | Opens `~/Library/Application Support/RecompDock` |
| **Open at Login** | Starts RecompDock when you log in |
| **Quit RecompDock** | Quits the app (the widget stops launching games until you open it again) |

🧪 Coming soon, also in this menu: **Add Games to Steam**, **Keep Steam Up to Date**, and an **Artwork** submenu (**Open Custom Art Folder**, **Look Up Missing Artwork**, **Look Up All Artwork Again**, **Set LaunchBox Page…**, **SteamGridDB Key…**, **Rotate Games in Widget**).

---

## 5. Building games

RecompDock can turn a game you own into a Mac app: a Switch 2 game from its `.nup` file, or (🧪 coming soon) a Switch game from its `.nsp`, `.xci`, `.nsz` or `.xcz` files. It doesn't include a recompiler. It runs the recomp tool you already use (such as nxnative, which builds both) and handles the busywork around it.

**Where the files go.** Put them in your game files folder (`~/Games/Game Files` by default):

- **Switch 2:** the `.nup` file, or a folder holding it.
- **Switch:** the game's files loose in the folder, or one folder per game. Loose files are grouped by the title ID in their names (`Game [010015100B514000][v0].nsp`), so the base game, its update and its DLC build together.
- **prod.keys:** Switch games need your `prod.keys`; Switch 2 games don't. RecompDock finds it by itself in the game files folder, the game's own folder, `~/.switch`, the Ryujinx and yuzu-family folders, or `~/Games`, and passes it to nxnative. Only if there's none anywhere does it ask you to put one in the game files folder. To point at a particular file, set `keysFile` in `recomp.json`.

### Set it up once

Create `recomp.json` in your settings folder. (If you pick a game before this file exists, RecompDock makes a starter one and opens it for you.) It looks like this:

```json
{
  "gameFilesFolder": "~/Games/Game Files",
  "toolFolder": "~/Games/Tools/my-recomp-tool",
  "buildCommand": "./build.sh {nup} --output {out} --temp {work}",
  "updateRepo": "owner/my-recomp-tool",
  "updateBranch": "main"
}
```

| Setting | What it means |
|---|---|
| `buildCommand` | The command that builds one game. RecompDock fills in `{nup}` (the `.nup`, or a folder of the Switch game's files), `{name}` (the game's name), `{out}` (where the finished `.app` goes), `{work}` (a temporary folder), `{tool}` (your tool folder) and `{keys}` (prod.keys, for Switch games). With nxnative you don't need `{keys}`: RecompDock adds `-k` itself |
| `toolFolder` | Your copy of the recomp tool. If it's a git checkout, each build remembers which version built it |
| `gameFilesFolder` | Where your game files live. Default: `~/Games/Game Files` |
| `keysFile` | Optional. Your `prod.keys`, if RecompDock can't find it by itself |
| `updateRepo` | Optional. The tool's GitHub repo (`owner/name`), used if `toolFolder` has no git remote |
| `updateBranch` | Optional. The branch to update the tool from. Default: `main` |

### Build a game

1. Open **Compile Game** in the menu and pick a game. With both kinds there, they're listed under **Switch 2** and **Switch**.
2. That's it. The build starts right away with nothing to answer. Pick more and they wait in line.
3. The menu shows progress. When it's done you get a notification, and the new app lands in your games folder.

**What happens to old copies?** If a game with the same name is already there, the old one goes to the **Trash** (not deleted), so you can always put it back. Your game files are never touched. Temporary build files are always cleaned up, even after a failed build.

### Problems it fixes for you

You shouldn't have to babysit a build. RecompDock handles these on its own:

- **A half-copied .nup.** Before building, it checks the file's size against its header. If the copy is incomplete, **Compile Game** shows it as "incomplete, copy it again" and won't start it, instead of wasting a long build.
- **Not enough disk space.** A build needs about twice the game's size plus 10 GB free. Before starting, RecompDock checks. If there isn't enough, it first clears leftovers only a build uses (old temporary build folders, old nxnative `<title ID>_build` work folders beside your game files, and Metal's old working folders from games). If that's still not enough, it tells you how many GB to free and doesn't start. If a disk still fills up mid-build, it says so plainly and doesn't retry.
- **A build that stops near the end.** The recomp tool's work folder (unpacked game files, rewritten code, shader caches) is kept until that game builds successfully, so building it again starts where it stopped instead of redoing the long shader step. It's removed after a successful build, or when RecompDock needs room.
- **Updating RecompDock during a build.** The build keeps running. When RecompDock starts again it picks the build back up and adds the game when it's done.
- **Missing Metal Toolchain.** It downloads it (`xcodebuild -downloadComponent MetalToolchain`) and carries on.
- **A newer Metal compiler than the tool was tested with.** It allows it (`--allow-other-metal` for nxnative) and lets you know small graphics glitches are possible.
- **The tool isn't on a branch.** When updating the tool it switches to `updateBranch` first. If you've made your own edits to the tool, it leaves them alone.
- **An out-of-date tool.** Before each build it brings the recomp tool up to date (a copy with your own changes is left as it is), so builds get nxnative's latest fixes.

Build logs live in `~/Library/Logs/RecompDock`.

---

## 6. Check for update

Recomp tools improve all the time. This tells you whether rebuilding a game is worth your time.

Click the **circular-arrows button** in the widget, or choose **Check for Update** in the menu. RecompDock:

1. compares the tool version that built the game with the newest one,
2. sorts the new changes into fixes, speed-ups and changes that mention your game,
3. counts the game's crash reports from the last 30 days,

and then gives you a plain answer:

| Verdict | Meaning |
|---|---|
| **Worth updating** | There are fixes aimed at this game, or it's been crashing and there are general fixes |
| **Probably worth it** | Nothing's clearly broken, but enough has improved that a rebuild should help |
| **Not worth it yet** | The changes are small and none are aimed at this game |

From there you can read the changes, or choose **Update Tool & Rebuild**. The old app goes to the Trash once the new one builds.

> [!NOTE]
> Games built before this feature existed don't record their tool version, so the check goes by the date the app was made.

---

## 7. Artwork

### Your own art (works today)

Each game shows its app icon and name. For nicer art or a description, create `titles.json` in your settings folder:

```json
[
  {
    "match": ["com.example.mygame", "my game"],
    "title": "My Game",
    "meta": "PLATFORMER • 2025",
    "desc": "A short line about the game, shown in the large widget.",
    "icon": "art/mygame-icon.png",
    "box": "art/mygame-box.png",
    "hero": "art/mygame-hero.png"
  }
]
```

| Field | What it does |
|---|---|
| `match` | Bits of the bundle id, file name or app name that identify the game (case doesn't matter) |
| `title`, `meta`, `desc` | The name, the small line above it, and the description |
| `icon`, `box`, `hero` | Image paths, relative to the settings folder or absolute |
| `app` | Adds an app that lives outside your games folder (a launcher or companion app, say) |

Save, then choose **Rescan**.

### Custom Art folder 🧪 Coming soon

The easiest way to pick your own art: drop images into the **Custom Art** folder. Choose **Artwork → Open Custom Art Folder** in the menu (it's `~/Library/Application Support/RecompDock/Custom Art`).

- **One folder per game**, named like the game in the menu (the app's file name works too). Case doesn't matter.
- **Name the images by what they are** (png, jpg, webp or heic):

| File | What it's used for |
|---|---|
| `box` (or `cover`) | The portrait cover |
| `character` (or `hero`, `art`) | The large character art on the right of the big widget |
| `logo` | The game's title logo, used by Steam |
| `background` (or `backdrop`) | The wide scene behind the widget |
| `icon` | Only if you want a carousel icon other than the game's own app icon |

For example: `Custom Art/Mario Tennis/box.png` and `Custom Art/Mario Tennis/background.jpg`.

- **Art in this folder always wins** over art found online. Anything you leave out is filled in with found art.
- **RecompDock never deletes anything in it.** It writes there only once: the first time it runs, it copies your own art (from `titles.json`, like your hand-picked pieces in `~/Games/Art/launcher-art`) into the folder, and any earlier art still on your Mac into each game's **Other Art** folder; move a file up a level and rename it to use it. If you had the build before character art, it also moves the copies of found art that build put in the folder into **Other Art**, so newer found art can show.
- Changes show in the widget within about 15 seconds. No Rescan needed.
- **To go back to found art** for a game, move its files (or its whole folder) out of Custom Art. Or hold **Option** while clicking the menu bar icon and tick the game under **Use Found Art Instead**.

### Art found for you 🧪 Coming soon

RecompDock looks up box art, a title logo, a background, a short description and a genre line for every game by itself, and makes character art from them. It checks, in order:

1. **LaunchBox Games Database**, no account needed: Switch 2 box art (North American box first), the clear logo and the background
2. **Steam store**, no key needed (exact name matches only, so it never grabs a soundtrack or DLC)
3. **SteamGridDB**, only for anything still missing, and only if you've added a key (see below)
4. **Wikipedia**, for games found nowhere else

**LaunchBox pages.** LaunchBox asks apps not to use its search, so RecompDock only opens the page of a game it knows. Mario Tennis Fever, Mario Kart World, Donkey Kong Bananza, Metroid Prime 4: Beyond, Hyrule Warriors: Age of Imprisonment and Kirby and the Forgotten Land are built in. For another game:

1. Choose **Artwork → Set LaunchBox Page…** and click **Open LaunchBox…**.
2. Find the game (pick its **Nintendo Switch 2** page when there is one) and copy the page's address.
3. Pick the game in the window, paste the address and click **Save**. It's looked up again straight away.

**Character art.** The large figure on the right of the big widget is cut out on your Mac by macOS's subject lifting (like Copy Subject in Photos), from the game's background art or its box art. If the cut-out is tiny, mostly lettering or several scattered pieces, it's thrown away and the widget shows the background scene instead. A title logo is never used as the large art, and nothing is uploaded. The carousel always shows each game's own app icon.

**Adding a SteamGridDB key (optional):** choose **Artwork → SteamGridDB Key…** in the menu, click **Get a Free Key…** (sign in at steamgriddb.com, then **Preferences → API**), paste the key and click **Save**. It only fills in art LaunchBox and Steam don't have.

- You can watch it work: the menu shows **Looking up art for …**, each game shows where its art came from, and the widget shows **Finding art…** while it looks.
- Nothing found? It tries again after six hours, or right away with **Artwork → Look Up Missing Artwork**.
- **Your own art always comes first**: the Custom Art folder, then `titles.json`. Found art only fills gaps. To use found art for a game that has its own, hold **Option** while clicking the menu bar icon and tick the game under **Use Found Art Instead**. Add `"keepArt": true` in `titles.json` to always keep yours.
- `found-art/lookup.log` in your settings folder lists each lookup step by step, so a miss can be explained.

Found images are saved in the `found-art` folder in your settings folder and stay on your Mac. The art belongs to its publishers and artists and is shown only on your own Mac. LaunchBox's images are uploaded by its users and used under its terms; RecompDock reads one game page at a time and never searches or bulk-downloads.

---

## 8. Add your games to Steam 🧪 Coming soon

Choose **Add Games to Steam** and every game appears in your Steam library as a non-Steam game, complete with cover, background, logo and icon.

- **Steam is open?** Steam only reads its game list when it starts, so RecompDock asks once: **Restart Steam** (it closes and reopens Steam for you) or **When I Quit Steam**.
- **Every Steam account** that has signed in on this Mac gets the games.
- **No duplicates.** A game that's already there is updated in place, keeping its play time and settings.
- **Backed up first.** Steam's game list is copied to `steam-backups` in your settings folder before anything changes (the last 20 are kept).
- **Keep Steam Up to Date** turns on after the first add, so new builds and new art follow automatically.

---

## 9. Your privacy

RecompDock doesn't collect anything. There's no account, no telemetry, no analytics and no usage ping. It only goes online to do something you asked for:

- checking a recomp tool for updates (git or GitHub),
- downloading Apple's Metal Toolchain when a build needs it,
- 🧪 looking up artwork from LaunchBox, Steam, SteamGridDB (with your key) and Wikipedia. Character art is cut out on your Mac.

Your games, files, art and logs stay on your Mac. The widget is sandboxed and can only read RecompDock's settings folder.

---

## 10. Troubleshooting

<details>
<summary><b>The widget says "No games yet"</b></summary>

Make sure the menu bar app is running (look for its icon) and that **Show Games Folder** opens the folder your games are actually in. Then choose **Rescan**.
</details>

<details>
<summary><b>Clicking Play does nothing</b></summary>

The widget launches games through the menu bar app. Open RecompDock from Applications so its menu bar icon is back, then try again.
</details>

<details>
<summary><b>I can't find RecompDock in Edit Widgets</b></summary>

Open RecompDock once from `/Applications`, then look again. If it still isn't listed, log out and back in.
</details>

<details>
<summary><b>After updating, the widget still looks like the old version</b></summary>

macOS sometimes keeps the old widget running. The install script tries to fix this and tells you if it couldn't. Logging out and back in always clears it.
</details>

<details>
<summary><b>The install script says "/Applications/RecompDock.app is a different app"</b></summary>

Something else with that name is already in Applications. Move it somewhere else, then run `./scripts/install.sh` again.
</details>

<details>
<summary><b>A build says "The .nup is incomplete; copy it again"</b></summary>

The file didn't finish copying. Copy it again from the original, then pick it in **Compile Game**.
</details>

<details>
<summary><b>A build says "Set buildCommand in recomp.json first"</b></summary>

RecompDock opened `recomp.json` for you. Fill in `buildCommand` with the command you use to build one game (see [section 5](#5-building-games-from-nup-files)).
</details>

<details>
<summary><b>A build finished but no app appeared</b></summary>

Your build command needs to leave the `.app` in `{out}` or `{work}`. Check **Show Build Log** to see where it went.
</details>

<details>
<summary><b>The recomp tool "has your own changes in it, so it wasn't updated"</b></summary>

That's on purpose, so your edits are never overwritten. Commit or undo them in the tool's folder if you want RecompDock to update it.
</details>

<details>
<summary><b>"Couldn't reach GitHub" during Check for update</b></summary>

Check your internet connection and the `updateRepo` name in `recomp.json`, then try again.
</details>

<details>
<summary><b>I want an old build back</b></summary>

Open the Trash, find the game, and choose **Put Back**. RecompDock never deletes an old build outright.
</details>

---

## 11. FAQ

**Does RecompDock come with games?**
No. It launches apps already on your Mac and builds from game files you own. Nothing in the repo ships any games or art.

**Do I need an Apple developer account?**
No. Building it yourself uses free ad hoc signing.

**Does it work on Intel Macs or older macOS?**
It needs macOS 15 or later. Whether a particular game runs well is up to that game and your recomp tool.

**Can I use any recompiler?**
Yes, if it can be run with one command. Put that command in `buildCommand`.

**Will it mess with my files?**
It never touches your game files, and replaced games go to the Trash rather than being deleted.

**How do I uninstall it?**
Choose **Quit RecompDock**, remove the widget from your desktop, and drag `/Applications/RecompDock.app` to the Trash. To clear everything, also delete `~/Library/Application Support/RecompDock` and `~/Library/Logs/RecompDock`.

**Where do I report a bug or ask for something?**
Open an [issue on GitHub](https://github.com/driajvec/RecompDock/issues). Include what you did, what happened, and the build log if it's about a build.

---

## For contributors

- `main` is what's released. New features are tested on `feature/…` branches first; they're the 🧪 items above.
- The project is generated with XcodeGen from `project.yml`. Run `./scripts/install.sh` to build, install and reload the widget in one go.
- The app lives in `Host/`, the widget in `WidgetExtension/`, and code they share in `Shared/`.

<div align="center">

Made for people who just want to play. MIT licensed.

</div>
