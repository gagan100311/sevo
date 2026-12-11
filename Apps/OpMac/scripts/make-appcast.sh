#!/usr/bin/env bash
# Adds a release to the Sparkle feed and signs it (EdDSA), writing build/appcast.xml.
#   SPARKLE_BIN=/path/to/Sparkle/bin SPARKLE_ED_KEY_FILE=key.txt \
#     Apps/OpMac/scripts/make-appcast.sh build/Op-0.1.0.dmg mac-v0.1.0 [previous-appcast.xml]
# The previous feed keeps older entries; without one the feed starts with this release.
# Without SPARKLE_ED_KEY_FILE, generate_appcast uses the key in the login Keychain (owner's Mac).
set -euo pipefail
# Paths are relative to where the script is called from: resolve them before changing folder.
abs() { [[ -z "$1" || "$1" == /* ]] && printf '%s' "$1" || printf '%s/%s' "$PWD" "$1"; }
dmg="$(abs "${1:?usage: make-appcast.sh <dmg> <tag> [previous appcast]}")"
tag="${2:?usage: make-appcast.sh <dmg> <tag> [previous appcast]}"
previous="$(abs "${3:-}")"
cd "$(dirname "$0")/.."
source Packaging/release.env
: "${SPARKLE_BIN:?set SPARKLE_BIN to the bin folder of the Sparkle release archive}"
[[ -n "$OP_SPARKLE_PUBLIC_KEY" ]] || { echo "OP_SPARKLE_PUBLIC_KEY is empty in Packaging/release.env" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "$dmg" "$work/"
if [[ -n "$previous" && -s "$previous" ]]; then cp "$previous" "$work/appcast.xml"; fi

args=(--download-url-prefix "${OP_DOWNLOAD_URL_PREFIX}/${tag}/" -o "$work/appcast.xml")
if [[ -n "${SPARKLE_ED_KEY_FILE:-}" ]]; then args+=(--ed-key-file "$SPARKLE_ED_KEY_FILE"); fi
"$SPARKLE_BIN/generate_appcast" "${args[@]}" "$work"
cp "$work/appcast.xml" build/appcast.xml
echo "build/appcast.xml"
