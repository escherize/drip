#!/usr/bin/env bash
#
# Deploys a drip binary you already have to Fly.io, without waiting for a GitHub release.
#
#   scripts/deploy-fly.sh --dry-run            check .drip/drip and print the command
#   scripts/deploy-fly.sh --bin ./drip         deploy this binary
#
# It sends Fly a temporary directory with three files: the binary, the Dockerfile (whose `local` target
# copies the binary) and fly.toml. To deploy a release instead, run `fly deploy --ha=false`.

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/deploy-fly.sh [OPTIONS]

Deploy a prebuilt Linux x86_64 drip binary to Fly.io. Verify the binary and back up the server first.

Options:
  --bin PATH    The binary (default: <repo-root>/.drip/drip)
  --app NAME    The Fly app (default: `app` in fly.toml)
  --dry-run     Check everything and print the fly command, but do not run it
  -h, --help    Show this help

Needs fly or flyctl, signed in, and curl (neither for --dry-run). When Fly is done it asks
https://APP.fly.dev for its version, and exits 1 if that is not the binary's.
USAGE
}

die() {
  printf 'deploy-fly: %s\n' "$1" >&2
  exit 2
}

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
bin="${repo_root}/.drip/drip"
app=
dry_run=0
while [ $# -gt 0 ]; do
  case "$1" in
    --bin | --app)
      if [ $# -lt 2 ] || [ -z "$2" ]; then die "$1 needs a value"; fi
      if [ "$1" = --bin ]; then bin=$2; else app=$2; fi
      shift 2 ;;
    --bin=?*) bin=${1#*=}; shift ;;
    --app=?*) app=${1#*=}; shift ;;
    --dry-run) dry_run=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown argument '$1'; see --help" ;;
  esac
done

[ -f "$bin" ] || die "no binary at ${bin}; build one on Linux x86_64 with 'blood build drip.cli.main -o .drip/drip', or pass --bin PATH"
# The ELF header: magic, 64-bit, little-endian; and at byte 18 the machine, 0x3e for x86-64.
magic=$(od -An -tx1 -N6 -- "$bin" | tr -d ' \n')
machine=$(od -An -tx1 -j18 -N2 -- "$bin" | tr -d ' \n')
if [ "$magic" != 7f454c460201 ] || [ "$machine" != 3e00 ]; then die "${bin} is not a Linux x86_64 binary"; fi

if [ -z "$app" ]; then app=$(sed -n 's/^app *= *"\([^"]*\)".*/\1/p' "${repo_root}/fly.toml"); fi
[[ "$app" =~ ^[a-z0-9-]+$ ]] || die "'${app}' is not the name of a Fly app; pass --app NAME"

# Elsewhere the image's own `drip --version` is the check.
version=
if [ "$(uname -sm)" = "Linux x86_64" ]; then
  version=$("$bin" --version) || die "${bin} does not run; is it executable?"
  [[ "$version" =~ ^drip\ [0-9]+\.[0-9]+\.[0-9]+ ]] || die "${bin} is not drip: it says '${version}'"
  version=${version#drip }
fi

context=$(mktemp -d "${TMPDIR:-/tmp}/deploy-fly.XXXXXX")
trap 'rm -rf -- "$context"' EXIT
cp -- "$bin" "${context}/drip"
cp -- "${repo_root}/Dockerfile" "${repo_root}/fly.toml" "${context}/"

# --ha=false: a second machine would be a second, separate workspace.
cmd=(deploy "$context" --app "$app" --config "${context}/fly.toml" --dockerfile "${context}/Dockerfile" --build-target local --ha=false)

printf 'binary:   %s\n' "$bin"
printf 'version:  %s\n' "${version:-unknown on this system}"
printf 'sha256:   %s\n' "$({ sha256sum -- "$bin" 2>/dev/null || shasum -a 256 -- "$bin"; } | cut -d' ' -f1)"
printf 'context:  %s KB in %s files\n' "$(du -sk -- "$context" | cut -f1)" "$(find "$context" -type f | wc -l | tr -d ' ')"
printf 'command:  fly %s\n' "${cmd[*]}"
if [ "$dry_run" -eq 1 ]; then
  printf 'Dry run: nothing was deployed.\n'
  exit 0
fi

fly=$(type -P fly || type -P flyctl) || die "fly is not on PATH; see https://fly.io/docs/flyctl/install/"
type -P curl >/dev/null || die "curl is not on PATH"
start=$SECONDS
"$fly" "${cmd[@]}"

url="https://${app}.fly.dev/api/v1/health"
for _ in {1..30}; do
  health=$(curl -fsS --max-time 5 "$url" 2>/dev/null || true)
  live=$(printf '%s' "$health" | sed -n 's/.*"version" *: *"\([^"]*\)".*/\1/p')
  if [ -n "$live" ] && [ "$live" = "${version:-$live}" ]; then
    printf 'Deployed: %s runs drip %s, after %ds\n' "$app" "$live" "$((SECONDS - start))"
    exit 0
  fi
  sleep 1
done
printf 'deploy-fly: %s does not answer with version %s; it said: %s\n' "$url" "${version:-(any)}" "${health:-nothing}" >&2
exit 1
