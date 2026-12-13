#!/usr/bin/env bash
# Materialize the release dependency for packaging or a local --binary install.
set -euo pipefail
target=$1
dest=$2
version=0.11.0
case "$target" in
    aarch64-apple-darwin) expected=9839424d03dd917b1042f5a2382d23f8681d190542a3983c81a653265db3b1a8 ;;
    x86_64-apple-darwin) expected=e14c3f17aa93ff5b4478c96ed46fe364b3723a342c8cb2d9255c94b02f75ed76 ;;
    aarch64-unknown-linux-musl) expected=e45793bd38b9ef8aedfda080180a8e34a34ff09a66b0c01f4c610d7ef0ee1bf5 ;;
    x86_64-unknown-linux-musl) expected=566b8401ac2bf1bb8e3c7f823fc7061624b86ad330862ba99bcebd478dce19b0 ;;
    *) echo "Unsupported zoxide target: $target" >&2; exit 1 ;;
esac
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
url="https://github.com/ajeetdsouza/zoxide/releases/download/v$version/zoxide-$version-$target.tar.gz"
curl -fLsS --retry 2 "$url" -o "$tmp/release.tar.gz"
if command -v sha256sum >/dev/null; then actual=$(sha256sum < "$tmp/release.tar.gz")
else actual=$(shasum -a 256 < "$tmp/release.tar.gz"); fi
[[ ${actual%% *} == "$expected" ]] || { echo "Checksum mismatch for zoxide $version ($target)" >&2; exit 1; }
tar -xzf "$tmp/release.tar.gz" -C "$tmp" zoxide LICENSE
mkdir -p "$dest"
install -m 755 "$tmp/zoxide" "$dest/zoxide"
install -m 644 "$tmp/LICENSE" "$dest/LICENSE-zoxide"
