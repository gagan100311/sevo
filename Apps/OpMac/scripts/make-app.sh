#!/usr/bin/env bash
# Builds OpMac and wraps it in a signed .app bundle (menu-bar agent).
#
#   Apps/OpMac/scripts/make-app.sh && open Apps/OpMac/build/Sevo.app     # local build, ad-hoc signed
#   OP_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" Apps/OpMac/scripts/make-app.sh
#
# Environment (all optional):
#   OP_VERSION        marketing version, e.g. 0.1.0 (default 0.1.0)
#   OP_BUILD          CFBundleVersion, must grow with every release (default: commit count)
#   OP_SIGN_IDENTITY  codesign identity; "-" (default) = ad-hoc, no hardened runtime
#   OP_KEYCHAIN       keychain holding the identity (CI uses a temporary one)
#   OP_HARDENED_RUNTIME=1  hardened runtime on an ad-hoc build too (CI uses it to test that the
#                     runtimes load with library validation, without a Developer ID)
#
# Built with xcodebuild, not `swift build`: only xcodebuild compiles MLX's Metal shaders
# (mlx-swift_Cmlx.bundle/default.metallib). The app itself has no model: make-dmg.sh adds the
# bundled one (OP_BUNDLED_MODEL) to the full DMG only.
# Settings that do not change per build live in Packaging/release.env.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=../Packaging/release.env
source Packaging/release.env

version="${OP_VERSION:-0.1.0}"
build="${OP_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
identity="${OP_SIGN_IDENTITY:--}"

derived="build/xcode"
xcodebuild -scheme OpMac -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$derived" -configuration Release \
  -skipMacroValidation -skipPackagePluginValidation \
  CODE_SIGNING_ALLOWED=NO ${OP_XCODEBUILD_FLAGS:-} build
bindir="$derived/Build/Products/Release"

app="build/${OP_APP_NAME}.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$bindir/OpMac" "$app/Contents/MacOS/OpMac"

# Embedded frameworks from binary targets: Sparkle (updates) and llama (llama.cpp + ggml, Metal).
# xcodebuild puts them next to the executable or in PackageFrameworks. ditto keeps the
# frameworks' symlinks, which signing and notarisation need.
embed_framework() {
  local src
  src="$(find "$bindir" -maxdepth 2 -type d -name "$1.framework" -print -quit)"
  if [[ -z "$src" ]]; then echo "$1.framework not found under $bindir" >&2; exit 1; fi
  ditto "$src" "$app/Contents/Frameworks/$1.framework"
}
embed_framework Sparkle
embed_framework llama
fw="$app/Contents/Frameworks/Sparkle.framework"
# The app is not sandboxed, so Sparkle's XPC services are unused (Sparkle docs, "Sandboxing").
rm -rf "$fw/Versions/B/XPCServices" "$fw/XPCServices"
# SwiftPM links frameworks via @rpath but only adds @loader_path; inside a bundle they live here.
if ! otool -l "$app/Contents/MacOS/OpMac" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$app/Contents/MacOS/OpMac"
fi

# SwiftPM resource bundles, where Bundle.module and MLX look for them (Contents/Resources).
# mlx-swift_Cmlx.bundle holds default.metallib, MLX's compiled Metal kernels.
shopt -s nullglob
for bundle in "$bindir"/*.bundle; do ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"; done
shopt -u nullglob
if [[ -z "$(find "$app/Contents/Resources/mlx-swift_Cmlx.bundle" -name default.metallib 2>/dev/null)" ]]; then
  echo "mlx-swift_Cmlx.bundle/default.metallib not found under $bindir: MLX could not run" >&2; exit 1
fi

cp Packaging/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp ../../catalogue/models.v0.json "$app/Contents/Resources/models.v0.json"
# Built-in skills (deterministic patterns for the in-app planner).
mkdir -p "$app/Contents/Resources/skills"
cp ../../skills/builtin/*.json "$app/Contents/Resources/skills/"
# PDFium for pdf.readText (pinned build, SHA-256 checked by the fetch script); signed below with the other dylibs.
if [[ ! -f ../../vendor/pdfium/mac-arm64/libpdfium.dylib ]]; then python3 -I ../../scripts/fetch_pdfium.py mac-arm64; fi
cp ../../vendor/pdfium/mac-arm64/libpdfium.dylib "$app/Contents/Frameworks/libpdfium.dylib"
# Licences: Sevo's own and the third-party notices shown in About and Acknowledgements.
cp ../../LICENSE "$app/Contents/Resources/LICENSE.txt"
cp ../../THIRD_PARTY_NOTICES.md "$app/Contents/Resources/THIRD_PARTY_NOTICES.md"

sparkle_keys=""
if [[ -n "${OP_SPARKLE_PUBLIC_KEY}" ]]; then
  # No SUEnableAutomaticChecks: Sparkle asks the user before its first check (no requests
  # until the user agrees, as with every other network feature).
  sparkle_keys="<key>SUFeedURL</key><string>${OP_FEED_URL}</string>
<key>SUPublicEDKey</key><string>${OP_SPARKLE_PUBLIC_KEY}</string>
<key>SURequireSignedFeed</key><true/>
<key>SUVerifyUpdateBeforeExtraction</key><true/>
<key>SURequireFeedBundleIdentifier</key><true/>
<key>SUScheduledCheckInterval</key><integer>86400</integer>"
fi

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>${OP_BUNDLE_ID}</string>
<key>CFBundleName</key><string>${OP_APP_NAME}</string>
<key>CFBundleDisplayName</key><string>${OP_APP_NAME}</string>
<key>CFBundleExecutable</key><string>OpMac</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleShortVersionString</key><string>${version}</string>
<key>CFBundleVersion</key><string>${build}</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>LSMinimumSystemVersion</key><string>${OP_MIN_MACOS}</string>
<key>LSArchitecturePriority</key><array><string>arm64</string></array>
<key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
<key>LSUIElement</key><true/>
<key>NSHumanReadableCopyright</key><string>Mozilla Public License 2.0</string>
<key>NSMicrophoneUsageDescription</key><string>Sevo listens only while you hold the shortcut or after you click the mic. Speech is turned into text on this Mac; audio is never saved or sent.</string>
<key>NSLocalNetworkUsageDescription</key><string>Sevo connects to a model server you added on your own network, and only when you use it.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
${sparkle_keys}
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist" >/dev/null

# Sign inside out, never with --deep (Apple TN2206; Sparkle docs give this order).
args=(--force --sign "$identity")
if [[ "$identity" != "-" ]]; then
  # Hardened runtime and a secure timestamp: both required for notarisation.
  args+=(--options runtime --timestamp)
elif [[ "${OP_HARDENED_RUNTIME:-}" == "1" ]]; then
  args+=(--options runtime)
fi
if [[ -n "${OP_KEYCHAIN:-}" ]]; then args+=(--keychain "$OP_KEYCHAIN"); fi
sign() { codesign "${args[@]}" "$@"; }

sign "$fw/Versions/B/Autoupdate"
sign "$fw/Versions/B/Updater.app"
sign "$fw"
# llama.framework (and any other framework or dylib) is re-signed here with the same identity,
# which keeps library validation on. MLX is linked statically; its Metal library is data.
while IFS= read -r -d '' f; do sign "$f"; done < <(
  find "$app/Contents/Frameworks" -mindepth 1 -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) \
    ! -name Sparkle.framework -print0)
sign --entitlements Packaging/OpMac.entitlements "$app"
codesign --verify --strict --verbose=2 "$app"
echo "Built $app ($version, build $build, signed: $identity)"
