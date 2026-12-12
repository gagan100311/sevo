#!/usr/bin/env bash
# Wraps build/<App>.app in a drag-to-Applications disk image and signs it.
#   Apps/OpMac/scripts/make-dmg.sh            # after make-app.sh (and notarize.sh on the app)
# Uses OP_SIGN_IDENTITY / OP_KEYCHAIN like make-app.sh. Prints the DMG path last.
#
# The window opens at 640x400 with the Coral background (Packaging/dmg/background*.png,
# drawn by make_background.py), the app on the left, Applications on the right, and the
# app icon as the volume icon. The layout (.DS_Store) is written by Packaging/dmg/dmg_layout.py
# in a private venv under build/ (pinned, hashed: Packaging/dmg/requirements.txt).
# OP_DMG_PLAIN=1 skips the layout and makes a plain window (no network needed).
set -euo pipefail
cd "$(dirname "$0")/.."
source Packaging/release.env
identity="${OP_SIGN_IDENTITY:--}"
app="build/${OP_APP_NAME}.app"
[[ -d "$app" ]] || { echo "$app not found; run make-app.sh first" >&2; exit 1; }
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
dmg="build/${OP_APP_NAME}-${version}.dmg"
volname="${OP_APP_NAME} ${version}"
plain="${OP_DMG_PLAIN:-0}"

work="$(mktemp -d)"
mnt="$work/mnt"
device=""
cleanup() {
  if [[ -n "$device" ]]; then hdiutil detach "$device" -force -quiet || true; fi
  rm -rf "$work"
}
trap cleanup EXIT

staging="$work/staging"
mkdir -p "$staging"
ditto "$app" "$staging/${OP_APP_NAME}.app"
ln -s /Applications "$staging/Applications"
rm -f "$dmg"

if [[ "$plain" == "1" ]]; then
  hdiutil create -volname "$volname" -srcfolder "$staging" -fs HFS+ -format UDZO -ov "$dmg" >/dev/null
else
  venv="build/.dmg-venv"
  if ! "$venv/bin/python3" -c 'import ds_store, mac_alias' 2>/dev/null; then
    rm -rf "$venv"
    python3 -m venv "$venv"
    "$venv/bin/python3" -m pip install --quiet --disable-pip-version-check --require-hashes \
      --only-binary :all: -r Packaging/dmg/requirements.txt
  fi

  mkdir -p "$staging/.background"
  tiffutil -cathidpicheck Packaging/dmg/background.png Packaging/dmg/background@2x.png \
    -out "$staging/.background/background.tiff" >/dev/null
  cp Packaging/AppIcon.icns "$staging/.VolumeIcon.icns"

  # Writable image, room for the layout files; compressed after Finder settings are in.
  rw="$work/rw.dmg"
  size_mb=$(( $(du -sm "$staging" | cut -f1) + 32 ))
  hdiutil create -volname "$volname" -srcfolder "$staging" -fs HFS+ -format UDRW -size "${size_mb}m" -ov "$rw" >/dev/null
  mkdir -p "$mnt"
  device="$(hdiutil attach "$rw" -readwrite -noverify -noautoopen -nobrowse -mountpoint "$mnt" \
    | awk '/^\/dev\// {print $1; exit}')"

  "$venv/bin/python3" -I Packaging/dmg/dmg_layout.py "$mnt" "$OP_APP_NAME"
  # Volume icon: set kHasCustomIcon (0x0400) in the root folder's Finder info.
  xattr -wx com.apple.FinderInfo \
    "0000000000000000040000000000000000000000000000000000000000000000" "$mnt"
  rm -rf "$mnt/.fseventsd" "$mnt/.Trashes"
  sync
  hdiutil detach "$device" -quiet || { sleep 2; hdiutil detach "$device" -force -quiet; }
  device=""
  hdiutil convert "$rw" -format UDZO -imagekey zlib-level=9 -ov -o "$dmg" >/dev/null
fi

if [[ "$identity" != "-" ]]; then
  args=(--force --sign "$identity" --timestamp)
  if [[ -n "${OP_KEYCHAIN:-}" ]]; then args+=(--keychain "$OP_KEYCHAIN"); fi
  codesign "${args[@]}" "$dmg"
fi
echo "$dmg"
