# RecompDock

I wanted a simple way to launch the games I already had on my Mac without digging through folders. RecompDock is a desktop widget plus a small menu bar app that does just that.

It doesn't include or download any games. It launches apps that are already on your Mac and can run your own recomp tool to build one from a .nup you own.

📖 **New here? Read the [RecompDock User Manual](docs/MANUAL.md)** for setup, building games, updates and troubleshooting, step by step.

## How it works

- The menu bar app looks in `~/Games/Game Apps` (you can pick another folder from its menu), finds every `.app` in it, and writes a small catalog to `~/Library/Application Support/RecompDock`. It watches the folder and updates when apps come or go.
- The widget reads that catalog and shows the games. Clicking **Play** (or an icon in the large widget) asks the menu bar app to open the game.
- The menu bar menu also lists the games, so you can launch from there too.

The widget comes in small, medium, large and extra large. In the extra large one you can step through the games with the arrows.

## Install

### Build it yourself (works today, free)

You need macOS 15 or later, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). No Apple developer account is needed; the app is signed ad hoc for your own Mac, and since you built it, macOS doesn't block it.

```
git clone https://github.com/driajvec/RecompDock.git
cd RecompDock
./scripts/install.sh
```

That builds the app, puts it in `/Applications`, and starts it. Then right-click the desktop, choose **Edit Widgets**, search for RecompDock and drag it out. Running `./scripts/install.sh` again updates it in place.

### Download a release

Each [release](https://github.com/driajvec/RecompDock/releases) has a ready-made `RecompDock-<version>.zip`. It needs macOS 15 or later and nothing else.

The download is signed ad hoc, not notarized by Apple (that needs a paid developer account), so macOS blocks it the first time:

1. Unzip it and drag `RecompDock.app` into `/Applications`.
2. Open it. When macOS says it can't verify the app, click **Done**.
3. Open **System Settings > Privacy & Security**, scroll down and click **Open Anyway** next to RecompDock, then confirm.

Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/RecompDock.app`, then open it.

Then add the widget as above. To update, replace the app with the newer download.

### First run

- Put your game apps in `~/Games/Game Apps`, or choose another folder from the RecompDock menu bar icon (**Choose Games Folder…**).
- To have it start when you log in, turn on **Open at Login** in the same menu.

## Your own titles and artwork

By default each game shows its app icon and name. If you want nicer art or a description, create `~/Library/Application Support/RecompDock/titles.json` (the menu has **Show Settings Folder**). See `titles.example.json`:

- `match`: bits of the bundle id, file name or app name to match (case doesn't matter)
- `title`, `meta`, `desc`: text shown in the widget
- `icon`, `box`, `hero`: image paths, relative to that folder (for example `art/mygame-hero.png`), or absolute
- `app`: an extra app to show even though it lives outside the games folder

Then choose **Rescan** from the menu. Artwork stays on your Mac; nothing in this repo ships any.

## Building games from .nup files (test branch)

The menu bar app can also build a game for you. RecompDock doesn't include a recompiler; it runs the one you already use, on .nup dumps of games you own.

1. Create `recomp.json` in the settings folder (see `recomp.example.json`). Choosing a .nup before it exists creates a starter file.
   - `buildCommand`: the command that builds one game. RecompDock fills in `{nup}`, `{name}`, `{out}` (where the finished `.app` should end up; RecompDock also looks in `{work}`), `{work}` (temporary files) and `{tool}`.
   - `toolFolder`: your copy of the recomp tool. If it's a git checkout, each build records which version of the tool it used.
   - `gameFilesFolder`: where your .nup files are (default `~/Games/Game Files`).
2. Open **Compile .nup** in the menu and pick one. The build starts straight away, with nothing to answer. Picking more queues them.
3. When it finishes you get a notification, and the new app is moved into your games folder. If an app with that name is already there, it goes to the Trash (not deleted) and the new build takes its place, so you can put the old one back from the Trash. The temporary build folder is always deleted, after a failed build too, and leftovers from earlier builds are cleared when RecompDock starts. The .nup is never touched. Logs are in `~/Library/Logs/RecompDock`.

RecompDock fixes common setup problems on its own, so a build needs nothing from you:

- **Incomplete .nup:** before building, it compares the file's size with the size in its header. A file that was only partly copied isn't built; you get a message to copy it again.
- **Missing Metal Toolchain:** it runs `xcodebuild -downloadComponent MetalToolchain` itself, then builds (and retries once if the build still asks for it).
- **Untested Metal compiler:** it adds `--allow-other-metal` for nxnative unless your command already has it, and tells you when the compiler differs from the one nxnative was tested with (small graphics glitches are possible).
- **Recomp tool not on a branch:** when updating the tool, it checks out `updateBranch` (default `main`) and fast-forwards it. A tool copy with your own edits is left as it is.
- **Out-of-date recomp tool:** if a build fails and a newer version of the tool is out, it updates the tool and builds once more.

## Check for update

The circular-arrows button next to **Play** in the widget (and **Check for Update** in the menu) compares the tool version a game was built with against the latest in the tool's repo (`toolFolder`'s git remote, or `updateRepo` on GitHub). It sorts the newer changes into fixes, speed-ups and changes that mention the game, counts the game's crash reports from the last 30 days, and tells you whether a rebuild is worth it. From there you can open the changes, or update the tool and rebuild; the old app goes to the Trash.

Games built before this feature have no record of their tool version, so the check goes by when the app was made.

## Notes

- The widget is sandboxed and can only read `~/Library/Application Support/RecompDock`. It never touches the games themselves; launching goes through the menu bar app.
- If the widget shows "No games yet", check that the menu bar app is running and pointed at the right folder.

## License

MIT
