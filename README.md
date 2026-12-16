# RecompDock

I wanted a simple way to launch the games I already had on my Mac without digging through folders. RecompDock is a desktop widget plus a small menu bar app that does just that.

It's for natively recompiled Switch and Switch 2 games. It doesn't include or download any games. It launches apps that are already on your Mac and can run your own recomp tool (such as nxnative) to build one from game files you own: a Switch 2 `.nup`, or a Switch game's `.nsp`/`.xci` files.

📖 **New here? Read the [RecompDock User Manual](docs/MANUAL.md)** for setup, building games, updates and troubleshooting, step by step.

## How it works

- The menu bar app looks in `~/Games/Game Apps` (you can pick another folder from its menu), finds every `.app` in it, and writes a small catalog to `~/Library/Application Support/RecompDock`. It watches the folder and updates when apps come or go.
- The widget reads that catalog and shows the games. Clicking **Play** (or an icon in the large widget) asks the menu bar app to open the game.
- The menu bar menu also lists the games, so you can launch from there too.

The widget comes in small, medium, large and extra large. In the extra large one you can step through the games with the arrows.

Each game is tagged **Switch** or **Switch 2** by itself, from the title ID nxnative writes into the app. A Nintendo Switch 2 Edition counts as Switch 2 even when it's packed under its Switch title ID: RecompDock also looks for the Switch 2 program inside the app, how RecompDock built it, and a `.nup` for it in your game files folder. The menu's **Show** submenu (All / Switch 2 / Switch) picks which games the menu and widget show, and the small label in the widget's corner does the same with a tap.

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

## Artwork, found for you

Each game gets box art, a title logo, a background scene, character art, a short description and a genre line on its own. After every scan, the menu bar app looks up each game by its app name, in this order, and takes each piece from the first place that has it:

- **LaunchBox Games Database**, no account or key: box art (the Switch 2 edition and the North American box first), the clear logo and the fan-art background. LaunchBox asks apps not to use its search or bulk download, so RecompDock never searches it: it opens only the page of a game whose LaunchBox number it knows. Mario Tennis Fever, Mario Kart World, Donkey Kong Bananza, Metroid Prime 4: Beyond, Hyrule Warriors: Age of Imprisonment and Kirby and the Forgotten Land are built in. For any other game, find it on LaunchBox yourself, then choose **Artwork → Set LaunchBox Page…**, pick the game and paste the page's address.
- **Steam store**, no key: the 600×900 library cover, the logo, the wide library background, the short description, genres and year. Only an exact name match is used, so a soundtrack or DLC is never picked.
- **SteamGridDB**, the fan art library, only for what's still missing and only if you add a free key under **Artwork → SteamGridDB Key…** (kept in `steamgriddb.key` in the settings folder).
- **Wikipedia**, no key, for games found nowhere else: the cover from the game's article and its first two sentences.

**Character art** (the large figure on the right of the big widget) is then made on your Mac: macOS's subject lifting, the same feature as Copy Subject in Photos, cuts the main character out of the game's background art, or out of its box art. A cut-out that's tiny, mostly lettering or several scattered pieces is thrown away, and the widget shows the background scene on its own. A title logo is never used as the large art. Nothing is uploaded.

Each game's own app icon is its icon in the widget's carousel.

Images are saved in the `found-art` folder inside the settings folder (apart from your own art) and stay on your Mac. A game that finds nothing is tried again each time RecompDock starts and after six hours, or straight away from the menu's **Artwork** submenu (**Look Up Missing Artwork**, or **Look Up All Artwork Again**). Adding a SteamGridDB key later looks every game up again by itself.

`found-art/lookup.log` lists each lookup step by step (the name searched, what LaunchBox, Steam and Wikipedia answered, and why a character cut-out was kept or thrown away), so a miss can be explained. You can see the lookup as it happens: the menu shows "Looking up art for …" and then what was found and what wasn't, each game in the menu has a second line saying where its art came from (LaunchBox, Steam, SteamGridDB, Wikipedia, Custom Art folder, Your art, or No art found online), and the widget shows "Finding art…" on a game while it's being looked up.

### Custom Art folder

