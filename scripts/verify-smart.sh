#!/usr/bin/env bash
#
# Looks at what a change touches and runs the smallest set of checks that is safe for it.
#
#   scripts/verify-smart.sh --dry-run     show the tier, why, and the commands
#   scripts/verify-smart.sh               run them
#   scripts/verify-smart.sh --yolo        only 'blood check' and the tests of the packages touched

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/verify-smart.sh [OPTIONS]

Pick a tier from the files that changed since BASE, committed or not, and run its checks.

  Tier 0  docs, Markdown, comments   blood check; tests of the packages touched
  Tier 1  scripts/, packages/cli     and tests of packages/cli; test-drip-work.sh
  Tier 2  packages/web, server       and tests of both; a build; the browser checks for those pages
  Tier 3  core, store, auth, access, manifests, releases, and any path not known here
                                     everything: check, lint, test, build, dead code, verify-drip.sh,
                                     verify-swarm.sh and every browser check

The highest tier among the files counts, and the tests of every package touched always run. A browser
check that was itself edited (scripts/verify-NAME.mjs) runs in every tier but 0.

Options:
  --base REF         Compare with the merge base of REF and HEAD (default: main, else origin/main)
  --tier 0|1|2|3     Use this tier, whatever changed
  --yolo             The same as --tier 0
  --files-from FILE  Take the changed paths from FILE, one a line ('-': stdin), and not from git
  --dry-run          Print the tier and the commands, but do not run them
  -h, --help         Show this help
USAGE
}

die() {
  printf 'verify-smart: %s\n' "$1" >&2
  exit 2
}

base=
forced=
files_from=
dry_run=0
while [ $# -gt 0 ]; do
  case "$1" in
    --base | --tier | --files-from)
      if [ $# -lt 2 ] || [ -z "$2" ]; then die "$1 needs a value"; fi
      case "$1" in --base) base=$2 ;; --tier) forced=$2 ;; *) files_from=$2 ;; esac
      shift 2 ;;
    --base=?*) base=${1#*=}; shift ;;
    --tier=?*) forced=${1#*=}; shift ;;
    --files-from=?*) files_from=${1#*=}; shift ;;
    --yolo) forced=0; shift ;;
    --dry-run) dry_run=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown argument '$1'; see --help" ;;
  esac
done
case "$forced" in '' | 0 | 1 | 2 | 3) ;; *) die "--tier must be 0, 1, 2 or 3, not '${forced}'" ;; esac
if [ -n "$base" ] && [ -n "$files_from" ]; then die "pass --base or --files-from, not both"; fi

if [ -n "$files_from" ]; then
  # Read before the directory changes.
  if [ "$files_from" = - ]; then listed=$(cat); else listed=$(cat -- "$files_from") || die "cannot read ${files_from}"; fi
fi
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

# ---- what changed

fork=
if [ -n "$files_from" ]; then
  source_line="the list given"
else
  if [ -z "$base" ]; then
    for base in main origin/main ''; do
      if [ -n "$base" ] && git rev-parse --verify --quiet "${base}^{commit}" >/dev/null; then break; fi
    done
    [ -n "$base" ] || die "neither main nor origin/main exists; pass --base REF"
  fi
  fork=$(git merge-base "$base" HEAD) || die "'${base}' and HEAD have no common commit"
  # A rename counts as both of its paths.
  listed=$(
    git diff --name-only --no-renames "$fork"
    git ls-files --others --exclude-standard
  )
  source_line="${base} (${fork:0:12}), and what is not committed"
fi
files=()
while IFS= read -r f; do
  if [ -n "$f" ]; then files+=("${f#./}"); fi
done < <(printf '%s\n' "$listed" | LC_ALL=C sort -u)

# ---- what it can break

tier=0
packages=' '
ui=' '
embeds=0
scripts=0
reasons=()

need_ui() {
  local check
  for check in "$@"; do
    case "$ui" in *" $check "*) ;; *) ui+="$check " ;; esac
  done
}

# Whether all that changed in a .blood file is comments and blank lines. Unknown without a diff.
only_comments() {
  [ -n "$fork" ] && git ls-files --error-unmatch -- "$1" >/dev/null 2>&1 || return 1
  git cat-file -e "${fork}:$1" 2>/dev/null || return 1
  # Read to the end: a reader that stops early would fail the pipe, and a long diff would pass for comments.
  local code
  code=$(git diff -U0 --no-ext-diff --no-color "$fork" -- "$1" | awk '/^@@/ { body = 1; next } body && /^[-+]/ && !/^[-+][[:space:]]*(\/\/.*)?$/ { n++ } END { print n + 0 }') || return 1
  [ "$code" = 0 ]
}

