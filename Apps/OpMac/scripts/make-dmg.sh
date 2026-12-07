#!/usr/bin/env bash
# Wraps build/<App>.app in a drag-to-Applications disk image and signs it.
#   Apps/OpMac/scripts/make-dmg.sh            # after make-app.sh (and notarize.sh on the app)
# Uses OP_SIGN_IDENTITY / OP_KEYCHAIN like make-app.sh. Prints the DMG path last.
set -euo pipefail
cd "$(dirname "$0")/.."
source Packaging/release.env
identity="${OP_SIGN_IDENTITY:--}"
app="build/${OP_APP_NAME}.app"
[[ -d "$app" ]] || { echo "$app not found; run make-app.sh first" >&2; exit 1; }
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
dmg="build/${OP_APP_NAME}-${version}.dmg"

staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
ditto "$app" "$staging/${OP_APP_NAME}.app"
ln -s /Applications "$staging/Applications"
rm -f "$dmg"
hdiutil create -volname "${OP_APP_NAME} ${version}" -srcfolder "$staging" -fs HFS+ -format UDZO -ov "$dmg" >/dev/null

if [[ "$identity" != "-" ]]; then
  args=(--force --sign "$identity" --timestamp)
  if [[ -n "${OP_KEYCHAIN:-}" ]]; then args+=(--keychain "$OP_KEYCHAIN"); fi
  codesign "${args[@]}" "$dmg"
fi
echo "$dmg"
