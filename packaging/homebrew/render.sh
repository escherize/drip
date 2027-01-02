#!/usr/bin/env bash
# Usage: packaging/homebrew/render.sh v0.13.0 SHA256SUMS.txt > Formula/drip.rb
set -euo pipefail

tag=${1:?expected release tag}
sums=${2:?expected path to SHA256SUMS.txt}
[[ $tag =~ ^v[0-9A-Za-z._-]+$ ]] || exit 1

checksum() {
  local hash
  hash=$(awk -v file="drip-$tag-$1.tar.gz" '$2 == file {print $1}' "$sums")
  [[ $hash =~ ^[a-f0-9]{64}$ ]] || {
    echo "Expected one SHA-256 for $tag $1" >&2
    exit 1
  }
  echo "$hash"
}

mac=$(checksum darwin-arm64)
linux=$(checksum linux-x86_64)
sed -e "s/@VERSION@/${tag#v}/g" -e "s/@DARWIN_ARM64@/$mac/g" \
    -e "s/@LINUX_X86_64@/$linux/g" "$(dirname "$0")/drip.rb"
