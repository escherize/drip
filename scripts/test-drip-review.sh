#!/usr/bin/env bash
#
# Tests scripts/drip-review.sh: how it classifies, what --dry-run prints, and whole reviews on a
# scratch drip server with a stubbed verifier.
#
#   scripts/test-drip-review.sh [--bin PATH]
#
# The binary is, in this order: --bin, $DRIP_BIN, .drip/drip of this checkout or of the main one, and
# the drip on PATH. HOME, the database and the repositories are temporary, and the environment is
# empty, so the workspace of whoever runs this is never touched.

set -euo pipefail

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
script=${repo_root}/scripts/drip-review.sh

die() { printf 'test-drip-review: %s\n' "$1" >&2; exit 2; }

bin=${DRIP_BIN:-}
while [ $# -gt 0 ]; do
  case "$1" in
    --bin) if [ $# -lt 2 ] || [ -z "$2" ]; then die "--bin needs a value"; fi; bin=$2; shift 2 ;;
    --bin=?*) bin=${1#*=}; shift ;;
    -h | --help) printf 'Usage: scripts/test-drip-review.sh [--bin PATH]\n'; exit 0 ;;
    *) die "unknown argument '$1'" ;;
  esac
done
if [ -z "$bin" ]; then
  main_root=$(dirname -- "$(git -C "$repo_root" rev-parse --path-format=absolute --git-common-dir)")
  for bin in "${repo_root}/.drip/drip" "${main_root}/.drip/drip" "$(type -P drip || true)"; do
    if [ -n "$bin" ] && [ -x "$bin" ]; then break; fi
  done
fi
if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then die "no drip binary at '${bin}'; pass --bin PATH"; fi
bin=$(realpath -- "$bin")

work=$(mktemp -d "${TMPDIR:-/tmp}/test-drip-review.XXXXXX")
server=
cleanup() {
  local status=$?
  trap - EXIT
  if [ -n "$server" ]; then
    kill -TERM "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
  fi
  rm -rf -- "$work"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
mkdir "$work/home" "$work/tmp" "$work/repo"

passed=0
failed=0
# same NAME GOT WANT
same() {
  if [ "$2" = "$3" ]; then
    passed=$((passed + 1))
    printf 'PASS: %s\n' "$1"
  else
    failed=$((failed + 1))
    printf 'FAIL: %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3" >&2
  fi
}
# has NAME TEXT PART
has() { case "$2" in *"$3"*) same "$1" yes yes ;; *) same "$1" "$2" "something with: $3" ;; esac; }

# json TEXT EXPRESSION: of the value d.
json() { printf '%s' "$1" | python3 -c 'import json, sys; d = json.load(sys.stdin); print(eval(sys.argv[1]))' "$2"; }

url=
clean() {
  env -i PATH="$PATH" HOME="$work/home" TMPDIR="$work/tmp" USER=founder DRIP_NO_REPO_CONFIG=1 DRIP_BIN="$bin" \
    GIT_CONFIG_NOSYSTEM=1 ${url:+DRIP_URL="$url"} "$@"
}
g() { clean git -C "$work/repo" "$@"; }

same "both scripts parse" "$(bash -n "$script" && bash -n "${BASH_SOURCE[0]}" && echo yes)" yes
if type -P shellcheck >/dev/null; then
  same "shellcheck" "$(shellcheck "$script" "${BASH_SOURCE[0]}" >&2 && echo yes)" yes
else
  printf 'SKIP: shellcheck is not installed\n'
fi

# ---- classification

g init -q -b main
g config user.name t
g config user.email t@example.invalid
mkdir "$work/repo/scripts"
# Stands in for the real one: $CHECKS, a file outside the repository, holds its exit status.
cat >"$work/repo/scripts/verify-smart.sh" <<STUB
#!/usr/bin/env bash
echo "stub checks \$*"
exit "\$(cat "$work/checks")"
STUB
echo 0 >"$work/checks"
echo '# Readme' >"$work/repo/README.md"
g add -A
g commit -q -m base

