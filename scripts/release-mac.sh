#!/bin/bash
# Humans only (`make release-mac`): the Mac app with its helpers, signed with
# Developer ID, notarized and stapled, as a DMG, and its Homebrew cask (ADR 0109).
#
# Needs:
#   - DEVELOPMENT_TEAM in apple/Muxa/Config/Local.xcconfig;
#   - a "Developer ID Application" certificate of that team in the keychain;
#   - MUXA_NOTARY_PROFILE: a profile saved with `xcrun notarytool store-credentials`.
# MUXA_HELPER_HC uses that hc instead of downloading the pinned one.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/build/release/mac"
profile=${MUXA_NOTARY_PROFILE:-}

fail() { echo "release-mac: $*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }

[ -n "$profile" ] || fail "set MUXA_NOTARY_PROFILE (xcrun notarytool store-credentials <name>)"
identity=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ { print $2; exit }')
[ -n "$identity" ] || fail "no Developer ID Application certificate in the keychain"
version=$(cd "$root" && cargo pkgid -p muxa-bridge | sed 's/.*[#@]//')

# Submits a file and waits; fails unless Apple accepts it.
notarize() {
  local result
  result=$(xcrun notarytool submit "$1" --keychain-profile "$profile" --wait --output-format json)
  case "$result" in
    *'"status":"Accepted"'*) ;;
    *) fail "notarization of $1 was not accepted: $result" ;;
  esac
}

step "Helpers"
"$root/scripts/mac-helpers.sh" release
archs=$(cat "$root/build/mac-helpers/ARCHS")

step "Archive ($archs)"
rm -rf "$out"
mkdir -p "$out"
(cd "$root/apple/Muxa" && xcodegen generate)
xcodebuild -project "$root/apple/Muxa/Muxa.xcodeproj" -scheme MuxaMac -skipPackagePluginValidation \
  -configuration Release -destination 'generic/platform=macOS' -archivePath "$out/Muxa.xcarchive" \
  -allowProvisioningUpdates ARCHS="$archs" ONLY_ACTIVE_ARCH=NO ENABLE_HARDENED_RUNTIME=YES archive
xcodebuild -exportArchive -archivePath "$out/Muxa.xcarchive" \
  -exportOptionsPlist "$root/apple/Muxa/Config/ExportOptions-mac.plist" -exportPath "$out/export" \
  -allowProvisioningUpdates
app="$out/export/Muxa.app"
[ -x "$app/Contents/Helpers/muxa-bridge" ] || fail "the app has no Contents/Helpers/muxa-bridge"
[ -f "$app/Contents/Library/LaunchAgents/tech.xdge.muxa.daemon.plist" ] || fail "the app has no LaunchAgent"

# The export may keep the helpers' archive signature: sign them, then the
# app around them, with Developer ID, the hardened runtime and a timestamp.
step "Sign with $identity"
for helper in "$app"/Contents/Helpers/*; do
  codesign --force --sign "$identity" --options runtime --timestamp "$helper"
done
codesign --force --sign "$identity" --options runtime --timestamp \
  --preserve-metadata=entitlements,requirements,flags "$app"
codesign --verify --strict --deep "$app"

step "Notarize the app"
ditto -c -k --keepParent "$app" "$out/Muxa.zip"
notarize "$out/Muxa.zip"
xcrun stapler staple "$app"

step "DMG"
dmg="$out/Muxa-$version.dmg"
mkdir "$out/dmg"
cp -R "$app" "$out/dmg/"
ln -s /Applications "$out/dmg/Applications"
hdiutil create -volname Muxa -srcfolder "$out/dmg" -ov -format UDZO "$dmg"
codesign --force --sign "$identity" --timestamp "$dmg"
notarize "$dmg"
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"

"$root/scripts/brew-cask.sh" "$version" "$dmg" >"$out/muxa-cask.rb"
cat <<EOF

Done: $dmg
Attach it to the draft release v$version, then copy $out/muxa-cask.rb
into the tap as Casks/muxa.rb.
EOF
