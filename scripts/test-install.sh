#!/usr/bin/env bash
# Exercise both release targets offline, including a failed upgrade.
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
export fixture
export DRIP_INSTALL_DIR="$fixture/test bin"
export DRIP_VERSION=v1.2.3
export PATH="$fixture:$PATH"

cat > "$fixture/curl" <<'MOCK'
#!/usr/bin/env bash
set -eu
url=${!#}
base=https://github.com/escherize/drip/releases/download/v1.2.3
[[ $url == "$base/"* ]]
while [[ $1 != -o ]]; do shift; done
cp "$fixture/${url##*/}" "$2"
MOCK
cat > "$fixture/uname" <<'MOCK'
#!/usr/bin/env bash
echo "$host"
MOCK
chmod +x "$fixture/curl" "$fixture/uname"

for target in linux-x86_64 darwin-arm64; do
  pkg="drip-$DRIP_VERSION-$target"
  mkdir "$fixture/$pkg"
  echo "$target" > "$fixture/$pkg/drip"
  tar -czf "$fixture/$pkg.tar.gz" -C "$fixture" "$pkg"
  if command -v sha256sum >/dev/null; then
    hash=$(sha256sum < "$fixture/$pkg.tar.gz")
  else
    hash=$(shasum -a 256 < "$fixture/$pkg.tar.gz")
  fi
  echo "${hash%% *}  $pkg.tar.gz" >> "$fixture/SHA256SUMS.txt"
done

packaging/homebrew/render.sh "$DRIP_VERSION" "$fixture/SHA256SUMS.txt" > "$fixture/drip.rb"
for host in 'Linux x86_64' 'Darwin arm64'; do
  export host
  scripts/install.sh
  [[ -x $DRIP_INSTALL_DIR/drip ]]
  target=$(cat "$DRIP_INSTALL_DIR/drip")
  [[ $target == linux-x86_64 && $host == 'Linux x86_64' ||
     $target == darwin-arm64 && $host == 'Darwin arm64' ]]
  digest=$(awk -v file="drip-$DRIP_VERSION-$target.tar.gz" '$2 == file {print $1}' "$fixture/SHA256SUMS.txt")
  grep -Fq "sha256 \"$digest\"" "$fixture/drip.rb"
done
grep -Fq "/v1.2.3/drip-v1.2.3-darwin-arm64.tar.gz" "$fixture/drip.rb"
if grep -Eq '@[A-Z0-9_]+@' "$fixture/drip.rb"; then exit 1; fi

export host='Linux x86_64'
echo corrupt >> "$fixture/drip-$DRIP_VERSION-linux-x86_64.tar.gz"
if scripts/install.sh; then exit 1; fi
[[ $(cat "$DRIP_INSTALL_DIR/drip") == darwin-arm64 ]]
export host='Linux aarch64'
if scripts/install.sh; then exit 1; fi
export host='Darwin arm64'
echo "bad  drip-$DRIP_VERSION-darwin-arm64.tar.gz" >> "$fixture/SHA256SUMS.txt"
if scripts/install.sh; then exit 1; fi
if packaging/homebrew/render.sh "$DRIP_VERSION" "$fixture/SHA256SUMS.txt"; then exit 1; fi
