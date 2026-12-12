#!/usr/bin/env bash
# Full direct-download release on the owner's Mac or in CI:
# build, sign, notarise the app, make and notarise the DMG, verify.
#   OP_VERSION=0.1.0 OP_SIGN_IDENTITY="Developer ID Application: …" OP_NOTARY_PROFILE=sevo-notary \
#     Apps/OpMac/scripts/release.sh
# With no OP_SIGN_IDENTITY it makes an ad-hoc signed dry run (no notarisation), which checks
# the packaging steps without any Apple credentials. The feed is a separate step: make-appcast.sh,
# given the -update.dmg.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
identity="${OP_SIGN_IDENTITY:--}"

"$here/make-app.sh"
# CI runners are short of disk for two DMGs and a 1.75 GB model: drop the build's intermediates
# (the app is already in build/; nothing later needs them).
if [[ -n "${CI:-}" ]]; then rm -rf "$here/../build/xcode/Build/Intermediates.noindex"; fi
source "$here/../Packaging/release.env"
app="$here/../build/${OP_APP_NAME}.app"
if [[ "$identity" != "-" ]]; then
  "$here/notarize.sh" "$app"
fi
# Full DMG (with the bundled model) for downloads; update DMG (no model) for the Sparkle feed.
dmg="$here/../$("$here/make-dmg.sh" full | tail -n 1)"
update_dmg="$here/../$("$here/make-dmg.sh" update | tail -n 1)"
if [[ "$identity" != "-" ]]; then
  "$here/notarize.sh" "$dmg"
  "$here/notarize.sh" "$update_dmg"
  "$here/verify.sh" --release
else
  "$here/verify.sh"
  echo "Dry run: ad-hoc signed, not notarised. Gatekeeper will block this DMG on other Macs."
fi
echo "Release files: $app, $dmg, $update_dmg"