Choose **Artwork → Open Custom Art Folder** (`~/Library/Application Support/RecompDock/Custom Art`). Make one folder per game, named like the game in the menu (or its app's file name), and put in any of `box` (or `cover`), `character` (or `hero`, `art`: the large character art), `logo` (the title logo, used by Steam), `background` (or `backdrop`) and `icon`, as png, jpg, webp or heic. For example `Custom Art/Mario Tennis/box.png`. Art in this folder always wins over found art and `titles.json`; anything left out is filled in. Changes show within about 15 seconds.

RecompDock never deletes anything in this folder and only writes to it once: the first time it runs, it copies your own art from `titles.json` in (plus any earlier art still on the Mac, into each game's `Other Art` folder, which isn't used) so nothing is lost. Updating from the build before character art does the same once, and also moves the copies of found art that the earlier build put there into `Other Art`, so better found art can show. To go back to found art for a game, move its files out of the folder, or use **Use Found Art Instead** below.

Your own art (the Custom Art folder, then `titles.json`) comes first. Found art fills in only what's missing (a game with no art of its own, or a missing background or logo). To show the found art for a game that has its own:

- hold **Option** while clicking the menu bar icon and tick the game under **Use Found Art Instead**. `"keepArt": true` in `titles.json` always keeps your art.

If the Option menu doesn't appear, `defaults write io.github.driajvec.recompdock showArtworkMenu -bool YES` shows it all the time.

The art belongs to the game publishers and artists and is used here only for display on your own Mac; LaunchBox's images are uploaded by its users and used under its terms (its pages are read one at a time, never searched or bulk-downloaded); Steam's store data comes under Valve's Steam terms, SteamGridDB under its own terms, and Wikipedia text is CC BY-SA. RecompDock doesn't ship or share any of it.

## Rotation

The widget moves to the next game every 30 seconds by itself. A tap on an arrow or an icon picks that game and holds it for one minute before rotation carries on. Turn it off with **Artwork → Rotate Games in Widget** in the menu.

## Your own titles and artwork

If you'd rather pick the art yourself, or a game isn't found, create `~/Library/Application Support/RecompDock/titles.json` (the menu has **Show Settings Folder**). See `titles.example.json`:

- `match`: bits of the bundle id, file name or app name to match (case doesn't matter)
- `title`, `meta`, `desc`: text shown in the widget
- `icon`, `box`, `hero`, `background`: image paths, relative to that folder (for example `art/mygame-hero.png`), or absolute
- `keepArt`: `true` to always show this art, even if the game is ticked under Use Found Art Instead
- `app`: an extra app to show even though it lives outside the games folder
- `system`: `switch` or `switch2`, only for an app RecompDock can't tag by itself (apps from nxnative are tagged automatically)

Then choose **Rescan** from the menu. Artwork stays on your Mac; nothing in this repo ships any.

## Building games (test branch)

The menu bar app can also build a game for you. RecompDock doesn't include a recompiler; it runs the one you already use, on games you own: Switch 2 `.nup` files (or a folder holding one), and Switch `.nsp`, `.xci`, `.nsz` or `.xcz` files, loose or one folder per game. Loose Switch files are grouped by the title ID in their names, so a base game, its update and DLC build together.

1. Create `recomp.json` in the settings folder (see `recomp.example.json`). Choosing a game before it exists creates a starter file.
   - `buildCommand`: the command that builds one game. RecompDock fills in `{nup}` (the .nup, or a folder of the Switch game's files), `{name}`, `{out}` (where the finished `.app` should end up; RecompDock also looks in `{work}`), `{work}` (temporary files), `{tool}` and `{keys}`.
   - `toolFolder`: your copy of the recomp tool. If it's a git checkout, each build records which version of the tool it used.
   - `gameFilesFolder`: where your game files are (default `~/Games/Game Files`).
   - `keysFile` (optional): your `prod.keys`. Switch games need it, Switch 2 games don't. RecompDock finds it by itself in the game files folder, `~/.switch`, Ryujinx or yuzu-family folders and `~/Games`, and adds `-k` for nxnative.
2. Open **Compile Game** in the menu and pick one. The build starts straight away, with nothing to answer. Picking more queues them.
3. When it finishes you get a notification, and the new app is moved into your games folder. If an app with that name is already there, it goes to the Trash (not deleted) and the new build takes its place, so you can put the old one back from the Trash. The temporary build folder is always deleted, after a failed build too, and leftovers from earlier builds are cleared when RecompDock starts. Your game files are never touched. Logs are in `~/Library/Logs/RecompDock`.

RecompDock fixes common setup problems on its own, so a build needs nothing from you:

- **Incomplete .nup:** before building, it compares the file's size with the size in its header. A file that was only partly copied isn't built; you get a message to copy it again.
- **Missing Metal Toolchain:** it runs `xcodebuild -downloadComponent MetalToolchain` itself, then builds (and retries once if the build still asks for it).
- **Untested Metal compiler:** it adds `--allow-other-metal` for nxnative unless your command already has it, and tells you when the compiler differs from the one nxnative was tested with (small graphics glitches are possible).
- **Recomp tool not on a branch:** when updating the tool, it checks out `updateBranch` (default `main`) and fast-forwards it. A tool copy with your own edits is left as it is.
- **Out-of-date recomp tool:** if a build fails and a newer version of the tool is out, it updates the tool and builds once more.

## Add your games to Steam

Choose **Add Games to Steam** in the menu and every game shows up in your Steam library as a non-Steam game, with its artwork: the cover, a wide capsule, the background behind the game's page, the logo on top of it, and an icon made from the cover. It uses the same art RecompDock picked for the widget; where a game has no background, one is made from its cover.

- **Steam open?** Steam only reads its list of non-Steam games when it starts, and writes its own copy back when it quits, so RecompDock never changes it while Steam is running. It asks once: **Restart Steam** (it closes Steam, adds the games and opens Steam again) or **When I Quit Steam** (the games are added the moment you quit).
- **Every Steam account** that has signed in on this Mac gets the games.
- **No duplicates.** A game already in Steam (same app, or same name) is updated in place, keeping its play time and settings.
- **Backups.** Before anything changes, Steam's `shortcuts.vdf` is copied to `steam-backups/<account>/` in the settings folder (the last 20 are kept), and any art Steam already had for a game is moved there instead of being deleted. To undo, quit Steam and copy a backup back to `~/Library/Application Support/Steam/userdata/<account>/config/shortcuts.vdf`.
- **Keep Steam Up to Date** turns on after the first add: new builds and new art follow on their own, straight away when Steam is closed or when you next quit it. Turn it off in the same menu.

## Check for update

The circular-arrows button next to **Play** in the widget (and **Check for Update** in the menu) compares the tool version a game was built with against the latest in the tool's repo (`toolFolder`'s git remote, or `updateRepo` on GitHub). It sorts the newer changes into fixes, speed-ups and changes that mention the game, counts the game's crash reports from the last 30 days, and tells you whether a rebuild is worth it. From there you can open the changes, or update the tool and rebuild; the old app goes to the Trash.

Games built before this feature have no record of their tool version, so the check goes by when the app was made.

## Notes

- The widget is sandboxed and can only read `~/Library/Application Support/RecompDock`. It never touches the games themselves; launching goes through the menu bar app.
- If the widget shows "No games yet", check that the menu bar app is running and pointed at the right folder.

## License

MIT
