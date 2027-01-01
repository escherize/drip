#!/usr/bin/env bash
#
# Repeatable parallel mutation testing runner for drip's security-critical core files
# powered by blood-mutants (https://github.com/jackrdye/blood-mutants).
#
# Pinned & verified commit: 7eb03fbae5399f37dedb0ea89d8fbbafaec8b59b.
# Builds cleanly on Blood 0.0.30 with zero source patches.
#
# By default, stages an isolated single-member temporary workspace containing only
# `packages/core` and its filtered `package.lock` entries under `.blood/tmp/` so each
# mutant runs only drip.core's 230 pure (`caps: []`) tests (including DST and pkg/verify
# model checks) without spinning up store/server/cli suites or modifying the working tree.
#
# Usage:
#   scripts/mutate-core.sh [OPTIONS]

set -euo pipefail

MUTANTS_REPO="https://github.com/jackrdye/blood-mutants.git"
MUTANTS_COMMIT="7eb03fbae5399f37dedb0ea89d8fbbafaec8b59b"
MUTANTS_SHORT="${MUTANTS_COMMIT:0:12}"

DEFAULT_FILES=(
  ocap.blood
  proofs.blood
  gates.blood
  verdicts.blood
)

usage() {
  cat <<'USAGE'
Usage: scripts/mutate-core.sh [OPTIONS]

Build (once, cached under .blood/tmp/qa-tools/) and run blood-mutants against
drip's security-critical core files (default: ocap.blood, proofs.blood,
gates.blood, verdicts.blood).

Options:
  --file NAME         Target file filter inside packages/core/src/ (repeatable)
  --files LIST        Comma-separated list of target files (replaces defaults)
  --categories LIST   Mutation classes (default: GUARD,REL,EQ,LOGIC,BOOL,ARITH)
  --workers N         Parallel worker sandboxes (default: auto, up to 6)
  --timeout SEC       Per-test Blood timeout in seconds (default: 120)
  --max-mutants N     Deterministic Fisher-Yates cap; 0 = exhaustive (default: 0)
  --seed N            Sampling seed for --max-mutants (default: 42)
  --fail-under PCT    Exit 1 if exact unrounded kill rate is below PCT
  --allow-empty       Exit 0 instead of 1 when --fail-under sees 0 viable mutants
  --engine MODE       Blood test engine: auto|vm|native (default: auto)
  --release           Pass --release (-O3) to `blood test`
  --diff REF          Only mutate lines changed vs git REF (runs against full workspace)
  --workspace         Run against the full drip workspace instead of core-only staging
  --json PATH         Write JSON report to PATH (or `-` for stdout)
  --list-only         Preview generated/sampled mutants without running tests
  --bin PATH          Use an existing blood-mutants binary (or set $BLOOD_MUTANTS_BIN)
  --blood PATH        Path to the blood compiler (default: $BLOOD_BIN, `blood` on PATH, or ~/.blood/bin/blood)
  --rebuild           Force re-cloning and rebuilding the cached blood-mutants binary
  -h, --help          Show this help

Examples:
  scripts/mutate-core.sh --list-only
  scripts/mutate-core.sh --workers 8 --json .blood/tmp/mutants-core.json
  scripts/mutate-core.sh --files ocap.blood,proofs.blood --fail-under 85
  scripts/mutate-core.sh --max-mutants 25 --seed 42
USAGE
}

die() {
  printf 'mutate-core: %s\n' "$1" >&2
  exit "${2:-2}"
}

log() {
  printf '[mutate-core] %s\n' "$1" >&2
}

default_workers() {
  local cpus=4
  if command -v nproc >/dev/null 2>&1; then
    cpus=$(nproc)
  elif command -v getconf >/dev/null 2>&1; then
    cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf '4')
  fi
  local half=$((cpus / 2))
  if [ "$half" -lt 2 ]; then
    half=2
  elif [ "$half" -gt 6 ]; then
    half=6
  fi
  printf '%s\n' "$half"
}

