# RecompDock

I wanted a simple way to launch the games I already had on my Mac without digging through folders. RecompDock is a desktop widget plus a small menu bar app that does just that.

It doesn't include, download or build any games. It only launches apps that are already on your Mac.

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

Not yet. A ready-made download needs to be signed and notarized by Apple so macOS will open it without warnings, and I haven't set that up. Until then, building it yourself (above) is the way in.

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

## Notes

- The widget is sandboxed and can only read `~/Library/Application Support/RecompDock`. It never touches the games themselves; launching goes through the menu bar app.
- If the widget shows "No games yet", check that the menu bar app is running and pointed at the right folder.

## License

MIT
