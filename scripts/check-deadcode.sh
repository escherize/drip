#!/usr/bin/env bash
#
# Repeatable dead-code, unused-dependency, and import/namespace-cycle checker for drip
# powered by Bandage (https://github.com/anveld-dev/bandage).
#
# Pinned & verified commit: 3ad0d3c151406bcf4ea5e8ca5f4c22095a0a60d2 ("Build on Blood 0.0.29",
# the first after v0.3.2, which no longer compiles since Blood 0.0.29). It declares toolchain
# "0.0.29"; on Blood 0.0.30 (drip's pinned toolchain), building with BLOOD_TOOLCHAIN=local after
# `blood pkg update` re-locks Bandage's stdlib deps to v0.0.30 and compiles cleanly with zero
# source modifications.
#
# Usage:
#   scripts/check-deadcode.sh [OPTIONS] [-- EXTRA_BANDAGE_ARGS...]

set -euo pipefail

BANDAGE_REPO="https://github.com/anveld-dev/bandage.git"
BANDAGE_COMMIT="3ad0d3c151406bcf4ea5e8ca5f4c22095a0a60d2"
BANDAGE_SHORT="${BANDAGE_COMMIT:0:12}"

usage() {
  cat <<'USAGE'
Usage: scripts/check-deadcode.sh [OPTIONS] [-- EXTRA_BANDAGE_ARGS...]

Build (once, cached under .blood/tmp/qa-tools/) and run Bandage across the drip
workspace to detect dead code, unused dependencies, and namespace/import cycles.

Options:
  --only MODE       Check suite to run (default: default):
                      default       Run `dead-code` + `architecture` (dead code, unused deps, cycles)
                      dead-code     Unused functions/types/fields/params/deps & test-only defs
                      architecture  Import/namespace cycles and boundary checks
                      bugs          UTF-8 slice / C-null bug checks
                      duplication   Duplicate functions and repeated code blocks
                      complexity    Functions exceeding cognitive complexity limit
                      all           Full Bandage workspace scan
  --fail-on LEVEL   Exit 1 on findings at or above LEVEL: error|warn|advice|never (default: error)
  --format FMT      Output format: text|json|sarif|github (default: text)
  --top N           Maximum findings shown per rule; 0 shows all (default: 0)
  --open-world      Treat library public APIs as live roots during dead-code analysis
  --bin PATH        Use an existing bandage binary (or set $BANDAGE_BIN)
  --blood PATH      Path to the blood compiler (default: $BLOOD_BIN, `blood` on PATH, or ~/.blood/bin/blood)
  --rebuild         Force re-cloning and rebuilding the cached bandage binary
  -h, --help        Show this help

Examples:
  scripts/check-deadcode.sh --fail-on never
  scripts/check-deadcode.sh --only dead-code --format json --fail-on never
  scripts/check-deadcode.sh --only architecture --fail-on warn
  scripts/check-deadcode.sh --only all --fail-on never
USAGE
}

die() {
  printf 'check-deadcode: %s\n' "$1" >&2
  exit "${2:-2}"
}

log() {
  printf '[check-deadcode] %s\n' "$1" >&2
}

mode="default"
fail_on="error"
fmt="text"
top="0"
open_world=0
bandage_bin="${BANDAGE_BIN:-}"
blood_bin="${BLOOD_BIN:-}"
rebuild=0
extra_args=()

while [ $# -gt 0 ]; do
  case "$1" in
    --only)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--only needs a value"
      mode=$2; shift 2 ;;
    --only=?*) mode=${1#*=}; shift ;;
    --fail-on)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--fail-on needs a value"
      fail_on=$2; shift 2 ;;
    --fail-on=?*) fail_on=${1#*=}; shift ;;
    --format)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--format needs a value"
      fmt=$2; shift 2 ;;
    --format=?*) fmt=${1#*=}; shift ;;
    --top)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--top needs a value"
      top=$2; shift 2 ;;
    --top=?*) top=${1#*=}; shift ;;
    --open-world) open_world=1; shift ;;
    --bin)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--bin needs a path"
      bandage_bin=$2; shift 2 ;;
    --bin=?*) bandage_bin=${1#*=}; shift ;;
    --blood)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--blood needs a path"
      blood_bin=$2; shift 2 ;;
    --blood=?*) blood_bin=${1#*=}; shift ;;
    --rebuild) rebuild=1; shift ;;
    -h | --help) usage; exit 0 ;;
    --) shift; extra_args=("$@"); break ;;
    *) die "unknown argument '$1'; see --help" ;;
  esac
done

case "$mode" in
  default | dead-code | architecture | bugs | duplication | complexity | all) ;;
  *) die "invalid --only mode '$mode'; expected default|dead-code|architecture|bugs|duplication|complexity|all" ;;
esac

case "$fail_on" in
  error | warn | advice | never) ;;
  *) die "invalid --fail-on level '$fail_on'; expected error|warn|advice|never" ;;
esac

