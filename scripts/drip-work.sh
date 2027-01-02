#!/usr/bin/env bash
#
# Thin git-worktree + multi-harness launcher for drip.
#
# Delegates isolated git worktree creation/reuse (`--worktree`), ephemeral subtree-scoped leaf
# capability minting (`--as-bot "<harness>-<KEY>"`), worktree-local TMPDIR, lease renewal, and
# cleanup to `drip run`, and optionally launches interactive herdr (`hc`) worker tabs via `--hc`.
# In such a tab, what people write on the issue while the worker runs is typed to it
# (`drip run --on-message`).
# A Claude Code worker asks for permission in drip chat, in a thread about its issue (`--permit-chat`).

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/drip-work.sh KEY --harness claude|codex|agy|omp|cmd [OPTIONS]

Launch a coding harness in a dedicated git worktree under `drip run KEY --as-bot --worktree`.
By default harnesses run unattended inside the isolated worktree; pass --interactive to keep
interactive prompts, or pass --hc to launch an interactive herdr (`hc`) worker tab with
spawn-compliant flags, BLOOD_CC/BLOOD_JOBS, and worktree-local TMPDIR. Comments and decisions that
others add to the issue then reach the worker in its tab. A worktree that --hc creates starts with a
copy-on-write clone of the repository's .blood/ (without tmp/) if the disk can clone files. Write the worker's job in the
issue's description (body@1); an issue without one is refused.

PATH automatically prepends <repo-root>/.drip, ~/.blood/bin, ~/.local/bin, mise node/shims,
/home/linuxbrew/.linuxbrew/opt/llvm/bin, and /home/linuxbrew/.linuxbrew/bin when present, so
no inline PATH=... is needed.

Arguments:
  KEY                   Drip issue key (e.g. ENG-42)

Required:
  --harness NAME        Harness to invoke: claude | codex | agy | omp | cmd

Options:
  --cmd CMD             Shell command to execute when --harness cmd is selected
  --interactive         Run the harness interactively instead of unattended non-interactive mode
  --hc                  Launch interactively in a new herdr (hc) tab (`hc run --bg --keep ...`)
  --hc-name NAME        Custom hc tab name (default: lowercase KEY, e.g. drip-261)
  --hc-space SPACE      Herdr space ID label (default: auto-detected from $HC_TERMINAL_ID)
  --hc-parent TARGET    Optional hc parent terminal ID (`hc run --parent TARGET`)
  --hc-report TARGET    HQ terminal ID appended to worker prompt (default: $HC_TERMINAL_ID)
  --blood-jobs N        Set BLOOD_JOBS=N (default: 2 in --hc mode)
  --model MODEL         Harness model override (in --hc: codex=gpt-6.2-sol, agy=gemini-4-neon-high)
  --base REF            Git ref to branch from when creating drip/<KEY> (default: HEAD)
  --worktree-dir DIR    Parent directory for worktrees (default: <repo-root>/.worktrees)
  --worktree DIR        Alias: worktree path (uses dirname if ending in /KEY, else DIR as parent)
  --cleanup             Remove the worktree on clean exit 0 (keeps branch drip/<KEY>)
  --no-worktree         Run in the current directory without creating/switching a worktree
  --ttl DURATION        Lease TTL passed to `drip run` (default: drip's 15m)
  --cap-ttl DURATION    Bot capability TTL passed to `drip run --as-bot` (default: 2h)
  --rights CSV          Rights passed to `drip run --as-bot` (default: read,write,claim)
  --keep-bot            Keep the ephemeral bot capability live after the harness exits
  --permit-chat         Ask for the worker's permissions in drip chat (default with --harness claude, and
                        only for it): announces the worker in #<stream>, in a thread linked to KEY, and
                        answers Claude Code's PermissionRequest hook with 'drip permit --hook'. It asks
                        only what Claude Code would ask a person, so nothing in the unattended mode, which
                        bypasses permissions. Nobody answering for 5 minutes is a denial. When Claude Code
                        ends, its changes are attached to the thread as a diff
  --no-permit-chat      Ask in the worker's terminal only, and post nothing to chat
  --prompt TEXT         Extra task instructions appended to the standard drip worker prompt
  --prompt-file PATH    Read those instructions from a file instead, kept as it is, so that multi-line
                        Markdown needs no shell quoting (not with --prompt)
  --allow-empty-body    Launch even if the issue has no description; without it, drip-work first runs
                        `drip show KEY --json` and refuses (exit 2) an issue with no body@1 text
  --bin PATH            Path to drip binary (default: $DRIP_BIN, <repo-root>/.drip/drip, or `drip`)
  --profile NAME        Drip profile for the parent `drip run` caller
  --url URL             Drip server URL override
  --dry-run             Print the resolved command and environment policy without executing
  -h, --help            Show this help
USAGE
}

die() {
  printf 'drip-work: %s\n' "$1" >&2
  exit 2
}

quote_cmd() {
  local out="" arg
  for arg in "$@"; do
    out+="$(printf '%q ' "$arg")"
  done
  printf '%s' "${out% }"
}

prepend_path_if_missing() {
  local dir=$1
  [ -n "$dir" ] && [ -d "$dir" ] || return 0
  case ":${PATH:-}:" in
    *":${dir}:"*) ;;
    *) PATH="${dir}${PATH:+:${PATH}}" ;;
  esac
}

