#!/usr/bin/env bash
# Builds OpMac and wraps it in an ad-hoc signed .app bundle (menu-bar agent).
#   Apps/OpMac/scripts/make-app.sh && open Apps/OpMac/build/Op.app
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
bin="$(swift build -c release --show-bin-path)/OpMac"
app=build/Op.app
rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
cp "$bin" "$app/Contents/MacOS/OpMac"
mkdir -p "$app/Contents/Resources"
cp ../../catalogue/models.v0.json "$app/Contents/Resources/models.v0.json"
# Licences: Sevo's own and the third-party notices shown in About and Acknowledgements.
cp ../../LICENSE "$app/Contents/Resources/LICENSE.txt"
cp ../../THIRD_PARTY_NOTICES.md "$app/Contents/Resources/THIRD_PARTY_NOTICES.md"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.op.mac</string>
<key>CFBundleName</key><string>Op</string>
<key>CFBundleExecutable</key><string>OpMac</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - --options runtime "$app"
echo "Built $app"
