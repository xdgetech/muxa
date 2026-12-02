#!/usr/bin/env bats
# scripts/brew-cask.sh writes the Mac app's cask from its DMG.

ROOT="$BATS_TEST_DIRNAME/../.."
CASK="$ROOT/scripts/brew-cask.sh"

@test "the cask names the release's DMG and its checksum" {
  dmg="$BATS_TEST_TMPDIR/Muxa-0.2.0.dmg"
  printf 'not a real dmg' >"$dmg"
  sha=$(shasum -a 256 "$dmg" | cut -d' ' -f1)
  run "$CASK" 0.2.0 "$dmg"
  [ "$status" -eq 0 ]
  [[ "$output" == *'version "0.2.0"'* ]]
  [[ "$output" == *"sha256 \"$sha\""* ]]
  [[ "$output" == *'releases/download/v#{version}/Muxa-#{version}.dmg"'* ]]
  [[ "$output" == *'uninstall launchctl: "tech.xdge.muxa.daemon"'* ]]
  [[ "$output" != *".local/state"* ]]
}

@test "no DMG prints no cask" {
  run "$CASK" 0.2.0 "$BATS_TEST_TMPDIR/missing.dmg"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no DMG at"* ]]
  [[ "$output" != *'cask "muxa"'* ]]
}