case "$fmt" in
  text | json | sarif | github) ;;
  *) die "invalid --format '$fmt'; expected text|json|sarif|github" ;;
esac

case "$top" in
  '' | *[!0-9]*) die "--top must be a non-negative integer, not '$top'" ;;
esac

if [ "$mode" = "default" ] && [ "$fmt" != "text" ]; then
  die "--format $fmt cannot combine two separate subcommands; pass --only dead-code, --only architecture, or --only all"
fi

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_dir/.." && pwd)

# Resolve relative --bin / --blood paths against the caller's cwd before switching to repo_root.
if [ -n "$bandage_bin" ] && [[ "$bandage_bin" == */* ]] && [[ "$bandage_bin" != /* ]]; then
  bandage_bin="$PWD/$bandage_bin"
fi
if [ -n "$blood_bin" ] && [[ "$blood_bin" == */* ]] && [[ "$blood_bin" != /* ]]; then
  blood_bin="$PWD/$blood_bin"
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

ensure_bandage() {
  if [ -n "$bandage_bin" ]; then
    [ -x "$bandage_bin" ] || die "bandage binary not executable: $bandage_bin"
    printf '%s\n' "$bandage_bin"
    return
  fi

  local cache_root="${DRIP_QA_TOOLS_CACHE:-$repo_root/.blood/tmp/qa-tools}"
  local tool_dir="$cache_root/bandage-$BANDAGE_SHORT"
  local cached_bin="$tool_dir/bandage"

  if [ "$rebuild" -eq 0 ] && [ -x "$cached_bin" ]; then
    printf '%s\n' "$cached_bin"
    return
  fi

  command -v git >/dev/null 2>&1 || die "git is required to fetch bandage"
  local blood_exe
  blood_exe=$(resolve_blood)
  local blood_ver
  blood_ver=$("$blood_exe" --version 2>/dev/null | awk '{print $2}' || true)

  mkdir -p "$tool_dir"
  _qa_build_tmp=$(mktemp -d "$tool_dir/build.XXXXXX")
  trap 'rm -rf -- "$_qa_build_tmp"' EXIT
  local build_tmp="$_qa_build_tmp"

  log "Fetching bandage @ $BANDAGE_SHORT from $BANDAGE_REPO ..."
  git init -q "$build_tmp/src"
  git -C "$build_tmp/src" remote add origin "$BANDAGE_REPO"
  git -C "$build_tmp/src" fetch -q --depth 1 origin "$BANDAGE_COMMIT"
  git -C "$build_tmp/src" checkout -q FETCH_HEAD

  local pkg_tc
  pkg_tc=$(sed -nE 's/^[[:space:]]*toolchain:[[:space:]]*"([^"]+)".*/\1/p' "$build_tmp/src/package.blood" | head -n 1)

  if [ -n "$pkg_tc" ] && [ -n "$blood_ver" ] && [ "$pkg_tc" != "$blood_ver" ]; then
    log "Bandage pins toolchain $pkg_tc; relocking stdlib deps for local Blood $blood_ver ..."
    (
      cd "$build_tmp/src"
      BLOOD_TOOLCHAIN=local "$blood_exe" pkg update >&2
      BLOOD_TOOLCHAIN=local "$blood_exe" build --release -o "$build_tmp/bandage" >&2
    )
  else
    log "Building bandage with Blood ${blood_ver:-unknown} ..."
    (
      cd "$build_tmp/src"
      "$blood_exe" build --release -o "$build_tmp/bandage" >&2
    )
  fi

  mv -f "$build_tmp/bandage" "$cached_bin"
  chmod +x "$cached_bin"
  log "Cached bandage binary at $cached_bin"
  printf '%s\n' "$cached_bin"
}

run_subcmd() {
  local subcmd=$1
  local args=()
  if [ "$subcmd" != "all" ]; then
    args+=("$subcmd")
  fi
  if [ "$subcmd" = "dead-code" ] && [ "$open_world" -eq 1 ]; then
    args+=(--open-world)
  fi
  if [ "$fmt" != "text" ]; then
    args+=(--format "$fmt")
  else
    args+=(--top "$top")
  fi
  args+=(--fail-on "$fail_on")
  if [ "${#extra_args[@]}" -gt 0 ]; then
    args+=("${extra_args[@]}")
  fi

  set +e
  "$bin" "${args[@]}"
  local rc=$?
  set -e
  return "$rc"
}

bin=$(ensure_bandage)
cd "$repo_root"

if [ "$mode" = "default" ]; then
  printf '=== bandage dead-code ===\n'
  rc_dead=0
  run_subcmd dead-code || rc_dead=$?

  printf '\n=== bandage architecture ===\n'
  rc_arch=0
  run_subcmd architecture || rc_arch=$?

  if [ "$rc_dead" -gt "$rc_arch" ]; then
    exit "$rc_dead"
  fi
  exit "$rc_arch"
else
  run_subcmd "$mode"
fi
