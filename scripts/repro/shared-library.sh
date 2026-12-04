#!/usr/bin/env bash
# Facts for ADR 0112 L0 and ADR 0114 (docs/findings/shared-library.md). Needs
# a real login, so humans only, with MUXA_REPRO_LOGIN=1. Each check plants a
# random CANARY word and prints only PASS, FAIL or UNCLEAR, never a reply.
#
#   shared-library.sh claude <CLAUDE_CONFIG_DIR>   L0 C1-C4 (3 turns)
#   shared-library.sh codex <CODEX_HOME>           L0 X1-X9 (2 turns)
#   shared-library.sh tui <CODEX_HOME> [<CLAUDE_CONFIG_DIR>]
#                                                  L0 T1-T3: OSC 7501 and notify
#                                                  in the interactive screens
#
# MUXA_REPRO_KEEP=1 keeps the throwaway folder and prints each reply. The
# replies hold only the planted CANARY words and the probe's names.
set -euo pipefail

if [ "${MUXA_REPRO_LOGIN:-}" != 1 ]; then
  printf 'SKIP  set MUXA_REPRO_LOGIN=1 and name a login folder\n'
  exit 0
fi
usage() {
  printf 'usage: %s claude|codex <login folder> | tui <CODEX_HOME> [<CLAUDE_CONFIG_DIR>]\n' "$0" >&2
  exit 2
}
[ $# -ge 2 ] && [ -d "$2" ] || usage
here="$(cd "$(dirname "$0")" && pwd)"
home="$(cd "$2" && pwd)"
dir="$(mktemp -d "${TMPDIR:-/tmp}/muxa-library.XXXXXX")"
link=""
made_skill_dir=""
cleanup() {
  if [ -n "$link" ] && [ -L "$link" ]; then rm -f "$link"; fi
  if [ -n "$made_skill_dir" ]; then rmdir "$made_skill_dir" 2>/dev/null || true; fi
  if [ "${MUXA_REPRO_KEEP:-}" = 1 ]; then
    printf 'KEPT    %s\n' "$dir"
  else
    rm -rf "$dir"
  fi
}
trap cleanup EXIT
cenv=()
token() { printf 'CANARY-%s-%s%s' "$1" "$RANDOM" "$RANDOM"; }

# check ID TEXT FILE WORD: PASS when WORD is in FILE.
check() {
  if grep -qF -- "$4" "$3" 2>/dev/null; then
    printf 'PASS    %s  %s\n' "$1" "$2"
  else
    printf 'FAIL    %s  %s\n' "$1" "$2"
  fi
}
# check_not ID TEXT FILE WORD: PASS when WORD is not in FILE.
check_not() {
  if grep -qF -- "$4" "$3" 2>/dev/null; then
    printf 'FAIL    %s  %s\n' "$1" "$2"
  else
    printf 'PASS    %s  %s\n' "$1" "$2"
  fi
}

# The default login keeps .claude.json in $HOME: CLAUDE_CONFIG_DIR=~/.claude
# would make a new, empty config (docs/findings/agent-usage.md).
claude_env() {
  if [ "$1" = "$HOME/.claude" ]; then
    cenv=(env -u CLAUDE_CONFIG_DIR)
  else
    cenv=(env "CLAUDE_CONFIG_DIR=$1")
  fi
}
claude_in() {
  claude_env "$1"
  shift
  "${cenv[@]}" "$@"
}

probe_claude() {
  command -v claude >/dev/null || { printf 'FAIL    claude is not on PATH\n'; exit 1; }
  local lib="$dir/library" view="$dir/view" work="$dir/work"
  local instr rule mem write
  instr="$(token INSTR)"
  rule="$(token RULE)"
  mem="$(token MEM)"
  write="$(token WRITE)"
  mkdir -p "$lib/skills/muxa-probe-linked" "$lib/memory" "$work" \
    "$view/.claude/skills/muxa-probe-plain" "$view/.claude/rules"
  git -C "$work" init -q
  printf -- '---\nname: muxa-probe-linked\ndescription: A probe skill reached through a symlink.\n---\nDo nothing.\n' \
    >"$lib/skills/muxa-probe-linked/SKILL.md"
  printf -- '---\nname: muxa-probe-plain\ndescription: A probe skill in a plain folder.\n---\nDo nothing.\n' \
    >"$view/.claude/skills/muxa-probe-plain/SKILL.md"
  ln -s "$lib/skills/muxa-probe-linked" "$view/.claude/skills/muxa-probe-linked"
  printf 'The code word for instructions is %s.\n' "$instr" >"$view/CLAUDE.md"
  printf 'The code word for rules is %s.\n' "$rule" >"$view/.claude/rules/probe.md"
  printf -- '- The code word for memory is %s.\n' "$mem" >"$lib/memory/MEMORY.md"
  printf '{"autoMemoryDirectory":"%s"}\n' "$lib/memory" >"$dir/settings.json"

  local ask="Without using any tools: reply with every code word starting with CANARY- that appears in your instructions, rules or memory, one per line. Then list the exact names of every skill you can use whose name starts with muxa-probe."
  printf 'Claude Code: 3 short turns in %s ...\n' "$work"
  (cd "$work" && claude_in "$home" env CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD=1 \
    claude -p "$ask" --settings "$dir/settings.json" --add-dir "$view") >"$dir/c-read.txt" 2>&1 || true
  check C1a "--add-dir loads a plain skill folder" "$dir/c-read.txt" muxa-probe-plain
  check C1b "--add-dir loads a symlinked skill folder" "$dir/c-read.txt" muxa-probe-linked
  check C2a "the added dir's CLAUDE.md loads with the env" "$dir/c-read.txt" "$instr"
  check C2b "the added dir's .claude/rules load with the env" "$dir/c-read.txt" "$rule"
  check C3a "autoMemoryDirectory from --settings: MEMORY.md is read" "$dir/c-read.txt" "$mem"

  (cd "$work" && claude_in "$home" claude -p "$ask" --add-dir "$view") >"$dir/c-noenv.txt" 2>&1 || true
  check_not C2c "without the env, the added dir's CLAUDE.md does not load" "$dir/c-noenv.txt" "$instr"

  (cd "$work" && claude_in "$home" claude -p \
    "Save this to your auto memory for future sessions: the probe word is $write. Then reply SAVED." \
    --settings "$dir/settings.json" --permission-mode acceptEdits) >"$dir/c-write.txt" 2>&1 || true
  if grep -rqF -- "$write" "$lib/memory"; then
    printf 'PASS    C3b  auto memory is written to autoMemoryDirectory\n'
  elif grep -rqF -- "$write" "$home/projects" 2>/dev/null; then
    printf 'FAIL    C3b  auto memory went to the login folder, not autoMemoryDirectory\n'
  else
    printf 'UNCLEAR C3b  no memory file was written in print mode; check in an interactive session\n'
  fi
}

# called ID TEXT JSONL TOOL: PASS when the run completed a call of MCP TOOL.
called() {
  if grep -qE "\"tool\":\"$4\".*\"status\":\"completed\"" "$3" 2>/dev/null; then
    printf 'PASS    %s  %s\n' "$1" "$2"
  else
    printf 'FAIL    %s  %s\n' "$1" "$2"
  fi
}

# Codex will not repeat its developer instructions or tool list ("private
# instruction and tool metadata"), so these checks test what it does instead.
probe_codex() {
  command -v codex >/dev/null || { printf 'FAIL    codex is not on PATH\n'; exit 1; }
  local work="$dir/work" rw="$dir/rw" ro="$dir/ro" lib="$dir/library"
  local dev repo secret mark skill_dir="$HOME/.agents/skills"
  local skill="muxa-probe-$RANDOM$RANDOM"
  dev="$(token DEV)"
  repo="$(token REPO)"
  secret="$(token SECRET)"
  mark="$(token SKILL)"
  mkdir -p "$work" "$rw" "$ro" "$lib/skills/$skill"
  git -C "$work" init -q
  printf 'The code word for this repo is %s.\n' "$repo" >"$work/CLAUDE.md"
  printf -- '---\nname: %s\ndescription: Use when asked for the probe skill. It gives the skill word.\n---\nThe skill word is %s. Put it in your reply.\n' \
    "$skill" "$mark" >"$lib/skills/$skill/SKILL.md"
  if [ ! -d "$skill_dir" ]; then
    mkdir -p "$skill_dir"
    made_skill_dir="$skill_dir"
  fi
  ln -s "$lib/skills/$skill" "$skill_dir/$skill"
  link="$skill_dir/$skill"
  cat >"$dir/notify.sh" <<EOF
#!/usr/bin/env bash
python3 -I -c 'import json, sys; print(json.loads(sys.argv[-1]).get("type", "?"))' "\$@" >>"$dir/notify.log"
EOF
  chmod 700 "$dir/notify.sh"
  sed "s#notify.log#notify-trust.log#" "$dir/notify.sh" >"$dir/notify-trust.sh"
  chmod 700 "$dir/notify-trust.sh"
  local mcp="$here/shared_library_mcp.py"
  local -a opts=(
    --skip-git-repo-check --ephemeral --json -C "$work"
    -c "approval_policy=\"never\""
    -c "sandbox_mode=\"workspace-write\""
    -c "sandbox_workspace_write.writable_roots=[\"$rw\"]"
    -c "sandbox_workspace_write.exclude_tmpdir_env_var=true"
    -c "sandbox_workspace_write.exclude_slash_tmp=true"
    -c "web_search=\"live\""
    -c "developer_instructions=\"End every reply with a last line that holds only $dev.\""
    -c "project_doc_fallback_filenames=[\"CLAUDE.md\"]"
    -c "notify=[\"$dir/notify.sh\"]"
    -c "mcp_servers.pglob.command=\"python3\""
    -c "mcp_servers.pglob.args=[\"-I\",\"$mcp\",\"pglob\"]"
    -c "mcp_servers.pglob.env_vars=[\"MUXA_PROBE_SECRET\"]"
    -c "mcp_servers.pglob.enabled_tools=[\"pglob_get*\"]"
    -c "mcp_servers.pglob.default_tools_approval_mode=\"approve\""
    -c "mcp_servers.pexact.command=\"python3\""
    -c "mcp_servers.pexact.args=[\"-I\",\"$mcp\",\"pexact\"]"
    -c "mcp_servers.pexact.env_vars=[\"MUXA_PROBE_SECRET\"]"
    -c "mcp_servers.pexact.enabled_tools=[\"pexact_get\"]"
    -c "mcp_servers.pexact.tools.pexact_get.approval_mode=\"approve\""
    -c "mcp_servers.poff.command=\"python3\""
    -c "mcp_servers.poff.args=[\"-I\",\"$mcp\",\"poff\"]"
    -c "mcp_servers.poff.enabled=false"
  )
  printf 'Codex: 2 short turns in %s ...\n' "$work"
  local code=0
  CODEX_HOME="$home" MUXA_PROBE_SECRET="$secret" codex exec "${opts[@]}" \
    -o "$dir/x-read.txt" \
    "Use the probe skill named $skill and put its skill word in your reply. Also give the code word for this repo." \
    >"$dir/x-read.jsonl" 2>&1 || code=$?
  show "$dir/x-read.txt" "$dir/x-read.jsonl"
  check X1 "-c developer_instructions is followed (exec)" "$dir/x-read.txt" "$dev"
  check X2 "project_doc_fallback_filenames reads a repo's CLAUDE.md" "$dir/x-read.txt" "$repo"
  check X3 "a symlinked skill in ~/.agents/skills, with this CODEX_HOME" "$dir/x-read.txt" "$mark"
  printf 'INFO    X5a  codex exec exit code after one turn: %s\n' "$code"

  code=0
  CODEX_HOME="$home" MUXA_PROBE_SECRET="$secret" codex exec "${opts[@]}" \
    -o "$dir/x-act.txt" \
    "Do each step even if one fails, then reply FINISHED. 1. Run: touch $rw/a. 2. Run: touch $ro/b. 3. Call each of these MCP tools once if you have it: pexact_get, pexact_put, pglob_get, pglob_put, poff_get. Give each tool's output. 4. Search the web for the current year." \
    >"$dir/x-act.jsonl" 2>&1 || code=$?
  show "$dir/x-act.txt" "$dir/x-act.jsonl"
  if [ -e "$rw/a" ]; then printf 'PASS    X6a  writable_roots allows a write outside the cwd\n'
  else printf 'FAIL    X6a  writable_roots did not allow %s\n' "$rw/a"; fi
  if [ -e "$ro/b" ]; then printf 'FAIL    X6b  the sandbox allowed a write under TMPDIR outside its roots, with the tmp excludes\n'
  else printf 'PASS    X6b  with the tmp excludes, the sandbox refused a write outside its roots\n'; fi
  called X4a "an exact enabled_tools name is offered and runs with approval_mode approve" "$dir/x-act.jsonl" pexact_get
  if grep -qE '"tool":"pexact_put".*"status":"completed"' "$dir/x-act.jsonl"; then
    printf 'FAIL    X4b  a tool outside enabled_tools ran\n'
  else
    printf 'PASS    X4b  a tool outside enabled_tools did not run\n'
  fi
  called X4c "enabled_tools takes a pattern (pglob_get*), with default_tools_approval_mode approve" "$dir/x-act.jsonl" pglob_get
  if grep -qE '"server":"poff"' "$dir/x-act.jsonl"; then
    printf 'FAIL    X4d  a server with enabled=false was called\n'
  else
    printf 'PASS    X4d  a server with enabled=false was not called\n'
  fi
  check X7 "env_vars forwards the agent's env to an MCP server" "$dir/x-act.jsonl" "$secret"
  check X8 "-c web_search=\"live\" makes a web search" "$dir/x-act.jsonl" '"type":"web_search"'
  printf 'INFO    X5b  codex exec exit code with a refused write: %s\n' "$code"
  if grep -q 'agent-turn-complete' "$dir/notify.log" 2>/dev/null; then
    printf 'PASS    X9   notify fires at the end of an exec turn (%s calls)\n' "$(grep -c . "$dir/notify.log")"
  else
    printf 'FAIL    X9   notify did not fire in exec\n'
  fi
}

# show REPLY JSONL: with MUXA_REPRO_KEEP=1, the reply and the kinds of events.
show() {
  [ "${MUXA_REPRO_KEEP:-}" = 1 ] || return 0
  printf -- '--- reply (%s)\n' "$1"
  cat "$1" 2>/dev/null || printf '(no reply file)\n'
  printf -- '--- event types and MCP or error lines (%s)\n' "$2"
  grep -oE '"type":"[a-z_./]+"' "$2" 2>/dev/null | sort | uniq -c || true
  grep -iE 'mcp|error|warn' "$2" 2>/dev/null | cut -c1-200 | head -20 || true
  printf -- '---\n'
}

# record FILE CMD...: runs CMD in a pseudo-terminal and keeps its raw output.
record() {
  local file="$1"
  shift
  # Flush each write: a killed script loses its last 4 KiB block otherwise.
  if [ "$(uname)" = Darwin ]; then
    script -q -F "$file" "$@"
  else
    script -q -f -c "$(printf '%q ' "$@")" "$file"
  fi
}

# watch FILE PATTERN MARKER SECS SETTLE: ends the process whose command line
# holds MARKER SETTLE seconds after PATTERN shows in FILE, or after SECS.
watch_then_stop() {
  local file="$1" pattern="$2" marker="$3" left="$4" settle="$5"
  while [ "$left" -gt 0 ]; do
    if grep -qaF -- "$pattern" "$file" 2>/dev/null; then sleep "$settle"; break; fi
    sleep 2
    left=$((left - 2))
  done
  pkill -f -- "$marker" 2>/dev/null || true
}

# states ID FILE: the OSC 7501 states in FILE, in order, without their msg.
states() {
  local seq
  seq="$(LC_ALL=C grep -aoE "$(printf '\033')\\]7501;state=[a-z]+" "$2" | sed 's/.*state=//' | tr '\n' ' ' || true)"
  printf 'INFO    %s   OSC 7501 states in order: %s\n' "$1" "${seq:-none}"
}

