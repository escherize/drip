#!/usr/bin/env bash
# Interactive live demo for drip Native Control Room & Live Terminal Teleport.
#
# Usage:
#   ./scripts/demo-teleport.sh          # Start isolated demo server + 2 live agent chat PTYs
#   ./scripts/demo-teleport.sh --verify # Automated end-to-end smoke check, then tear down
#   ./scripts/demo-teleport.sh --stop   # Stop any running demo server and agent PTYs
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

DEMO_ROOT="${DRIP_DEMO_DIR:-$HOME/.cache/drip-teleport-demo}"
BIN_DIR="$DEMO_ROOT/bin"
SESSION_DIR="$DEMO_ROOT/sessions"
DB_PATH="$DEMO_ROOT/demo.db"
ENV_FILE="$DEMO_ROOT/demo.env"
SERVER_PID_FILE="$DEMO_ROOT/server.pid"
PORT="${DRIP_DEMO_PORT:-4848}"
DEMO_URL="http://127.0.0.1:$PORT"

if [ -d "$HOME/.blood/bin" ]; then
    export PATH="$HOME/.blood/bin:$PATH"
fi
if [ -d "/home/linuxbrew/.linuxbrew/opt/llvm/bin" ]; then
    export PATH="/home/linuxbrew/.linuxbrew/opt/llvm/bin:$PATH"
    export BLOOD_CC="${BLOOD_CC:-/home/linuxbrew/.linuxbrew/opt/llvm/bin/clang}"
elif [ -z "${BLOOD_CC:-}" ] && command -v clang >/dev/null 2>&1; then
    export BLOOD_CC="$(command -v clang)"
fi

MODE="start"
if [ "${1:-}" = "--verify" ]; then
    MODE="verify"
elif [ "${1:-}" = "--stop" ]; then
    MODE="stop"
fi