prepend_path_front() {
  local dir=$1
  [ -n "$dir" ] && [ -d "$dir" ] || return 0
  local cleaned=":${PATH:-}:"
  while [[ "$cleaned" == *":${dir}:"* ]]; do
    cleaned=${cleaned/":${dir}:"/:}
  done
  cleaned=${cleaned#:}
  cleaned=${cleaned%:}
  PATH="${dir}${cleaned:+:${cleaned}}"
}

abs_path() {
  local p=$1
  if [[ "$p" != /* ]]; then
    p="${PWD}/${p}"
  fi
  if [ -d "$p" ]; then
    (cd -- "$p" && pwd -P)
    return 0
  fi
  local parent base
  parent=$(dirname -- "$p")
  base=$(basename -- "$p")
  if [ "$parent" = "$p" ]; then
    printf '%s\n' "$p"
  else
    parent=$(abs_path "$parent")
    printf '%s/%s\n' "${parent%/}" "$base"
  fi
}

find_mise_node_bin() {
  local mise_data=${MISE_DATA_DIR:-${XDG_DATA_HOME:-${HOME:-}/.local/share}/mise}
  local node_root="${mise_data}/installs/node"
  [ -d "$node_root" ] || return 0

  local best_codex="" best_any="" d ver
  while IFS= read -r ver; do
    [ -n "$ver" ] || continue
    if [ -x "${node_root}/${ver}/bin/codex" ]; then
      best_codex="${node_root}/${ver}/bin"
    fi
    if [ -d "${node_root}/${ver}/bin" ]; then
      best_any="${node_root}/${ver}/bin"
    fi
  done < <(
    for d in "${node_root}"/*; do
      [ -d "$d" ] && [ ! -L "$d" ] || continue
      basename -- "$d"
    done | sort -V
  )

  if [ -n "$best_codex" ]; then
    printf '%s\n' "$best_codex"
    return 0
  fi
  if [ -n "$best_any" ]; then
    printf '%s\n' "$best_any"
    return 0
  fi
  if [ -d "${node_root}/latest/bin" ]; then
    printf '%s\n' "${node_root}/latest/bin"
  fi
}

detect_blood_cc() {
  if [ -n "${BLOOD_CC:-}" ]; then
    printf '%s\n' "$BLOOD_CC"
    return 0
  fi
  if [ -x /home/linuxbrew/.linuxbrew/opt/llvm/bin/clang ]; then
    printf '%s\n' /home/linuxbrew/.linuxbrew/opt/llvm/bin/clang
    return 0
  fi
  local clang_path=""
  if clang_path=$(command -v clang 2>/dev/null); then
    printf '%s\n' "$clang_path"
  fi
}

detect_hc_space() {
  local tid=${HC_TERMINAL_ID:-}
  [ -n "$tid" ] || return 0
  type -P "$hc_bin" >/dev/null 2>&1 || [ -x "$hc_bin" ] || return 0
  local out=""
  out=$("$hc_bin" get "$tid" --json 2>/dev/null || true)
  [ -n "$out" ] || return 0
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$out" | jq -r '.labels["herdr.space"] // empty' 2>/dev/null || true
  elif command -v python3 >/dev/null 2>&1; then
    printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); print((d.get("labels") or {}).get("herdr.space") or "")' 2>/dev/null || true
  else
    if [[ "$out" =~ \"herdr\.space\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]]; then
      printf '%s\n' "${BASH_REMATCH[1]}"
    fi
  fi
}

# What `drip run --on-message` runs in a worker tab, with /bin/sh: it types the message into the tab.
# The text comes from the environment and goes on as one argument, so no shell reads it as code.
# Control characters are dropped, because in a terminal they would be keys such as Ctrl-C or Esc.
# shellcheck disable=SC2016
hc_message_sh='text=$(printf "[drip] Message from %s on %s (%s, seq %s):\n\n%s" "$DRIP_MESSAGE_AUTHOR" "$DRIP_NODE" "$DRIP_MESSAGE_SCHEMA" "$DRIP_MESSAGE_SEQ" "$DRIP_MESSAGE_TEXT" | tr -d "\000-\010\013-\037\177")
exec "${HC_BIN:-hc}" send "${HC_TERMINAL_ID:?is not set, so the message has no tab to go to}" "$text"'

trust_codex_worktree() {
  local target=$1
  local rd
  rd=$(cd -- "$target" && pwd -P)
  local codex_dir="${HOME}/.codex"
  local codex_cfg="${codex_dir}/config.toml"
  mkdir -p "$codex_dir"
  if [ -f "$codex_cfg" ] && grep -qF "[projects.\"${rd}\"]" "$codex_cfg"; then
    return 0
  fi
  printf '\n[projects."%s"]\ntrust_level = "trusted"\n' "$rd" >> "$codex_cfg"
}

# The git directory of the worktree `dir`, where its index and HEAD are: <repo>/.git/worktrees/<name>.
# Before the worktree exists (--dry-run), the name git will normally pick.
worktree_git_dir() {
  local dir=$1
  if [ -e "${dir}/.git" ]; then
    git -C "$dir" rev-parse --absolute-git-dir 2>/dev/null || true
  elif [ "$no_worktree" -eq 0 ]; then
    printf '%s/worktrees/%s\n' "$codex_git_dir" "$(basename -- "$dir")"
  fi
}

# `s` as a JSON string.
json_str() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  s=${s//$'\t'/\\t}
  printf '"%s"' "$s"
}

# The Claude Code settings that route its permission prompts to drip chat: permit_settings PERMIT_CMD DIFF_CMD.
# They also allow routine local git without asking. Anything else, such as push, reset or clean, is
# left to the permission mode. Forced branch changes match `git branch*`, so `ask`, which wins, names them.
# PermissionRequest runs only when Claude Code is about to ask a person; PreToolUse would run on every
# call. An allowance alone answers neither a question nor a plan, so those two stay in the terminal.
permit_settings() {
  local end=
  if [ -n "$2" ]; then
    end=$(printf ',\n    "SessionEnd": [{"hooks": [{"type": "command", "command": %s, "timeout": 30}]}]' "$(json_str "$2")")
  fi
  cat <<JSON
{
  "permissions": {
    "allow": [
      "Bash(git status*)",
      "Bash(git diff*)",
      "Bash(git log*)",
      "Bash(git show*)",
      "Bash(git add *)",
      "Bash(git commit *)",
      "Bash(git branch*)",
      "Bash(git rev-parse*)"
    ],
    "ask": [
      "Bash(git branch -D*)",
      "Bash(git branch * -D*)",
      "Bash(git branch -M*)",
      "Bash(git branch * -M*)",
      "Bash(git branch -f*)",
      "Bash(git branch * -f*)",
      "Bash(git branch *--force*)"
    ]
  },
  "hooks": {
    "PermissionRequest": [{
      "matcher": "^(?!(AskUserQuestion|ExitPlanMode)$)",
      "hooks": [{"type": "command", "command": $(json_str "$1"), "timeout": $((permit_wait + 30))}]
    }]${end}
  }
}
JSON
}

# How long a permission request waits for a person, in seconds. The hook gets a little longer.
permit_wait=300

# permit_chat_exec KEY DRIP_BIN CLAUDE [ARGS...] runs inside `drip run`, where the worker's own token is:
# starts the worker's thread in chat, writes the hook settings, and becomes Claude Code with them.
# Whatever fails here only costs the chat, never the worker. It must `exec`, since `drip run` passes signals
# on to this process alone.
permit_chat_exec() {
  local key=$1 bin=$2 claude=$3
  shift 3
  if [ -z "${DRIP_TOKEN:-}" ] || [ -z "${DRIP_URL:-}" ]; then
    printf 'drip-work: no DRIP_TOKEN or DRIP_URL, so permissions are not asked in drip chat\n' >&2
    exec "$claude" "$@"
  fi
  local channel=${key%-*} root=${DRIP_WORKTREE:-$PWD} said="" thread="" base="" permit="" diff="" settings
  channel=${channel,,}
  bin=$(type -P "$bin" || printf '%s' "$bin")
  if said=$("$bin" chat say "$channel" "Started claude worker on ${key}" --issue "$key" --json) &&
    [[ "$said" =~ \"id\":[[:space:]]*([0-9]+) ]]; then
    thread=${BASH_REMATCH[1]}
    export DRIP_THREAD_ID=$thread
  else
    printf 'drip-work: could not start a thread in #%s; permissions are asked outside one\n' "$channel" >&2
  fi
  permit=$(quote_cmd "$bin" permit --hook --channel "$channel" --issue "$key" --timeout "$permit_wait")
  if [ -n "$thread" ]; then
    permit+=" --thread ${thread}"
    # Against the commit it starts from, because a worker commits its changes.
    if base=$(git -C "$root" rev-parse --verify --quiet HEAD); then
      diff="d=\$($(quote_cmd git -C "$root" diff --no-color --no-ext-diff "$base")); if [ -n \"\$d\" ]; then printf '%s\\n' \"\$d\" | $(quote_cmd "$bin" chat diff "$thread" --file -) >/dev/null; fi"
    fi
  fi
  settings="${root}/.blood/tmp/drip-claude-hooks.json"
  if mkdir -p "${settings%/*}" && permit_settings "$permit" "$diff" >"$settings"; then
    exec "$claude" --settings "$settings" "$@"
  fi
  printf 'drip-work: cannot write %s, so permissions are not asked in drip chat\n' "$settings" >&2
  exec "$claude" "$@"
}

# How the launcher calls itself inside `drip run`; not for use by hand.
if [ "${1:-}" = "__permit-chat" ]; then
  shift
  permit_chat_exec "$@"
fi

# Resolve repository root relative to this script so invocation needs zero caller PATH setup.
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo_root=$(git -C "$script_dir" rev-parse --show-toplevel 2>/dev/null || (cd -- "$script_dir/.." && pwd -P))
common_git_dir=
common_repo_root=
if common_git_dir=$(git -C "$repo_root" rev-parse --git-common-dir 2>/dev/null); then
  if [[ "$common_git_dir" != /* ]]; then
    common_git_dir=$(cd -- "$repo_root/$common_git_dir" 2>/dev/null && pwd -P || true)
  else
    common_git_dir=$(cd -- "$common_git_dir" 2>/dev/null && pwd -P || printf '%s' "$common_git_dir")
  fi
  if [[ "$common_git_dir" == */.git ]]; then
    common_repo_root=${common_git_dir%/.git}
  fi
fi
main_repo_root=${common_repo_root:-$repo_root}

# Prepend toolchain and launcher paths cleanly (reverse priority order).
mise_data=${MISE_DATA_DIR:-${XDG_DATA_HOME:-${HOME:-}/.local/share}/mise}
mise_node_bin=$(find_mise_node_bin || true)
prepend_path_if_missing "/home/linuxbrew/.linuxbrew/bin"
prepend_path_if_missing "/home/linuxbrew/.linuxbrew/opt/llvm/bin"
prepend_path_if_missing "${mise_data}/shims"
prepend_path_if_missing "$mise_node_bin"
prepend_path_if_missing "${HOME:-}/.local/bin"
prepend_path_front "${HOME:-}/.blood/bin"
if [ -n "$common_repo_root" ] && [ "$common_repo_root" != "$repo_root" ]; then
  prepend_path_front "${common_repo_root}/.drip"
fi
prepend_path_front "${repo_root}/.drip"
export PATH

detected_blood_cc=$(detect_blood_cc || true)
if [ -n "$detected_blood_cc" ]; then
  BLOOD_CC=$detected_blood_cc
  export BLOOD_CC
fi

# Whether the `drip show KEY --json` document on stdin holds a description with text in it: prints yes
# or no, or nothing if the document cannot be read. A redacted description does not count.
issue_body_state() {
  local doc out=""
  doc=$(cat)
  if command -v jq >/dev/null 2>&1; then
    out=$(printf '%s' "$doc" | jq -r 'if any(.blocks[]; .schema == "body@1" and (.redacted | not) and ((.body // "") | explode | any(. > 32))) then "yes" else "no" end' 2>/dev/null || true)
  fi
  # A jq that is only a version manager's shim may print nothing.
  if [ -z "$out" ] && command -v python3 >/dev/null 2>&1; then
    out=$(printf '%s' "$doc" | python3 -c 'import json,sys; print("yes" if any(b["schema"] == "body@1" and not b.get("redacted") and (b.get("body") or "").strip() for b in json.load(sys.stdin)["blocks"]) else "no")' 2>/dev/null || true)
  fi
  printf '%s' "$out"
}

# clones_files SRC DIR: whether SRC, a file, can be cloned into DIR, sharing its blocks. Linux says so
# when a clone is demanded. macOS copies in full instead of failing, so there the disk is looked up.
clones_files() {
  local probe="$2/.clone-probe.$$" disk ok=1
  if [ "$(uname -s)" = Darwin ]; then
    disk=$(df -P "$2" 2>/dev/null | awk 'NR == 2 { print $1 }')
    if [ -z "$disk" ] || [ "$disk" != "$(df -P "$1" 2>/dev/null | awk 'NR == 2 { print $1 }')" ]; then return 1; fi
    mount | grep -F "${disk} on " | grep -q '(apfs' || return 1
    cp -c "$1" "$probe" 2>/dev/null && ok=0
  else
    cp --reflink=always "$1" "$probe" 2>/dev/null && ok=0
  fi
  rm -f -- "$probe"
  return "$ok"
}

# seed_blood_cache REPO WORKTREE: gives a worktree without a .blood/ a copy-on-write clone of the
# repository's, all but tmp/. Where files cannot be cloned it does nothing: a full copy would cost more
# than it saves. Never fatal, and what it could not finish it takes away.
seed_blood_cache() {
  local from="$1/.blood" to="$2/.blood" stage file entry cp_argv
  [ -d "$from" ] && [ ! -e "$to" ] && [ ! -L "$to" ] || return 0
  file=$(find "$from" -path "${from}/tmp" -prune -o -type f -size +0 -print 2>/dev/null | head -n 1 || true)
  [ -n "$file" ] || return 0
  # In .blood/tmp, which git ignores and where a leftover does no harm.
  stage="${to}/tmp/seed.$$"
  mkdir -p "$stage" 2>/dev/null || return 0
  if clones_files "$file" "$stage"; then
    cp_argv=(cp -a --reflink=auto)
    if [ "$(uname -s)" = Darwin ]; then cp_argv=(cp -cRp); fi
    for entry in "$from"/* "$from"/.[!.]*; do
      if [ ! -e "$entry" ] || [ "$entry" = "${from}/tmp" ]; then continue; fi
      # Moved into place only when whole, so that no build finds half an entry.
      if "${cp_argv[@]}" "$entry" "${stage}/" 2>/dev/null; then
        mv -- "${stage}/${entry##*/}" "${to}/" 2>/dev/null || true
      fi
    done
  fi
  chmod -R u+w "$stage" 2>/dev/null || true
  rm -rf -- "$stage" || true
}

# Refuses an issue that tells a worker nothing, before any worktree, lease or tab exists.
require_issue_body() {
  local show_argv=("$drip_bin") doc
  if [ -n "$url" ]; then show_argv+=(--url "$url"); fi
  if [ -n "$profile" ]; then show_argv+=(--profile "$profile"); fi
  show_argv+=(show "$key" --json)
  doc=$("${show_argv[@]}") || die "cannot read ${key} to check its description; fix the error above, or pass --allow-empty-body to skip the check"
  case "$(printf '%s' "$doc" | issue_body_state)" in
    yes) ;;
    no) die "${key} has no description (body@1), so a worker would start blind; add one with: drip note ${key} body@1 - < body.md (or pass --allow-empty-body)" ;;
    *) die "cannot tell whether ${key} has a description: 'drip show ${key} --json' was not readable with jq or python3; pass --allow-empty-body to skip the check" ;;
  esac
}