# branch NAME LINES PATH...: a branch off main that adds files of so many lines, and is checked out.
branch() {
  local name=$1 count=$2 path
  shift 2
  g checkout -q -b "$name" main
  for path in "$@"; do
    mkdir -p "$work/repo/$(dirname "$path")"
    seq "$count" >"$work/repo/$path"
  done
  g add -A
  g commit -q -m "$name"
}

# review ARGUMENTS...: runs the script in the repository; sets $out, $err and $status.
review() {
  status=0
  out=$(cd "$work/repo" && clean "$script" "$@" 2>"$work/err") || status=$?
  err=$(<"$work/err")
}

n=0
# radius WANT LINES PATH...
radius() {
  local want=$1
  shift
  n=$((n + 1))
  branch "c$n" "$@"
  review --classify-only --json
  same "${want}: $(($# - 1)) files of $1 lines, ${*:2:3}" "$(json "$out" 'd["radius"]')" "$want"
}

radius low 5 docs/a.md CHANGELOG.md docs/b.html
radius low 5 packages/web/src/chat_css.blood
radius low 5 packages/web/src/board_tests.blood packages/cli/src/plan_tests.blood scripts/test-x.sh
radius low 5 packages/web/src/board_html.blood
radius low 5 scripts/x.sh docs/x.md packages/web/src/x_tests.blood
radius medium 5 scripts/x.sh scripts/y.sh
radius medium 5 packages/web/src/board_html.blood packages/web/src/list_html.blood
radius medium 5 packages/web/src/html.blood
radius medium 5 packages/cli/src/plan.blood
radius medium 5 packages/server/src/search.blood docs/a.md
radius high 1 packages/core/src/views.blood
radius high 1 packages/core/src/core_tests.blood
radius high 1 packages/store/src/sqlite_store.blood
radius high 1 packages/server/src/auth_bridge.blood
radius high 1 packages/server/src/sessions.blood
radius high 1 packages/server/src/ocap_routes.blood
radius high 1 packages/server/src/migrate.blood
radius high 1 packages/cli/src/schema.blood
radius high 1 packages/web/package.blood
radius high 1 scripts/drip-review.sh
radius high 1 something/new.txt
radius low 800 docs/long.md
radius high 801 docs/long.md
# shellcheck disable=SC2046
radius low 1 $(printf 'docs/%s.md ' {1..15})
# shellcheck disable=SC2046
radius high 1 $(printf 'docs/%s.md ' {1..16})

# Lines taken away count too, and a file that leaves packages/core is still a change of it.
g checkout -q -b deletes c23
g rm -q docs/long.md
g commit -q -m deletes
review --classify-only --json --base c23
same "high: 801 deleted lines" "$(json "$out" 'd["radius"], d["lines"]')" "('high', 801)"
g checkout -q -b moves c11
mkdir -p "$work/repo/docs"
g mv packages/core/src/views.blood docs/views.md
g commit -q -m moves
review --classify-only --json --base c11
same "high: a file moved out of packages/core" "$(json "$out" 'd["radius"], d["files"]')" "('high', 2)"

# What main gained since the branch was made is not the branch's doing.
g checkout -q main
branch ahead 1 packages/core/src/new.blood
review --classify-only --json --base ahead --head c1
same "low: what only the base has does not count" "$(json "$out" 'd["radius"], d["files"]')" "('low', 3)"
review --classify-only --base main --head c11
has "text: the radius" "$out" "radius:   high"
has "text: the reason" "$out" "packages/core/src/views.blood (the kernel)"

# ---- --dry-run and usage; url is not set, so there is no server to ask

review --issue eng-1 --head c9 --dry-run --json --verifier-cmd 'my verifier'
same "dry run: exit, radius and action" "$status $(json "$out" 'd["radius"], d["action"], d["issue"], d["verdict"]')" \
  "0 ('medium', 'dry-run', 'ENG-1', None)"
