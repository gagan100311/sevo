#!/usr/bin/env bash
# Builds the probe twice (sandboxed and direct), ad-hoc signs both, runs them and
# writes results/<variant>.json. Needs Xcode command line tools on macOS 26.
#   ./build.sh                 non-interactive probes
#   ./build.sh --interactive   also shows a folder picker for the user-selected folder test
set -euo pipefail
cd "$(dirname "$0")"
out=build; mkdir -p "$out" results
for variant in sandboxed direct; do
  app="$out/OpProbe-$variant.app"
  rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.op.probe.$variant</string>
<key>CFBundleName</key><string>OpProbe-$variant</string>
<key>CFBundleExecutable</key><string>OpProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
  xcrun swiftc -O -target arm64-apple-macos26.0 Probe.swift -o "$app/Contents/MacOS/OpProbe"
  codesign --force --sign - --entitlements "$variant.entitlements" --options runtime "$app"
  echo "== $variant =="
  "$app/Contents/MacOS/OpProbe" "$@" | tee "results/$variant.json"
done
