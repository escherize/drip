#!/usr/bin/env bash
# Interactive mock coding-agent chat TUI for trying out drip live PTY teleport.
# Runs inside `drip run --pty --detach <NODE> -- ...` so you can attach/detach
# from `drip-desktop` or `drip attach <NODE>` without losing conversation state.
set -u

NODE="${1:-${DRIP_NODE:-DEMO-1}}"
AGENT_NAME="${2:-Coding Agent}"
PROMPT_Q="${3:-Should I proceed with the migration? (type a reply, 'status', 'tests', or 'exit')}"

BOLD=$'\033[1m'
DIM=$'\033[2m'
CYAN=$'\033[36m'
GREEN=$'\033[32m'
YELLOW=$'\033[33m'
MAGENTA=$'\033[35m'
RESET=$'\033[0m'

printf "%s╭──────────────────────────────────────────────────────────────╮%s\n" "$CYAN" "$RESET"
printf "%s│%s  %s%s%s  %s· node=%s · fence=%s · pid=$$%s\n" \
    "$CYAN" "$RESET" "$BOLD" "$AGENT_NAME" "$RESET" "$DIM" "$NODE" "${DRIP_FENCE:-0}" "$RESET"
printf "%s╰──────────────────────────────────────────────────────────────╯%s\n\n" "$CYAN" "$RESET"

printf "%s[%s]%s Booted in workspace, claimed lease on %s%s%s.\n" "$GREEN" "$AGENT_NAME" "$RESET" "$BOLD" "$NODE" "$RESET"
printf "%s[%s]%s Running initial checks... %s3/3 passed%s\n" "$DIM" "$AGENT_NAME" "$RESET" "$GREEN" "$RESET"
printf "\n%s[%s asks]%s %s\n" "$YELLOW" "$AGENT_NAME" "$RESET" "$PROMPT_Q"
printf "%s(Tip: type a message and press Enter, or press Ctrl-] in 'drip attach' to detach without stopping this agent.)%s\n\n" "$DIM" "$RESET"

turn=1
while true; do
    printf "%s%s > %s" "$MAGENTA" "$NODE" "$RESET"
    if ! IFS= read -r line; then
        printf "\n%s[%s]%s stdin closed; exiting cleanly.\n" "$DIM" "$AGENT_NAME" "$RESET"
        exit 0
    fi
    case "$line" in
        exit|quit|done)
            printf "%s[%s]%s Wrapping up %s cleanly. Goodbye!\n" "$GREEN" "$AGENT_NAME" "$RESET" "$NODE"
            exit 0
            ;;
        status)
            printf "%s[%s]%s Live under %s (fence=%s, turn=%d, pid=$$).\n" "$CYAN" "$AGENT_NAME" "$RESET" "$NODE" "${DRIP_FENCE:-0}" "$turn"
            ;;
        tests)
            printf "%s[%s]%s Running verification suite...\n" "$CYAN" "$AGENT_NAME" "$RESET"
            printf "  %sPASS%s domain invariants (0.4ms)\n" "$GREEN" "$RESET"
            printf "  %sPASS%s ocap attenuation lattice (1.1ms)\n" "$GREEN" "$RESET"
            printf "  %sPASS%s loopback websocket teleport (4.8ms)\n" "$GREEN" "$RESET"
            ;;
        "")
            continue
            ;;
        *)
            printf "%s[%s · turn %d]%s Got it: \"%s\"\n" "$GREEN" "$AGENT_NAME" "$turn" "$RESET" "$line"
            printf "%s[%s]%s Applied your steering note to %s. What next? ('status', 'tests', or 'done')\n" "$DIM" "$AGENT_NAME" "$RESET" "$NODE"
            ;;
    esac
    turn=$((turn + 1))
done
