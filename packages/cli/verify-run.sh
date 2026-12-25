#!/usr/bin/env bash
#
# Checks 'drip run' and 'drip new --file' in a compiled binary against a real server, in a temporary
# HOME and on a free port. Leases of 4 seconds are renewed for real; the scenarios run side by side,
# so it all takes about 10 seconds.
#
#   packages/cli/verify-run.sh ./drip

set -euo pipefail

[ $# -eq 1 ] && [ -x "$1" ] || { echo "usage: verify-run.sh DRIP_BINARY" >&2; exit 2; }
bin=$(realpath -- "$1")
work=$(mktemp -d "${TMPDIR:-/tmp}/verify-run.XXXXXX")
server=
cleanup() {
  local status=$?
  trap - EXIT
  if [ -n "$server" ]; then kill -TERM "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi
  rm -rf -- "$work"
  exit "$status"
}
trap cleanup EXIT
cd -- "$work"

port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
clean=(env -i "HOME=$work" "PATH=$PATH" USER=founder)
"${clean[@]}" "$bin" up --db "$work/w.db" --port "$port" >up.log 2>&1 &
server=$!
for _ in {1..100}; do
  "${clean[@]}" "$bin" health --url "http://127.0.0.1:$port" >/dev/null 2>&1 && break
  sleep 0.1
done
token=$(grep -oE 'drip_[A-Za-z0-9_-]{20,}' up.log | head -n 1)
drip() { "${clean[@]}" "DRIP_URL=http://127.0.0.1:$port" "DRIP_TOKEN=$token" "$bin" "$@"; }

fail() { echo "FAIL  $1" >&2; exit 1; }
# field KEY EXPRESSION: a Python expression over the issue's node document, n.
field() { drip show "$1" --json | python3 -c "import json, sys; n = json.load(sys.stdin)['node']; print($2)"; }
expires() { field "$1" "n['claim']['expires_at'] if n['claim'] else 0"; }
# run STATUS COMMAND...: the command must exit with STATUS.
run() {
  local want=$1 got=0
  shift
  "$@" || got=$?
  [ "$got" -eq "$want" ] || fail "exit $got, not $want: $*"
}

drip stream RUN Runs >/dev/null
printf '%s' '{"stream": "RUN", "nodes": [
  {"id": "c", "title": "Child", "parent": "m", "needs": ["b"]},
  {"id": "m", "title": "Top", "milestone": true, "body": "why"},
  {"id": "b", "title": "Blocker", "parent": "m", "blocks": ["c"]}]}' >plan.json
drip new --file plan.json --dry-run >dry.txt
[ "$(drip ls RUN)" = "" ] || fail "a dry run wrote something"
drip new --file - --json <plan.json >made.json
python3 - <<'PY' || fail "the plan was not carried out: $(cat made.json)"
import json
d = json.load(open("made.json"))
assert [(c["id"], c["key"]) for c in d["created"]] == [("m", "RUN-1"), ("c", "RUN-2"), ("b", "RUN-3")]
assert d["edges"] == [{"from": "RUN-3", "to": "RUN-2", "kind": "blocks"}]
PY
run 2 drip new Title --file plan.json 2>/dev/null
echo "ok    a plan from a file and from stdin"

for t in renewed failing done signal pipe; do drip new "$t" --stream RUN >/dev/null; done

renewed() {
  drip run RUN-4 --ttl 4s -- sh -c 'echo "$DRIP_NODE $DRIP_FENCE"; sleep 5; exit 0' >renewed.txt &
  local pid=$! first second
  sleep 1
  first=$(expires RUN-4)
  sleep 3.4
  second=$(expires RUN-4)
  run 0 wait "$pid"
  [ "$first" -gt 0 ] && [ "$second" -gt "$first" ] || fail "the lease was not renewed: $first, then $second"
  [ "$(expires RUN-4)" = 0 ] || fail "the lease was not released"
  grep -qE '^RUN-4 [0-9]+$' renewed.txt || fail "the command did not see its lease"
  echo "ok    the lease went from $first to $second while the command ran, then ended"
}
failing() {
  run 23 drip run RUN-5 --ttl 4s --done -- sh -c 'sleep 5; exit 23'
  [ "$(field RUN-5 "n['status'], n['claim']")" = "backlog None" ] || fail "a failed command left its issue $(field RUN-5 n)"
  echo "ok    a failure keeps its exit status and frees the issue"
}
completed() {
  echo "all good" | drip run RUN-6 --ttl 4s --done --result - -- sh -c 'sleep 5; cat' >completed.txt
  [ "$(field RUN-6 "n['status'], n['claim']")" = "done None" ] || fail "the issue is not done"
  drip show RUN-6 | grep -q 'all good' || fail "the result was not recorded"
  [ ! -s completed.txt ] || fail "the command got the result on stdin"
  echo "ok    --done marks it done, with its result"
}
signalled() {
  # Not through the function, so that $! is drip itself.
  "${clean[@]}" "DRIP_URL=http://127.0.0.1:$port" "DRIP_TOKEN=$token" "$bin" run RUN-7 -- sleep 30 &
  local pid=$!
  sleep 1
  kill -TERM "$pid"
  run 143 wait "$pid"
  [ "$(expires RUN-7)" = 0 ] || fail "a signal left the lease behind"
  echo "ok    SIGTERM reaches the command and frees the issue"
}
piped() {
  [ "$(echo in | drip run RUN-8 -- cat -)" = in ] || fail "stdin or stdout is not the command's"
  # A closed pipe ends the command, as it would without drip.
  run 0 sh -c 'env -i "$@" run RUN-8 -- yes | head -n 1 >/dev/null' sh "HOME=$work" "PATH=$PATH" "DRIP_URL=http://127.0.0.1:$port" "DRIP_TOKEN=$token" "$bin"
  [ "$(expires RUN-8)" = 0 ] || fail "a closed pipe left the lease behind"
  echo "ok    streams are the command's own"
}

jobs=()
for scenario in renewed failing completed signalled piped; do
  "$scenario" &
  jobs+=($!)
done
bad=0
for j in "${jobs[@]}"; do wait "$j" || bad=1; done
exit "$bad"