files=()
categories="GUARD,REL,EQ,LOGIC,BOOL,ARITH"
workers=$(default_workers)
timeout_secs=120
max_mutants=0
seed=42
fail_under=""
allow_empty=0
engine="auto"
release=0
diff_ref=""
full_workspace=0
json_out=""
list_only=0
mutants_bin="${BLOOD_MUTANTS_BIN:-}"
blood_bin="${BLOOD_BIN:-}"
rebuild=0

while [ $# -gt 0 ]; do
  case "$1" in
    --file)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--file needs a value"
      files+=("$2"); shift 2 ;;
    --file=?*) files+=("${1#*=}"); shift ;;
    --files)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--files needs a value"
      IFS=',' read -r -a split_files <<< "$2"
      for f in "${split_files[@]}"; do
        [ -n "$f" ] && files+=("$f")
      done
      shift 2 ;;
    --files=?*)
      IFS=',' read -r -a split_files <<< "${1#*=}"
      for f in "${split_files[@]}"; do
        [ -n "$f" ] && files+=("$f")
      done
      shift ;;
    --categories)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--categories needs a value"
      categories=$2; shift 2 ;;
    --categories=?*) categories=${1#*=}; shift ;;
    --workers)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--workers needs a value"
      workers=$2; shift 2 ;;
    --workers=?*) workers=${1#*=}; shift ;;
    --timeout)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--timeout needs a value"
      timeout_secs=$2; shift 2 ;;
    --timeout=?*) timeout_secs=${1#*=}; shift ;;
    --max-mutants)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--max-mutants needs a value"
      max_mutants=$2; shift 2 ;;
    --max-mutants=?*) max_mutants=${1#*=}; shift ;;
    --seed)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--seed needs a value"
      seed=$2; shift 2 ;;
    --seed=?*) seed=${1#*=}; shift ;;
    --fail-under)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--fail-under needs a value"
      fail_under=$2; shift 2 ;;
    --fail-under=?*) fail_under=${1#*=}; shift ;;
    --allow-empty) allow_empty=1; shift ;;
    --engine)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--engine needs a value"
      engine=$2; shift 2 ;;
    --engine=?*) engine=${1#*=}; shift ;;
    --release) release=1; shift ;;
    --diff)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--diff needs a git ref"
      diff_ref=$2; full_workspace=1; shift 2 ;;
    --diff=?*) diff_ref=${1#*=}; full_workspace=1; shift ;;
    --workspace) full_workspace=1; shift ;;
    --json)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--json needs a path"
      json_out=$2; shift 2 ;;
    --json=?*) json_out=${1#*=}; shift ;;
    --list-only) list_only=1; shift ;;
    --bin)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--bin needs a path"
      mutants_bin=$2; shift 2 ;;
    --bin=?*) mutants_bin=${1#*=}; shift ;;
    --blood)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--blood needs a path"
      blood_bin=$2; shift 2 ;;
    --blood=?*) blood_bin=${1#*=}; shift ;;
    --rebuild) rebuild=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown argument '$1'; see --help" ;;
  esac
done

if [ "${#files[@]}" -eq 0 ]; then
  files=("${DEFAULT_FILES[@]}")
fi

case "$workers" in
  '' | *[!0-9]* | 0) die "--workers must be a positive integer, not '$workers'" ;;
esac
case "$timeout_secs" in
  '' | *[!0-9]* | 0) die "--timeout must be a positive integer, not '$timeout_secs'" ;;
esac
case "$max_mutants" in
  '' | *[!0-9]*) die "--max-mutants must be a non-negative integer, not '$max_mutants'" ;;
esac
case "$seed" in
  '' | *[!0-9]*) die "--seed must be a non-negative integer, not '$seed'" ;;
