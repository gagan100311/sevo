#!/usr/bin/env bash
# Wraps build/<App>.app in a drag-to-Applications disk image and signs it.
#   Apps/OpMac/scripts/make-dmg.sh [full|update]   # after make-app.sh (and notarize.sh on the app)
# Uses OP_SIGN_IDENTITY / OP_KEYCHAIN like make-app.sh. Prints the DMG path last.
#
#   full (default)  build/<App>-<version>.dmg: the app with the bundled model (OP_BUNDLED_MODEL in
#                   release.env, fetched and SHA-256 checked by scripts/fetch_bundled_model.py)
#                   in Contents/Resources/Models, so Sevo works with nothing to download. The
#                   staged copy is re-signed (outer bundle only); notarising the DMG covers it.
#   update          build/<App>-<version>-update.dmg: the app as built, no model. The Sparkle
#                   feed points here, so updates stay small; the app moved the bundled model
#                   into Application Support on its first launch, so updating keeps it.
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
kind="${1:-full}"
[[ "$kind" == "full" || "$kind" == "update" ]] || { echo "usage: make-dmg.sh [full|update]" >&2; exit 1; }
[[ "$kind" == "update" || -n "${OP_BUNDLED_MODEL:-}" ]] || { echo "OP_BUNDLED_MODEL is not set in release.env" >&2; exit 1; }
app="build/${OP_APP_NAME}.app"
[[ -d "$app" ]] || { echo "$app not found; run make-app.sh first" >&2; exit 1; }
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
dmg="build/${OP_APP_NAME}-${version}.dmg"
[[ "$kind" == "update" ]] && dmg="build/${OP_APP_NAME}-${version}-update.dmg"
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
if [[ "$kind" == "full" ]]; then
  model="../../vendor/models/${OP_BUNDLED_MODEL}"
  python3 -I ../../scripts/fetch_bundled_model.py "$OP_BUNDLED_MODEL" --out "$model" >&2
  staged="$staging/${OP_APP_NAME}.app"
  mkdir -p "$staged/Contents/Resources/Models"
  # A clone on APFS (cp -c): no second 1.75 GB copy on disk.
  cp -cR "$model" "$staged/Contents/Resources/Models/${OP_BUNDLED_MODEL}"
  # Resources changed, so seal the outer bundle again (nested code is untouched), with the same
  # options as make-app.sh.
  resign=(--force --sign "$identity" --entitlements Packaging/OpMac.entitlements)
  if [[ "$identity" != "-" ]]; then resign+=(--options runtime --timestamp)
  elif [[ "${OP_HARDENED_RUNTIME:-}" == "1" ]]; then resign+=(--options runtime); fi
  if [[ -n "${OP_KEYCHAIN:-}" ]]; then resign+=(--keychain "$OP_KEYCHAIN"); fi
  codesign "${resign[@]}" "$staged" >&2
  codesign --verify --deep --strict "$staged" >&2
fi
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
  df -h "$work" | tail -n 1 >&2
  # HFS+ needs room beyond the files (catalog, journal: grows with the volume), so 5% + 64 MB.
  content_mb=$(du -sm "$staging" | cut -f1)
  size_mb=$(( content_mb + content_mb / 20 + 64 ))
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
  rm -f "$rw"
fi

if [[ "$identity" != "-" ]]; then
  args=(--force --sign "$identity" --timestamp)
  if [[ -n "${OP_KEYCHAIN:-}" ]]; then args+=(--keychain "$OP_KEYCHAIN"); fi
  codesign "${args[@]}" "$dmg"
fi
# GitHub refuses release files of 2 GiB or more; keep a margin.
size=$(stat -f %z "$dmg")
(( size < 2147483648 - 16777216 )) || { echo "$dmg is $size bytes: over GitHub's 2 GiB release-file cap" >&2; exit 1; }
echo "$dmg"
