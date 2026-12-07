#!/usr/bin/env bash
# Checks a built app (and optionally its DMG) the way Gatekeeper and Sparkle will.
#   Apps/OpMac/scripts/verify.sh            # structure and signature (any build)
#   Apps/OpMac/scripts/verify.sh --release  # also Developer ID, team, notarisation ticket, Gatekeeper
# APPLE_TEAM_ID, when set, must match the signing team.
set -euo pipefail
cd "$(dirname "$0")/.."
source Packaging/release.env
release=false; [[ "${1:-}" == "--release" ]] && release=true
app="build/${OP_APP_NAME}.app"
plist="$app/Contents/Info.plist"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

[[ -d "$app" ]] || fail "$app not found"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$plist")" == "$OP_BUNDLE_ID" ]] || fail "bundle id"
/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$plist" | grep -Eq '^[0-9]+$' || fail "CFBundleVersion must be a number"
[[ -f "$app/Contents/Resources/LICENSE.txt" && -f "$app/Contents/Resources/THIRD_PARTY_NOTICES.md" ]] || fail "licence files missing"
[[ -f "$app/Contents/Resources/models.v0.json" ]] || fail "model catalogue missing"
[[ -d "$app/Contents/Frameworks/Sparkle.framework" ]] || fail "Sparkle.framework missing"
[[ ! -e "$app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" ]] || fail "Sparkle XPC services should be removed"
otool -l "$app/Contents/MacOS/OpMac" | grep -q "@executable_path/../Frameworks" || fail "rpath to Frameworks missing"
ok "bundle layout"
codesign --verify --deep --strict --verbose=2 "$app" || fail "codesign verify"
ok "signature valid"
if [[ -n "$OP_SPARKLE_PUBLIC_KEY" ]]; then
  /usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$plist" >/dev/null || fail "SUPublicEDKey missing"
  ok "Sparkle keys present"
else
  echo "note: OP_SPARKLE_PUBLIC_KEY is empty, so this build has no updater"
fi

if $release; then
  info="$(codesign -dvv "$app" 2>&1)"
  grep -q "Authority=Developer ID Application" <<<"$info" || fail "not signed with Developer ID"
  grep -q "flags=.*runtime" <<<"$info" || fail "hardened runtime off"
  grep -q "Timestamp=" <<<"$info" || fail "no secure timestamp"
  if [[ -n "${APPLE_TEAM_ID:-}" ]]; then grep -q "TeamIdentifier=${APPLE_TEAM_ID}" <<<"$info" || fail "team id"; fi
  ok "Developer ID, hardened runtime, timestamp"
  xcrun stapler validate "$app" || fail "app has no stapled ticket"
  spctl --assess --type execute --verbose=2 "$app" || fail "Gatekeeper rejects the app"
  ok "notarised app accepted by Gatekeeper"
  version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")"
  dmg="build/${OP_APP_NAME}-${version}.dmg"
  if [[ -f "$dmg" ]]; then
    codesign --verify --strict "$dmg" || fail "DMG signature"
    xcrun stapler validate "$dmg" || fail "DMG has no stapled ticket"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg" || fail "Gatekeeper rejects the DMG"
    ok "DMG signed, notarised, accepted"
  fi
fi
echo "verify: all checks passed"
