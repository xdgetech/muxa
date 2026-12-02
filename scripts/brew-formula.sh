#!/usr/bin/env bash
# Prints the Homebrew formula of one release (ADR 0109), from its SHA256SUMS:
#   scripts/brew-formula.sh 0.2.0 SHA256SUMS > muxa.rb
# The release workflow attaches muxa.rb; a human copies it into the tap.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  printf 'usage: %s VERSION SHA256SUMS\n' "$0" >&2
  exit 2
fi
version="$1"
sums="$2"
root="$(cd "$(dirname "$0")/.." && pwd)"
url="https://github.com/xdgetech/muxa/releases/download/v$version"
hc_version="$(sed -n 's/^pub const TESTED_VERSION: &str = "\(.*\)";/\1/p' "$root/crates/muxa-herdr/src/client.rs")"
[ -n "$hc_version" ] || { echo "no TESTED_VERSION in crates/muxa-herdr/src/client.rs" >&2; exit 1; }

# Each target's two formula lines, read before anything is printed.
target_lines() {
  local asset="muxa-$1.tar.gz" found
  found="$(awk -v f="$asset" '$2 == f { print $1 }' "$sums")"
  [ -n "$found" ] || { echo "$sums has no line for $asset" >&2; exit 1; }
  printf '      url "%s/%s"\n      sha256 "%s"' "$url" "$asset" "$found"
}
mac_arm="$(target_lines macos-aarch64)"
mac_intel="$(target_lines macos-x86_64)"
linux_arm="$(target_lines linux-aarch64)"
linux_intel="$(target_lines linux-x86_64)"

cat <<EOF
class Muxa < Formula
  desc "Host for the muxa apps: run and follow coding agents from your devices"
  homepage "https://github.com/xdgetech/muxa"
  version "$version"
  license any_of: ["Apache-2.0", "MIT"]

  on_macos do
    on_arm do
$mac_arm
    end
    on_intel do
$mac_intel
    end
  end

  on_linux do
    on_arm do
$linux_arm
    end
    on_intel do
$linux_intel
    end
  end

  def install
    bin.install "muxa-bridge", "muxa-cli"
  end

  def caveats
    <<~EOS
      muxa runs every agent in herdr-core. Install the version muxa was tested with:
        curl -fsSL https://releases.herdr.dev/core/install.sh | HC_VERSION=$hc_version sh
      Then start muxa at every login, and check this host:
        muxa-bridge daemon install
        muxa-bridge doctor
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/muxa-bridge --version")
  end
end
EOF
