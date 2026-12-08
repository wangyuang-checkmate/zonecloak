#!/usr/bin/env bash
# The real chain: the built app's own verifier (the hidden `zonecloak verify-update`, production
# trust only) on the published 0.3.1 archive and the Sigstore bundle GitHub's attestation made for
# it (Tests/ZCCoreTests/Fixtures/release-0.3.1.sigstore.json), on the Mac this job runs on: the
# portable tests check the verifier on Linux; this checks it with CryptoKit on each macOS.
#
#   genuine      the archive as published, under its own name: exit 0, "verified: <its sha256>"
#   one byte     the same archive with one byte appended, under the same name: refused (exit 1)
#   renamed      the genuine bytes under another release's name: refused (exit 1): the attestation
#                names another archive
#
# Usage: ZC_APP=<ZoneCloak.app> ZC_BUILD_ID=<id> ci/realchain.sh. Needs GITHUB_REPOSITORY (the
# archive is downloaded from its releases, without a token); without it the check is recorded as
# not run, which fails it.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
cd "$ZC_ROOT" || exit 1

app="${ZC_APP:?ZC_APP is not set}"
id="${ZC_BUILD_ID:-local}"
zc="$app/Contents/MacOS/zonecloak"
name="ZoneCloak-0.3.1-x27.zip"
sha256="9bd2549c6c6975b50dc63784c636fd961dfc840d6828cea58aced3b19b2c280d"
bundle="$ZC_ROOT/Tests/ZCCoreTests/Fixtures/release-0.3.1.sigstore.json"
data="$ZC_RESULTS/data"
work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/zc-realchain.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/genuine" "$work/byte" "$work/renamed" "$data"

# verify CASE DIR NAME WANT  Runs the verifier on DIR/NAME; WANT is the exit status expected.
verify() {
  local case="$1" dir="$2" file="$3" want="$4" said code
  said="$("$zc" verify-update "$dir/$file" "$bundle" 2>&1)"
  code=$?
  json_line "$data/realchain-$id.jsonl" "case=$case" "exit:=$code" "said=$said"
  echo "$case: exit $code: $said"
  [ "$code" -eq "$want" ] || { echo "$case: expected exit $want"; return 1; }
}

realchain_genuine() {
  local found
  [ -n "${GITHUB_REPOSITORY:-}" ] || { echo "not run: the repository is not known here (GITHUB_REPOSITORY)"; return 1; }
  [ -f "$bundle" ] || { echo "the fixture $bundle is missing"; return 1; }
  env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 --max-time 300 \
    -o "$work/genuine/$name" "https://github.com/$GITHUB_REPOSITORY/releases/download/v0.3.1/$name" \
    || { echo "the published archive could not be downloaded"; return 1; }
  found="$(shasum -a 256 "$work/genuine/$name" | cut -d' ' -f1)"
  [ "$found" = "$sha256" ] || { echo "the downloaded archive is not the published one: $found"; return 1; }
  verify genuine "$work/genuine" "$name" 0 || return 1
  "$zc" verify-update "$work/genuine/$name" "$bundle" 2>&1 | grep -qx "verified: $sha256" \
    || { echo "the verifier did not name the archive's checksum"; return 1; }
}

realchain_refusals() {
  local bad=0
  [ -f "$work/genuine/$name" ] || { echo "not run: no genuine archive (see the step before)"; return 1; }
  cp "$work/genuine/$name" "$work/byte/$name" && printf 'x' >>"$work/byte/$name" || return 1
  cp "$work/genuine/$name" "$work/renamed/ZoneCloak-0.3.2-x27.zip" || return 1
  verify one-byte "$work/byte" "$name" 1 || bad=1
  verify renamed "$work/renamed" "ZoneCloak-0.3.2-x27.zip" 1 || bad=1
  [ "$bad" -eq 0 ]
}

failed=0
step "real chain: the published 0.3.1 archive verifies with the built-in trust ($id)" realchain_genuine || failed=1
step "real chain: one byte more, or another name, is refused ($id)" realchain_refusals || failed=1
if [ "$failed" -eq 0 ]; then
  verdict REALCHAIN PASS "0.3.1's archive and its GitHub attestation verify with the app's own verifier; a changed or renamed archive is refused" "data/realchain-$id.jsonl"
else
  verdict REALCHAIN FAIL "see the real chain steps" "data/realchain-$id.jsonl"
fi
[ "$failed" -eq 0 ]
