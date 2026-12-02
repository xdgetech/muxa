#!/usr/bin/env bats
# scripts/install.sh against a fake release folder and a fake herdr installer:
# no network, no real daemon, no real herdr-core.

ROOT="$BATS_TEST_DIRNAME/../.."
INSTALL="$ROOT/scripts/install.sh"

setup() {
  case "$(uname -s)" in Darwin) os=macos ;; *) os=linux ;; esac
  case "$(uname -m)" in arm64 | aarch64) arch=aarch64 ;; *) arch=x86_64 ;; esac
  asset="muxa-$os-$arch.tar.gz"

  t="$BATS_TEST_TMPDIR"
  export HOME="$t/home"
  export LOG="$t/log"
  mkdir -p "$HOME" "$t/tools"
  : >"$LOG"
  # A PATH with the system tools and no hc.
  export PATH="$t/tools:/usr/bin:/bin:/usr/sbin:/sbin"
  export MUXA_RELEASES_URL="file://$t/releases"
  export HERDR_RELEASES_URL="file://$t/herdr"

  release latest/download 0.9.0
  release download/v0.8.0 0.8.0

  mkdir -p "$t/herdr/core"
  cat >"$t/herdr/core/install.sh" <<'EOF'
echo "herdr-install HC_VERSION=$HC_VERSION HC_INSTALL_DIR=$HC_INSTALL_DIR" >>"$LOG"
mkdir -p "$HC_INSTALL_DIR"
printf '#!/bin/sh\necho "hc %s"\n' "$HC_VERSION" >"$HC_INSTALL_DIR/hc"
chmod 755 "$HC_INSTALL_DIR/hc"
EOF
}

# A release folder whose muxa-bridge logs each call to $LOG.
release() {
  local dir="$t/releases/$1" version="$2" stage="$t/stage-$2"
  mkdir -p "$dir" "$stage"
  cat >"$stage/muxa-bridge" <<EOF
#!/bin/sh
[ "\$1" = --version ] && { echo "muxa-bridge $version"; exit 0; }
echo "muxa-bridge \$*" >>"\$LOG"
[ "\$1" = doctor ] && [ -n "\${FAKE_DOCTOR_FAILS:-}" ] && exit 1
exit 0
EOF
  printf '#!/bin/sh\necho muxa-cli\n' >"$stage/muxa-cli"
  chmod 755 "$stage/muxa-bridge" "$stage/muxa-cli"
  tar -czf "$dir/$asset" -C "$stage" muxa-bridge muxa-cli
  (cd "$dir" && { sha256sum "$asset" 2>/dev/null || shasum -a 256 "$asset"; } >SHA256SUMS)
}

@test "a bare host gets both programs, the pinned hc, the daemon and the check" {
  run sh "$INSTALL"
  [ "$status" -eq 0 ]
  [ -x "$HOME/.local/bin/muxa-bridge" ]
  [ -x "$HOME/.local/bin/muxa-cli" ]
  [[ "$output" == *"muxa-bridge 0.9.0 installed into $HOME/.local/bin."* ]]
  [[ "$output" == *"Add $HOME/.local/bin to your PATH"* ]]
  local pinned
  pinned=$(sed -n 's/^hc_version=//p' "$INSTALL")
  run cat "$LOG"
  [ "${lines[0]}" = "herdr-install HC_VERSION=$pinned HC_INSTALL_DIR=$HOME/.local/bin" ]
  [ "${lines[1]}" = "muxa-bridge daemon install" ]
  [ "${lines[2]}" = "muxa-bridge doctor" ]
}

@test "an hc already on the PATH is kept" {
  printf '#!/bin/sh\necho "hc 0.1.30"\n' >"$t/tools/hc"
  chmod 755 "$t/tools/hc"
  run sh "$INSTALL"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Using $t/tools/hc (hc 0.1.30)."* ]]
  ! grep -q herdr-install "$LOG"
}

@test "MUXA_VERSION picks a release and MUXA_NO_DAEMON skips the daemon" {
  MUXA_VERSION=0.8.0 MUXA_NO_DAEMON=1 run sh "$INSTALL"
  [ "$status" -eq 0 ]
  [[ "$output" == *"muxa-bridge 0.8.0 installed"* ]]
  [[ "$output" == *"The daemon was not installed"* ]]
  ! grep -q "daemon install" "$LOG"
  grep -q "muxa-bridge doctor" "$LOG"
}

@test "a damaged download installs nothing" {
  printf 'garbage' >>"$t/releases/latest/download/$asset"
  run sh "$INSTALL"
  [ "$status" -eq 1 ]
  [[ "$output" == *"checksum mismatch"* ]]
  [ ! -e "$HOME/.local/bin/muxa-bridge" ]
}

@test "a missing release names the URL" {
  MUXA_VERSION=7.7.7 run sh "$INSTALL"
  [ "$status" -eq 1 ]
  [[ "$output" == *"download failed: file://$t/releases/download/v7.7.7/$asset"* ]]
}

@test "a failing host check does not fail the install" {
  FAKE_DOCTOR_FAILS=1 run sh "$INSTALL"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Fix what failed above, then check again"* ]]
}

@test "the pinned hc is the version muxa was tested with" {
  local pinned tested
  pinned=$(sed -n 's/^hc_version=//p' "$INSTALL")
  tested=$(sed -n 's/^pub const TESTED_VERSION: &str = "\(.*\)";/\1/p' "$ROOT/crates/muxa-herdr/src/client.rs")
  [ -n "$tested" ]
  [ "$pinned" = "$tested" ]
}