# The browser checks for a source file of packages/web or packages/server. One that is not known here,
# such as the theme or the frame of every page, can show anywhere.
pages_of() {
  case "$1" in
    *_tests.blood) ;;
    chat*) need_ui chat cockpit layout ;;
    docs* | workspace_docs* | agent_docs_embed*) need_ui docs layout ;;
    dag_* | subtree* | milestones*) need_ui graph windows layout ;;
    timeline* | scrubber* | replay*) need_ui timeline graph layout ;;
    landing* | dag_showcase*) need_ui graph timeline layout ;;
    board* | list* | lens* | window_script*) need_ui windows layout ;;
    control* | agents* | asks* | gates* | presence* | inbox* | notify* | permissions*) need_ui cockpit chat layout ;;
    node_html* | blocks_html* | diff_html* | saved_views* | verdicts*) need_ui cockpit graph layout ;;
    log_html* | settings* | invite_qr* | search* | syntax*) need_ui layout ;;
    *) need_ui layout chat docs cockpit graph windows pulse-tabs timeline ;;
  esac
}

for f in "${files[@]}"; do
  name=${f##*/}
  case "$f" in
    packages/*/*)
      package=${f#packages/}
      package=${package%%/*}
      if [ ! -d "packages/${package}" ] && [ "$package" != core ]; then
        t=3 why="a package not known here"
      else
        case "$packages" in *" packages/${package} "*) ;; *) packages+="packages/${package} " ;; esac
        case "$package/$name" in
          */package.blood) t=3 why="a package manifest" ;;
          core/* | store/*) t=3 why="the kernel or the store" ;;
          *migrat* | *auth* | *access* | *session* | *security* | *csrf* | *policy* | *permission* | *capab* | *redact* | *sandbox*)
            t=3 why="auth, access or migrations" ;;
          web/* | server/*) t=2 why="the web pages or their server" ;;
          cli/*) t=1 why="the command line" ;;
          *) t=3 why="a package not known here" ;;
        esac
        if [ "$t" -gt 0 ] && [[ "$f" == *.blood ]] && [ "$name" != package.blood ] && only_comments "$f"; then
          t=0 why="comments only"
        elif [ "$package" = web ] || [ "$package" = server ]; then
          pages_of "$name"
        fi
      fi ;;
    docs/* | demos/* | skills/* | .agents/* | .claude/*) t=0 why="docs" ;;
    scripts/verify-*.mjs)
      t=1 why="a browser check"
      check=${name#verify-}
      if [ -f "$f" ]; then need_ui "${check%.mjs}"; fi ;;
    scripts/*) t=1 why="a script" ;;
    Dockerfile | Dockerfile.* | .dockerignore | fly.toml) t=1 why="the Fly.io image" ;;
    .github/workflows/release.yml | packaging/*) t=3 why="releases" ;;
    .github/*) t=1 why="a workflow" ;;
    *.md | LICENSE | .gitignore) t=0 why="docs" ;;
    *) t=3 why="a path not known here" ;;
  esac
  case "$f" in scripts/*) scripts=1 ;; esac
  case "$f" in
    docs/*.md | docs/index.html | skills/*/SKILL.md) embeds=1 ;;
  esac
  reasons+=("tier ${t}  ${f}  (${why})")
  if [ "$t" -gt "$tier" ]; then tier=$t; fi
done

found=$tier
if [ -n "$forced" ]; then tier=$forced; fi

# ---- what to run: each group runs at once, and the next one only if all of it passed

first=('blood check')
second=()
third=()
add_packages() {
  local p
  for p in "$@"; do
    case "$packages" in *" $p "*) ;; *) packages+="$p " ;; esac
  done
}
bin=.blood/tmp/verify-smart/drip
build="blood build drip.cli.main -o ${bin}"

case "$tier" in
  1) add_packages packages/cli ;;
  2) add_packages packages/web packages/server ;;
  3) ui=' ' ; need_ui layout chat docs cockpit graph windows pulse-tabs timeline ;;
esac
# With --tier 2 on a change that has no pages of its own.
if [ "$tier" -eq 2 ] && [ "$found" -ne 2 ] && [ "$ui" = ' ' ]; then need_ui layout; fi
if [ "$tier" -eq 0 ]; then ui=' '; fi

if [ "$tier" -eq 3 ]; then
  second+=('blood test')
elif [ "$packages" != ' ' ]; then
  read -r -a names <<<"$packages"
  second+=("blood test ${names[*]}")
fi
if [ "$tier" -eq 1 ] || [ "$tier" -eq 3 ] || { [ "$tier" -eq 2 ] && [ "$scripts" -eq 1 ]; }; then
  second+=('bash scripts/test-drip-work.sh')
