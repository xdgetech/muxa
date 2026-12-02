#!/bin/sh
# Installs muxa on a host (ADR 0111):
#
#   curl -fsSL https://github.com/xdgetech/muxa/releases/latest/download/install.sh | sh
#
# muxa-bridge and muxa-cli go into ~/.local/bin, the path the apps use. The
# herdr-core version muxa was tested with goes beside them when no hc is
# found. Then the daemon starts at every login, and the host check runs.
# MUXA_VERSION=0.2.0 picks a release, MUXA_INSTALL_DIR another folder, and
# MUXA_NO_DAEMON=1 skips the daemon. MUXA_RELEASES_URL and HERDR_RELEASES_URL
# point elsewhere (tests).
set -eu

# muxa_herdr::TESTED_VERSION; tests/harness/install.bats keeps them equal.
hc_version=0.1.21
releases=${MUXA_RELEASES_URL:-https://github.com/xdgetech/muxa/releases}
herdr=${HERDR_RELEASES_URL:-https://releases.herdr.dev}
bin=${MUXA_INSTALL_DIR:-$HOME/.local/bin}

say() { printf '%s\n' "$*"; }
fail() { say "muxa: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "needs $1"; }
need curl
need tar

case "$(uname -s)" in
  Linux) os=linux ;;
  Darwin) os=macos ;;
  *) fail "muxa runs on macOS and Linux" ;;
esac
case "$(uname -m)" in
  x86_64 | amd64) arch=x86_64 ;;
  arm64 | aarch64) arch=aarch64 ;;
  *) fail "no build for $(uname -m)" ;;
esac
asset="muxa-$os-$arch.tar.gz"

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

if [ -n "${MUXA_VERSION:-}" ]; then
  base="$releases/download/v$MUXA_VERSION"
else
  base="$releases/latest/download"
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

curl -fsSL "$base/$asset" -o "$tmp/$asset" || fail "download failed: $base/$asset"
curl -fsSL "$base/SHA256SUMS" -o "$tmp/SHA256SUMS" || fail "download failed: $base/SHA256SUMS"
want=$(awk -v f="$asset" '$2 == f { print $1 }' "$tmp/SHA256SUMS")
[ -n "$want" ] || fail "SHA256SUMS has no line for $asset"
[ "$(sha256 "$tmp/$asset")" = "$want" ] || fail "the download is damaged (checksum mismatch); try again"

mkdir "$tmp/x"
tar -xzf "$tmp/$asset" -C "$tmp/x"
for p in muxa-bridge muxa-cli; do
  [ -f "$tmp/x/$p" ] || fail "$asset has no $p"
done
version=$("$tmp/x/muxa-bridge" --version 2>/dev/null) || fail "the downloaded muxa-bridge does not run on this machine"

# A new name, then a rename: a running daemon keeps its old file.
mkdir -p "$bin"
for p in muxa-bridge muxa-cli; do
  cp "$tmp/x/$p" "$bin/$p.new"
  chmod 755 "$bin/$p.new"
  mv -f "$bin/$p.new" "$bin/$p"
done
say "$version installed into $bin."

# The daemon records this PATH, so it finds hc in $bin.
user_path=$PATH
PATH="$bin:$PATH"
export PATH

if command -v hc >/dev/null 2>&1; then
  say "Using $(command -v hc) ($(hc --version 2>/dev/null || echo 'version unknown'))."
else
  curl -fsSL "$herdr/core/install.sh" -o "$tmp/hc-install.sh" || fail "download failed: $herdr/core/install.sh"
  HC_VERSION=$hc_version HC_INSTALL_DIR=$bin HERDR_RELEASES_URL=$herdr sh "$tmp/hc-install.sh" ||
    fail "installing herdr-core failed (see above)"
fi

if [ "${MUXA_NO_DAEMON:-0}" = 1 ]; then
  say "The daemon was not installed (MUXA_NO_DAEMON=1)."
else
  "$bin/muxa-bridge" daemon install ||
    fail "the daemon did not start; run $bin/muxa-bridge daemon install to see why"
fi

say ""
"$bin/muxa-bridge" doctor || say "Fix what failed above, then check again: $bin/muxa-bridge doctor"

case ":$user_path:" in
  *":$bin:"*) ;;
  *) say "Add $bin to your PATH to use muxa-cli." ;;
esac
