#!/usr/bin/env bash
# Notarises an .app or .dmg with Apple and staples the ticket, so Gatekeeper accepts it offline.
#   Apps/OpMac/scripts/notarize.sh build/Sevo.app
#   Apps/OpMac/scripts/notarize.sh build/Op-0.1.0.dmg
# Credentials, either:
#   OP_NOTARY_PROFILE   a profile saved with `xcrun notarytool store-credentials` (owner's Mac), or
#   APPLE_NOTARY_KEY_PATH + APPLE_NOTARY_KEY_ID + APPLE_NOTARY_ISSUER_ID   (App Store Connect API key; CI)
set -euo pipefail
target="${1:?usage: notarize.sh <path to .app or .dmg>}"

if [[ -n "${OP_NOTARY_PROFILE:-}" ]]; then
  auth=(--keychain-profile "$OP_NOTARY_PROFILE")
elif [[ -n "${APPLE_NOTARY_KEY_PATH:-}" && -n "${APPLE_NOTARY_KEY_ID:-}" && -n "${APPLE_NOTARY_ISSUER_ID:-}" ]]; then
  auth=(--key "$APPLE_NOTARY_KEY_PATH" --key-id "$APPLE_NOTARY_KEY_ID" --issuer "$APPLE_NOTARY_ISSUER_ID")
else
  echo "No notary credentials: set OP_NOTARY_PROFILE or the APPLE_NOTARY_* variables" >&2; exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
case "$target" in
  *.app) upload="$work/$(basename "$target" .app).zip"; ditto -c -k --keepParent "$target" "$upload" ;;
  *.dmg|*.pkg|*.zip) upload="$target" ;;
  *) echo "Unsupported file: $target" >&2; exit 1 ;;
esac

echo "Submitting $(basename "$target") to the Apple notary service…"
xcrun notarytool submit "$upload" "${auth[@]}" --wait --timeout 30m --output-format json | tee "$work/result.json"
id="$(plutil -extract id raw -o - "$work/result.json")"
status="$(plutil -extract status raw -o - "$work/result.json")"
if [[ "$status" != "Accepted" ]]; then
  echo "Notarisation $status ($id). Apple's log:" >&2
  xcrun notarytool log "$id" "${auth[@]}" >&2 || true
  exit 1
fi
[[ "$target" == *.zip ]] || xcrun stapler staple "$target"
echo "Notarised and stapled: $target ($id)"