plan=$(json "$out" '"\n".join(d["plan"])')
has "dry run: the checks" "$plan" "scripts/verify-smart.sh --base"
has "dry run: the verifier's bot" "$plan" "--under ENG-1 --rights read,verify --depth 0 --ttl 30m"
has "dry run: the verifier's command" "$plan" "my verifier"
review --issue ENG-1 --head c11 --dry-run
has "dry run, high: asks a person" "$out" "drip edit ENG-1 --label needs-human=true"
case "$out" in *--pass* | *spawn*) same "dry run, high: no verifier" "$out" "" ;; *) same "dry run, high: no verifier" yes yes ;; esac
review --help
has "--help" "$out" "Usage: scripts/drip-review.sh"
review --dry-run
same "no --issue is bad usage" "$status" 2
review --classify-only --base nope
same "an unknown base is bad usage" "$status" 2
review --wat
same "an unknown option is bad usage" "$status" 2

# ---- whole reviews on a scratch server

env -i HOME="$work/home" TMPDIR="$work/tmp" USER=founder DRIP_NO_REPO_CONFIG=1 \
  "$bin" up --host 127.0.0.1 --port 0 --db "$work/drip.db" --founder-handle founder >"$work/up.log" 2>&1 &
server=$!
for _ in {1..150}; do
  url=$(sed -n 's/^drip: listening on \(http:[^ ]*\)$/\1/p' "$work/up.log")
  if [ -n "$url" ] || ! kill -0 "$server" 2>/dev/null; then break; fi
  sleep 0.1
done
[ -n "$url" ] || die "the server did not start: $(cat "$work/up.log")"
d() { clean "$bin" "$@"; }
grep -oE 'drip_[A-Za-z0-9_-]{8,}' "$work/up.log" | head -n 1 | d login >/dev/null
d stream ENG Engineering >/dev/null
d spawn hq --stream ENG --depth 1 --rights read,write,spawn_bot,verify --save-profile hq --json >/dev/null
d spawn builder --stream ENG --depth 1 --rights read,write,claim,spawn_bot,verify --save-profile builder --json >/dev/null

# submit: the builder takes $key, proves it and hands it in.
submit() {
  local fence
  fence=$(json "$(d --profile builder claim "$key" --json)" 'd["claim"]["fence"]')
  d --profile builder note "$key" proof@1 "Done; tests pass." --fence "$fence" >/dev/null
  d --profile builder edit "$key" --status in-review --fence "$fence" >/dev/null
  d --profile builder release "$key" --fence "$fence" >/dev/null
}
# issue [FLAG]...: a new issue that is in review; sets $key.
issue() {
  key=$(json "$(d new "An issue" --stream ENG --body "Do it." "$@" --json)" 'd["node"]')
  submit
}
# look: what the server holds about $key, in $seen.
look() { seen=$(d show "$key" --json); }
facts='d["node"]["status"], d["node"]["labels"].get("needs-human"), [b["schema"] for b in d["blocks"] if b["schema"] in ("verdict@1", "finding@1")]'
# bots PREFIX: each bot with such a name: whether it is revoked, its rights, scope and depth.
bots() {
  json "$(d agents --json)" "[(c['revoked'] or b['revoked'], c['live'], c['rights'], c['scope'], c['max_bot_depth']) for b in d if b['display'].startswith('$1-${key,,}') for c in b['caps']]"
}
# The stub writes down who it is, and answers with its first argument.
cat >"$work/verifier" <<STUB
#!/usr/bin/env bash
cat >"$work/prompt"
"$bin" whoami --json >"$work/whoami"
"$bin" edit "\$DRIP_NODE" --status done >/dev/null 2>&1; echo \$? >"$work/write"
grep -c . "\$DRIP_REVIEW_DIFF" >"$work/diff"
"$bin" show "\$DRIP_NODE" --json >/dev/null || exit 9
echo "I looked at it with drip_bot_0123456789abcdef0123456789abcdef."
printf '%s\n' "\$1"
exit "\${2:-0}"
STUB
chmod +x "$work/verifier"
pass="$work/verifier 'VERDICT: PASS'"
fail="$work/verifier 'VERDICT: FAIL'"