resolve_codex_cmd() {
  local want_abs=${1:-0}
  codex_cmd=(codex)
  local ver_out=""
  local resolved=""
  if resolved=$(command -v codex 2>/dev/null); then
    if ver_out=$("$resolved" --version 2>&1); then
      if [ "$want_abs" -eq 1 ]; then
        codex_cmd=("$resolved")
      else
        codex_cmd=(codex)
      fi
      return 0
    fi
  fi
  if command -v mise >/dev/null 2>&1; then
    local node_root="${mise_data}/installs/node"
    local best_ver=""
    if [ -d "$node_root" ]; then
      local d ver
      while IFS= read -r ver; do
        [ -n "$ver" ] || continue
        if [ -x "${node_root}/${ver}/bin/codex" ]; then
          best_ver=$ver
        fi
      done < <(
        for d in "${node_root}"/*; do
          [ -d "$d" ] && [ ! -L "$d" ] || continue
          basename -- "$d"
        done | sort -V
      )
      if [ -z "$best_ver" ]; then
        for d in "${node_root}"/*; do
          [ -d "$d" ] && [ -x "${d}/bin/codex" ] || continue
          best_ver=$(basename -- "$d")
          break
        done
      fi
    fi
    if [ -n "$best_ver" ]; then
      local mise_bin=mise
      if [ "$want_abs" -eq 1 ]; then
        mise_bin=$(command -v mise 2>/dev/null || printf 'mise')
      fi
      codex_cmd=("$mise_bin" x "node@${best_ver}" -- codex)
      return 0
    fi
    if [[ "$ver_out" =~ node@([0-9]+(\.[0-9]+)*) ]]; then
      local mise_bin=mise
      if [ "$want_abs" -eq 1 ]; then
        mise_bin=$(command -v mise 2>/dev/null || printf 'mise')
      fi
      codex_cmd=("$mise_bin" x "node@${BASH_REMATCH[1]}" -- codex)
      return 0
    fi
  fi
  if [ "$want_abs" -eq 1 ] && [ -n "$resolved" ]; then
    codex_cmd=("$resolved")
  fi
}

key=
harness=
custom_cmd=
interactive=0
hc_mode=0
hc_name=
hc_space=
hc_parent=
hc_report=
blood_jobs=
model=
base_ref=
worktree_dir=
worktree_alias=
cleanup=0
no_worktree=0
ttl=
cap_ttl=
rights=
keep_bot=0
extra_prompt=
prompt_file=
allow_empty_body=0
permit_chat=
if [ -n "${DRIP_BIN:-}" ]; then
  drip_bin=$DRIP_BIN
elif [ -x "${repo_root}/.drip/drip" ]; then
  drip_bin="${repo_root}/.drip/drip"
elif [ -n "$common_repo_root" ] && [ -x "${common_repo_root}/.drip/drip" ]; then
  drip_bin="${common_repo_root}/.drip/drip"
else
  drip_bin=drip
fi
hc_bin=${HC_BIN:-hc}
profile=
url=
dry_run=0

while [ $# -gt 0 ]; do
  case "$1" in
    --harness)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--harness needs a value"
      harness=$2; shift 2 ;;
    --harness=?*) harness=${1#*=}; shift ;;
    --cmd)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--cmd needs a value"
      custom_cmd=$2; shift 2 ;;
    --cmd=?*) custom_cmd=${1#*=}; shift ;;
    --interactive) interactive=1; shift ;;
    --hc) hc_mode=1; shift ;;
    --hc-name)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--hc-name needs a value"
      hc_name=$2; shift 2 ;;
    --hc-name=?*) hc_name=${1#*=}; shift ;;
    --hc-space)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--hc-space needs a value"
      hc_space=$2; shift 2 ;;
    --hc-space=?*) hc_space=${1#*=}; shift ;;
    --hc-parent)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--hc-parent needs a value"
      hc_parent=$2; shift 2 ;;
    --hc-parent=?*) hc_parent=${1#*=}; shift ;;
    --hc-report)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--hc-report needs a value"
      hc_report=$2; shift 2 ;;
    --hc-report=?*) hc_report=${1#*=}; shift ;;
    --blood-jobs)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--blood-jobs needs a value"
      blood_jobs=$2; shift 2 ;;
    --blood-jobs=?*) blood_jobs=${1#*=}; shift ;;
    --model)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--model needs a value"
      model=$2; shift 2 ;;
    --model=?*) model=${1#*=}; shift ;;
    --base)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--base needs a value"
      base_ref=$2; shift 2 ;;
    --base=?*) base_ref=${1#*=}; shift ;;
    --worktree-dir)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--worktree-dir needs a value"
      worktree_dir=$2; shift 2 ;;
    --worktree-dir=?*) worktree_dir=${1#*=}; shift ;;
    --worktree)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--worktree needs a value"
      worktree_alias=$2; shift 2 ;;
    --worktree=?*) worktree_alias=${1#*=}; shift ;;
    --cleanup) cleanup=1; shift ;;
    --no-worktree) no_worktree=1; shift ;;
    --ttl)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--ttl needs a value"
      ttl=$2; shift 2 ;;
    --ttl=?*) ttl=${1#*=}; shift ;;
    --cap-ttl)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--cap-ttl needs a value"
      cap_ttl=$2; shift 2 ;;
    --cap-ttl=?*) cap_ttl=${1#*=}; shift ;;
    --rights)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--rights needs a value"
      rights=$2; shift 2 ;;
    --rights=?*) rights=${1#*=}; shift ;;
    --keep-bot) keep_bot=1; shift ;;
    --prompt)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--prompt needs a value"
      extra_prompt=$2; shift 2 ;;
    --prompt=?*) extra_prompt=${1#*=}; shift ;;
    --prompt-file)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--prompt-file needs a value"
      prompt_file=$2; shift 2 ;;
    --prompt-file=?*) prompt_file=${1#*=}; shift ;;
    --permit-chat) permit_chat=1; shift ;;
    --no-permit-chat) permit_chat=0; shift ;;
    --allow-empty-body) allow_empty_body=1; shift ;;
    --bin)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--bin needs a value"
      drip_bin=$2; shift 2 ;;
    --bin=?*) drip_bin=${1#*=}; shift ;;
    --profile)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--profile needs a value"
      profile=$2; shift 2 ;;
    --profile=?*) profile=${1#*=}; shift ;;
    --url)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--url needs a value"
      url=$2; shift 2 ;;
    --url=?*) url=${1#*=}; shift ;;
    --dry-run) dry_run=1; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) die "unknown option '$1'; see --help" ;;
    *)
      if [ -n "$key" ]; then die "unexpected argument '$1'; see --help"; fi
      key=${1^^}
      shift ;;
  esac
done

[ -n "$key" ] || die "missing KEY; see --help"
[[ "$key" =~ ^[A-Z0-9]{2,10}-[1-9][0-9]*$ ]] || die "'$key' is not a valid issue key (expected STREAM-N, e.g. ENG-42)"
[ -n "$harness" ] || die "--harness claude|codex|agy|omp|cmd is required; see --help"

case "$harness" in
  claude | codex | agy | omp)
    if [ -n "$custom_cmd" ]; then die "--cmd is only used with --harness cmd"; fi
    ;;
  cmd)
    [ -n "$custom_cmd" ] || die "--harness cmd requires --cmd CMD"
    if [ "$interactive" -eq 1 ]; then die "--interactive is not used with --harness cmd"; fi
    if [ -n "$model" ]; then die "--model is not used with --harness cmd"; fi
    ;;
  *)
    die "unsupported harness '$harness'; expected one of: claude, codex, agy, omp, cmd"
    ;;
esac

if [ "$harness" != claude ]; then
  if [ "$permit_chat" = 1 ]; then die "--permit-chat is only used with --harness claude"; fi
  permit_chat=0
fi
permit_chat=${permit_chat:-1}

if [ -n "$prompt_file" ]; then
  if [ -n "$extra_prompt" ]; then die "pass either --prompt or --prompt-file, not both"; fi
  [ -r "$prompt_file" ] && [ ! -d "$prompt_file" ] || die "cannot read --prompt-file '$prompt_file'"
  extra_prompt=$(cat -- "$prompt_file")
  [[ "$extra_prompt" =~ [^[:space:]] ]] || die "--prompt-file '$prompt_file' is empty"
fi

if [ "$hc_mode" -eq 0 ]; then
  if [ -n "$hc_name" ]; then die "--hc-name requires --hc"; fi
  if [ -n "$hc_space" ]; then die "--hc-space requires --hc"; fi
  if [ -n "$hc_parent" ]; then die "--hc-parent requires --hc"; fi
  if [ -n "$hc_report" ]; then die "--hc-report requires --hc"; fi
fi

if [ -n "$blood_jobs" ]; then
  [[ "$blood_jobs" =~ ^[1-9][0-9]*$ ]] || die "--blood-jobs must be a positive integer (got '$blood_jobs')"
  BLOOD_JOBS=$blood_jobs
  export BLOOD_JOBS
elif [ "$hc_mode" -eq 1 ]; then
  blood_jobs=2
  BLOOD_JOBS=2
  export BLOOD_JOBS
fi

if [ "$no_worktree" -eq 1 ]; then
  if [ -n "$base_ref" ]; then die "--base cannot be combined with --no-worktree"; fi
  if [ -n "$worktree_dir" ] || [ -n "$worktree_alias" ]; then die "--worktree/--worktree-dir cannot be combined with --no-worktree"; fi
  if [ "$cleanup" -eq 1 ]; then die "--cleanup cannot be combined with --no-worktree"; fi
fi

if [ -n "$worktree_alias" ] && [ -n "$worktree_dir" ]; then
  die "pass either --worktree-dir or --worktree, not both"
fi

# Resolve relative binary paths before exec.
if [[ "$drip_bin" == */* ]] && [[ "$drip_bin" != /* ]]; then
  drip_bin="$(pwd)/${drip_bin}"
fi
if [[ "$hc_bin" == */* ]] && [[ "$hc_bin" != /* ]]; then
  hc_bin="$(pwd)/${hc_bin}"
fi

# Resolve worktree targeting.
custom_existing_worktree=0
hc_cwd=
if [ -n "$worktree_alias" ]; then
  trimmed=${worktree_alias%/}
  if [ "$hc_mode" -eq 1 ] && [ -e "${trimmed}/.git" ] && [ "$(basename -- "$trimmed")" != "$key" ]; then
    custom_existing_worktree=1
    hc_cwd=$(abs_path "$trimmed")
  elif [ "$(basename -- "$trimmed")" = "$key" ]; then
    worktree_dir=$(dirname -- "$trimmed")
  else
    worktree_dir=$trimmed
  fi
fi

if [ "$hc_mode" -eq 1 ]; then
  if [ -z "$hc_name" ]; then
    hc_name=${key,,}
  fi
  [[ "$hc_name" =~ ^[a-z0-9_-]{1,32}$ ]] || die "--hc-name '$hc_name' is invalid (expected 1-32 chars of a-z, 0-9, -, _)"

  if [ -z "$hc_space" ]; then
    hc_space=$(detect_hc_space || true)
  fi
  if [ -z "$hc_report" ] && [ -n "${HC_TERMINAL_ID:-}" ]; then
    hc_report=$HC_TERMINAL_ID
  fi

  if [ "$no_worktree" -eq 1 ]; then
    hc_cwd=$(pwd -P)
  elif [ "$custom_existing_worktree" -eq 0 ]; then
    if [ -z "$worktree_dir" ]; then
      worktree_dir="${main_repo_root}/.worktrees"
    else
      worktree_dir=$(abs_path "$worktree_dir")
    fi
    hc_cwd="${worktree_dir}/${key}"
  fi

  # Default spawn-skill models in --hc mode.
  if [ -z "$model" ]; then
    case "$harness" in
      codex) model="gpt-6.2-sol" ;;
      agy) model="gemini-4-neon-high" ;;
      claude) model="" ;;
      omp) model="" ;;
    esac
  fi

  # Resolve absolute drip binary for herdr-core (whose PATH may lack ~/.local/bin).
  if [[ "$drip_bin" != */* ]]; then
    resolved_drip=$(type -P "$drip_bin" 2>/dev/null || true)
    if [ -n "$resolved_drip" ]; then
      drip_bin=$resolved_drip
    fi
  fi
