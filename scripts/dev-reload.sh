#!/usr/bin/env bash
# Run from anywhere. Install reblood on PATH or use --poll to force polling.
# The database survives reloads and is discarded when the watcher exits.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

if (( $# > 1 )) || [[ ${1:-} != "" && $1 != --poll ]]; then
    echo "usage: scripts/dev-reload.sh [--poll]" >&2
    exit 2
fi

unset DRIP_URL DRIP_TOKEN DRIP_PROFILE DRIP_NODE DRIP_FENCE
work=$(mktemp -d /tmp/drip-reload.XXXXXXXX)
child=
stop() {
    if [[ -n $child ]]; then
        kill -TERM "$child" 2>/dev/null || true
        wait "$child" || true
        child=
    fi
}
cleanup() {
    stop
    rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

args=(up --host 127.0.0.1 --port 4793 --db "$work/drip.db" --founder-handle dev)
echo "Scratch drip at http://127.0.0.1:4793 ($work/drip.db)"
if [[ $# == 0 ]] && command -v reblood >/dev/null; then
    reblood --entry drip.cli.main --tmp-dir bin/reload -- "${args[@]}" &
    child=$!
    status=0
    wait "$child" || status=$?
    child=
    exit "$status"
fi

# Hash contents so atomic saves, additions and deletions all trigger builds.
echo "Polling packages/*/src for changes"
previous=
while true; do
    current=$(find packages/*/src -type f -name '*.blood' -exec cksum {} + | LC_ALL=C sort)
    if [[ $current != "$previous" ]]; then
        previous=$current
        if blood build --dev drip.cli.main -o "$work/next"; then
            stop
            mv "$work/next" "$work/drip"
            "$work/drip" "${args[@]}" &
            child=$!
        fi
    fi
    sleep 1
    if [[ -n $child ]] && ! kill -0 "$child" 2>/dev/null; then
        wait "$child"
        exit 0
    fi
done
