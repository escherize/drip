#!/usr/bin/env bash
#
# Runs a compiled drip binary through its real user and multi-agent paths, end to end, in a clean
# room: a temporary HOME and database, an empty environment, and a free port that the kernel picks.
# It never reads your profiles or talks to a server you already run.
#
#   scripts/verify-drip.sh --bin ./drip        check this binary
#   scripts/verify-drip.sh                     build one into the temporary directory, and check it
#   scripts/verify-drip.sh --help              list the options
#
# It stops at the first check that fails and exits 1. The server and the directory go either way.

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/verify-drip.sh [OPTIONS]

Check a drip binary end to end, in a temporary HOME, on a free localhost port.

Options:
  --bin PATH    The drip binary (default: build one with 'blood build')
  --pages DIR   Also save the web pages it rendered, and their scripts, into DIR
  -h, --help    Show this help

Needs bash, curl and python3; without --bin, also blood and clang.
USAGE
}

die() {
  printf 'verify-drip: %s\n' "$1" >&2
  exit 2
}

bin=
pages=
while [ $# -gt 0 ]; do
  case "$1" in
    --bin | --pages)
      if [ $# -lt 2 ] || [ -z "$2" ]; then die "$1 needs a value"; fi
      if [ "$1" = --bin ]; then bin=$2; else pages=$2; fi
      shift 2
      ;;
    --bin=?*) bin=${1#*=}; shift ;;
    --pages=?*) pages=${1#*=}; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown argument '$1'; see --help" ;;
  esac
done

for tool in curl python3; do
  type -P "$tool" >/dev/null || die "$tool is not on PATH"
done

# ------------------------------------------------------------------------------------------------
# The clean room
# ------------------------------------------------------------------------------------------------

work=$(mktemp -d "${TMPDIR:-/tmp}/verify-drip.XXXXXX")
server=

cleanup() {
  local status=$? pid
  trap - EXIT
  for pid in $(jobs -p); do kill -TERM "$pid" 2>/dev/null || true; done
  if [ -n "$server" ]; then
    for _ in {1..50}; do
      kill -0 "$server" 2>/dev/null || break
      sleep 0.1
    done
    kill -KILL "$server" 2>/dev/null || true
  fi
  wait 2>/dev/null || true
  rm -rf -- "$work"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

if [ -z "$bin" ]; then
  type -P blood >/dev/null || die "blood is not on PATH; install it or pass --bin PATH"
  printf 'Building drip.cli.main\n'
  bin=$work/drip
  (cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && blood build drip.cli.main -o "$bin")
fi
if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then die "no executable at $bin"; fi
bin=$(cd -- "$(dirname -- "$bin")" && pwd)/$(basename -- "$bin")
if [ -n "$pages" ]; then
  mkdir -p -- "$pages"
  pages=$(cd -- "$pages" && pwd)
fi

mkdir "$work/home" "$work/tmp" "$work/data" "$work/backup"
cd -- "$work"
db=$work/data/drip.db
url=
# Whatever is private below is private because drip made it so.
umask 022

# Ignore ancestor drip.toml files even when the scratch directory lives under a bound stream.
clean_drip() { env -i DRIP_NO_REPO_CONFIG=1 HOME="$work/home" TMPDIR="$work/tmp" USER=founder ${url:+DRIP_URL="$url"} "$@"; }
# As the founder, from the saved profile.
drip() { clean_drip "$bin" "$@"; }
# As the holder of a token: as_bot TOKEN ARGUMENTS...
as_bot() {
  local token=$1
  shift
  clean_drip DRIP_TOKEN="$token" "$bin" "$@"
}

# ------------------------------------------------------------------------------------------------
# Checks
# ------------------------------------------------------------------------------------------------

passed=0

section() { printf '\n%s\n' "$1"; }

ok() {
  passed=$((passed + 1))
  printf '  ok    %s\n' "$1"
}

# Not the names of tools, which also start with drip_.
hide_tokens() { sed -E 's/drip_(bot_)?[0-9a-f]{16,}/drip_(hidden)/g'; }

fail() {
  {
    printf '  FAIL  %s\n' "$1"
    # A whole page would bury the message.
    if [ $# -gt 1 ]; then printf '%s\n' "${2:0:4000}" | sed 's/^/        /'; fi
    if [ -s "$work/up.log" ]; then
      printf '\nServer log:\n'
      tail -n 20 "$work/up.log"
    fi
  } | hide_tokens >&2
  exit 1
}

# run STATUS NAME COMMAND...: the command must exit with STATUS. Its output is kept in $out (stdout)
# and $err (stderr).
run() {
  local want=$1 name=$2 got=0
  shift 2
  "$@" >"$work/out" 2>"$work/err" || got=$?
  out=$(<"$work/out")
  err=$(<"$work/err")
  [ "$got" -eq "$want" ] || fail "$name: exit $got, not $want" "$out$err"
}

# check STATUS NAME COMMAND...: `run`, counted as a check of its own.
check() {
  run "$@"
  ok "$2"
}

# has NAME TEXT PART: TEXT must contain PART.
has() {
  case "$2" in
    *"$3"*) ok "$1" ;;
    *) fail "$1: '$3' is missing" "$2" ;;
  esac
}

# lacks NAME TEXT PART: TEXT must not contain PART.
lacks() {
  case "$2" in
    *"$3"*) fail "$1: '$3' is present" ;;
    *) ok "$1" ;;
  esac
}

# same NAME GOT WANT
same() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1" "got:  $2"$'\n'"want: $3"; fi; }

# json TEXT PATH: the value at a dotted path, such as claim.fence or blocks.-1.payload.
json() {
  printf '%s' "$1" | python3 -c '
import json, sys
value = json.load(sys.stdin)
for step in sys.argv[1].split("."):
    value = value[int(step)] if isinstance(value, list) else value[step]
print(value if isinstance(value, str) else json.dumps(value))' "$2"
}

mode_of() { python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$1"; }

# How often the bytes TEXT occur in the files. grep may skip binary files, so it is not used.
occurrences() {
  python3 -c '
import sys
print(sum(open(path, "rb").read().count(sys.argv[1].encode()) for path in sys.argv[2:]))' "$@"
}

# The database and whichever of its side files exist, into $db_files.
find_db_files() {
  local file
  db_files=()
  for file in "$db" "$db-wal" "$db-shm"; do
    if [ -e "$file" ]; then db_files+=("$file"); fi
  done
}

# until_true SECONDS COMMAND...: waits for the command to succeed.
until_true() {
  local tries=$(($1 * 20))
  shift
  while ! "$@"; do
    tries=$((tries - 1))
    if [ "$tries" -le 0 ]; then return 1; fi
    sleep 0.05
  done
}

running() { kill -0 "$1" 2>/dev/null; }
stopped() { ! running "$1"; }
either_stopped() { stopped "$1" || stopped "$2"; }

# finish PID: its exit status, into $status.
finish() {
  status=0
  wait "$1" || status=$?
}

page() {
  curl -fsS --max-time 10 -H "Authorization: Bearer $root" "$url$1" -o "$work/page.html" || fail "GET $1"
  if [ -n "$pages" ]; then
    cp -- "$work/page.html" "$pages/$2.html"
    local file
    # The scripts of a page are files of their own.
    while IFS= read -r file; do
      if [ ! -e "$pages/$file" ]; then asset "$file"; cp -- "$work/asset" "$pages/$file"; fi
    done < <(grep -oE '<script src="/assets/[^"]+' "$work/page.html" | sed 's|.*/||')
  fi
  out=$(<"$work/page.html")
}

# asset FILE: fetches /assets/FILE into $work/asset.
asset() { curl -fsS --max-time 10 "$url/assets/$1" -o "$work/asset" || fail "GET /assets/$1"; }

# ------------------------------------------------------------------------------------------------
section "1. Start, sign in"
# ------------------------------------------------------------------------------------------------

# Not through a function, so that $! is the server itself. Port 0 is any free port.
env -i DRIP_NO_REPO_CONFIG=1 HOME="$work/home" TMPDIR="$work/tmp" USER=founder \
  "$bin" up --host 127.0.0.1 --port 0 --db "$db" --founder-handle founder >"$work/up.log" 2>&1 &
server=$!
listening() { grep -q 'listening on http' "$work/up.log" || stopped "$server"; }
until_true 15 listening || fail "drip up: not listening after 15 s"
running "$server" || fail "drip up: it exited"
url=$(sed -n 's/^drip: listening on \(http:[^ ]*\)$/\1/p' "$work/up.log")
case "$url" in
  *:4747) fail "drip up: took port 4747" ;;
  http://127.0.0.1:[1-9]*) ok "drip up founds a workspace at $url" ;;
  *) fail "drip up: unexpected address '$url'" ;;
