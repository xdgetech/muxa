#!/usr/bin/env bash
# Fact (docs/findings/codex-input.md): Codex reads fast characters as a paste
# and the Return after them as a new line, unless the paste is marked or the
# guess is off. Runs Codex on its own pty with a throwaway CODEX_HOME and a
# local stand-in for the model: no login, no network. MUXA_REPRO_CODEX=1.
set -euo pipefail

if [ "${MUXA_REPRO_CODEX:-}" != 1 ] || ! command -v codex >/dev/null; then
  printf 'SKIP  set MUXA_REPRO_CODEX=1, with codex on PATH\n'
  exit 0
fi
dir="$(mktemp -d "${TMPDIR:-/tmp}/muxa-codex-input.XXXXXX")"
# Codex may leave its app-server running: it has the throwaway folder in its path.
cleanup() { pkill -9 -f "${dir##*/}/" 2>/dev/null || true; sleep 0.5; rm -rf "$dir"; }
trap cleanup EXIT
python3 -I "$(dirname "$0")/codex_input.py" "$dir"
