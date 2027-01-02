#!/usr/bin/env bash
#
# Runs the browser checks (scripts/verify-NAME.mjs) in parallel against a compiled drip binary. It
# finds Playwright by itself and gives each check free ports, so several worktrees can do this at once.
#
#   scripts/verify-ui.sh                         every check, against .drip/drip
#   scripts/verify-ui.sh --bin ./drip graph chat only these

set -euo pipefail

all_checks=(layout chat docs cockpit graph windows pulse-tabs timeline)

usage() {
  cat <<USAGE
Usage: scripts/verify-ui.sh [OPTIONS] [CHECK...]

Run browser checks in parallel. Without a CHECK, run them all: ${all_checks[*]}

Options:
  --bin PATH    The drip binary (default: <repo-root>/.drip/drip)
  --jobs N      How many checks run at once (default: half the processors)
  --dry-run     Print the Playwright module and the commands, but do not run them
  -h, --help    Show this help

Needs node and Playwright with its Chromium. \$PLAYWRIGHT, if set, is the module to use. Otherwise the
newest one is taken from node_modules, npx's cache or npm's global directory whose browser is installed.
USAGE
}

die() {
  printf 'verify-ui: %s\n' "$1" >&2
  exit 2
}

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
bin="${repo_root}/.drip/drip"
jobs=
dry_run=0
checks=()
while [ $# -gt 0 ]; do
  case "$1" in
    --bin | --jobs)
      if [ $# -lt 2 ] || [ -z "$2" ]; then die "$1 needs a value"; fi
      if [ "$1" = --bin ]; then bin=$2; else jobs=$2; fi
      shift 2 ;;
    --bin=?*) bin=${1#*=}; shift ;;
    --jobs=?*) jobs=${1#*=}; shift ;;
    --dry-run) dry_run=1; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) die "unknown option '$1'; see --help" ;;
    *)
      case " ${all_checks[*]} " in
        *" $1 "*) ;;
        *) die "unknown check '$1'; expected one of: ${all_checks[*]}" ;;
      esac
      case " ${checks[*]-} " in *" $1 "*) ;; *) checks+=("$1") ;; esac
      shift ;;
  esac
