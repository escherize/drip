#!/usr/bin/env bash
#
# Installs drip as a systemd user service, so that it runs in the background and restarts if it
# crashes. It needs no root, which suits image-based systems such as Bazzite and Silverblue.
#
# It writes ~/.config/systemd/user/drip.service and creates the database's directory. It never
# runs systemctl, loginctl or tailscale: it prints those commands for you to run.
#
#   scripts/install-systemd.sh --dry-run       show the unit and the commands, change nothing
#   scripts/install-systemd.sh                 install with the defaults
#   scripts/install-systemd.sh --help          list the options
#
# Running it again replaces the unit. If the old one differed, it is kept as drip.service.bak.

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/install-systemd.sh [OPTIONS]

Install drip as a systemd user service (~/.config/systemd/user/drip.service).

Options:
  --host ADDR        Address to listen on (default 127.0.0.1)
  --port PORT        Port to listen on (default 4747)
  --db PATH          Database file (default ~/.local/share/drip/drip.db)
  --bin PATH         The drip binary (default: drip on PATH, else ~/.local/bin/drip)
  --trust-tailscale  Set DRIP_TRUST_TAILSCALE=1 for the service
  --dry-run          Print the unit file and the commands; change nothing
  -h, --help         Show this help
USAGE
}

# Bad usage exits 2, as drip itself does.
die() {
  printf 'install-systemd: %s\n' "$1" >&2
  exit "${2:-2}"
}

warn() { printf 'install-systemd: warning: %s\n' "$1" >&2; }

# A path as systemd needs it: absolute.
absolute() {
  case "$1" in
    /*) printf '%s' "$1" ;;
    *) printf '%s/%s' "$PWD" "$1" ;;
  esac
}

# An absolute path without '.', '..' or doubled slashes, which systemd refuses in a program's path.
# Links are kept, so that a link to the current version stays one, unless dropping a '..' that
# follows a link would name another file.
normalized() {
  local path
  path=$(realpath -sm -- "$1") || return
  if [ -e "$1" ] && ! [ "$path" -ef "$1" ]; then path=$(realpath -m -- "$1") || return; fi
  printf '%s' "$path"
}

# One argument of ExecStart=, quoted. systemd expands % and $ even inside quotes.
unit_word() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//%/%%}
  s=${s//\$/\$\$}
  printf '"%s"' "$s"
}

[ -n "${HOME:-}" ] || die "HOME is not set"

host=127.0.0.1
port=4747
db=$HOME/.local/share/drip/drip.db
bin=
trust_tailscale=no
dry_run=no

while [ $# -gt 0 ]; do
  # Accept --name=value as well as --name value.
  case "$1" in
    --host=* | --port=* | --db=* | --bin=*)
      option=${1%%=*}
      value=${1#*=}
      shift
      ;;
    --host | --port | --db | --bin)
      option=$1
      [ $# -ge 2 ] || die "$option needs a value"
      value=$2
      shift 2
      ;;
    --trust-tailscale) trust_tailscale=yes; shift; continue ;;
    --dry-run) dry_run=yes; shift; continue ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown argument '$1'; see --help" ;;
  esac
  case "$value" in
    '' | --*) die "$option needs a value" ;;
    *[[:cntrl:]]*) die "$option must not contain control characters" ;;
  esac
  case "$option" in
    --host) host=$value ;;
    --port) port=$value ;;
    --db) db=$value ;;
    --bin) bin=$value ;;
  esac
done

case "$port" in
  *[!0-9]* | ??????*) die "--port must be a number from 1 to 65535, not '$port'" ;;
esac
port=$((10#$port))
if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then die "--port must be from 1 to 65535"; fi

if [ -z "$bin" ]; then
  bin=$(type -P drip || true)
  [ -n "$bin" ] || bin=$HOME/.local/bin/drip
fi
bin=$(absolute "$bin")
bin=$(normalized "$bin") || die "cannot normalize the path given to --bin"
db=$(absolute "$db")
# systemd reads the program's own path by stricter rules than its arguments.
case "$bin" in
  *[\"\'\\\$]*) die "--bin must not contain quotes, backslashes or dollar signs: $bin" ;;
esac

if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then
  why="no drip binary at $bin; build one with 'blood build drip.cli.main -o drip', then pass --bin PATH"
  if [ "$dry_run" = yes ]; then warn "$why"; else die "$why" 3; fi
fi

if [ "$trust_tailscale" = yes ]; then
  warn "--trust-tailscale trusts any process able to reach $host; do NOT enable it on a host where untrusted local coding agents share loopback access"
  warn "--trust-tailscale also requires DRIP_AUTH_ROOT_TOKEN (a dedicated revocable person capability with grant right, never the last live root)"
  case "$host" in
    127.* | ::1 | localhost) ;;
    *) warn "--trust-tailscale with --host $host: anyone who can reach that address directly can forge Tailscale's identity headers" ;;
  esac
fi

unit_dir=$HOME/.config/systemd/user
unit=$unit_dir/drip.service
db_dir=$(dirname -- "$db")

unit_text() {
  cat <<UNIT
# Written by drip's scripts/install-systemd.sh; run it again to change this file.
[Unit]
Description=drip work graph server

[Service]
Type=simple
ExecStart=$(unit_word "$bin") up --host $(unit_word "$host") --port $port --db $(unit_word "$db")
UNIT
  if [ "$trust_tailscale" = yes ]; then printf 'Environment=DRIP_TRUST_TAILSCALE=1\n'; fi
  cat <<'UNIT'
Restart=on-failure
RestartSec=2
# Files the server creates are readable by you alone.
UMask=0077
NoNewPrivileges=true

[Install]
WantedBy=default.target
UNIT
}

next_steps() {
  cat <<STEPS

Start it now and at every login (after a reinstall, follow with: systemctl --user restart drip):
  systemctl --user daemon-reload && systemctl --user enable --now drip

Keep it running while you are logged out, and start it at boot:
  loginctl enable-linger

Check on it:
  systemctl --user status drip
  journalctl --user -u drip -f

A new workspace prints its root token once, into that journal. Read it, then save it with
'drip login':
  journalctl --user -u drip | grep 'root token'

Optional: serve it over HTTPS to your tailnet:
  tailscale serve --bg $port
STEPS
}

if [ "$dry_run" = yes ]; then
  printf 'Dry run: nothing is changed.\n\nWould run:\n'
  printf '  mkdir -p %q\n' "$unit_dir"
  [ -d "$db_dir" ] || printf '  mkdir -p -m 700 %q\n' "$db_dir"
  printf '\nWould write %s:\n\n' "$unit"
  unit_text
  next_steps
  exit 0
fi

mkdir -p "$unit_dir"
# An existing directory keeps its mode: it may be shared with other things.
[ -d "$db_dir" ] || mkdir -p -m 700 "$db_dir"

# Written beside its destination and renamed, so systemd never reads half a unit.
tmp=$(mktemp "$unit_dir/.drip.service.XXXXXX")
trap 'rm -f "$tmp"' EXIT
unit_text >"$tmp"
chmod 644 "$tmp"
if [ -e "$unit" ] && ! cmp -s "$tmp" "$unit"; then
  cp -p "$unit" "$unit.bak"
  printf 'Kept the previous unit as %s.bak\n' "$unit"
fi
mv -f "$tmp" "$unit"
printf 'Installed %s\n' "$unit"
next_steps
