#!/usr/bin/env bash
# Builds an UNSIGNED RecipeShare.ipa for sideloading (SideStore / AltStore re-sign it on install).
# Needs macOS with Xcode installed, and XcodeGen:  brew install xcodegen
set -euo pipefail
cd "$(dirname "$0")"

[[ "$(uname)" == "Darwin" ]] || { echo "This must run on a Mac (it needs Xcode)."; exit 1; }
command -v xcodegen >/dev/null || { echo "Install XcodeGen first:  brew install xcodegen"; exit 1; }

# Config.local.xcconfig is optional. Without it the app is built generic and you enter your Worker and
# AI key in the app's Settings. With it, they are baked in (needed for the share sheet's "Save Recipe").
if [[ -f Config.local.xcconfig ]] && grep -q -E "yourname|replace_me" Config.local.xcconfig; then
  echo "Config.local.xcconfig still has the example values. Fill it in or delete it."
  exit 1
fi

# The torrent engine (libtorrent + OpenSSL) is built once and reused until its source changes. Needs cmake.
command -v cmake >/dev/null || { echo "Install cmake first:  brew install cmake"; exit 1; }
bash scripts/build-torrent-lib.sh

# Software decoders for the Videos tool (10-bit H.264, VP9, FLAC, Opus, ...). Built once, then reused.
bash scripts/build-ffmpeg.sh

# The Recipes backend goes inside the app, so Settings can deploy it to the person's own Cloudflare account.
bash scripts/copy-worker.sh

xcodegen generate

rm -rf build Payload RecipeShare.ipa
xcodebuild \
  -project RecipeShare.xcodeproj \
  -scheme RecipeShare \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  build

APP="build/Build/Products/Release-iphoneos/RecipeShare.app"
[[ -d "$APP" ]] || { echo "Build finished but $APP wasn't found."; exit 1; }

# Sanity checks before packaging: the share extension must be embedded.
[[ -d "$APP/PlugIns/ShareExtension.appex" ]] || { echo "ShareExtension.appex is missing from the app."; exit 1; }
for plist in "$APP/Info.plist" "$APP/PlugIns/ShareExtension.appex/Info.plist"; do
  host=$(/usr/libexec/PlistBuddy -c "Print :BackendHost" "$plist")
  if [[ -z "$host" || "$host" == *REPLACE* ]]; then
    echo "Note: no Worker address built into $plist. That is fine: enter it in the app's Settings."
  fi
done
app_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")
ext_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/PlugIns/ShareExtension.appex/Info.plist")
[[ "$ext_id" == "$app_id.share" ]] || { echo "Extension id ($ext_id) must be app id ($app_id) + .share"; exit 1; }

# Test library for the App Importer's signing test: a tiny dylib compiled on its own (never linked into the app).
mkdir -p "$APP/Frameworks"
xcrun -sdk iphoneos clang -dynamiclib -arch arm64 -miphoneos-version-min=16.0 -fobjc-arc \
  -framework Foundation -install_name @rpath/TestJITLess.dylib \
  -o "$APP/Frameworks/TestJITLess.dylib" Launcher/test/TestJITLess.m
[[ -f "$APP/Frameworks/TestJITLess.dylib" ]] || { echo "TestJITLess.dylib was not built."; exit 1; }

mkdir Payload
cp -R "$APP" Payload/
zip -qry -X RecipeShare.ipa Payload
rm -rf Payload

echo
echo "Done: $(pwd)/RecipeShare.ipa"
echo "App id: $app_id   Extension id: $ext_id"
echo "Next: move the .ipa to your iPhone and open it with SideStore."