done
if [ ${#checks[@]} -eq 0 ]; then checks=("${all_checks[@]}"); fi
if [ -z "$jobs" ]; then
  jobs=$(($(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4) / 2))
  if [ "$jobs" -lt 1 ]; then jobs=1; fi
fi
[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || die "--jobs must be a number above 0, not '${jobs}'"
type -P node >/dev/null || die "node is not on PATH"
if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then die "no executable at ${bin}; build one with 'blood build drip.cli.main -o .drip/drip'"; fi
bin=$(cd -- "$(dirname -- "$bin")" && pwd)/$(basename -- "$bin")

# Prints the module to import: the newest Playwright that has the browser it wants. Each release of
# Playwright works with one build of Chromium, so a module without its browser is of no use.
find_playwright() {
  local common roots=("$repo_root")
  common=$(git -C "$repo_root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
  if [ -n "$common" ]; then roots+=("$(dirname -- "$common")"); fi
  node --input-type=module - "${roots[@]}" <<'JS'
import { execFileSync } from 'node:child_process';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { pathToFileURL } from 'node:url';

const dirs = [];
for (let at of process.argv.slice(2)) for (;;) { dirs.push(join(at, 'node_modules')); if (dirname(at) === at) break; at = dirname(at); }
const npx = join(process.env.npm_config_cache ?? join(homedir(), '.npm'), '_npx');
if (existsSync(npx)) for (const d of readdirSync(npx)) dirs.push(join(npx, d, 'node_modules'));
try { dirs.push(execFileSync('npm', ['root', '-g'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim()); } catch { /* no npm */ }

const found = [];
for (const d of new Set(dirs)) {
  const at = join(d, 'playwright', 'index.mjs');
  if (existsSync(at)) found.push({ at, version: JSON.parse(readFileSync(join(d, 'playwright', 'package.json'), 'utf8')).version });
}
found.sort((a, b) => b.version.localeCompare(a.version, 'en', { numeric: true }));
for (const { at, version } of found) {
  try {
    const { chromium } = await import(pathToFileURL(at));
    if (existsSync(chromium.executablePath())) { console.log(at); process.exit(0); }
    console.error(`verify-ui: skipped Playwright ${version}, whose Chromium is not installed: ${at}`);
  } catch (e) { console.error(`verify-ui: skipped ${at}: ${e.message}`); }
}
console.error(`verify-ui: ${found.length ? 'no Playwright here has its browser' : 'Playwright was not found'}; run: npx playwright install chromium`);
process.exit(1);
JS
}
if [ -z "${PLAYWRIGHT:-}" ]; then PLAYWRIGHT=$(find_playwright) || exit 2; fi
export PLAYWRIGHT

# Two free ports in a row for each check; pulse-tabs uses both. They lie below the range from which the
# system picks, and start at random, so that runs side by side do not meet.
read -r -a ports < <(node - "${#checks[@]}" <<'JS'
const net = require('node:net');
const free = port => new Promise(r => { const s = net.createServer(); s.once('error', () => r(false)); s.listen(port, '0.0.0.0', () => s.close(() => r(true))); });
(async () => {
  const out = [];
  for (let at = 15000 + 2 * Math.floor(Math.random() * 7000); out.length < Number(process.argv[2]) && at < 32000; at += 2) {
    if (await free(at) && await free(at + 1)) out.push(at);
  }
  console.log(out.join(' '));
})();
JS
)
[ ${#ports[@]} -eq ${#checks[@]} ] || die "no free ports"

printf 'playwright: %s\n' "$PLAYWRIGHT"
if [ "$dry_run" -eq 1 ]; then
  for i in "${!checks[@]}"; do
    printf 'node scripts/verify-%s.mjs --bin %s --port %s\n' "${checks[i]}" "$bin" "${ports[i]}"
  done
  exit 0
fi

logs=$(mktemp -d "${TMPDIR:-/tmp}/verify-ui.XXXXXX")
pids=()
cleanup() {
  local status=$? pid
  trap - EXIT
  # Each check stops its server and its browser itself.
  for pid in "${pids[@]}"; do kill -TERM "$pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf -- "$logs"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

begun=$SECONDS
failed=()
next=0
left=${#checks[@]}
running=0
while [ "$left" -gt 0 ]; do
  while [ "$next" -lt ${#checks[@]} ] && [ "$running" -lt "$jobs" ]; do
    (
      trap - EXIT
      trap 'kill -TERM "$child" 2>/dev/null; wait "$child"; exit 143' TERM
      start=$SECONDS status=0
      node "${repo_root}/scripts/verify-${checks[next]}.mjs" --bin "$bin" --port "${ports[next]}" >"${logs}/${checks[next]}.log" 2>&1 &
      child=$!
      wait "$child" || status=$?
      printf '%s %s\n' "$status" "$((SECONDS - start))" >"${logs}/${checks[next]}.part"
      mv -- "${logs}/${checks[next]}.part" "${logs}/${checks[next]}.done"
    ) &
    pids+=("$!")
    next=$((next + 1))
    running=$((running + 1))
  done
  sleep 0.2
  for check in "${checks[@]}"; do
    [ -f "${logs}/${check}.done" ] || continue
    read -r status took <"${logs}/${check}.done"
    rm -f -- "${logs}/${check}.done"
    left=$((left - 1))
    running=$((running - 1))
    if [ "$status" -eq 0 ]; then
      printf 'PASS  %-10s %3ds  %s checks\n' "$check" "$took" "$(grep -c '^ok' "${logs}/${check}.log" || true)"
    else
      failed+=("$check")
      printf 'FAIL  %-10s %3ds  exit %s\n' "$check" "$took" "$status"
      sed 's/^/      /' "${logs}/${check}.log"
    fi
  done
done
pids=()

if [ ${#failed[@]} -gt 0 ]; then
  printf 'verify-ui: %d of %d failed in %ds: %s\n' ${#failed[@]} ${#checks[@]} $((SECONDS - begun)) "${failed[*]}"
  exit 1
fi
printf 'verify-ui: all %d passed in %ds\n' ${#checks[@]} $((SECONDS - begun))