esac
for file in "$db" "$db-wal" "$db-shm"; do
  [ -e "$file" ] || fail "${file##*/} does not exist"
  same "${file##*/} has mode 0600" "$(mode_of "$file")" 600
done

check 0 "drip health answers" drip health
run 6 "whoami before login" drip whoami
ok "no credential leaks in: whoami exits 6 before login"

root=$(grep -oE 'drip_[A-Za-z0-9_-]{8,}' "$work/up.log" | head -n 1) || fail "drip up printed no root token"
login_from_stdin() { printf '%s\n' "$root" | drip login; }
check 0 "drip login reads the token from stdin" login_from_stdin
lacks "drip login does not echo the token" "$out$err" "$root"
config=$work/home/.config/drip/config.json
run 0 "profile --show" drip profile --show --json
same "the profile is saved in the temporary HOME" "$(json "$out" config)" "$config"
same "config.json has mode 0600" "$(mode_of "$config")" 600
run 0 "whoami" drip whoami --json
same "drip whoami is the founder" "$(json "$out" display) $(json "$out" scope)" "@founder *"

# ------------------------------------------------------------------------------------------------
section "2. Stream, milestone, issues, edges"
# ------------------------------------------------------------------------------------------------

# new ARGUMENTS...: creates an issue as the founder; its key goes into $key.
new() {
  run 0 "drip new $1" drip new "$@" --json
  key=$(json "$out" node)
}

check 0 "drip stream creates a stream" drip stream E2E "End to end"
milestone_from_stdin() {
  printf '# Goal\n\nShip the **first** release.\n\n- one\n- two\n\n<img src=x onerror=alert(1)>\n' |
    drip new "First release" --body - --json
}
run 0 "new --body -" milestone_from_stdin
milestone=$(json "$out" node)
run 0 "show the milestone" drip show "$milestone" --json
has "its body came from stdin" "$(json "$out" blocks.0.body)" "Ship the **first** release."

new "Parser" --parent "$milestone"; parser=$key
new "Printer" --parent "$milestone"; printer=$key
new "Unrelated"; outside=$key
check 0 "drip link adds a blocks edge" drip link "$parser" "$printer"
run 0 "show the blocked issue" drip show "$printer" --json
same "the blocked issue is not ready" "$(json "$out" node.blocked_by) $(json "$out" node.ready)" "[\"$parser\"] false"

run 0 "dag" drip dag E2E
has "drip dag marks the unblocked issue" "$out" "$parser Parser [backlog] [READY]"
has "drip dag marks the blocked issue" "$out" "$printer Printer [backlog] (blocked by: $parser)"
run 0 "dag --milestones" drip dag E2E --milestones
has "drip dag --milestones sums up the milestone" "$out" "$milestone First release [backlog] (+2: 0/2 done, 1 ready)"
lacks "drip dag --milestones leaves other issues out" "$out" "Unrelated"
run 0 "dag --depth 0" drip dag E2E --depth 0
has "drip dag --depth 0 draws the top level" "$out" "$outside Unrelated"
lacks "drip dag --depth 0 stops there" "$out" "Printer"

# ------------------------------------------------------------------------------------------------
section "3. Bots: scope, attenuation, revocation"
# ------------------------------------------------------------------------------------------------

run 0 "spawn leaf" drip spawn leaf --under "$milestone" --depth 0 --json
leaf=$(json "$out" token)
leaf_cap=$(json "$out" cap)
run 0 "whoami as leaf" as_bot "$leaf" whoami --json
same "drip spawn makes a scoped leaf bot" \
  "$(json "$out" is_bot) $(json "$out" scope) $(json "$out" max_bot_depth)" "true subtree:$milestone 0"
check 4 "the leaf bot cannot spawn a bot" as_bot "$leaf" spawn grandchild --under "$milestone"
check 4 "the leaf bot cannot read outside its subtree" as_bot "$leaf" show "$outside"

run 0 "spawn planner" drip spawn planner --under "$milestone" --depth 1 --rights read,write,claim,spawn_bot --json
planner=$(json "$out" token)
planner_cap=$(json "$out" cap)
check 4 "the planner cannot grant a wider scope" as_bot "$planner" spawn wide --stream E2E
check 4 "the planner cannot grant its own depth" as_bot "$planner" spawn deep --under "$parser" --depth 1
check 4 "the planner cannot grant a right it lacks" as_bot "$planner" spawn strong --under "$parser" --rights read,redact
run 0 "spawn child" as_bot "$planner" spawn child --under "$parser" --rights read,write --json
child=$(json "$out" token)
check 0 "the planner's child bot can write" as_bot "$child" note "$parser" "hello from the child"

as_bot "$child" wait "$parser" --timeout 20s >"$work/child.out" 2>&1 &
child_wait=$!
sleep 0.3
running "$child_wait" || fail "the child's drip wait ended early" "$(<"$work/child.out")"
check 0 "the founder revokes the planner" drip revoke "$planner_cap" --reason "end of shift"
check 6 "the planner is cut off" as_bot "$planner" whoami
check 6 "its child is cut off from reading" as_bot "$child" whoami
check 6 "its child is cut off from writing" as_bot "$child" note "$parser" "still here?"
until_true 5 stopped "$child_wait" || fail "the child's open drip wait outlived the revocation"
finish "$child_wait"
same "the child's open drip wait ends with exit 6" "$status" 6
check 0 "the unrelated leaf bot still works" as_bot "$leaf" whoami

# ------------------------------------------------------------------------------------------------
section "4. Racing for ready work; the web page"
# ------------------------------------------------------------------------------------------------

racers=()
for n in 1 2; do
  run 0 "spawn racer$n" drip spawn "racer$n" --stream E2E --json
  racers+=("$(json "$out" token)")
done
check 5 "drip claim --ready exits 5 when nothing is ready" as_bot "${racers[0]}" claim E2E --ready --label lane=race

