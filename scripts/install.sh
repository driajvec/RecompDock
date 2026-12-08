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
xcodebuild -project RecompDock.xcodeproj -scheme RecompDock -configuration Release \
  -derivedDataPath build -quiet build

app=build/Build/Products/Release/RecompDock.app
dest=/Applications/RecompDock.app

bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist")
if [[ -e "$dest" ]]; then
  existing=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$dest/Contents/Info.plist" 2>/dev/null || echo unknown)
  if [[ "$existing" != "$bundle_id" ]]; then
    echo "$dest is a different app ($existing). Move it away first; not replacing it." >&2
    exit 1
  fi
fi

pkill -f "$dest/Contents/MacOS/RecompDock" 2>/dev/null || true
rm -rf "$dest"
cp -R "$app" "$dest"

# Tell macOS about the new widget and URL scheme, then start the menu bar app.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest"
pluginkit -a "$dest/Contents/PlugIns/RecompDockWidget.appex"
open "$dest"

echo "Installed. Right-click the desktop, choose Edit Widgets, and search for RecompDock."
