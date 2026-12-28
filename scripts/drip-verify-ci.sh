#!/usr/bin/env bash
#
# Deterministic Right.Verify-only CI / local test verifier bot for drip.
#
# Polls open `in-review` `verify=N` issues awaiting verification by this principal at their current
# `subject_seq`, runs a deterministic shell command (`--cmd`), and records `--pass` or `--fail`
# with `--expected-seq` and a stable `--idem` key.
#
# Zero vendor lock-in: requires only `drip`, `bash`, and `python3`.

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/drip-verify-ci.sh --cmd CMD [OPTIONS]

Run a deterministic verification command against open `in-review` `verify=N` drip issues
and record PASS/FAIL verdicts using a Right.Verify capability.

Required:
  --cmd CMD           Deterministic verification command run via `bash -lc CMD` with
                      DRIP_NODE, DRIP_SUBJECT_SEQ, and DRIP_VERIFY_TITLE exported

Options:
  --bin PATH          Path to drip binary (default: $DRIP_BIN or `drip`)
  --profile NAME      Drip profile name (else uses $DRIP_TOKEN / $DRIP_URL / default profile)
  --url URL           Drip server URL override
  --stream STREAM     Optional stream filter
  --under KEY         Optional subtree root issue filter
  --once              Check all eligible issues once and exit 0 (default)
  --watch             Continuously watch for new work via `drip wait --inbox`
  --interval SEC      Wait timeout / poll interval in seconds for --watch (default: 30)
  --dry-run           Run --cmd and print the verdict that would be recorded without writing
  -h, --help          Show this help
USAGE
}

die() {
  printf 'drip-verify-ci: %s\n' "$1" >&2
  exit 2
}

log() {
  printf '[drip-verify-ci] %s\n' "$1" >&2
}

drip_bin=${DRIP_BIN:-drip}
profile=
url=
stream=
under=
cmd=
mode=once
interval=30
dry_run=0

while [ $# -gt 0 ]; do
  case "$1" in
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
    --stream)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--stream needs a value"
      stream=$2; shift 2 ;;
    --stream=?*) stream=${1#*=}; shift ;;
    --under)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--under needs a value"
      under=$2; shift 2 ;;
    --under=?*) under=${1#*=}; shift ;;
    --cmd)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--cmd needs a value"
      cmd=$2; shift 2 ;;
    --cmd=?*) cmd=${1#*=}; shift ;;
    --once) mode=once; shift ;;
    --watch) mode=watch; shift ;;
    --interval)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--interval needs a value"
      interval=$2; shift 2 ;;
    --interval=?*) interval=${1#*=}; shift ;;
    --dry-run) dry_run=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown argument '$1'; see --help" ;;
  esac
done

[ -n "$cmd" ] || die "--cmd CMD is required; see --help"
case "$interval" in
  '' | *[!0-9]* | 0) die "--interval must be a positive integer number of seconds, not '$interval'" ;;
esac

type -P python3 >/dev/null || die "python3 is not on PATH"
type -P "$drip_bin" >/dev/null || [ -x "$drip_bin" ] || die "drip binary '$drip_bin' not found"

drip_args=()
if [ -n "$url" ]; then drip_args+=(--url "$url"); fi
if [ -n "$profile" ]; then drip_args+=(--profile "$profile"); fi

# Verify caller identity and Right.Verify at startup.
whoami_err=$(mktemp "${TMPDIR:-/tmp}/drip-verify-whoami.XXXXXX")
trap 'rm -f "$whoami_err"' EXIT

if ! whoami_json=$("$drip_bin" "${drip_args[@]}" whoami --json --json-errors 2>"$whoami_err"); then
  err_msg=$(cat "$whoami_err")
  printf 'drip-verify-ci: failed to query `drip whoami`: %s\n' "$err_msg" >&2
  exit 1
fi

