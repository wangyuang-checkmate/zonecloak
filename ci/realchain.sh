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
#   signatures   the genuine archive under its own name with GitHub's bundle changed in ONE signature
#                (ci/mkattest.py alter): the envelope signed again by another key, the envelope's
#                payload in other bytes, one bit of the certificate's own signature. Refused, and for
#                the reason of that signature (envelopeSignature, chainSignature): a signature check
#                that said yes to everything would refuse them too, but only later, for the log's
#                record (logEntryMismatch), which is why the reason is what is judged here.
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
mkdir -p "$work/genuine" "$work/byte" "$work/renamed" "$work/altered" "$data"

# verify CASE DIR NAME WANT [BUNDLE [SAID]]  Runs the verifier on DIR/NAME with BUNDLE (default: the
# fixture); WANT is the exit status expected, SAID the line it must print.
verify() {
  local case="$1" dir="$2" file="$3" want="$4" with="${5:-$bundle}" expected="${6:-}" said code
  said="$("$zc" verify-update "$dir/$file" "$with" 2>&1)"
  code=$?
  json_line "$data/realchain-$id.jsonl" "case=$case" "exit:=$code" "said=$said"
  echo "$case: exit $code: $said"
  [ "$code" -eq "$want" ] || { echo "$case: expected exit $want"; return 1; }
  [ -z "$expected" ] || [ "$said" = "$expected" ] || { echo "$case: expected the verifier to say '$expected'"; return 1; }
}

realchain_genuine() {
  local found url
  [ -n "${GITHUB_REPOSITORY:-}" ] || { echo "not run: the repository is not known here (GITHUB_REPOSITORY)"; return 1; }
  [ -f "$bundle" ] || { echo "the fixture $bundle is missing"; return 1; }
  url="https://github.com/$GITHUB_REPOSITORY/releases/download/v0.3.1/$name"
  # Measured: curl said "(3) URL rejected: Malformed input to a URL function" for this address on
  # all three runners (cause unknown; the same command works elsewhere). So: one plain try with
  # curl, its version and its verbose trace (no token is sent: none is in its environment) kept
  # for the next look, then Python's own client, which follows the redirect to the asset host.
  if ! env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --max-time 300 -o "$work/genuine/$name" "$url"; then
    { curl --version; printf 'url: %s\n' "$url"
      env -u GH_TOKEN -u GITHUB_TOKEN curl -sS -v -L --max-time 60 -o /dev/null "$url"; } 2>&1 \
      | sed -E 's/[0-9]{1,3}(\.[0-9]{1,3}){3}/<address>/g; s/[0-9a-fA-F]{0,4}(:[0-9a-fA-F]{0,4}){3,7}/<address>/g' \
      >"$data/realchain-curl-$id.txt"
    echo "curl could not download it (see data/realchain-curl-$id.txt); trying Python's client"
    env -u GH_TOKEN -u GITHUB_TOKEN python3 -I -c '
import shutil, sys, urllib.request
with urllib.request.urlopen(sys.argv[1], timeout=300) as answer, open(sys.argv[2], "wb") as out:
    shutil.copyfileobj(answer, out, 1 << 16)
' "$url" "$work/genuine/$name" || { echo "the published archive could not be downloaded"; return 1; }
  fi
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

# The genuine archive under its own name, and GitHub's bundle with one signature broken: each is
# refused for that signature.
realchain_signatures() {
  local bad=0 change reason candidate made
  [ -f "$work/genuine/$name" ] || { echo "not run: no genuine archive (see the step before)"; return 1; }
  for change in envelope-key envelope-payload certificate-signature; do
    made=""
    # Signing again (envelope-key) asks for openssl: the first one that can.
    for candidate in $(openssl_candidates); do
      if ZC_OPENSSL="$candidate" python3 ci/mkattest.py alter "$bundle" --out "$work/altered/$change.sigstore.json" --change "$change" \
           >"$work/altered/$change.txt" 2>&1; then
        made=1
        break
      fi
    done
    [ -n "$made" ] || { echo "not run: the bundle could not be altered ($change):"; cat "$work/altered/$change.txt" 2>/dev/null; bad=1; continue; }
    case "$change" in certificate-signature) reason=chainSignature ;; *) reason=envelopeSignature ;; esac
    verify "signature-$change" "$work/genuine" "$name" 1 "$work/altered/$change.sigstore.json" "refused: $reason" || bad=1
  done
  [ "$bad" -eq 0 ]
}

failed=0
step "real chain: the published 0.3.1 archive verifies with the built-in trust ($id)" realchain_genuine || failed=1
step "real chain: one byte more, or another name, is refused ($id)" realchain_refusals || failed=1
step "real chain: a broken signature of the envelope or of the certificate is refused for it ($id)" realchain_signatures || failed=1
if [ "$failed" -eq 0 ]; then
  verdict REALCHAIN PASS "0.3.1's archive and its GitHub attestation verify with the app's own verifier; a changed or renamed archive, and a broken signature in the bundle, are refused for what is wrong" "data/realchain-$id.jsonl"
else
  verdict REALCHAIN FAIL "see the real chain steps" "data/realchain-$id.jsonl"
fi
[ "$failed" -eq 0 ]