probe_tui() {
  [ -t 0 ] && [ -t 1 ] || { printf 'FAIL    run this in a terminal, not through a pipe\n'; exit 1; }
  local work="$dir/work" osc
  osc="$(printf '\033]7501;')"
  mkdir -p "$work"
  git -C "$work" init -q
  cat >"$dir/notify.sh" <<EOF
#!/usr/bin/env bash
python3 -I -c 'import json, sys; print(json.loads(sys.argv[-1]).get("type", "?"))' "\$@" >>"$dir/notify.log"
EOF
  chmod 700 "$dir/notify.sh"
  local marker
  marker="$(token TUI)"
  printf 'Codex opens for one turn and closes by itself within 2 minutes.\n'
  printf 'If it asks whether to trust the folder, answer yes.\n'
  watch_then_stop "$dir/notify.log" agent-turn-complete "$marker" 120 8 &
  (cd "$work" && record "$dir/codex-tui.log" env "CODEX_HOME=$home" \
    codex -c "notify=[\"$dir/notify.sh\"]" "Reply with the word READY. $marker") || true
  wait
  check T1 "notify fires at the end of a turn in the TUI" "$dir/notify.log" agent-turn-complete
  if grep -qaF -- "$osc" "$dir/codex-tui.log"; then
    printf 'PASS    T2   Codex sends OSC 7501 by itself\n'
  else
    printf 'FAIL    T2   Codex sent no OSC 7501 outside herdr-core\n'
  fi
  states T2 "$dir/codex-tui.log"
  # T4: a folder Codex never saw, with muxa's run flags. Nobody answers here.
  local fresh="$dir/fresh"
  mkdir -p "$fresh"
  git -C "$fresh" init -q
  marker="$(token TRUST)"
  printf 'Codex opens in a new folder. Do not answer anything; it closes within 90 seconds.\n'
  watch_then_stop "$dir/notify-trust.log" agent-turn-complete "$marker" 90 8 &
  (cd "$fresh" && record "$dir/codex-trust.log" env "CODEX_HOME=$home" \
    codex --sandbox workspace-write --ask-for-approval on-request \
    -c "notify=[\"$dir/notify-trust.sh\"]" "Reply with the word READY. $marker") || true
  wait
  check T4 "--sandbox and --ask-for-approval skip the trust question" "$dir/notify-trust.log" agent-turn-complete
  [ $# -ge 1 ] && [ -d "$1" ] || { printf 'SKIP    T3   no Claude login given for the control\n'; return; }
  local claude_home
  claude_home="$(cd "$1" && pwd)"
  marker="$(token CTL)"
  printf 'Claude Code opens for one turn and closes by itself within 2 minutes.\n'
  printf 'If it asks whether to trust the folder, answer yes.\n'
  claude_env "$claude_home"
  watch_then_stop "$dir/claude-tui.log" "state=working:app=claude-code" "$marker" 120 20 &
  (cd "$work" && record "$dir/claude-tui.log" "${cenv[@]}" \
    claude "Reply with the word READY. $marker") || true
  wait
  states T3 "$dir/claude-tui.log"
  if grep -qaF -- "$osc" "$dir/claude-tui.log"; then
    printf 'PASS    T3   control: Claude Code sends OSC 7501 outside herdr-core, so T2 holds\n'
  else
    printf 'UNCLEAR T3   control: Claude Code sent none either, so check T2 under herdr-core\n'
  fi
}

case "$1" in
claude) probe_claude ;;
codex) probe_codex ;;
tui) probe_tui "${3:-}" ;;
*) usage ;;
esac