fi

if [ "$no_worktree" -eq 0 ]; then
  env_line="Your environment already has DRIP_NODE=${key}, DRIP_FENCE, DRIP_URL, DRIP_WORKTREE, DRIP_BRANCH=drip/${key}, TMPDIR (worktree-local .blood/tmp unless preset), and a scoped leaf DRIP_TOKEN (subtree:${key}, depth=0)."
else
  env_line="Your environment already has DRIP_NODE=${key}, DRIP_FENCE, DRIP_URL, TMPDIR, and a scoped leaf DRIP_TOKEN (subtree:${key}, depth=0)."
fi

task_prompt="You are working on drip issue ${key}.
${env_line}
Steps:
1. Run \`drip show \"\$DRIP_NODE\"\` to inspect the issue, context, and any existing blocks.
2. Implement the requested change in this workspace and run the relevant checks/tests.
3. Record concrete verification evidence with \`drip note \"\$DRIP_NODE\" proof@1 \"<summary>\" --fence \"\$DRIP_FENCE\"\`. For Markdown of more than one line, pass \`-\` instead of the text and send it on stdin.
4. Move the issue to review with \`drip edit \"\$DRIP_NODE\" --status in-review --fence \"\$DRIP_FENCE\"\`, then immediately run \`drip release \"\$DRIP_NODE\" --fence \"\$DRIP_FENCE\"\` before notifying HQ."

if [ -n "$extra_prompt" ]; then
  task_prompt="${task_prompt}

Additional instructions:
${extra_prompt}"
fi

if [ "$hc_mode" -eq 1 ]; then
  task_prompt="${task_prompt}

If a \`[drip] Message from ...\` arrives mid-run, a person is steering you from drip: read it, act on it, and reply with \`drip note \"\$DRIP_NODE\" comment@1 -\` (text on stdin) so they see it live in drip."
fi

if [ "$hc_mode" -eq 1 ] && [ -n "$hc_report" ]; then
  task_prompt="${task_prompt}

Report when done or blocked: \`hc send ${hc_report} \"${hc_name}: <status and commit sha>\"\`."
fi

if [ "$dry_run" -eq 0 ]; then
  type -P "$drip_bin" >/dev/null || [ -x "$drip_bin" ] || die "drip binary '$drip_bin' not found"
  if [ "$allow_empty_body" -eq 0 ]; then require_issue_body; fi
fi

# The worktree comes before the harness command, because Codex is told the git directory it really got.
if [ "$hc_mode" -eq 1 ]; then
  hc_tmpdir="${hc_cwd}/.blood/tmp"
  if [ "$dry_run" -eq 0 ]; then
    if [ "$no_worktree" -eq 0 ] && [ "$custom_existing_worktree" -eq 0 ]; then
      if [ -e "$hc_cwd" ]; then
        [ -d "$hc_cwd" ] && [ -e "${hc_cwd}/.git" ] || die "worktree path '${hc_cwd}' exists and is not a git worktree"
      else
        mkdir -p "$worktree_dir"
        if git -C "$main_repo_root" show-ref --verify --quiet "refs/heads/drip/${key}"; then
          git -C "$main_repo_root" worktree add "$hc_cwd" "drip/${key}" >&2
        else
          git -C "$main_repo_root" worktree add -b "drip/${key}" "$hc_cwd" "${base_ref:-HEAD}" >&2
        fi
        seed_blood_cache "$main_repo_root" "$hc_cwd"
      fi
      hc_cwd=$(cd -- "$hc_cwd" && pwd -P)
      hc_tmpdir="${hc_cwd}/.blood/tmp"
    fi
    mkdir -p "$hc_tmpdir"
    export TMPDIR="$hc_tmpdir"
    if [ "$harness" = "codex" ]; then
      trust_codex_worktree "$hc_cwd"
    fi
  fi
fi

codex_cmd=()
harness_argv=()
if [ "$hc_mode" -eq 1 ]; then
  case "$harness" in
    claude)
      claude_bin=$(command -v claude 2>/dev/null || printf 'claude')
      harness_argv=("$claude_bin" --permission-mode auto)
      if [ -n "$model" ]; then harness_argv+=(--model "$model"); fi
      harness_argv+=("$task_prompt")
      ;;
    codex)
      resolve_codex_cmd 1
      codex_git_dir=${common_git_dir:-${main_repo_root}/.git}
      # Codex's workspace-write sandbox follows the worktree's .git file and mounts the directory it names
      # read-only, even inside a writable --add-dir of the shared .git. Only naming that very directory as
      # a writable root lifts this (seen with codex-cli 0.178.0); without it `git add` cannot lock the index.
      codex_git_dirs=(--add-dir "$codex_git_dir")
      codex_worktree_git_dir=$(worktree_git_dir "$hc_cwd")
      if [ -n "$codex_worktree_git_dir" ] && [ "$codex_worktree_git_dir" != "$codex_git_dir" ]; then
        codex_git_dirs+=(--add-dir "$codex_worktree_git_dir")
      fi
      harness_argv=(
        "${codex_cmd[@]}"
        --no-daemon
        -m "$model"
        -s workspace-write
        -c sandbox_workspace_write.network_access=true
        "${codex_git_dirs[@]}"
        --add-dir "${main_repo_root}/.blood"
        --add-dir "${HOME}/.blood"
        --add-dir "${HOME}/.cache"
        --add-dir /tmp
        -a on-request
        --dangerously-bypass-hook-trust
        "$task_prompt"
      )
      ;;
    agy)
      agy_bin=$(command -v agy 2>/dev/null || printf 'agy')
      harness_argv=("$agy_bin" --model "$model" --mode auto -i "$task_prompt")
      ;;
    omp)
      omp_bin=$(command -v omp 2>/dev/null || printf 'omp')
      harness_argv=("$omp_bin")
      if [ -n "$model" ]; then harness_argv+=(--model "$model"); fi
      harness_argv+=("$task_prompt")
      ;;
    cmd)
      harness_argv=(env "DRIP_TASK_PROMPT=${task_prompt}" bash -lc "$custom_cmd")
      ;;
  esac
else
  case "$harness" in
    claude)
      if [ "$interactive" -eq 1 ]; then
        harness_argv=(claude)
        if [ -n "$model" ]; then harness_argv+=(--model "$model"); fi
        harness_argv+=("$task_prompt")
      else
        harness_argv=(claude -p --permission-mode bypassPermissions --no-session-persistence)
        if [ -n "$model" ]; then harness_argv+=(--model "$model"); fi
        harness_argv+=("$task_prompt")
      fi
      ;;
    codex)
      resolve_codex_cmd 0
      if [ "$interactive" -eq 1 ]; then
        harness_argv=("${codex_cmd[@]}")
        if [ -n "$model" ]; then harness_argv+=(-m "$model"); fi
        harness_argv+=("$task_prompt")
      else
        harness_argv=("${codex_cmd[@]}" exec --dangerously-bypass-approvals-and-sandbox --skip-git-repo-check)
        if [ -n "$model" ]; then harness_argv+=(-m "$model"); fi
        harness_argv+=("$task_prompt")
      fi
      ;;
    agy)
      if [ "$interactive" -eq 1 ]; then
        harness_argv=(agy)
        if [ -n "$model" ]; then harness_argv+=(--model "$model"); fi
        harness_argv+=(-i "$task_prompt")
      else
        harness_argv=(agy -p --dangerously-skip-permissions)
        if [ -n "$model" ]; then harness_argv+=(--model "$model"); fi
        harness_argv+=("$task_prompt")
      fi
      ;;
    omp)
      if [ "$interactive" -eq 1 ]; then
        harness_argv=(omp)
        if [ -n "$model" ]; then harness_argv+=(--model "$model"); fi
        harness_argv+=("$task_prompt")
      else
        harness_argv=(omp -p --auto-approve --no-session)
        if [ -n "$model" ]; then harness_argv+=(--model "$model"); fi
        harness_argv+=("$task_prompt")
      fi
      ;;
    cmd)
      harness_argv=(env "DRIP_TASK_PROMPT=${task_prompt}" bash -lc "$custom_cmd")
      ;;
  esac
fi

if [ "$permit_chat" -eq 1 ]; then
  harness_argv=(bash "${script_dir}/$(basename -- "${BASH_SOURCE[0]}")" __permit-chat "$key" "$drip_bin" "${harness_argv[@]}")
fi

bot_name="${harness}-${key}"
run_argv=("$drip_bin")
if [ -n "$url" ]; then run_argv+=(--url "$url"); fi
if [ -n "$profile" ]; then run_argv+=(--profile "$profile"); fi
# Let drip run claim and release on exit. Passing --fence would retain the lease.
run_argv+=(run "$key" --as-bot "$bot_name")
if [ "$no_worktree" -eq 0 ] && [ "$custom_existing_worktree" -eq 0 ]; then
  run_argv+=(--worktree)
  if [ -n "$base_ref" ]; then run_argv+=(--base "$base_ref"); fi
  if [ -n "$worktree_dir" ]; then run_argv+=(--worktree-dir "$worktree_dir"); fi
  if [ "$cleanup" -eq 1 ]; then run_argv+=(--cleanup); fi
fi
if [ -n "$ttl" ]; then run_argv+=(--ttl "$ttl"); fi
if [ -n "$cap_ttl" ]; then run_argv+=(--cap-ttl "$cap_ttl"); fi
if [ -n "$rights" ]; then run_argv+=(--rights "$rights"); fi
if [ "$keep_bot" -eq 1 ]; then run_argv+=(--keep-bot); fi
if [ "$hc_mode" -eq 1 ]; then run_argv+=(--on-message "$hc_message_sh"); fi
run_argv+=(-- "${harness_argv[@]}")

if [ "$hc_mode" -eq 1 ]; then
  env_argv=(env)
  if [ "$harness" = "claude" ]; then
    env_argv+=(
      -u ANTHROPIC_API_KEY
      -u ANTHROPIC_AUTH_TOKEN
      -u CLAUDE_CODE_OAUTH_TOKEN
      -u ANTHROPIC_WORKER_KEY
    )
  fi
  if [ -n "${BLOOD_CC:-}" ]; then
    env_argv+=("BLOOD_CC=${BLOOD_CC}")
  fi
  env_argv+=("BLOOD_JOBS=${blood_jobs}")
  env_argv+=("TMPDIR=${hc_tmpdir}")
  if [ "$custom_existing_worktree" -eq 1 ]; then
    env_argv+=("DRIP_WORKTREE=${hc_cwd}")
    custom_branch=$(git -C "$hc_cwd" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
    if [ -n "$custom_branch" ] && [ "$custom_branch" != "HEAD" ]; then
      env_argv+=("DRIP_BRANCH=${custom_branch}")
    fi
  fi
  env_argv+=("PATH=${PATH}")
  env_argv+=("HC_BIN=$(type -P "$hc_bin" 2>/dev/null || printf '%s' "$hc_bin")")

  hc_argv=(
    "$hc_bin" run
    --bg
    --keep
    --outlive-parent
    --name "$hc_name"
    --json
    --cwd "$hc_cwd"
  )
  if [ -n "$hc_parent" ]; then
    hc_argv+=(--parent "$hc_parent")
  fi
  if [ -n "$hc_space" ]; then
    hc_argv+=(--label "herdr.space=${hc_space}")
  fi
  hc_argv+=(
    --label "agent.kind=${harness}"
    --label "drip.issue=${key}"
    --
    "${env_argv[@]}"
    "${run_argv[@]}"
  )

  if [ "$dry_run" -eq 1 ]; then
    printf 'blood_cc: %s\n' "${BLOOD_CC:-<unset>}"
    printf 'blood_jobs: %s\n' "$blood_jobs"
    printf 'tmpdir: %s (created and exported for hc worktree)\n' "$hc_tmpdir"
    if [ "$harness" = "codex" ]; then
      printf 'codex_trust: %s (would ensure in ~/.codex/config.toml)\n' "$hc_cwd"
    fi
    printf 'hc cmd: %s\n' "$(quote_cmd "${hc_argv[@]}")"
    exit 0
  fi

  type -P "$hc_bin" >/dev/null || [ -x "$hc_bin" ] || die "hc binary '$hc_bin' not found"

  exec "${hc_argv[@]}"
fi

if [ "$dry_run" -eq 1 ]; then
  if [ -n "${BLOOD_CC:-}" ]; then
    printf 'blood_cc: %s\n' "$BLOOD_CC"
  fi
  if [ -n "${BLOOD_JOBS:-}" ]; then
    printf 'blood_jobs: %s\n' "$BLOOD_JOBS"
  fi
  if [ -n "${TMPDIR:-}" ]; then
    printf 'tmpdir: %s (preserved from caller env)\n' "$TMPDIR"
  elif [ "$no_worktree" -eq 0 ]; then
    printf 'tmpdir: <worktree>/.blood/tmp (created and exported by drip run --worktree)\n'
  else
    printf 'tmpdir: %s (created and exported by drip-work --no-worktree)\n' "$PWD/.blood/tmp"
  fi
  printf 'run cmd: %s\n' "$(quote_cmd "${run_argv[@]}")"
  exit 0
fi

if [ "$no_worktree" -eq 1 ] && [ -z "${TMPDIR:-}" ]; then
  mkdir -p "$PWD/.blood/tmp"
  export TMPDIR="$PWD/.blood/tmp"
fi

exec "${run_argv[@]}"
