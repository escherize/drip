#!/usr/bin/env bash
#
# Thin git-worktree + multi-harness launcher for drip.
#
# Creates or reuses an isolated git worktree on branch `drip/<KEY>` and invokes the chosen coding
# harness wrapped in `drip run <KEY> --as-bot "<harness>-<KEY>"` so the harness runs under an
# ephemeral subtree-scoped leaf capability (depth=0) with automatic lease renewal and cleanup.

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/drip-work.sh KEY --harness claude|codex|agy|omp|cmd [OPTIONS]

Launch a coding harness in a dedicated git worktree under `drip run KEY --as-bot`.

Arguments:
  KEY                   Drip issue key (e.g. ENG-42)

Required:
  --harness NAME        Harness to invoke: claude | codex | agy | omp | cmd

Options:
  --cmd CMD             Shell command to execute when --harness cmd is selected
  --base REF            Git ref to branch from when creating drip/<KEY> (default: HEAD)
  --worktree DIR        Worktree directory (default: <repo>/.worktrees/<KEY>)
  --no-worktree         Run in the current directory without creating/switching a worktree
  --ttl DURATION        Lease TTL passed to `drip run` (default: drip's 15m)
  --cap-ttl DURATION    Bot capability TTL passed to `drip run --as-bot` (default: 2h)
  --rights CSV          Rights passed to `drip run --as-bot` (default: read,write,claim)
  --keep-bot            Keep the ephemeral bot capability live after the harness exits
  --prompt TEXT         Extra task instructions appended to the standard drip worker prompt
  --bin PATH            Path to drip binary (default: $DRIP_BIN or `drip`)
  --profile NAME        Drip profile for the parent `drip run` caller
  --url URL             Drip server URL override
  --dry-run             Print the worktree and `drip run --as-bot` commands without running them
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
base_ref=HEAD
worktree=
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
    --worktree)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--worktree needs a value"
      worktree=$2; shift 2 ;;
    --worktree=?*) worktree=${1#*=}; shift ;;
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

# Resolve relative drip binary paths before potentially changing into the worktree.
if [[ "$drip_bin" == */* ]] && [[ "$drip_bin" != /* ]]; then
  drip_bin="$(pwd)/${drip_bin}"
fi

branch="drip/${key}"
repo_root=""
if [ "$no_worktree" -eq 0 ]; then
  repo_root=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository (pass --no-worktree to run without git)"
  if [ -z "$worktree" ]; then
    worktree="${repo_root}/.worktrees/${key}"
  elif [[ "$worktree" != /* ]]; then
    worktree="$(pwd)/${worktree}"
  fi
fi

task_prompt="You are working on drip issue ${key}.
Your environment already has DRIP_NODE=${key}, DRIP_FENCE, DRIP_URL, and a scoped leaf DRIP_TOKEN (subtree:${key}, depth=0).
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
if [ -n "$ttl" ]; then run_argv+=(--ttl "$ttl"); fi
if [ -n "$cap_ttl" ]; then run_argv+=(--cap-ttl "$cap_ttl"); fi
if [ -n "$rights" ]; then run_argv+=(--rights "$rights"); fi
if [ "$keep_bot" -eq 1 ]; then run_argv+=(--keep-bot); fi
run_argv+=(-- "${harness_argv[@]}")

worktree_action="none (--no-worktree)"
worktree_cmd=()
if [ "$no_worktree" -eq 0 ]; then
  if [ -d "$worktree" ]; then
    worktree_action="reuse existing worktree ${worktree}"
  elif git -C "$repo_root" show-ref --verify --quiet "refs/heads/${branch}"; then
    worktree_action="attach existing branch ${branch} at ${worktree}"
    worktree_cmd=(git -C "$repo_root" worktree add "$worktree" "$branch")
  else
    worktree_action="create branch ${branch} from ${base_ref} at ${worktree}"
    worktree_cmd=(git -C "$repo_root" worktree add -b "$branch" "$worktree" "$base_ref")
  fi
fi

if [ "$dry_run" -eq 1 ]; then
  printf 'worktree: %s\n' "$worktree_action"
  if [ "${#worktree_cmd[@]}" -gt 0 ]; then
    printf 'git cmd:  %s\n' "$(quote_cmd "${worktree_cmd[@]}")"
  fi
  if [ "$no_worktree" -eq 0 ]; then
    printf 'cwd:      %s\n' "$worktree"
  else
    printf 'cwd:      %s\n' "$(pwd)"
  fi
  printf 'run cmd:  %s\n' "$(quote_cmd "${run_argv[@]}")"
  exit 0
fi

type -P "$drip_bin" >/dev/null || [ -x "$drip_bin" ] || die "drip binary '$drip_bin' not found"

if [ "$no_worktree" -eq 0 ]; then
  mkdir -p "$(dirname "$worktree")"
  if [ "${#worktree_cmd[@]}" -gt 0 ]; then
    "${worktree_cmd[@]}"
  fi
  cd "$worktree"
fi

exec "${run_argv[@]}"
