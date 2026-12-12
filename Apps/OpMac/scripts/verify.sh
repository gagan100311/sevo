#!/usr/bin/env bash
# Checks a built app (and optionally its DMG) the way Gatekeeper and Sparkle will.
#   Apps/OpMac/scripts/verify.sh            # structure and signature (any build)
#   Apps/OpMac/scripts/verify.sh --release  # also Developer ID, team, notarisation ticket, Gatekeeper
# Both run the bundled app once with --check-runtimes (MLX and llama.cpp load, no model needed).
# OP_SKIP_RUNTIME_CHECK=1 skips that run (for a machine without a usable Metal GPU).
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
[[ -d "$app/Contents/Frameworks/llama.framework" ]] || fail "llama.framework missing"
otool -L "$app/Contents/MacOS/OpMac" | grep -q "@rpath/llama.framework" || fail "OpMac does not link llama.framework"
[[ -n "$(find "$app/Contents/Resources/mlx-swift_Cmlx.bundle" -name default.metallib 2>/dev/null)" ]] || fail "MLX Metal library missing"
[[ -f "$app/Contents/Resources/AppIcon.icns" ]] || fail "app icon missing"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIconFile' "$plist")" == "AppIcon" ]] || fail "CFBundleIconFile"
# Nothing but our own frameworks may be loaded from outside the system.
if otool -L "$app/Contents/MacOS/OpMac" | tail -n +2 | awk '{print $1}' | grep -Ev '^(/usr/lib/|/System/Library/|@rpath/(Sparkle|llama)\.framework/)'; then
  fail "OpMac links a library outside the system and the bundle (listed above)"
fi
ok "bundle layout (Sparkle, llama.framework, MLX Metal library, icon)"
codesign --verify --deep --strict --verbose=2 "$app" || fail "codesign verify"
ok "signature valid"
if [[ "${OP_SKIP_RUNTIME_CHECK:-}" != "1" ]]; then
  out="$("$app/Contents/MacOS/OpMac" --check-runtimes)" || { echo "$out"; fail "runtime check (MLX or llama.cpp did not load from the bundle)"; }
  echo "$out"
  ok "MLX and llama.cpp load from the bundle"
  grep -q '"whisper"' <<<"$out" || fail "whisper.cpp is not linked into the app"
  ok "whisper.cpp is linked (on llama.framework's ggml)"
fi
# Voice (M14): the microphone prompt's text, and the hardened-runtime audio-input entitlement.
/usr/libexec/PlistBuddy -c 'Print NSMicrophoneUsageDescription' "$plist" >/dev/null || fail "NSMicrophoneUsageDescription missing"
codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q 'com.apple.security.device.audio-input' \
  || fail "audio-input entitlement missing from the signature"
ok "microphone usage text and entitlement present"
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
  for dmg in "build/${OP_APP_NAME}-${version}.dmg" "build/${OP_APP_NAME}-${version}-update.dmg"; do
    if [[ -f "$dmg" ]]; then
      codesign --verify --strict "$dmg" || fail "DMG signature ($dmg)"
      xcrun stapler validate "$dmg" || fail "DMG has no stapled ticket ($dmg)"
      spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg" || fail "Gatekeeper rejects $dmg"
      ok "$dmg signed, notarised, accepted"
    fi
  done
fi
# The full DMG: the app inside carries the bundled model and a valid signature over it.
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")"
full="build/${OP_APP_NAME}-${version}.dmg"
if [[ -f "$full" && -n "${OP_BUNDLED_MODEL:-}" ]]; then
  mnt="$(mktemp -d)"
  hdiutil attach "$full" -readonly -nobrowse -noautoopen -mountpoint "$mnt" >/dev/null || fail "cannot open $full"
  inner="$mnt/${OP_APP_NAME}.app"
  status=0
  python3 -I - "$inner/Contents/Resources/Models/$OP_BUNDLED_MODEL" "$OP_BUNDLED_MODEL" ../../catalogue/models.v0.json <<'PY' || status=1
import json, os, sys
folder, model_id, catalogue = sys.argv[1:]
model = next(m for m in json.load(open(catalogue))["models"] if m["id"] == model_id)
bad = [f["path"] for f in model["files"] if os.path.getsize(os.path.join(folder, f["path"])) != f["size"]] if os.path.isdir(folder) else ["(folder)"]
sys.exit(f"bundled model files missing or wrong size: {bad}" if bad else 0)
PY
  codesign --verify --deep --strict "$inner" || status=2
  if $release && (( status == 0 )); then spctl --assess --type execute "$inner" || status=3; fi
  hdiutil detach "$mnt" -quiet || true
  (( status == 0 )) || fail "full DMG: bundled model or the app's signature (step $status)"
  ok "full DMG carries $OP_BUNDLED_MODEL and its app is signed over it"
fi
echo "verify: all checks passed"
