#!/usr/bin/env bash
# Downloads one asset of a release without any credentials and compares it with the local file.
# Usage: ci/check-download.sh <tag>   (run from the repository root, assets in dist/release)
set -euo pipefail
tag="${1:?tag}"
cd dist/release
asset="$(find . -maxdepth 1 -name '*.zip' | head -n 1)"
asset="${asset#./}"
[ -n "$asset" ] || { echo "no zip in dist/release"; exit 1; }
url="https://github.com/${GITHUB_REPOSITORY:?}/releases/download/${tag}/${asset}"
copy="$(mktemp)"
# No token on purpose: this is what a user's curl will see.
env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors -o "$copy" "$url"
sum() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
local_sum="$(sum "$asset")"
remote_sum="$(sum "$copy")"
echo "asset:  $asset"
echo "local:  $local_sum"
echo "remote: $remote_sum"
[ "$local_sum" = "$remote_sum" ]
