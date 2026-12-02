#!/bin/bash
# The Mac app's helpers (ADR 0111): muxa-bridge and hc in Contents/Helpers.
#
#   mac-helpers.sh build     muxa-bridge for this Mac (debug) into build/mac-helpers;
#                            hc too when MUXA_HELPER_HC names one
#   mac-helpers.sh release   muxa-bridge (release) for every architecture of the
#                            pinned hc, which herdr's installer downloads
#   mac-helpers.sh copy      Xcode's Helpers phase: copy them into the app and sign
#
# A build without hc runs the hc on the daemon's PATH.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/build/mac-helpers"
herdr=${HERDR_RELEASES_URL:-https://releases.herdr.dev}

fail() { echo "mac-helpers: $*" >&2; exit 1; }

# The herdr-core version muxa was tested with.
hc_version() {
  sed -n 's/^pub const TESTED_VERSION: &str = "\(.*\)";/\1/p' "$root/crates/muxa-herdr/src/client.rs"
}

rust_target() {
  case "$1" in
    arm64) echo aarch64-apple-darwin ;;
    x86_64) echo x86_64-apple-darwin ;;
    *) fail "no Rust target for $1" ;;
  esac
}

build() {
  mkdir -p "$out"
  (cd "$root" && cargo build -p muxa-bridge)
  cp -f "$root/target/debug/muxa-bridge" "$out/muxa-bridge"
  if [ -n "${MUXA_HELPER_HC:-}" ]; then
    cp -f "$MUXA_HELPER_HC" "$out/hc"
  else
    rm -f "$out/hc"
    echo "mac-helpers: no hc bundled (set MUXA_HELPER_HC); the daemon uses the hc on its PATH."
  fi
}

release() {
  rm -rf "$out"
  mkdir -p "$out"
  if [ -n "${MUXA_HELPER_HC:-}" ]; then
    cp -f "$MUXA_HELPER_HC" "$out/hc"
  else
    local tmp
    tmp=$(mktemp -d)
    curl -fsSL "$herdr/core/install.sh" -o "$tmp/install.sh" || fail "download failed: $herdr/core/install.sh"
    HC_VERSION=$(hc_version) HC_INSTALL_DIR="$out" HERDR_RELEASES_URL=$herdr sh "$tmp/install.sh" ||
      fail "installing herdr-core $(hc_version) failed"
    rm -rf "$tmp"
  fi
  [ -x "$out/hc" ] || fail "no hc in $out"
  local archs bins=() arch target
  archs=$(lipo -archs "$out/hc")
  for arch in $archs; do
    target=$(rust_target "$arch")
    (cd "$root" && cargo build --release --locked --target "$target" -p muxa-bridge)
    bins+=("$root/target/$target/release/muxa-bridge")
  done
  lipo -create "${bins[@]}" -output "$out/muxa-bridge"
  echo "$archs" >"$out/ARCHS"
  echo "mac-helpers: muxa-bridge and hc $(hc_version) for $archs in $out"
}

# Runs inside Xcode's build: TARGET_BUILD_DIR, CONTENTS_FOLDER_PATH and
# EXPANDED_CODE_SIGN_IDENTITY come from it.
copy() {
  local dst="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
  local identity="${EXPANDED_CODE_SIGN_IDENTITY:-}"
  if [ ! -x "$out/muxa-bridge" ]; then
    echo "warning: no $out/muxa-bridge (make mac-helpers); this build cannot set up This Mac."
    rm -rf "$dst"
    return 0
  fi
  rm -rf "$dst"
  mkdir -p "$dst"
  local name
  for name in muxa-bridge hc; do
    [ -f "$out/$name" ] || continue
    cp -f "$out/$name" "$dst/$name"
    if [ -z "$identity" ] || [ "$identity" = "-" ]; then
      codesign --force --sign - "$dst/$name"
    else
      codesign --force --sign "$identity" --options runtime --timestamp "$dst/$name"
    fi
  done
}

case "${1:-}" in
  build) build ;;
  release) release ;;
  copy) copy ;;
  *) fail "usage: mac-helpers.sh build|release|copy" ;;
esac
