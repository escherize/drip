#!/usr/bin/env bash
#
# Thin git-worktree + multi-harness launcher for drip.
#
# Delegates isolated git worktree creation/reuse (`--worktree`), ephemeral subtree-scoped leaf
# capability minting (`--as-bot "<harness>-<KEY>"`), lease renewal, and cleanup directly to
# `drip run`.

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/drip-work.sh KEY --harness claude|codex|agy|omp|cmd [OPTIONS]

Launch a coding harness in a dedicated git worktree under `drip run KEY --as-bot --worktree`.

Arguments:
  KEY                   Drip issue key (e.g. ENG-42)

Required:
  --harness NAME        Harness to invoke: claude | codex | agy | omp | cmd

Options:
  --cmd CMD             Shell command to execute when --harness cmd is selected
  --base REF            Git ref to branch from when creating drip/<KEY> (default: HEAD)
  --worktree-dir DIR    Parent directory for worktrees (default: <repo-root>/.worktrees)
  --worktree DIR        Alias: worktree path (uses dirname if ending in /KEY, else DIR as parent)
  --cleanup             Remove the worktree on clean exit 0 (keeps branch drip/<KEY>)
  --no-worktree         Run in the current directory without creating/switching a worktree
  --ttl DURATION        Lease TTL passed to `drip run` (default: drip's 15m)
  --cap-ttl DURATION    Bot capability TTL passed to `drip run --as-bot` (default: 2h)
  --rights CSV          Rights passed to `drip run --as-bot` (default: read,write,claim)
  --keep-bot            Keep the ephemeral bot capability live after the harness exits
  --prompt TEXT         Extra task instructions appended to the standard drip worker prompt
  --bin PATH            Path to drip binary (default: $DRIP_BIN or `drip`)
  --profile NAME        Drip profile for the parent `drip run` caller
  --url URL             Drip server URL override
  --dry-run             Print the `drip run` command without executing it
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

key=
harness=
custom_cmd=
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
drip_bin=${DRIP_BIN:-drip}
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
    ;;
  *)
    die "unsupported harness '$harness'; expected one of: claude, codex, agy, omp, cmd"
    ;;
esac

if [ "$no_worktree" -eq 1 ]; then
  if [ -n "$base_ref" ]; then die "--base cannot be combined with --no-worktree"; fi
  if [ -n "$worktree_dir" ] || [ -n "$worktree_alias" ]; then die "--worktree/--worktree-dir cannot be combined with --no-worktree"; fi
  if [ "$cleanup" -eq 1 ]; then die "--cleanup cannot be combined with --no-worktree"; fi
fi

if [ -n "$worktree_alias" ] && [ -n "$worktree_dir" ]; then
  die "pass either --worktree-dir or --worktree, not both"
fi

if [ -n "$worktree_alias" ]; then
  trimmed=${worktree_alias%/}
  if [ "$(basename "$trimmed")" = "$key" ]; then
    worktree_dir=$(dirname "$trimmed")
  else
    worktree_dir=$trimmed
  fi
fi

# Resolve relative drip binary paths before exec.
if [[ "$drip_bin" == */* ]] && [[ "$drip_bin" != /* ]]; then
  drip_bin="$(pwd)/${drip_bin}"
fi

if [ "$no_worktree" -eq 0 ]; then
  env_line="Your environment already has DRIP_NODE=${key}, DRIP_FENCE, DRIP_URL, DRIP_WORKTREE, DRIP_BRANCH=drip/${key}, and a scoped leaf DRIP_TOKEN (subtree:${key}, depth=0)."
else
  env_line="Your environment already has DRIP_NODE=${key}, DRIP_FENCE, DRIP_URL, and a scoped leaf DRIP_TOKEN (subtree:${key}, depth=0)."
fi

task_prompt="You are working on drip issue ${key}.
${env_line}
Steps:
1. Run \`drip show \"\$DRIP_NODE\"\` to inspect the issue, context, and any existing blocks.
2. Implement the requested change in this workspace and run the relevant checks/tests.
3. Record concrete verification evidence with \`drip note \"\$DRIP_NODE\" proof@1 \"<summary>\" --fence \"\$DRIP_FENCE\"\`.
4. Move the issue to review with \`drip edit \"\$DRIP_NODE\" --status in-review --fence \"\$DRIP_FENCE\"\`."

if [ -n "$extra_prompt" ]; then
  task_prompt="${task_prompt}

Additional instructions:
${extra_prompt}"
fi

harness_argv=()
case "$harness" in
  claude) harness_argv=(claude -p "$task_prompt") ;;
  codex)  harness_argv=(codex exec "$task_prompt") ;;
  agy)    harness_argv=(agy -p "$task_prompt") ;;
  omp)    harness_argv=(omp -p "$task_prompt") ;;
  cmd)    harness_argv=(env "DRIP_TASK_PROMPT=${task_prompt}" bash -lc "$custom_cmd") ;;
esac

bot_name="${harness}-${key}"
run_argv=("$drip_bin")
if [ -n "$url" ]; then run_argv+=(--url "$url"); fi
if [ -n "$profile" ]; then run_argv+=(--profile "$profile"); fi
run_argv+=(run "$key" --as-bot "$bot_name")
if [ "$no_worktree" -eq 0 ]; then
  run_argv+=(--worktree)
  if [ -n "$base_ref" ]; then run_argv+=(--base "$base_ref"); fi
  if [ -n "$worktree_dir" ]; then run_argv+=(--worktree-dir "$worktree_dir"); fi
  if [ "$cleanup" -eq 1 ]; then run_argv+=(--cleanup); fi
fi
if [ -n "$ttl" ]; then run_argv+=(--ttl "$ttl"); fi
if [ -n "$cap_ttl" ]; then run_argv+=(--cap-ttl "$cap_ttl"); fi
if [ -n "$rights" ]; then run_argv+=(--rights "$rights"); fi
if [ "$keep_bot" -eq 1 ]; then run_argv+=(--keep-bot); fi
run_argv+=(-- "${harness_argv[@]}")

if [ "$dry_run" -eq 1 ]; then
  printf 'run cmd: %s\n' "$(quote_cmd "${run_argv[@]}")"
  exit 0
fi

type -P "$drip_bin" >/dev/null || [ -x "$drip_bin" ] || die "drip binary '$drip_bin' not found"

exec "${run_argv[@]}"