racer_pids=()
for n in 0 1; do
  as_bot "${racers[$n]}" claim E2E --ready --label lane=race --wait 5s --ttl 10m --json >"$work/racer$n.out" 2>"$work/racer$n.err" &
  racer_pids+=($!)
done
sleep 0.3
for n in 0 1; do
  running "${racer_pids[$n]}" || fail "racer $n did not wait" "$(<"$work/racer$n.err")"
done
new "Raced for" --label lane=race; raced=$key
until_true 3 either_stopped "${racer_pids[@]}" || fail "no waiting claim woke for $raced"
winner=0
if running "${racer_pids[0]}"; then winner=1; fi
loser=$((1 - winner))
finish "${racer_pids[$winner]}"
[ "$status" -eq 0 ] || fail "the first claim to end: exit $status" "$(<"$work/racer$winner.err")"
won=$(<"$work/racer$winner.out")
same "a new ready issue wakes drip claim --ready --wait" "$(json "$won" claim.node)" "$raced"
# The loser waits out its 5 s, which writes nothing, while the next sections run. Section 12 looks
# at how it ended.

run 0 "note finding@1" drip note "$parser" finding@1 '{"module":"lexer","counts":{"errors":3}}' --json
page "/n/$milestone" milestone
has "/n/$milestone renders Markdown" "$out" "<strong>first</strong>"
has "/n/$milestone renders lists" "$out" "<li><p>one</p></li>"
lacks "/n/$milestone escapes HTML in Markdown" "$out" "<img src=x"
run 0 "log --verify" drip log --verify --json
newest=$(($(json "$out" len) - 1)) # seqs start at 0
page "/n/$parser" issue
has "/n/$parser renders a JSON block" "$out" '<span class="json-key">module</span>'
if [[ $out =~ data-live-seq=\"([0-9]+)\" ]]; then
  same "/n/$parser is live from the newest event" "${BASH_REMATCH[1]}" "$newest"
else
  fail "/n/$parser has no data-live-seq attribute"
fi
[[ $out =~ \<script\ src=\"/assets/(app\.[0-9a-f]+\.js)\"\> ]] || fail "/n/$parser does not load the app script"
asset "${BASH_REMATCH[1]}"
has "/n/$parser subscribes to the pulse" "$(<"$work/asset")" "new EventSource('/pulse/stream'"

# The server ends each answer and the browser's EventSource asks again from the last event, as here.
stream_from() { curl -fsS --max-time 10 -H "Authorization: Bearer $root" -H "Last-Event-ID: $1" "$url/log/stream"; }
run 0 "the event stream" stream_from "$newest"
lacks "/log/stream sends nothing when there is no news" "$out" "event: drip-event"
run 0 "a note for the event stream" drip note "$outside" "over the wire" --json
sent=$(json "$out" seq)
run 0 "the event stream" stream_from "$newest"
has "/log/stream resumes with the new event" "$out" "event: drip-event"$'\n'"id: $sent"

# The remaining pages, which must at least answer.
page / landing
page /s/E2E/board board
page /s/E2E/list list
page /s/E2E/dag dag
page /agents agents
page /log log
ok "the landing page, board, list, DAG, agents and log pages answer"

# ------------------------------------------------------------------------------------------------
section "5. Steering a bot that holds a lease"
# ------------------------------------------------------------------------------------------------

run 0 "claim as leaf" as_bot "$leaf" claim "$parser" --ttl 10m --json
fence=$(json "$out" claim.fence)
as_bot "$leaf" wait "$parser" --timeout 20s --json >"$work/wait.out" 2>"$work/wait.err" &
steered=$!
sleep 0.3
running "$steered" || fail "drip wait ended before there was news" "$(<"$work/wait.err")"
run 0 "an unfenced comment" drip note "$parser" "Please cover tabs too" --json
ok "the founder comments on a claimed issue without a fence"
note_seq=$(json "$out" seq)
until_true 5 stopped "$steered" || fail "drip wait $parser slept through the comment"
finish "$steered"
[ "$status" -eq 0 ] || fail "drip wait $parser: exit $status" "$(<"$work/wait.err")"
same "the comment wakes drip wait $parser" "$(json "$(<"$work/wait.out")" seq)" "$note_seq"
run 0 "inbox" as_bot "$leaf" inbox --json
same "the comment tops the bot's inbox" \
  "$(json "$out" items.0.node) $(json "$out" items.0.reasons) $(json "$out" items.0.snippet)" \
  "$parser [\"steering_note\"] Please cover tabs too"
check 4 "an unfenced proof@1 by the founder is refused" drip note "$parser" proof@1 "looks done"
check 4 "an unfenced proof@1 by the holder is refused" as_bot "$leaf" note "$parser" proof@1 "looks done"
check 4 "a proof@1 with a stale fence is refused" as_bot "$leaf" note "$parser" proof@1 "looks done" --fence "$((fence - 1))"
run 0 "show the claimed issue" drip show "$parser" --json
lacks "no refused proof@1 was recorded" "$out" "looks done"
check 0 "a proof@1 with the live fence is accepted" as_bot "$leaf" note "$parser" proof@1 "tests pass" --fence "$fence"

# ------------------------------------------------------------------------------------------------
section "6. A wrong flag, verb or stream"
# ------------------------------------------------------------------------------------------------

check 2 "drip note KEY -m x exits 2" drip note "$parser" -m x
has "and says what to type instead" "$err" 'drip note KEY "text"'
check 2 "drip cliam exits 2" drip cliam "$parser"
has "and suggests the closest command" "$err" "did you mean 'drip claim'?"
run 2 "drip frobnicate" drip frobnicate
lacks "a word like no command gets no suggestion" "$err" "did you mean"
check 3 "drip ls with a mistyped stream exits 3" drip ls E2F
has "and passes on the server's hint" "$err" $'\n'"hint: Did you mean stream 'E2E'?"
run 3 "ls --json-errors with a mistyped stream" drip ls E2F --json-errors
has "--json-errors keeps the hint" "$(json "$err" hint)" "Did you mean stream 'E2E'?"
same "--json-errors keeps the code" "$(json "$err" error.code)" not_found

# ------------------------------------------------------------------------------------------------
section "7. Redaction"
# ------------------------------------------------------------------------------------------------

secret=SECRET-$(python3 -c 'import secrets; print(secrets.token_hex(16))')
run 0 "a note with a secret" drip note "$outside" "the key is $secret, oops" --json
run 0 "show the secret" drip show "$outside" --json
hash=$(json "$out" blocks.-1.payload)
find_db_files
# Without this, finding nothing afterwards would prove nothing.
[ "$(occurrences "$secret" "${db_files[@]}")" -gt 0 ] || fail "the secret is not findable on disk before redaction"
ok "the secret is on disk before redaction"
check 0 "drip log --redact" drip log --redact "$hash" --reason "leaked key"
find_db_files
same "no byte of it is left in drip.db, drip.db-wal or drip.db-shm" "$(occurrences "$secret" "${db_files[@]}")" 0
run 0 "show the redacted note" drip show "$outside" --json
same "the note shows as redacted" "$(json "$out" blocks.-1.redacted)" true
lacks "the server no longer returns it" "$out" "$secret"
run 0 "log --verify" drip log --verify --json
same "drip log --verify stays ok" "$(json "$out" ok)" true

# ------------------------------------------------------------------------------------------------
section "8. Online backup"
# ------------------------------------------------------------------------------------------------

backup=$work/backup/copy.db
check 0 "drip backup beside the running server" drip backup "$backup" --db "$db"
check 4 "drip backup never replaces a file" drip backup "$backup" --db "$db"
chmod 444 "$backup"
sum=$(cksum <"$backup")
run 0 "live log --verify" drip log --verify --json
live=$out
run 0 "backup log --verify" drip log --verify --db "$backup" --json
for field in ok len head root; do
  same "the 0444 backup matches the live log: $field" "$(json "$out" "$field")" "$(json "$live" "$field")"
done
run 0 "live dag" drip dag E2E
live_dag=$out
run 0 "backup dag" drip dag E2E --db "$backup"
same "drip dag --db draws the same graph" "$out" "$live_dag"
same "nothing is created beside the backup" "$(ls -A "$work/backup")" copy.db
same "the backup is unchanged" "$(cksum <"$backup")" "$sum"
same "the backup holds no redacted secret" "$(occurrences "$secret" "$backup")" 0

# ------------------------------------------------------------------------------------------------
section "9. A plan from one file"
# ------------------------------------------------------------------------------------------------

log_length() { json "$(drip log --verify --json)" len; }

run 0 "a stream for the plan" drip stream PLAN "Planned"
# Children first, one level nested in another, and one link given from both ends.
cat >"$work/plan.json" <<'JSON'
{"stream": "PLAN", "nodes": [
  {"id": "test", "title": "Test it", "parent": "build", "needs": ["design"]},
  {"id": "build", "title": "Build it", "parent": "top", "labels": ["priority=1"]},
  {"id": "top", "title": "Ship it", "body": "Why we ship"},
  {"id": "design", "title": "Design it", "parent": "top", "blocks": ["test"]}]}
JSON
before=$(log_length)
check 0 "drip new --file --dry-run accepts the plan" drip new --file "$work/plan.json" --dry-run
has "and says what it would create" "$out" "would create 4 issues and 1 link in PLAN; nothing was written"
same "and writes no event" "$(log_length)" "$before"

cyclic_plan() {
  printf '%s' '{"stream": "PLAN", "nodes": [{"id": "a", "title": "A", "needs": ["b"]}, {"id": "b", "title": "B", "needs": ["a"]}]}' |
    drip new --file -
}
check 2 "a plan with a cycle is refused" cyclic_plan
has "and the refusal names the cycle" "$err" "has a cycle: "
same "and nothing of it is written" "$(log_length)" "$before"

plan_from_stdin() { drip new --file - --json <"$work/plan.json"; }
check 0 "drip new --file - creates the plan from stdin" plan_from_stdin
made=$out
same "parents come before children" "$(json "$made" created.0.id) $(json "$made" created.1.id) $(json "$made" created.2.id)" "top build test"
same "a link given from both ends is made once" "$(json "$made" edges)" '[{"from": "PLAN-4", "to": "PLAN-3", "kind": "blocks"}]'
run 0 "show the planned milestone" drip show PLAN-1 --json
same "the milestone has its body and children" \
  "$(json "$out" blocks.0.body) $(json "$out" node.children)" 'Why we ship ["PLAN-2", "PLAN-4"]'
run 0 "show the nested issue" drip show PLAN-3 --json
same "the nested issue has its parent and blocker" "$(json "$out" node.parent) $(json "$out" node.blocked_by)" 'PLAN-2 ["PLAN-4"]'

# ------------------------------------------------------------------------------------------------
section "10. A command under a lease"
# ------------------------------------------------------------------------------------------------

# As the founder, with a PATH for the command to use.
drip_run() { clean_drip PATH="$PATH" "$bin" run "$@"; }
# When the lease on issue KEY ends, or 0 when nobody holds it.
lease_end() {
  drip show "$1" --json |
    python3 -c 'import json, sys; c = json.load(sys.stdin)["node"]["claim"]; print(c["expires_at"] if c else 0)'
}

new "Long job" --stream E2E; job=$key
new "Quick job" --stream E2E; quick=$key
new "Failing job" --stream E2E; failing=$key
# It lasts longer than its lease, and the checks of the next section run meanwhile.
drip_run "$job" --ttl 4s -- sh -c 'echo "$DRIP_NODE $DRIP_FENCE"; sleep 5' >"$work/run.out" 2>"$work/run.err" &
job_run=$!
leased() { lease_first=$(lease_end "$job") && [ "$lease_first" -gt 0 ]; }
until_true 3 leased || fail "drip run did not claim $job" "$(<"$work/run.err")"
# A lease that ends later is one still held, so the command is still running then.
renewed() { lease_later=$(lease_end "$job") && [ "$lease_later" -gt "$lease_first" ]; }
until_true 6 renewed &
renewal=$!

check 0 "drip run --done --result exits 0 with its command" drip_run "$quick" --done --result "built fine" -- sh -c 'exit 0'
run 0 "show the quick job" drip show "$quick" --json
same "and marks the issue done, with the result" "$(json "$out" node.status) $(json "$out" node.claim) $(json "$out" blocks.-1.body)" "done null built fine"
new "Stdin result job" --stream E2E; stdin_job=$key
run_with_stdin_result() { printf 'stdin result\n' | drip_run "$stdin_job" --done --result - -- cat >"$work/stdin-child.out"; }
check 0 "drip run --done --result - consumes stdin before starting the command" run_with_stdin_result
[ ! -s "$work/stdin-child.out" ] || fail "the command got --result - on stdin"
run 0 "show the stdin result job" drip show "$stdin_job" --json
same "and records the stdin result without leaving a lease" "$(json "$out" node.status) $(json "$out" node.claim) $(json "$out" blocks.-1.body)" "done null stdin result"
check 23 "drip run --done exits with its command's failure" drip_run "$failing" --done -- sh -c 'exit 23'
run 0 "show the failing job" drip show "$failing" --json
same "and frees the issue without closing it" "$(json "$out" node.status) $(json "$out" node.claim)" "in-progress null"

new "Signalled job" --stream E2E; sig_job=$key
env -i DRIP_NO_REPO_CONFIG=1 HOME="$work/home" TMPDIR="$work/tmp" USER=founder PATH="$PATH" ${url:+DRIP_URL="$url"} \
  "$bin" run "$sig_job" -- sleep 30 >"$work/sig.out" 2>"$work/sig.err" &
sig_pid=$!
sig_leased() { [ "$(lease_end "$sig_job")" -gt 0 ]; }
until_true 3 sig_leased || fail "drip run did not claim $sig_job" "$(<"$work/sig.err")"
kill -TERM "$sig_pid"
finish "$sig_pid"
same "SIGTERM reaches the command and exits 143" "$status" 143
same "and frees the signalled issue's lease" "$(lease_end "$sig_job")" 0

new "Piped job" --stream E2E; pipe_job=$key
run_piped_cat() { printf 'in\n' | drip_run "$pipe_job" -- cat -; }
run 0 "piped stdin/stdout" run_piped_cat
same "drip run passes stdin and stdout through to the command" "$out" "in"
run_sigpipe() { sh -c 'env -i DRIP_NO_REPO_CONFIG=1 HOME="$1" TMPDIR="$2" USER=founder PATH="$3" DRIP_URL="$4" "$5" run "$6" -- yes | head -n 1 >/dev/null' sh "$work/home" "$work/tmp" "$PATH" "$url" "$bin" "$pipe_job"; }
check 0 "a closed pipe ends drip run cleanly" run_sigpipe
same "and frees the piped issue's lease" "$(lease_end "$pipe_job")" 0

# ------------------------------------------------------------------------------------------------
section "11. Reading on, and explaining access"
# ------------------------------------------------------------------------------------------------

run 0 "an older note" drip note PLAN-1 "old news" --json
old=$(json "$out" seq)
run 0 "a newer note" drip note PLAN-1 "fresh news" --json
fresh=$(json "$out" seq)
run 0 "show --after" drip show PLAN-1 --after "$old"
has "drip show --after shows the newer block" "$out" "fresh news"
lacks "and not the older one" "$out" "old news"
same "and ends with the next command" "${out##*$'\n'}" "next: drip show PLAN-1 --after $fresh"
run 0 "show --after the newest" drip show PLAN-1 --after "$fresh"
has "with nothing newer it says so" "$out" "(no new blocks after seq=$fresh)"
run 0 "show --after --json" drip show PLAN-1 --after "$old" --json
same "--json holds only the newer block" "$(json "$out" blocks.0.seq) $(json "$out" blocks.-1.seq)" "$fresh $fresh"
lacks "and no next line" "$out" "next:"
check 2 "a bad --after exits 2" drip show PLAN-1 --after soon
run 0 "log" drip log --after "$old"
has "drip log ends with the next command" "${out##*$'\n'}" "next: drip log --after "
run 0 "inbox" drip inbox
has "drip inbox ends with the next command" "${out##*$'\n'}" "next: drip inbox "

run 0 "whoami --check in scope" as_bot "$leaf" whoami --check "$parser"
has "drip whoami --check allows what is in scope" "$out" "access         allowed: read, write, claim (scope subtree:$milestone covers $parser)"
has "and names the bot's own lease" "$out" "held by you (fence=$fence)"
run 0 "whoami --check out of scope" as_bot "$leaf" whoami --check "$outside"
has "drip whoami --check denies what is out of scope" "$out" "access         denied: target $outside is outside scope subtree:$milestone"
denied=$out
run 0 "whoami --check a missing issue" as_bot "$leaf" whoami --check E2E-9999
same "a missing issue gets the same answer" "${out//E2E-9999/$outside}" "$denied"
run 0 "whoami --check --cap" drip whoami --check "$outside" --cap "$leaf_cap" --json
same "the founder can ask for the leaf's capability" "$(json "$out" check.cap) $(json "$out" check.in_scope)" "$leaf_cap false"
check 4 "the leaf cannot ask for a capability" as_bot "$leaf" whoami --check "$parser" --cap "$leaf_cap"
check 2 "--cap without --check exits 2" drip whoami --cap "$leaf_cap"

# ------------------------------------------------------------------------------------------------
section "12. The losing racer, and the long job's lease"
# ------------------------------------------------------------------------------------------------

finish "${racer_pids[$loser]}"
same "the second racer exits 5" "$status" 5
run 0 "show the raced issue" drip show "$raced" --json
same "the winner holds the only lease" "$(json "$out" node.claim.fence)" "$(json "$won" claim.fence)"

finish "$renewal"
[ "$status" -eq 0 ] || fail "the lease on $job was not renewed: it ended at $lease_first" "$(<"$work/run.err")"
ok "drip run renews its lease while the command runs"
until_true 10 stopped "$job_run" || fail "drip run outlived its command"
finish "$job_run"
same "drip run exits 0 after a command longer than its lease" "$status" 0
[ ! -s "$work/run.err" ] || fail "drip run complained" "$(<"$work/run.err")"
same "and releases the issue" "$(lease_end "$job")" 0
has "the command saw its issue in DRIP_NODE" "$(<"$work/run.out")" "$job "

# ------------------------------------------------------------------------------------------------
section "13. MCP, in both generations of the protocol"
# ------------------------------------------------------------------------------------------------

modern=2026-07-28
legacy=2025-11-25

# message VERSION ID METHOD PARAMS: one request as a line, where PARAMS is a JSON object. Since
# 2026-07-28 each request names its version; before that, `initialize` settles it.
message() {
  python3 -c '
import json, sys
version, id, method, params = sys.argv[1:]
params = json.loads(params)
if version == "2026-07-28":
    prefix = "io.modelcontextprotocol/"
    params["_meta"] = {prefix + "protocolVersion": version, prefix + "clientCapabilities": {},
                       prefix + "clientInfo": {"name": "verify-drip", "version": "1"}}
print(json.dumps({"jsonrpc": "2.0", "id": int(id), "method": method, "params": params}))' "$@"
}

initialize() {
  message none 0 initialize '{"protocolVersion": "'"$1"'", "capabilities": {}, "clientInfo": {"name": "verify-drip", "version": "1"}}'
  printf '{"jsonrpc":"2.0","method":"notifications/initialized"}\n'
}

# mcp VERSION TOKEN METHOD PARAMS: asks a fresh `drip mcp` one thing; the whole answer goes into $out.
mcp() {
  local version=$1 token=$2
  {
    if [ "$version" != "$modern" ]; then initialize "$version"; fi
    message "$version" 1 "$3" "$4"
  } >"$work/mcp.in"
  mcp_session() { as_bot "$token" mcp <"$work/mcp.in"; }
  run 0 "drip mcp $3 ($version)" mcp_session
  out=${out##*$'\n'}
}

# tool VERSION TOKEN NAME ARGUMENTS: calls a tool that must succeed; its structured answer goes into $out.
tool() {
  mcp "$1" "$2" tools/call '{"name": "'"$3"'", "arguments": '"$4"'}'
  case "$out" in
    *'"isError":false'*) out=$(json "$out" result.structuredContent) ;;
    *) fail "$3 ($1) was refused" "$out" ;;
  esac
}

# The names in the answer to tools/list, on one line.
tool_names() { json "$out" result.tools | python3 -c 'import json, sys; print(*(t["name"] for t in json.load(sys.stdin)))'; }

mcp "$modern" "$root" server/discover '{}'
same "MCP $modern: server/discover needs no handshake" "$(json "$out" result.supportedVersions.0) $(json "$out" result.resultType)" "$modern complete"
versions=$(json "$out" result.supportedVersions)
for version in 2025-11-25 2025-06-18 2025-03-26; do
  has "server/discover also names $version" "$versions" "\"$version\""
  initialize "$version" >"$work/mcp.in"
  hello() { as_bot "$leaf" mcp <"$work/mcp.in"; }
  run 0 "initialize $version" hello
  same "MCP $version: initialize agrees on the version, and the notification gets no answer" "$(json "$out" result.protocolVersion)" "$version"
done
message none 1 tools/list '{}' >"$work/mcp.in"
run 0 "a request without a version" hello
same "a request before initialize that names no version is refused" "$(json "$out" error.code)" -32602
message "$modern" 1 tools/list '{}' | sed "s/$modern/1999-01-01/" >"$work/mcp.in"
run 0 "a request for an unknown version" hello
same "an unknown version is refused, with those that would do" "$(json "$out" error.code) $(json "$out" error.data.supported)" "-32022 $versions"

mcp "$modern" "$root" tools/list '{}'
all_tools=$(tool_names)
has "tools/list offers a founder drip_spawn" " $all_tools " " drip_spawn "
same "and at most eight tools in all" "$(wc -w <<<"$all_tools" | tr -d " ")" 8
lacks "no tool decides a gate" "$all_tools" approve
for version in "$modern" "$legacy"; do
  mcp "$version" "$leaf" tools/list '{}'
  leaf_tools=$(tool_names)
  has "MCP $version: tools/list offers a leaf bot drip_claim" " $leaf_tools " " drip_claim "
  lacks "MCP $version: but not drip_spawn" "$leaf_tools" drip_spawn

  new "Work over MCP $version" --parent "$milestone" --label "mcp=$version"; mcp_job=$key
  tool "$version" "$leaf" drip_query '{"mode": "status"}'
  same "MCP $version: drip_query says it is the leaf bot" "$(json "$out" you.is_bot) $(json "$out" you.cap)" "true $leaf_cap"
  tool "$version" "$leaf" drip_claim '{"action": "claim_ready", "under": "'"$milestone"'", "labels": ["mcp='"$version"'"]}'
  same "MCP $version: drip_claim takes the ready issue" "$(json "$out" key)" "$mcp_job"
  mcp_fence=$(json "$out" fence)
  mcp "$version" "$leaf" tools/call '{"name": "drip_edit", "arguments": {"key": "'"$mcp_job"'", "status": "done", "fence": '"$((mcp_fence - 1))"'}}'
  same "MCP $version: a stale fence is refused as a result" "$(json "$out" result.isError)" true
  tool "$version" "$leaf" drip_note '{"key": "'"$mcp_job"'", "fence": '"$mcp_fence"', "schema": "proof@1", "body": "Done over MCP: true, exit 0"}'
  tool "$version" "$leaf" drip_edit '{"key": "'"$mcp_job"'", "status": "done", "fence": '"$mcp_fence"'}'
  run 0 "show the MCP issue" drip show "$mcp_job" --json
  same "MCP $version: proof and completion are recorded" \
    "$(json "$out" node.status) $(json "$out" node.claim) $(json "$out" blocks.-1.schema)" "done null proof@1"
  mcp "$version" "$leaf" tools/call '{"name": "drip_query", "arguments": {"mode": "show", "key": "'"$outside"'"}}'
  same "MCP $version: an issue out of scope is refused as a result" "$(json "$out" result.isError)" true
done

tool "$modern" "$root" drip_spawn '{"action": "spawn", "handle": "mcp-worker", "under": "'"$milestone"'"}'
lacks "drip_spawn never shows the token" "$out" "drip_"
worker_cap=$(json "$out" cap)
worker_profile=$(json "$out" mcp.args.-1)
run 0 "whoami with the worker's profile" drip --profile "$worker_profile" whoami --json
same "the profile it names is the worker's" "$(json "$out" cap) $(json "$out" scope)" "$worker_cap subtree:$milestone"
tool "$legacy" "$root" drip_spawn '{"action": "revoke", "cap": "'"$worker_cap"'"}'
same "drip_spawn with action revoke removes the profile" "$(json "$out" profiles_removed)" "[\"$worker_profile\"]"

# ------------------------------------------------------------------------------------------------
section "14. Gates and the control room"
# ------------------------------------------------------------------------------------------------

# request METHOD PATH TOKEN [BODY]: the status goes into $code and the body into $out.
request() {
  local method=$1 path=$2 token=$3
  shift 3
  code=$(curl -sS --max-time 10 -X "$method" -H "Authorization: Bearer $token" -H "Content-Type: application/json" \
    ${1:+--data-binary "$1"} -o "$work/reply" -w '%{http_code}' "$url$path") || fail "$method $path"
  out=$(<"$work/reply")
}

# gate_stands GATE WANT: the CLI, HTTP and both MCP generations must all say that GATE stands as WANT.
gate_stands() {
  local gate=$1 want=$2 version
  request GET "/api/v1/gates/$gate/check" "$leaf"
  if [ "$want" = approved ]; then
    same "HTTP: the approval of $gate stands" "$code $(json "$out" ok)" "200 true"
    check 0 "CLI: drip gate $gate --check exits 0" as_bot "$leaf" gate "$gate" --check
  else
    same "HTTP: $gate is not approved: $want" "$code $(json "$out" error.code)" "409 $want"
    check 4 "CLI: drip gate $gate --check exits 4" as_bot "$leaf" gate "$gate" --check
  fi
  for version in "$modern" "$legacy"; do
    tool "$version" "$leaf" drip_gate '{"action": "check", "key": "'"$gate"'"}'
    same "MCP $version: drip_gate agrees" "$(json "$out" standing)" "$want"
  done
}

# needs_you: how many issues the control room says need the founder.
needs_you() {
  request GET "/control?count=1" "$root"
  [ "$code" = 200 ] || fail "GET /control?count=1: $code" "$out"
  needs=$(json "$out" needs)
}

ready_now() {
  run 0 "show $1" drip show "$1" --json
  json "$out" node.ready
}

needs_you
needs_before=$needs
new "Drop the old table" --parent "$milestone"; risky=$key
run 0 "spawn a bot that may ask" drip spawn asker --under "$milestone" --rights read,write,claim,spawn_issue --json
asker=$(json "$out" token)
for version in "$modern" "$legacy"; do
  tool "$version" "$asker" drip_create '{"title": "Drop it? ('"$version"')", "body": "Unread for **30** days", "labels": ["kind=gate"], "parent": "'"$milestone"'", "blocks": ["'"$risky"'"]}'
  same "MCP $version: a bot asks for approval" "$(json "$out" links.0.to)" "$risky"
  if [ "$version" = "$modern" ]; then gate=$(json "$out" created.0.key); else second_gate=$(json "$out" created.0.key); fi
done
same "the issue waits for its gates" "$(ready_now "$risky")" false
gate_stands "$gate" gate_pending
run 0 "drip gate" drip gate E2E
has "drip gate lists the gate" "$out" "$gate  ["
request GET "/api/v1/gates?stream=E2E" "$leaf"
has "GET /api/v1/gates lists it too" "$out" "\"key\":\"$gate\""

page /control control
has "/control shows the gate to the founder" "$out" "/n/$gate"
needs_you
same "and counts both gates" "$needs" "$((needs_before + 2))"
run 0 "spawn a bot elsewhere" drip spawn elsewhere --under "$outside" --json
elsewhere=$(json "$out" token)
request GET /control "$elsewhere"
same "/control answers a scoped bot" "$code" 200
lacks "but shows it no gate out of its scope" "$out" "$gate"
request GET "/control?at=1" "$root"
same "/control does not pass the present off as the past" "$code" 501

subject_of() {
  run 0 "drip gate $1" drip gate "$1" --json
  json "$out" gate.subject_seq
}
subject=$(subject_of "$gate")
check 4 "CLI: a bot cannot approve" as_bot "$leaf" gate "$gate" --approve --expected-seq "$subject"
check 4 "CLI: nor close the gate as an issue" as_bot "$leaf" edit "$gate" --status done
request POST "/api/v1/gates/$gate/decide" "$leaf" '{"approve": true, "subject_seq": '"$subject"'}'
same "HTTP: a bot cannot approve" "$code" 403
request POST "/api/v1/gates/$gate/decide" "$root" '{"approve": true}'
same "HTTP: an approval that names no version is refused" "$code" 400
check 0 "new evidence arrives" drip note "$gate" finding@1 "A report still reads it"
request POST "/api/v1/gates/$gate/decide" "$root" '{"approve": true, "subject_seq": '"$subject"'}'
same "HTTP: an approval of the older version is refused" "$code $(json "$out" error.code)" "409 gate_changed"
check 4 "CLI: and so it is there" drip gate "$gate" --approve --expected-seq "$subject"
gate_stands "$gate" gate_pending

run 0 "log --verify" drip log --verify --json
before_approval=$(($(json "$out" len) - 1))
check 0 "CLI: the founder approves what is there now" drip gate "$gate" --approve --expected-seq "$(subject_of "$gate")" --comment "Checked"
gate_stands "$gate" approved
same "one approval of two does not free the issue" "$(ready_now "$risky")" false
second_subject=$(subject_of "$second_gate")
request POST "/api/v1/gates/$second_gate/decide" "$root" '{"approve": false, "subject_seq": '"$second_subject"', "comment": "Not yet"}'
same "HTTP: the founder rejects the second gate" "$code $(json "$out" approved)" "200 false"
gate_stands "$second_gate" gate_rejected
same "a rejected gate goes on blocking" "$(ready_now "$risky")" false
request POST "/api/v1/gates/$second_gate/decide" "$root" '{"approve": true, "subject_seq": '"$(subject_of "$second_gate")"'}'
same "HTTP: the founder approves it after all" "$code $(json "$out" approved)" "200 true"
gate_stands "$second_gate" approved
same "with both approved, the issue is ready" "$(ready_now "$risky")" true
needs_you
same "and the control room is as it was" "$needs" "$needs_before"

# ------------------------------------------------------------------------------------------------
section "15. The pulse"
# ------------------------------------------------------------------------------------------------

# listen NAME TOKEN [CURL OPTIONS]: a pulse stream into $work/NAME.sse, by process $listener.
listen() {
  local name=$1 token=$2
  shift 2
  curl -sSN --max-time 60 -H "Authorization: Bearer $token" "$@" "$url/pulse/stream" >"$work/$name.sse" 2>/dev/null &
  listener=$!
  until_true 5 grep -q '^event: snapshot' "$work/$name.sse" || fail "the pulse stream sent no snapshot" "$(<"$work/$name.sse")"
}
heard() { grep -qx "id: $2" "$work/$1.sse"; }

request GET /api/v1/pulse "$root"
same "GET /api/v1/pulse answers" "$code" 200
pulse=$out
run 0 "log --verify" drip log --verify --json
same "its cursor is the newest event" "$(json "$pulse" cursor)" "$(($(json "$out" len) - 1))"
has "it lists what is ready" "$(json "$pulse" ready)" "\"$risky\""
has "and who holds what" "$(json "$pulse" leases)" "\"node\": \"$raced\""
lacks "and holds no token" "$pulse" "drip_"

listen first "$root"
ok "/pulse/stream opens with a snapshot"
run 0 "a claim" drip claim "$risky" --json
claimed_seq=$(json "$out" claim.fence)
until_true 5 heard first "$claimed_seq" || fail "the pulse missed the claim" "$(<"$work/first.sse")"
has "a claim is on the stream as it happens" "$(<"$work/first.sse")" '"state":"acquired"'
kill -TERM "$listener"
finish "$listener"
run 0 "a completion while nobody listens" drip done "$risky" --fence "$claimed_seq" --json
missed=$(json "$out" seq)
listen second "$root" -H "Last-Event-ID: $claimed_seq"
until_true 5 heard second "$missed" || fail "the resumed pulse missed event $missed" "$(<"$work/second.sse")"
ok "a stream that was cut resumes with what it missed"
if heard second "$claimed_seq"; then fail "the resumed pulse repeated event $claimed_seq"; fi
ok "and repeats nothing"
kill -TERM "$listener"
finish "$listener"

run 0 "spawn a listener" drip spawn listener --under "$milestone" --json
listener_token=$(json "$out" token)
listener_cap=$(json "$out" cap)
listen third "$listener_token"
run 0 "a note out of its scope" drip note "$outside" "not for the listener" --json
unseen=$(json "$out" seq)
run 0 "a note in its scope" drip note "$milestone" "for the listener" --json
until_true 5 heard third "$(json "$out" seq)" || fail "the scoped pulse missed a note" "$(<"$work/third.sse")"
if heard third "$unseen"; then fail "the scoped pulse shows event $unseen, which is out of scope"; fi
ok "a scoped bot hears what is in its scope, and nothing else"
run 0 "revoke the listener" drip revoke "$listener_cap"
until_true 5 stopped "$listener" || fail "the pulse stream outlived the revocation"
finish "$listener"
has "revoking the bot ends its stream" "$(<"$work/third.sse")" "event: refused"

# ------------------------------------------------------------------------------------------------
section "16. Replay"
# ------------------------------------------------------------------------------------------------

request GET "/api/v1/replay?at=$before_approval&stream=E2E" "$root"
same "GET /api/v1/replay?at=$before_approval answers for that event" "$code $(json "$out" seq) $(json "$out" root_ok)" "200 $before_approval true"
# status_then KEY: its status in the graph of $out.
status_then() {
  json "$out" dag.nodes |
    python3 -c 'import json, sys; print(*(n["status"] for n in json.load(sys.stdin) if n["key"] == sys.argv[1]))' "$1"
}
same "before the approval, the gate was open" "$(status_then "$gate")" backlog
request GET "/api/v1/replay?at=$missed&stream=E2E" "$root"
same "and later it was closed" "$(status_then "$gate")" done
page "/s/E2E/dag?at=$before_approval" dag-replay
has "/s/E2E/dag?at=$before_approval draws that moment" "$out" "data-scrub"
lacks "and does not follow the present" "$out" "data-live-seq="
request GET "/api/v1/replay?marks=20" "$root"
same "?marks=20 gives at most 20 ticks" "$code $(json "$out" marks | python3 -c 'import json, sys; print(len(json.load(sys.stdin)) <= 20)')" "200 True"

run 0 "log --verify" drip log --verify --json
length=$(json "$out" len)
newest_root=$(json "$out" root)
request GET "/api/v1/replay?at=$length" "$root"
same "an event that has not happened is not found" "$code" 404

# Every event, against the root that the log itself gives for it.
replay_all() {
  VERIFY_TOKEN=$root python3 - "$url" "$length" <<'PY'
import json, os, sys, urllib.request

url, length = sys.argv[1], int(sys.argv[2])

def get(path):
    request = urllib.request.Request(url + path, headers={"Authorization": "Bearer " + os.environ["VERIFY_TOKEN"]})
    with urllib.request.urlopen(request, timeout=10) as answer:
        return json.load(answer)

events, after = [], ""
while len(events) < length:
    page = get("/api/v1/events" + after)
    if not page["events"]:
        break
    events += page["events"]
    after = f"?after={page['next_after']}"
if [e["seq"] for e in events] != list(range(length)):
    sys.exit(f"the log lists {len(events)} events, not {length}")
for event in events:
    past = get(f"/api/v1/replay?at={event['seq']}")
    if not past["root_ok"] or (past["seq"], past["root"]) != (event["seq"], event["root"]):
        sys.exit(f"event {event['seq']}: the replay does not have its root")
print(events[-1]["root"])
PY
}
check 0 "all $length events replay to the root the log gives" replay_all
same "and the last root is the one drip log --verify reaches" "$out" "$newest_root"

# ------------------------------------------------------------------------------------------------
section "17. Permissions in chat"
# ------------------------------------------------------------------------------------------------

new "Ask before pushing" --parent "$milestone"; asking=$key
run 0 "spawn a worker" drip spawn hooked --under "$asking" --depth 0 --rights read,write,claim --json
hooked=$(json "$out" token)
hooked_cap=$(json "$out" cap)
run 0 "the worker starts a thread" as_bot "$hooked" chat say e2e "Started claude worker on $asking" --issue "$asking" --json
thread=$(json "$out" id)
same "a worker starts a thread about its issue" "$(json "$out" issue_key)" "$asking"
check 4 "but none about nothing in particular" as_bot "$hooked" chat say e2e "hello"

# hook EVENT SECONDS: runs the hook for EVENT in the background, as the worker. Its output goes to $work/hook.out.
hook() {
  printf '{"session_id":"s","hook_event_name":"%s","cwd":"/work","tool_name":"Bash","tool_input":{"command":"git push","description":"Publish"},"permission_suggestions":[]}' "$1" >"$work/hook.in"
  env -i DRIP_NO_REPO_CONFIG=1 HOME="$work/home" TMPDIR="$work/tmp" DRIP_URL="$url" DRIP_TOKEN="$hooked" \
    "$bin" permit --hook --channel e2e --issue "$asking" --thread "$thread" --timeout "$2" <"$work/hook.in" >"$work/hook.out" 2>"$work/hook.err" &
  hook_pid=$!
}
asked_now() {
  drip permit ls --channel e2e --thread "$thread" --json >"$work/asked" 2>/dev/null && [ "$(json "$(<"$work/asked")" 0.status 2>/dev/null)" = pending ]
}
# answered NAME WANT: the hook ends with status 0 and prints WANT.
answered() {
  finish "$hook_pid"
  same "$1" "$status $(<"$work/hook.out")" "0 $2"
}
for event in PermissionRequest PreToolUse; do
  for decision in allow-once allow-session deny; do
    hook "$event" 30
    until_true 10 asked_now || fail "$event: no request arrived" "$(<"$work/hook.err")"
    asked=$(<"$work/asked")
    same "$event: the founder sees the command and why" "$(json "$asked" 0.command) $(json "$asked" 0.reason) $(json "$asked" 0.issue_key)" "git push Publish $asking"
    run 0 "decide" drip permit decide "$(json "$asked" 0.id)" "--$decision" --note "as said"
    case "$event $decision" in
      "PermissionRequest deny") want='"decision":{"behavior":"deny","message":"as said"}' ;;
      "PermissionRequest "*) want='"decision":{"behavior":"allow"}' ;;
      "PreToolUse deny") want='"permissionDecision":"deny","permissionDecisionReason":"as said"' ;;
      *) want='"permissionDecision":"allow","permissionDecisionReason":"as said"' ;;
    esac
    answered "$event: --$decision reaches the hook" '{"hookSpecificOutput":{"hookEventName":"'"$event"'",'"$want"'}}'
  done