g checkout -q c1
issue --verify
review --issue "$key" --profile hq --verifier-cmd "$pass" --json
same "low, PASS: exit and result" "$status $(json "$out" 'd["radius"], d["action"], d["checks"], d["verdict"]')" "0 ('low', 'verified', 'passed', 'PASS')"
look
same "low, PASS: recorded, and the issue closes" "$(json "$seen" "$facts")" "('done', None, ['verdict@1'])"
verdict=$(json "$seen" '[b for b in d["blocks"] if b["schema"] == "verdict@1"][0]')
has "low, PASS: the verdict is a PASS" "$verdict" "'body': 'PASS (subject "
has "low, PASS: its author is the verifier's bot" "$verdict" "'author': '$(json "$out" 'd["verifier"]')'"
has "low, PASS: it names the commit" "$verdict" "$(g rev-parse HEAD)"
has "low, PASS: tokens are hidden" "$verdict" "[REDACTED]"
same "low, PASS: the verifier was that bot" "$(json "$(<"$work/whoami")" 'd["principal"], d["rights"], d["scope"]')" \
  "('$(json "$out" 'd["verifier"]')', ['read', 'verify'], 'subtree:$key')"
same "low, PASS: the verifier could not write" "$(<"$work/write")" 4
has "low, PASS: the prompt names the issue" "$(<"$work/prompt")" "verifier of the drip issue $key"
same "low, PASS: its capability is revoked" "$(bots verify)" "[(True, False, 'read,verify', 'subtree:$key', 0)]"

g checkout -q c9
issue --verify
review --issue "$key" --profile hq --verifier-cmd "$fail" --json
same "medium, FAIL: exit and result" "$status $(json "$out" 'd["radius"], d["action"], d["verdict"]')" "1 ('medium', 'needs-human', 'FAIL')"
look
same "medium, FAIL: recorded, sent back, and a person is asked" "$(json "$seen" "$facts")" "('todo', 'true', ['verdict@1', 'finding@1'])"
has "medium, FAIL: the verdict is a FAIL" "$(json "$seen" '[b["body"] for b in d["blocks"] if b["schema"] == "verdict@1"]')" "FAIL (subject "
same "medium, FAIL: its capability is revoked" "$(bots verify)" "[(True, False, 'read,verify', 'subtree:$key', 0)]"
same "medium, FAIL: so is that of the finding's author" "$(bots finding)" "[(True, False, 'read,write', 'subtree:$key', 0)]"

submit
review --issue "$key" --profile hq --verifier-cmd "$pass" --json
look
same "after a FAIL: no PASS until a person has looked" "$status $(json "$out" 'd["action"], d["verdict"]') $(json "$seen" 'd["node"]["status"]')" "0 ('needs-human', None) in-review"
d edit "$key" --clear-label needs-human >/dev/null
review --issue "$key" --profile hq --verifier-cmd "$pass" --json
look
same "after a person has looked: the same profile can review it" "$status $(json "$seen" 'd["node"]["status"]')" "0 done"

g checkout -q c11
issue --verify
rm -f "$work/whoami"
review --issue "$key" --profile hq --verifier-cmd "$pass" --json
same "high: exit and result" "$status $(json "$out" 'd["radius"], d["action"], d["checks"], d["verdict"]')" "0 ('high', 'needs-human', 'passed', None)"
look
same "high: a person is asked, and there is no verdict" "$(json "$seen" "$facts")" "('in-review', 'true', [])"
same "high: no verifier ran" "$(bots verify) $([ -e "$work/whoami" ] && echo ran)" "[] "

g checkout -q c1
issue --verify
echo 1 >"$work/checks"
rm -f "$work/whoami"
review --issue "$key" --profile hq --verifier-cmd "$pass" --json
look
same "failed checks: FAIL, without asking the verifier" \
  "$status $(json "$out" 'd["checks"], d["verdict"]') $(json "$seen" "$facts") $([ -e "$work/whoami" ] && echo ran)" \
  "1 ('failed', 'FAIL') ('todo', 'true', ['verdict@1', 'finding@1']) "