esac
case "$engine" in
  auto | vm | native) ;;
  *) die "invalid --engine '$engine'; expected auto|vm|native" ;;
esac

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_dir/.." && pwd)

# Resolve relative paths against caller cwd before switching directories.
if [ -n "$mutants_bin" ] && [[ "$mutants_bin" == */* ]] && [[ "$mutants_bin" != /* ]]; then
  mutants_bin="$PWD/$mutants_bin"
fi
if [ -n "$blood_bin" ] && [[ "$blood_bin" == */* ]] && [[ "$blood_bin" != /* ]]; then
  blood_bin="$PWD/$blood_bin"
fi
if [ -n "$json_out" ] && [ "$json_out" != "-" ] && [[ "$json_out" != /* ]]; then
  json_out="$PWD/$json_out"
fi

resolve_blood() {
  if [ -n "$blood_bin" ]; then
    [ -x "$blood_bin" ] || die "blood binary not executable: $blood_bin"
    printf '%s\n' "$blood_bin"
    return
  fi
  if command -v blood >/dev/null 2>&1; then
    command -v blood
    return
  fi
  if [ -x "$HOME/.blood/bin/blood" ]; then
    printf '%s\n' "$HOME/.blood/bin/blood"
    return
  fi
  die "blood compiler not found on PATH or at ~/.blood/bin/blood (pass --blood PATH)"
}

ensure_blood_mutants() {
  if [ -n "$mutants_bin" ]; then
    [ -x "$mutants_bin" ] || die "blood-mutants binary not executable: $mutants_bin"
    printf '%s\n' "$mutants_bin"
    return
  fi

  local cache_root="${DRIP_QA_TOOLS_CACHE:-$repo_root/.blood/tmp/qa-tools}"
  local tool_dir="$cache_root/blood-mutants-$MUTANTS_SHORT"
  local cached_bin="$tool_dir/blood-mutants"

  if [ "$rebuild" -eq 0 ] && [ -x "$cached_bin" ]; then
    printf '%s\n' "$cached_bin"
    return
  fi

  command -v git >/dev/null 2>&1 || die "git is required to fetch blood-mutants"
  local blood_exe
  blood_exe=$(resolve_blood)

  mkdir -p "$tool_dir"
  _qa_build_tmp=$(mktemp -d "$tool_dir/build.XXXXXX")
  trap 'rm -rf -- "$_qa_build_tmp"' EXIT
  local build_tmp="$_qa_build_tmp"

  log "Fetching blood-mutants @ $MUTANTS_SHORT from $MUTANTS_REPO ..."
  git init -q "$build_tmp/src"
  git -C "$build_tmp/src" remote add origin "$MUTANTS_REPO"
  git -C "$build_tmp/src" fetch -q --depth 1 origin "$MUTANTS_COMMIT"
  git -C "$build_tmp/src" checkout -q FETCH_HEAD

  log "Building blood-mutants ..."
  (
    cd "$build_tmp/src"
    "$blood_exe" build --release -o "$build_tmp/blood-mutants" >&2
  )

  mv -f "$build_tmp/blood-mutants" "$cached_bin"
  chmod +x "$cached_bin"
  log "Cached blood-mutants binary at $cached_bin"
  printf '%s\n' "$cached_bin"
}

stage_core_workspace() {
  local stage_dir=$1
  command -v python3 >/dev/null 2>&1 || die "python3 is required to stage packages/core"

  python3 - "$repo_root" "$stage_dir" <<'PY'
import os
import re
import shutil
import sys

repo_root, stage_dir = sys.argv[1], sys.argv[2]

with open(os.path.join(repo_root, "workspace.blood"), "r", encoding="utf-8") as f:
    ws_text = f.read()
tc_match = re.search(r'toolchain:\s*"([^"]+)"', ws_text)
toolchain_line = f'    toolchain: "{tc_match.group(1)}"\n' if tc_match else ""

with open(os.path.join(repo_root, "packages/core/package.blood"), "r", encoding="utf-8") as f:
    core_pkg = f.read()
direct_deps = set(re.findall(r'Dep\s*\{[^}]*name:\s*"([^"]+)"', core_pkg, flags=re.S))

with open(os.path.join(repo_root, "package.lock"), "r", encoding="utf-8") as f:
    lock_text = f.read()
blocks = re.findall(r"    LockedDep \{.*?\n    \}", lock_text, flags=re.S)

by_name = {}
trans = {}
for block in blocks:
    nm = re.search(r'name:\s*"([^"]+)"', block)
    if not nm:
        continue
    name = nm.group(1)
    by_name[name] = block
    dm = re.search(r"deps:\s*\[([^\]]*)\]", block)
    trans[name] = re.findall(r'"([^"]+)"', dm.group(1)) if dm else []

needed = set()
queue = list(direct_deps)
while queue:
    dep = queue.pop()
    if dep in needed:
        continue
    needed.add(dep)
    for child in trans.get(dep, []):
        if child not in needed:
            queue.append(child)

kept = [b for b in blocks if (m := re.search(r'name:\s*"([^"]+)"', b)) and m.group(1) in needed]
if not kept:
    raise SystemExit("failed to filter package.lock for packages/core")

os.makedirs(os.path.join(stage_dir, "packages"), exist_ok=True)
with open(os.path.join(stage_dir, "workspace.blood"), "w", encoding="utf-8") as f:
    f.write("Workspace {\n" + toolchain_line + '    members: [\n        "packages/core"\n    ]\n}\n')
with open(os.path.join(stage_dir, "package.lock"), "w", encoding="utf-8") as f:
    f.write("Lock {\n  deps: [\n" + "\n".join(kept) + "\n  ]\n}\n")

shutil.copytree(os.path.join(repo_root, "packages/core"), os.path.join(stage_dir, "packages/core"))
PY
}

bin=$(ensure_blood_mutants)
blood_exe=$(resolve_blood)

target_repo="$repo_root"
stage_dir=""
cleanup() {
  if [ -n "$stage_dir" ] && [ -d "$stage_dir" ]; then
    rm -rf "$stage_dir"
  fi
}
trap cleanup EXIT

if [ "$full_workspace" -eq 0 ]; then
  mkdir -p "$repo_root/.blood/tmp"
  stage_dir=$(mktemp -d "$repo_root/.blood/tmp/mutate-core.XXXXXX")
  stage_core_workspace "$stage_dir"
  target_repo="$stage_dir"
fi

# Normalize bare filenames like `ocap.blood` to `packages/core/src/ocap.blood` so
# they never accidentally match identically named files in other workspace packages.
file_filters=()
for f in "${files[@]}"; do
  if [[ "$f" == */* ]]; then
    file_filters+=("$f")
  else
    file_filters+=("packages/core/src/$f")
  fi
done

cmd=(
  "$bin"
  --repo "$target_repo"
  --blood-bin "$blood_exe"
  --categories "$categories"
  --workers "$workers"
  --timeout "$timeout_secs"
  --seed "$seed"
  --engine "$engine"
  --files "${file_filters[@]}"
)

if [ "$max_mutants" -gt 0 ]; then
  cmd+=(--max-mutants "$max_mutants")
fi
if [ -n "$fail_under" ]; then
  cmd+=(--fail-under "$fail_under")
fi
if [ "$allow_empty" -eq 1 ]; then
  cmd+=(--allow-empty)
fi
if [ "$release" -eq 1 ]; then
  cmd+=(--release)
fi
if [ -n "$diff_ref" ]; then
  cmd+=(--diff "$diff_ref")
fi
if [ -n "$json_out" ]; then
  cmd+=(--json "$json_out")
fi
if [ "$list_only" -eq 1 ]; then
  cmd+=(--list-only)
fi

"${cmd[@]}"