stop_demo() {
    if [ -d "$SESSION_DIR" ]; then
        for f in "$SESSION_DIR"/*.json; do
            [ -f "$f" ] || continue
            pid="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("pid", 0))' "$f" 2>/dev/null || echo 0)"
            if [ "$pid" -gt 1 ] 2>/dev/null; then
                kill "$pid" 2>/dev/null || true
            fi
        done
    fi
    if [ -f "$SERVER_PID_FILE" ]; then
        spid="$(cat "$SERVER_PID_FILE" 2>/dev/null || true)"
        if [ -n "$spid" ] && [ "$spid" -gt 1 ] 2>/dev/null; then
            kill "$spid" 2>/dev/null || true
        fi
        rm -f "$SERVER_PID_FILE"
    fi
    rm -rf "$SESSION_DIR" "$DB_PATH" "${DB_PATH}-wal" "${DB_PATH}-shm" "${DB_PATH}.lock" "$ENV_FILE"
}

if [ "$MODE" = "stop" ]; then
    stop_demo
    echo "Stopped drip teleport demo and cleaned $DEMO_ROOT."
    exit 0
fi

# Clean any prior demo instance before starting fresh
stop_demo
mkdir -p "$BIN_DIR" "$SESSION_DIR"
chmod 700 "$SESSION_DIR"
chmod +x "$SCRIPT_DIR/mock-agent-chat.sh"

DRIP_BIN="$BIN_DIR/drip"
DESKTOP_BIN="$BIN_DIR/drip-desktop"

if [ ! -x "$DRIP_BIN" ]; then
    echo "Building drip CLI -> $DRIP_BIN ..."
    (cd "$REPO_ROOT" && blood build drip.cli.main -o "$DRIP_BIN")
fi

if [ ! -x "$DESKTOP_BIN" ]; then
    echo "Building drip-desktop -> $DESKTOP_BIN ..."
    (cd "$REPO_ROOT" && blood build drip.desktop.main -o "$DESKTOP_BIN")
fi

echo "Starting isolated drip demo server on $DEMO_URL ..."
(umask 077 && : > "$DEMO_ROOT/server.log")
"$DRIP_BIN" up --db "$DB_PATH" --host 127.0.0.1 --port "$PORT" \
    > "$DEMO_ROOT/server.log" 2>&1 &
SERVER_PID=$!
echo "$SERVER_PID" > "$SERVER_PID_FILE"

if [ "$MODE" = "verify" ]; then
    trap 'stop_demo' EXIT
fi

# Wait for server health & bootstrap token
TOKEN=""
for _ in $(seq 1 50); do
    if curl -sf "$DEMO_URL/api/v1/health" >/dev/null 2>&1; then
        TOKEN="$(grep -oE 'drip_[0-9a-f]{32,}' "$DEMO_ROOT/server.log" | head -n1 || true)"
        if [ -n "$TOKEN" ]; then
            break
        fi
    fi
    sleep 0.2
done

if [ -z "$TOKEN" ]; then
    echo "Failed to start demo server or extract bootstrap token." >&2
    exit 1
fi
# Scrub bootstrap token from server.log now that it lives in 0600 demo.env
sed -i 's/drip_[0-9a-f]\{32,\}/[redacted]/g' "$DEMO_ROOT/server.log" 2>/dev/null || true

(
    umask 077
    cat > "$ENV_FILE" <<EOF
export DRIP_URL="$DEMO_URL"
export DRIP_TOKEN="$TOKEN"
export DRIP_SESSION_DIR="$SESSION_DIR"
export DRIP_DESKTOP_BIN="$DESKTOP_BIN"
export PATH="$BIN_DIR:\$PATH"
EOF
)

export DRIP_URL="$DEMO_URL"
export DRIP_TOKEN="$TOKEN"
export DRIP_SESSION_DIR="$SESSION_DIR"
export DRIP_DESKTOP_BIN="$DESKTOP_BIN"

echo "Creating DEMO stream and seeding 5-task DAG ..."
"$DRIP_BIN" stream DEMO "Teleport Demo" >/dev/null
"$DRIP_BIN" new --file - --idem demo-teleport-seed <<'EOF' >/dev/null
{
  "stream": "DEMO",
  "nodes": [
    {
      "id": "root",
      "title": "Ship Auth & Telemetry Control Plane",
      "milestone": true,
      "labels": ["priority=1"]
    },
    {
      "id": "auth",
      "title": "Implement OCap Token Rotation Middleware",
      "parent": "root",
      "labels": ["priority=1", "area=auth"],
      "body": "Agent is running live in a PTY and waiting for your steering answer."
    },
    {
      "id": "tests",
      "title": "Run Integration & Chaos Test Suite",
      "parent": "root",
      "labels": ["priority=1", "area=verify"],
      "body": "Blocks the release gate; live agent terminal is streaming test status."
    },
    {
      "id": "gate",
      "title": "Release Gate: Cut v0.5.0 Candidate",
      "parent": "root",
      "needs": ["auth", "tests"],
      "labels": ["priority=1", "area=release"],
      "body": "Blocked by DEMO-2 and DEMO-3 — click either blocker in drip-desktop to teleport."
    },
    {
      "id": "metrics",
      "title": "Add Prometheus Metrics Exporter",
      "parent": "root",
      "labels": ["priority=2", "area=obs"],
      "body": "Ready Frontier task: click 'Launch in Live PTY' in drip-desktop to dispatch."
    }
  ]
}
EOF

# Spawn a scoped bot to leave a real @mention steering note on DEMO-2 so it surfaces in the founder's inbox
WHOAMI_PID="$("$DRIP_BIN" whoami --json | python3 -c 'import json,sys; print(json.load(sys.stdin).get("principal",""))')"
(
    umask 077
    "$DRIP_BIN" spawn auth-agent --under DEMO-2 --rights read,write,claim --depth 0 --ttl 4h --env > "$DEMO_ROOT/auth-agent.env"
    set -a
    # shellcheck disable=SC1091
    . "$DEMO_ROOT/auth-agent.env"
    set +a
    "$DRIP_BIN" note DEMO-2 "@${WHOAMI_PID} Quick question in my live terminal: should token refresh rotate on every call?" >/dev/null
    rm -f "$DEMO_ROOT/auth-agent.env"
)

echo "Launching 2 live interactive agent chat PTYs (DEMO-2 and DEMO-3) ..."
"$DRIP_BIN" run --pty --detach --session-dir "$SESSION_DIR" DEMO-2 -- \
    "$SCRIPT_DIR/mock-agent-chat.sh" DEMO-2 "Auth Agent" \
    "Should token refresh rotate on every call? (reply y/n, 'status', 'tests', or 'done')" >/dev/null

"$DRIP_BIN" run --pty --detach --session-dir "$SESSION_DIR" DEMO-3 -- \
    "$SCRIPT_DIR/mock-agent-chat.sh" DEMO-3 "Verify Agent" \
    "Test suite ready — type 'tests' to run checks, 'status', or 'done' to finish." >/dev/null

if [ "$MODE" = "verify" ]; then
    echo "--- Verifying drip sessions --json (and checking zero token leak) ---"
    SESS_JSON="$("$DRIP_BIN" sessions --json --session-dir "$SESSION_DIR")"
    echo "$SESS_JSON"
    echo "$SESS_JSON" | python3 -c '
import json, sys
rows = json.load(sys.stdin)
nodes = sorted(r["node"] for r in rows)
assert nodes == ["DEMO-2", "DEMO-3"], f"expected DEMO-2 and DEMO-3, got {nodes}"
for r in rows:
    assert "token" not in r, "token leaked into SessionSummary JSON!"
print("ok: 2 live sessions verified with zero token leakage")
'
    echo "--- Verifying drip-desktop --headless-check ---"
    "$DESKTOP_BIN" --headless-check
    echo "--- Verifying live drip attach input/output round-trip to DEMO-2 ---"
    ATTACH_OUT="$((printf 'status\n'; sleep 0.5; printf '\035') | "$DRIP_BIN" attach --session-dir "$SESSION_DIR" DEMO-2 2>/dev/null || true)"
    echo "$ATTACH_OUT" | grep -q "Auth Agent" || { echo "Expected Auth Agent output in attach stream"; exit 1; }
    echo "$ATTACH_OUT" | grep -q "Live under DEMO-2" || { echo "Expected interactive 'status' reply from DEMO-2"; exit 1; }
    echo "ok: live interactive attach + Ctrl-] detach succeeded"
    # Verify DEMO-2 is STILL alive after Ctrl-] detach!
    "$DRIP_BIN" sessions --json --session-dir "$SESSION_DIR" | python3 -c '
import json, sys
rows = json.load(sys.stdin)
assert any(r["node"] == "DEMO-2" for r in rows), "DEMO-2 died on detach!"
print("ok: DEMO-2 still running after Ctrl-] detach")
'
    echo "ALL DEMO VERIFICATION CHECKS PASSED!"
    exit 0
fi

cat <<EOF

====================================================================
  drip Live Terminal Teleport Demo is RUNNING!
====================================================================
  Server:      $DEMO_URL  (PID $SERVER_PID)
  Session dir: $SESSION_DIR

  Load demo env in your shell:
    source "$ENV_FILE"

  Try teleporting from the CLI:
    drip dag                          # see the 5-task DAG
    drip sessions                     # list the 2 live agent chat PTYs
    drip attach DEMO-2                # teleport into Auth Agent chat (Ctrl-] detaches!)
    drip attach DEMO-3                # teleport into Verify Agent chat (Ctrl-] detaches!)

  Try the native Blood UI Control Room:
    drip app                          # launches drip-desktop connected to the live demo
    drip-desktop --demo               # standalone 5-task showcase
    drip-desktop --headless-check     # headless pkg/ui verification (works without Wayland/wgpu dev headers)

  Stop and clean up when finished:
    $SCRIPT_DIR/demo-teleport.sh --stop
====================================================================
EOF
