#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${WINDOW_BUNDLE:-$PWD/dist/0.6.0/Window.app}"
if [[ "$app" != /*.app || "$app" == "/Applications/"* || -L "$app" ]]; then
  echo "Use an absolute staging path ending in .app outside /Applications." >&2
  exit 1
fi
config="${CONFIG:-release}"
SIGNING_IDENTITY="${WINDOW_SIGNING_IDENTITY:-}"
if [[ -z "$SIGNING_IDENTITY" ]]; then
  SIGNING_IDENTITY=$(security find-identity -v -p codesigning | awk '/"Apple Development:/ && !seen++ {print $2}')
  SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"
fi
if pgrep -f "^$app/Contents/MacOS/Window( |$)" >/dev/null; then
  echo "Window is running. Close that copy before replacing it or set WINDOW_BUNDLE to a new app path." >&2
  exit 1
fi
swift build -c "$config"
bin=$(swift build -c "$config" --show-bin-path)
mkdir -p "$app/Contents/"{MacOS,Resources}
cp "$bin/Window" "$bin/Ask" "$app/Contents/MacOS/"
cp Brand/Window.icns "$app/Contents/Resources/"
install -m 644 LICENSE "$app/Contents/Resources/Window-LICENSE.txt"
install -m 644 .build/checkouts/SwiftTerm/LICENSE "$app/Contents/Resources/SwiftTerm-LICENSE.txt"
chmod -R u+w "$app/Contents/Resources"
ditto "$bin/SwiftTerm_SwiftTerm.bundle" "$app/Contents/Resources/SwiftTerm_SwiftTerm.bundle"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleName</key><string>Window</string>
<key>CFBundleExecutable</key><string>Window</string>
<key>CFBundleIdentifier</key><string>dev.window.ssh</string>
<key>CFBundleIconFile</key><string>Window.icns</string>
<key>CFBundleShortVersionString</key><string>0.6.0</string>
<key>CFBundleVersion</key><string>6</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
if [[ "$SIGNING_IDENTITY" != "-" ]] && ! security find-identity -v -p codesigning | grep -Fq "$SIGNING_IDENTITY"; then
  echo "Signing identity not found: $SIGNING_IDENTITY" >&2
  exit 1
fi
codesign --force --sign "$SIGNING_IDENTITY" --timestamp=none "$app/Contents/MacOS/Ask"
codesign --force --sign "$SIGNING_IDENTITY" --timestamp=none "$app"
codesign --verify --deep --strict "$app"
if [[ "${1:-}" = --build ]]; then exit; fi
open -n "$app"
if [[ "${1:-}" = --verify ]]; then
  sleep 2
  pgrep -f "^$app/Contents/MacOS/Window( |$)"
fi
