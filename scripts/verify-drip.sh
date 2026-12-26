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
  --pages DIR   Also save the web pages it rendered into DIR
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

# Runs drip with nothing inherited: no DRIP_* variable, no XDG directory, not even PATH.
clean_drip() { env -i HOME="$work/home" TMPDIR="$work/tmp" USER=founder ${url:+DRIP_URL="$url"} "$@"; }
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

hide_tokens() { sed -E 's/drip_[A-Za-z0-9_-]{8,}/drip_(hidden)/g'; }

fail() {
  {
    printf '  FAIL  %s\n' "$1"
    if [ $# -gt 1 ]; then printf '%s\n' "$2" | sed 's/^/        /'; fi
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
  if [ -n "$pages" ]; then cp -- "$work/page.html" "$pages/$2.html"; fi
  out=$(<"$work/page.html")
}

# ------------------------------------------------------------------------------------------------
section "1. Start, sign in"
# ------------------------------------------------------------------------------------------------

# Not through a function, so that $! is the server itself. Port 0 is any free port.
env -i HOME="$work/home" TMPDIR="$work/tmp" USER=founder \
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
    drip new "First release" --milestone --body - --json
}
run 0 "new --milestone --body -" milestone_from_stdin
milestone=$(json "$out" node)
run 0 "show the milestone" drip show "$milestone" --json
same "drip new --milestone sets kind=milestone" "$(json "$out" node.labels.kind)" milestone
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
has "drip dag --milestones sums up the milestone" "$out" "$milestone First release [backlog] [MILESTONE] (+2: 0/2 done, 1 ready)"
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
has "/n/$parser subscribes to the event stream" "$out" "new EventSource('/log/stream'"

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
  {"id": "top", "title": "Ship it", "milestone": true, "body": "Why we ship"},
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
same "the milestone has its label, body and children" \
  "$(json "$out" node.labels.kind) $(json "$out" blocks.0.body) $(json "$out" node.children)" 'milestone Why we ship ["PLAN-2", "PLAN-4"]'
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
same "and frees the issue without closing it" "$(json "$out" node.status) $(json "$out" node.claim)" "backlog null"

new "Signalled job" --stream E2E; sig_job=$key
env -i HOME="$work/home" TMPDIR="$work/tmp" USER=founder PATH="$PATH" ${url:+DRIP_URL="$url"} \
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
run_sigpipe() { sh -c 'env -i HOME="$1" TMPDIR="$2" USER=founder PATH="$3" DRIP_URL="$4" "$5" run "$6" -- yes | head -n 1 >/dev/null' sh "$work/home" "$work/tmp" "$PATH" "$url" "$bin" "$pipe_job"; }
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
section "13. Shutdown"
# ------------------------------------------------------------------------------------------------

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

printf '\nAll %d checks passed.\n' "$passed"
