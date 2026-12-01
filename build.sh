#!/bin/bash
# Builds PrintPeek.app from PrintPeek.swift using only the Xcode command line tools.
set -euo pipefail
cd "$(dirname "$0")"

NAME="PrintPeek"
APP="$NAME.app"
BUNDLE_ID="com.example.printpeek"
VERSION="1.0"
MIN_MACOS="13.0"

if ! command -v swiftc >/dev/null 2>&1; then
    echo "swiftc not found. Install the command line tools first: xcode-select --install" >&2
    exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Compiling…"
swiftc -O "$NAME.swift" -o "$APP/Contents/MacOS/$NAME"

# Optional custom menu bar icon: a single-colour PNG with a transparent background
if [ -f MenuIcon.png ]; then
    cp MenuIcon.png "$APP/Contents/Resources/"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>LSUIElement</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSBonjourServices</key><array><string>_printpeek._tcp</string></array>
  <key>NSLocalNetworkUsageDescription</key><string>PrintPeek reads print status directly from your printers on your local network.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature so macOS will run the app on this Mac
codesign --force --deep --sign - "$APP"

echo "Built $APP. Run it with: open $APP"