done
hook PermissionRequest 1
answered "nobody answering is a denial" '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Permission timed out: nobody answered in drip chat"}}}'
hook PermissionRequest 30
until_true 10 asked_now || fail "no request arrived" "$(<"$work/hook.err")"
run 0 "revoke the worker" drip revoke "$hooked_cap"
finish "$hook_pid"
same "a worker revoked while it waits is denied" "$status $(json "$(<"$work/hook.out")" hookSpecificOutput.decision.behavior)" "0 deny"
has "and told why" "$(<"$work/hook.out")" "drip lost the permission request while waiting: "
hook PermissionRequest 30
finish "$hook_pid"
same "a request that cannot be posted is left to Claude Code" "$status $(<"$work/hook.out")" "1 "
hook PreToolUse 30
finish "$hook_pid"
same "but before a tool call it is denied" "$status $(json "$(<"$work/hook.out")" hookSpecificOutput.permissionDecision)" "0 deny"

# ------------------------------------------------------------------------------------------------
section "18. Shutdown"
# ------------------------------------------------------------------------------------------------

# A browser signs in, to come back in the next section.
sessions=$db.sessions.json
signin() { curl -fsS --max-time 10 -c "$work/jar" -o /dev/null --data-urlencode "token=$root" "$url/session"; }
run 0 "sign in" signin
same "the sessions file has mode 0600" "$(mode_of "$sessions")" 600
session=$(json "$(<"$sessions")" sessions.0.id)
same "the browser got that session" "$(awk '$6 == "drip_session" { print $7 }' "$work/jar")" "$session"
check 0 "a backup with someone signed in" drip backup "$work/backup/signed-in.db" --db "$db"
same "the backup holds neither the session nor its token" \
  "$(occurrences "$session" "$work/backup/signed-in.db") $(occurrences "$root" "$work/backup/signed-in.db")" "0 0"

