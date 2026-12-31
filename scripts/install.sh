#!/usr/bin/env bash
set -euo pipefail

die() {
  echo "drip: $*" >&2
  exit 1
}

download() {
  curl -qfsSL --proto '=https' --proto-redir '=https' "$@"
}

releases=https://github.com/escherize/drip/releases
tag=${DRIP_VERSION:-}
if [[ -z $tag ]]; then
  latest=$(download -o /dev/null -w '%{url_effective}' "$releases/latest")
  tag=${latest##*/}
fi
[[ $tag =~ ^v[0-9A-Za-z._-]+$ ]] || die "Invalid release tag: $tag"

case "$(uname -sm)" in
  'Linux x86_64') target=linux-x86_64 ;;
  'Darwin arm64') target=darwin-arm64 ;;
  *) die "Prebuilt drip requires Linux x86_64 (glibc 2.38+) or Apple Silicon macOS" ;;
esac

base="$releases/download/$tag"
pkg="drip-$tag-$target"
archive="$pkg.tar.gz"
dest=${DRIP_INSTALL_DIR:-"$HOME/.local/bin"}
[[ ! -d $dest/drip ]] || die "$dest/drip is a directory"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

download -o "$tmp/SHA256SUMS.txt" "$base/SHA256SUMS.txt"
expected=$(awk -v file="$archive" '$2 == file {print $1}' "$tmp/SHA256SUMS.txt")
[[ $expected =~ ^[a-f0-9]{64}$ ]] || die "Missing or ambiguous checksum for $archive"
download -o "$tmp/$archive" "$base/$archive"
if command -v sha256sum >/dev/null; then
  actual=$(sha256sum < "$tmp/$archive")
else
  actual=$(shasum -a 256 < "$tmp/$archive")
fi
[[ ${actual%% *} == "$expected" ]] || die "Checksum mismatch for $archive"

tar -xzf "$tmp/$archive" -C "$tmp" "$pkg/drip"
[[ -f $tmp/$pkg/drip && ! -L $tmp/$pkg/drip ]] || die "Expected a regular drip binary"
mkdir -p "$dest"
stage=$(mktemp "$dest/.drip.XXXXXX")
trap 'rm -rf "$tmp"; rm -f "$stage"' EXIT
install -m 755 "$tmp/$pkg/drip" "$stage"
mv -f "$stage" "$dest/drip"
echo "Installed drip $tag to $dest/drip"
