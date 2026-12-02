#!/usr/bin/env bash
# Prints the Homebrew cask of the Mac app (ADR 0111), from its notarized DMG:
#   scripts/brew-cask.sh 0.2.0 build/release/mac/Muxa-0.2.0.dmg > muxa-cask.rb
# `make release-mac` writes it; a human copies it into the tap as Casks/muxa.rb.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  printf 'usage: %s VERSION DMG\n' "$0" >&2
  exit 2
fi
version="$1"
dmg="$2"
[ -f "$dmg" ] || { echo "no DMG at $dmg" >&2; exit 1; }
sha="$(shasum -a 256 "$dmg" | cut -d' ' -f1)"

cat <<EOF
cask "muxa" do
  version "$version"
  sha256 "$sha"

  url "https://github.com/xdgetech/muxa/releases/download/v#{version}/Muxa-#{version}.dmg"
  name "Muxa"
  desc "Run and follow coding agents on this Mac and from your other devices"
  homepage "https://github.com/xdgetech/muxa"

  depends_on macos: ">= :sequoia"

  app "Muxa.app"

  uninstall launchctl: "tech.xdge.muxa.daemon"

  # Not the state dir: Tasks and the Inbox there outlive the app.
  zap trash: "~/Library/Preferences/tech.xdge.Muxa.mac.plist"
end
EOF