run 0 "a last write" drip note "$outside" "last words"
[ -s "$db-wal" ] || fail "the WAL is empty before shutdown, so this would prove nothing"
run 0 "log --verify" drip log --verify --json
live=$out
kill -TERM "$server"
until_true 15 stopped "$server" || fail "drip up still runs 15 s after SIGTERM"
finish "$server"
server=
same "drip up exits 0 on SIGTERM" "$status" 0
# SQLite deletes an emptied WAL when the last connection closes.
if [ -s "$db-wal" ]; then fail "drip.db-wal still holds $(wc -c <"$db-wal") bytes"; fi
ok "drip.db-wal holds 0 bytes"
run 0 "log --verify --db" drip log --verify --db "$db" --json
same "drip.db alone holds the whole log" "$out" "$live"
find_db_files
same "the secret did not come back" "$(occurrences "$secret" "${db_files[@]}")" 0
check 1 "drip health exits 1 once the server is gone" drip health

# ------------------------------------------------------------------------------------------------
section "18. A restart keeps browsers signed in"
# ------------------------------------------------------------------------------------------------

env -i DRIP_NO_REPO_CONFIG=1 HOME="$work/home" TMPDIR="$work/tmp" USER=founder \
  "$bin" up --host 127.0.0.1 --port 0 --db "$db" >"$work/up.log" 2>&1 &
server=$!
until_true 15 listening || fail "drip up: not listening again after 15 s"
running "$server" || fail "drip up: it exited on its second start"
url=$(sed -n 's/^drip: listening on \(http:[^ ]*\)$/\1/p' "$work/up.log")
# as_browser CURL_ARGUMENTS...: with the cookie of the last section. Prints the status.
as_browser() { curl -sS --max-time 10 -b "$work/jar" -o "$work/page.html" -w '%{http_code}' "$@"; }
same "the old cookie still opens the workspace" "$(as_browser "$url/s")" 200
csrf=$(grep -oE 'name="_csrf"[^>]*' "$work/page.html" | head -n 1 | sed 's/.*value="\([^"]*\)".*/\1/')
same "and signs out" "$(as_browser --data-urlencode "_csrf=$csrf" "$url/session/end")" 303
same "the sessions file no longer holds the session" "$(occurrences "$session" "$sessions")" 0
same "the cookie opens nothing any more" "$(as_browser "$url/s")" 303
kill -TERM "$server"
until_true 15 stopped "$server" || fail "drip up still runs 15 s after SIGTERM"
finish "$server"
server=
same "the second run exits 0 on SIGTERM" "$status" 0

printf '\nAll %d checks passed.\n' "$passed"