mapfile -t who_info < <(python3 -c '
import json, sys
d = json.load(sys.stdin)
rights = d.get("rights") or []
print(d.get("principal", ""))
print(d.get("display", ""))
print(d.get("scope", ""))
print("yes" if "verify" in rights else "no")
print(",".join(rights))
' <<< "$whoami_json")

principal=${who_info[0]:-}
display=${who_info[1]:-}
scope=${who_info[2]:-}
has_verify=${who_info[3]:-no}
rights_csv=${who_info[4]:-}

[ -n "$principal" ] || die "could not determine principal from 'drip whoami --json'"
log "authenticated as ${display} (${principal}) scope=${scope} rights=${rights_csv}"

if [ "$has_verify" != "yes" ]; then
  log "WARNING: credential for ${principal} does not hold the 'verify' right (has: ${rights_csv})"
  if [ "$dry_run" -eq 0 ]; then
    printf 'drip-verify-ci: refusing to run without Right.Verify (spawn a verifier bot with --rights read,verify)\n' >&2
    exit 4
  fi
fi

# Collect optional --under subtree keys so we can scope `drip verify` output locally.
allowed_keys_json() {
  if [ -z "$under" ]; then
    printf 'null'
    return 0
  fi
  local ls_args=("${drip_args[@]}" ls --under "$under" --json --json-errors)
  if [ -n "$stream" ]; then ls_args+=("$stream"); fi
  local out
  if ! out=$("$drip_bin" "${ls_args[@]}" 2>/dev/null); then
    # Fallback: at least allow the root key itself if `ls` is out of scope.
    python3 -c 'import json, sys; print(json.dumps([sys.argv[1].upper()]))' "$under"
    return 0
  fi
  python3 -c '
import json, sys
nodes = json.load(sys.stdin)
print(json.dumps([n.get("key", "") for n in nodes if n.get("key")]))
' <<< "$out"
}

# List eligible `in-review` verify=N issues not yet verified by `principal` at current `subject_seq`.
list_candidates() {
  local verify_args=("${drip_args[@]}" verify --json --json-errors)
  if [ -n "$stream" ]; then
    verify_args+=("$stream")
  elif [ -n "$under" ]; then
    local derived_stream=${under%%-*}
    if [ -n "$derived_stream" ] && [ "$derived_stream" != "$under" ]; then
      verify_args+=("$derived_stream")
    fi
  fi

  local verify_json
  if ! verify_json=$("$drip_bin" "${verify_args[@]}" 2>"$whoami_err"); then
    log "failed to list verification queue: $(cat "$whoami_err")"
    return 1
  fi

  local allowed
  allowed=$(allowed_keys_json)

  python3 -c '
import json, sys

principal = sys.argv[1]
allowed_raw = json.loads(sys.argv[2])
allowed = set(allowed_raw) if allowed_raw is not None else None
items = json.load(sys.stdin)

for item in items:
    key = item.get("key", "")
    if allowed is not None and key not in allowed:
        continue
    if item.get("status") != "in-review":
        continue
    if int(item.get("required") or 0) < 1:
        continue
    if not item.get("can_verify", False):
        continue
    seq = int(item.get("subject_seq") or 0)
    already = False
    for entry in (item.get("passed") or []) + (item.get("failed") or []):
        if entry.get("verifier") == principal and int(entry.get("subject_seq") or 0) == seq:
            already = True
            break
    if already:
        continue
    title = (item.get("title") or "").replace("\t", " ").replace("\n", " ").replace("\r", " ")
    print(f"{key}\t{seq}\t{title}")
' "$principal" "$allowed" <<< "$verify_json"
}

# Format a compact, token-redacted verdict comment from the last 20 lines of command output.
format_comment() {
  local key=$1 seq=$2 rc=$3 outfile=$4
  python3 - "$key" "$seq" "$rc" "$outfile" <<'PY'
import os, re, sys

key, seq, rc, path = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
verdict = "PASS" if rc == 0 else "FAIL"
with open(path, "r", encoding="utf-8", errors="replace") as fh:
    lines = fh.read().splitlines()

tail = "\n".join(lines[-20:])
token = os.environ.get("DRIP_TOKEN", "")
if token:
    tail = tail.replace(token, "[REDACTED]")
tail = re.sub(r"drip_[A-Za-z0-9_-]{8,}", "[REDACTED]", tail)
if len(tail) > 3500:
    tail = tail[-3500:]

header = f"CI verify {verdict} (exit {rc}) for {key} at subject_seq={seq}"
if tail.strip():
    print(f"{header}\n\n```\n{tail}\n```")
else:
    print(header)
PY
}

process_one() {
  local key=$1 seq=$2 title=$3
  local out_file err_file rc verdict_flag idem comment rec_rc err_code err_msg

  out_file=$(mktemp "${TMPDIR:-/tmp}/drip-verify-out.XXXXXX")
  err_file=$(mktemp "${TMPDIR:-/tmp}/drip-verify-err.XXXXXX")

  log "verifying ${key} (subject_seq=${seq}): ${title}"
  rc=0
  DRIP_NODE="$key" DRIP_SUBJECT_SEQ="$seq" DRIP_VERIFY_TITLE="$title" \
    bash -lc "$cmd" >"$out_file" 2>&1 || rc=$?

  if [ "$rc" -eq 0 ]; then
    verdict_flag="--pass"
  else
    verdict_flag="--fail"
  fi
  idem="ci-verify-${key}-${seq}-${principal}"
  comment=$(format_comment "$key" "$seq" "$rc" "$out_file")
  rm -f "$out_file"

  if [ "$dry_run" -eq 1 ]; then
    log "[dry-run] ${key} exit=${rc} -> would run: ${drip_bin} verify ${key} ${verdict_flag} --expected-seq ${seq} --idem ${idem}"
    printf '%s\n' "$comment"
    rm -f "$err_file"
    return 0
  fi

  rec_rc=0
  "$drip_bin" "${drip_args[@]}" verify "$key" "$verdict_flag" \
    --expected-seq "$seq" \
    --idem "$idem" \
    --comment "$comment" \
    --json --json-errors >/dev/null 2>"$err_file" || rec_rc=$?

  if [ "$rec_rc" -eq 0 ]; then
    log "recorded ${verdict_flag#--} on ${key} (subject_seq=${seq}, cmd_exit=${rc})"
    rm -f "$err_file"
    return 0
  fi

  mapfile -t err_info < <(python3 -c '
import json, sys
raw = sys.stdin.read().strip()
try:
    d = json.loads(raw)
    e = d.get("error") or {}
    print(e.get("code", "unknown"))
    print(e.get("message", raw))
except Exception:
    print("unknown")
    print(raw)
' <"$err_file")
  err_code=${err_info[0]:-unknown}
  err_msg=${err_info[1]:-}
  rm -f "$err_file"

  if [ "$rec_rc" -eq 4 ]; then
    # Expected race or policy conflict (subject_moved, self_verification, already_verified, etc.): never crash.
    log "skipped ${key} (exit 4, code=${err_code}): ${err_msg}"
    return 0
  fi

  log "error recording verdict on ${key} (exit ${rec_rc}, code=${err_code}): ${err_msg}"
  return "$rec_rc"
}

sweep_once() {
  local candidates key seq title failures=0
  if ! candidates=$(list_candidates); then
    return 1
  fi
  if [ -z "$candidates" ]; then
    log "no eligible in-review verify=N issues awaiting verification"
    return 0
  fi
  while IFS=$'\t' read -r key seq title; do
    [ -n "$key" ] || continue
    if ! process_one "$key" "$seq" "$title"; then
      failures=$((failures + 1))
    fi
  done <<< "$candidates"
  if [ "$failures" -gt 0 ]; then
    return 1
  fi
  return 0
}

if [ "$mode" = "once" ]; then
  sweep_once
  exit $?
fi

# Watch mode: sweep, then wait on `drip wait --inbox` advancing cursor (falling back to sleep on error).
cursor=0
at_ts=
if inbox_json=$("$drip_bin" "${drip_args[@]}" inbox --json --json-errors 2>/dev/null); then
  mapfile -t cur_info < <(python3 -c '
import json, sys
d = json.load(sys.stdin)
print(d.get("cursor", 0))
print("" if d.get("at") is None else d.get("at"))
' <<< "$inbox_json")
  cursor=${cur_info[0]:-0}
  at_ts=${cur_info[1]:-}
fi

log "watching for verification work (timeout=${interval}s)"
while true; do
  sweep_once || true
  wait_args=("${drip_args[@]}" wait --inbox --timeout "${interval}s" --after "$cursor" --json --json-errors)
  if [ -n "$at_ts" ]; then wait_args+=(--at "$at_ts"); fi
  if [ -n "$under" ]; then
    wait_args+=(--under "$under")
  elif [ -n "$stream" ]; then
    wait_args+=("$stream")
  fi
  wait_rc=0
  wait_out=$("$drip_bin" "${wait_args[@]}" 2>/dev/null) || wait_rc=$?
  if [ "$wait_rc" -eq 0 ]; then
    mapfile -t next_info < <(python3 -c '
import json, sys
d = json.load(sys.stdin)
print(d.get("cursor", 0))
print("" if d.get("at") is None else d.get("at"))
' <<< "$wait_out")
    cursor=${next_info[0]:-$cursor}
    at_ts=${next_info[1]:-}
  elif [ "$wait_rc" -ne 5 ]; then
    sleep "$interval"
  fi
done
