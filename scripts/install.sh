#!/bin/zsh
# Builds RecompDock, installs it in /Applications and starts it.
# Needs Xcode and XcodeGen (brew install xcodegen). No Apple developer account needed.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f Host/AppIcon.icns ]]; then
  tmp=$(mktemp -d)
  swift scripts/make-icon.swift "$tmp/AppIcon.iconset"
  iconutil -c icns "$tmp/AppIcon.iconset" -o Host/AppIcon.icns
  rm -rf "$tmp"
fi

xcodegen generate --quiet
# A fresh build number on every install, so macOS sees a new widget version and starts the new code.
build_number=$(date +%y%m%d.%H%M%S)
xcodebuild -project RecompDock.xcodeproj -scheme RecompDock -configuration Release \
  -derivedDataPath build -quiet build CURRENT_PROJECT_VERSION="$build_number"

app=build/Build/Products/Release/RecompDock.app
dest=/Applications/RecompDock.app
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# Keep macOS from treating the build output as a second copy of the app and widget.
"$lsregister" -u "$app" 2>/dev/null || true
pluginkit -r "$app/Contents/PlugIns/RecompDockWidget.appex" 2>/dev/null || true

bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist")
if [[ -e "$dest" ]]; then
  existing=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$dest/Contents/Info.plist" 2>/dev/null || echo unknown)
  if [[ "$existing" != "$bundle_id" ]]; then
    echo "$dest is a different app ($existing). Move it away first; not replacing it." >&2
    exit 1
  fi
fi

# Stage the new copy next to the old one and swap with renames, so there is never a moment
# without an app around the widget (macOS's widget service drops widgets that lose their app).
staged=/Applications/.RecompDock.app.new
old=/Applications/.RecompDock.app.old
widget_exec="$dest/Contents/PlugIns/RecompDockWidget.appex/Contents/MacOS/RecompDockWidget"
rm -rf "$staged" "$old"
# Note any widget process still running the previous build.
old_widget_pids=(${(f)"$(pgrep -f "$widget_exec" || true)"})
ditto "$app" "$staged"
pgrep -qf build_ipa_from_nsp.py && echo "A game is building. It keeps going, and RecompDock picks it back up when it starts."
pkill -f "$dest/Contents/MacOS/RecompDock" 2>/dev/null || true
[[ -e "$dest" ]] && mv "$dest" "$old"
mv "$staged" "$dest"
rm -rf "$old"

# Tell macOS about the new widget and URL scheme.
"$lsregister" -f "$dest"
pluginkit -a "$dest/Contents/PlugIns/RecompDockWidget.appex"

# macOS parks a finished widget process and reuses it instead of starting a new one, so the
# previous build would keep drawing the widget, and after a version change its reloads fail.
# Only now, with the new copy in place and registered, ask that old process to quit (SIGTERM),
# so the next reload starts the new code. Nothing else is stopped.
if (( ${#old_widget_pids} )); then
  sleep 2
  kill -TERM $old_widget_pids 2>/dev/null || true
  for i in {1..20}; do
    alive=0
    for pid in $old_widget_pids; do kill -0 $pid 2>/dev/null && alive=1; done
    (( alive )) || break
    sleep 0.5
  done
  (( alive )) && echo "The previous widget process is still running; log out and back in to load the new widget." >&2
fi

# Start the menu bar app; it scans the games folder and asks the widget to reload.
started=$(date '+%Y-%m-%d %H:%M:%S')
open "$dest"

# Check the widget service's log for a successful reload of the new build.
reloaded=0
for i in {1..20}; do
  sleep 1
  if /usr/bin/log show --start "$started" --style compact \
      --predicate 'subsystem == "com.apple.chrono" AND eventMessage CONTAINS "recompdock.widget:RecompDockWidget] reload: succeeded"' \
      2>/dev/null | grep -q "reload: succeeded"; then
    reloaded=1; break
  fi
done

echo "Installed build $build_number."
echo "Box art and descriptions for your games are being fetched in the background; the widget updates when they arrive."
if (( reloaded )); then
  echo "The widget reloaded with the new build."
else
  echo "No widget reload seen yet. If the widget isn't on your desktop, right-click the desktop,"
  echo "choose Edit Widgets and search for RecompDock. If it is and looks stuck, log out and back in."
fi