fi
if [ "$tier" -eq 3 ]; then second+=('blood lint' 'bash scripts/check-deadcode.sh'); fi
if [ "$tier" -eq 3 ] || [ "$ui" != ' ' ]; then second+=("$build"); fi
if [ "$tier" -eq 3 ]; then third+=("bash scripts/verify-drip.sh --bin ${bin}" "bash scripts/verify-swarm.sh --bin ${bin}"); fi
if [ "$ui" != ' ' ]; then
  read -r -a names <<<"$ui"
  third+=("bash scripts/verify-ui.sh --bin ${bin} ${names[*]}")
fi

printf 'changed:  %d files against %s\n' "${#files[@]}" "$source_line"
if [ ${#reasons[@]} -gt 0 ]; then printf '  %s\n' "${reasons[@]}" | LC_ALL=C sort -r; fi
if [ "$tier" -eq "$found" ]; then
  printf 'tier:     %s\n' "$tier"
else
  printf 'tier:     %s (asked for; the files call for %s)\n' "$tier" "$found"
fi
if [ "$tier" -lt "$found" ]; then
  printf 'warning:  tier %s leaves out checks that this change calls for; run tier %s before it is released\n' "$tier" "$found"
fi
if [ "$embeds" -eq 1 ]; then
  printf 'note:     embedded docs or skills changed; until scripts/sync-embeds.sh runs at integration, the tests\n'
  printf '          that compare them with their copies fail\n'
fi
printf 'commands:\n'
printf '  %s\n' "${first[@]}" ${second[@]+"${second[@]}"} ${third[@]+"${third[@]}"}
if [ "$dry_run" -eq 1 ]; then exit 0; fi

# ---- run it

if ! type -P blood >/dev/null && [ -x "${HOME}/.blood/bin/blood" ]; then PATH="${HOME}/.blood/bin:${PATH}"; fi
type -P blood >/dev/null || die "blood is not on PATH"
brew_clang=/home/linuxbrew/.linuxbrew/opt/llvm/bin/clang
if [ -z "${BLOOD_CC:-}" ] && [ -x "$brew_clang" ]; then export BLOOD_CC=$brew_clang; fi
mkdir -p .blood/tmp/verify-smart
# Bandage takes minutes to build; use the one the main checkout has.
if [ -z "${DRIP_QA_TOOLS_CACHE:-}" ] && [ ! -d .blood/tmp/qa-tools ]; then
  shared=$(dirname -- "$(git rev-parse --path-format=absolute --git-common-dir)")/.blood/tmp/qa-tools
  if [ -d "$shared" ]; then export DRIP_QA_TOOLS_CACHE=$shared; fi
fi

logs=$(mktemp -d "${TMPDIR:-/tmp}/verify-smart.XXXXXX")
pids=()
cleanup() {
  local status=$? pid
  trap - EXIT
  for pid in ${pids[@]+"${pids[@]}"}; do kill -TERM "$pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf -- "$logs"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

begun=$SECONDS
# Runs the commands given at once; prints each one's result, and all it said if it failed.
run_group() {
  local i status bad=0 commands=("$@")
  pids=()
  for i in "${!commands[@]}"; do
    (
      trap - EXIT
      trap 'kill -TERM "$child" 2>/dev/null; wait "$child"; exit 143' TERM
      start=$SECONDS status=0
      # The commands are the fixed ones above, so splitting at spaces is right.
      # shellcheck disable=SC2086
      ${commands[i]} >"${logs}/${i}.log" 2>&1 &
      child=$!
      wait "$child" || status=$?
      if [ "$status" -eq 0 ]; then result=PASS; else result=FAIL; fi
      printf '%s  %3ds  %s\n' "$result" "$((SECONDS - start))" "${commands[i]}"
      exit "$status"
    ) &
    pids+=("$!")
  done
  for i in "${!commands[@]}"; do
    status=0
    wait "${pids[i]}" || status=$?
    if [ "$status" -ne 0 ]; then
      bad=1
      printf -- '---- %s (exit %s)\n' "${commands[i]}" "$status"
      tail -n 200 "${logs}/${i}.log"
    fi
  done
  pids=()
  return "$bad"
}

printf 'results:\n'
for group in first second third; do
  declare -n commands=$group
  if [ ${#commands[@]} -eq 0 ]; then continue; fi
  if ! run_group "${commands[@]}"; then
    printf 'verify-smart: tier %s failed after %ds\n' "$tier" "$((SECONDS - begun))"
    exit 1
  fi
done
printf 'verify-smart: tier %s passed in %ds\n' "$tier" "$((SECONDS - begun))"