echo 2 >"$work/checks"
issue --verify
review --issue "$key" --profile hq --verifier-cmd "$pass" --json
look
same "checks that cannot run: no verdict" "$status $(json "$seen" "$facts")" "2 ('in-review', None, [])"
echo 0 >"$work/checks"

# no_verdict NAME COMMAND: the verifier's answer does not count, and a person is asked.
no_verdict() {
  issue --verify
  review --issue "$key" --profile hq --verifier-cmd "$2" --json
  look
  same "$1: no verdict, and a person is asked" "$status $(json "$seen" "$facts") $(bots verify)" \
    "1 ('in-review', 'true', []) [(True, False, 'read,verify', 'subtree:$key', 0)]"
}
no_verdict "a verifier that says nothing" true
no_verdict "a PASS with exit 7" "$pass 7"
no_verdict "a PASS that is not the last line" "echo 'VERDICT: PASS'; echo 'or is it?'"

# refused NAME WHY ARGUMENTS...: exit 2, with the reason, and nothing recorded.
refused() {
  local name=$1 why=$2
  shift 2
  review --issue "$key" --verifier-cmd "$pass" --json "$@"
  look
  same "$name: refused, nothing recorded" "$status $(json "$seen" 'd["node"]["labels"].get("needs-human"), [b["schema"] for b in d["blocks"] if b["schema"] == "verdict@1"]') $(bots verify)" "2 (None, []) []"
  has "$name: says why" "$err" "$why"
}
issue --verify
refused "the builder's own profile" self_verification --profile builder
refused "a head that is not checked out" "not checked out" --profile hq --head c2
touch "$work/repo/stray"
refused "changes that are not committed" "not committed" --profile hq
rm "$work/repo/stray"
refused "no changes" "nothing to review" --profile hq --base c1
d --profile builder claim "$key" --json >/dev/null
d --profile builder edit "$key" --status in-review --fence "$(json "$(d show "$key" --json)" 'd["node"]["claim"]["fence"]')" >/dev/null
refused "an issue that its builder still holds" "still claimed" --profile hq
issue
refused "an issue without verify=1" "asks for no verification" --profile hq
issue --verifiers 2
refused "an issue with verify=2" "asks for 2 verifiers" --profile hq

# The work changes while the verifier looks at it.
issue --verify
review --issue "$key" --profile hq --json --verifier-cmd "env -u DRIP_TOKEN '$bin' --profile builder note $key proof@1 more >&2; echo 'VERDICT: PASS'"
look
same "an issue that changed meanwhile: no verdict" "$status $(json "$seen" "$facts") $(bots verify)" \
  "2 ('in-review', None, []) [(True, False, 'read,verify', 'subtree:$key', 0)]"

# Interrupted, it still revokes, and stops the verifier.
issue --verify
cat >"$work/slow" <<STUB
#!/usr/bin/env bash
echo \$\$ >"$work/slow.pid"
exec sleep 60
STUB
(cd "$work/repo" && clean bash -c 'echo $$ >"$0"; exec "$@"' "$work/review.pid" "$script" --issue "$key" --profile hq --verifier-cmd "bash $work/slow") >/dev/null 2>&1 &
running=$!
for _ in {1..100}; do if [ -s "$work/slow.pid" ]; then break; fi; sleep 0.1; done
same "interrupted: the capability was live until then" "$(bots verify)" "[(False, True, 'read,verify', 'subtree:$key', 0)]"
kill -TERM "$(<"$work/review.pid")"
status=0
wait "$running" || status=$?
same "interrupted: its capability is revoked" "$status $(bots verify)" "143 [(True, False, 'read,verify', 'subtree:$key', 0)]"
same "interrupted: the verifier is stopped" "$(kill -0 "$(<"$work/slow.pid")" 2>/dev/null && echo running)" ""
same "no temporary files are left" "$(find "$work/tmp" -name 'drip-review.*')" ""

printf '%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
