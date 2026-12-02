#!/usr/bin/env bats
# scripts/brew-formula.sh writes one formula from a release's SHA256SUMS.

ROOT="$BATS_TEST_DIRNAME/../.."
FORMULA="$ROOT/scripts/brew-formula.sh"

setup() {
  sums="$BATS_TEST_TMPDIR/SHA256SUMS"
  local i=1 t
  for t in macos-aarch64 macos-x86_64 linux-aarch64 linux-x86_64; do
    printf '%064d  muxa-%s.tar.gz\n' "$i" "$t" >>"$sums"
    i=$((i + 1))
  done
}

@test "each target gets its own URL and checksum, and hc is pinned" {
  run "$FORMULA" 0.2.0 "$sums"
  [ "$status" -eq 0 ]
  [[ "$output" == *'version "0.2.0"'* ]]
  [[ "$output" == *'url "https://github.com/xdgetech/muxa/releases/download/v0.2.0/muxa-linux-aarch64.tar.gz"
      sha256 "0000000000000000000000000000000000000000000000000000000000000003"'* ]]
  local tested
  tested=$(sed -n 's/^pub const TESTED_VERSION: &str = "\(.*\)";/\1/p' "$ROOT/crates/muxa-herdr/src/client.rs")
  [[ "$output" == *"HC_VERSION=$tested sh"* ]]
}

@test "a target missing from SHA256SUMS prints no formula" {
  sed -i.bak '/linux-x86_64/d' "$sums"
  run "$FORMULA" 0.2.0 "$sums"
  [ "$status" -eq 1 ]
  [[ "$output" == *"has no line for muxa-linux-x86_64.tar.gz"* ]]
  [[ "$output" != *"class Muxa"* ]]
}
