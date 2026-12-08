#!/usr/bin/env bash
# The archives of the end-to-end update scenario (ci/z3update.sh), made by the build job right
# after ci/package.sh made the release's own archive, from the SAME binaries (nothing is built
# again), under other versions. Usage: ci/e2e-builds.sh <builder id>
#
# Everything goes to dist/e2e, never to dist/out: the workflow uploads it as the artifact
# e2e-<builder>, and the release job downloads app-* only, so none of it can reach a release.
#
#   ZoneCloak-9.0.0-<b>.zip        the update (newer than any build under test)
#   ZoneCloak-8.9.9-<b>.zip        older than 9.0.0: "not newer" once 9.0.0 is installed
#   ZoneCloak-9.1.0-dev-<b>.zip    not a release
#   ZoneCloak-9.0.1-<b>.zip        a release whose helper cannot start (/usr/bin/false, packaged
#                                  and signed as the helper: every check of the bundle passes)
#   ZoneCloak-<self>-<b>.zip       this build as the release it is to become (VERSION without
#                                  "-dev"): what a released version (ci/plan.json "update_from")
#                                  installs with its own updater before the installer runs (z3)
#   <zip>.sigstore.json            each one signed under a throw-away trust (ci/mkattest.py)
#   trust.json                     that trust, in the helper's test-trust format
#   wrong-subject.sigstore.json    a valid bundle, about the 8.9.9 archive (served with other-bytes.zip
#                                  under 9.0.0's name: the bundle of another artifact)
#   older-as-newer.sigstore.json   8.9.9's bytes, attested under the name ZoneCloak-9.0.5-<b>.zip
#   dev-as-release.sigstore.json   9.1.0-dev's bytes, attested under the name ZoneCloak-9.1.0-<b>.zip
#   tampered.zip                   the 9.0.0 archive with one byte appended
#   other-bytes.zip                the 9.0.0 archive with two other bytes appended
#   sig-<case>.zip                 the 9.0.0 archive with a zip comment of its own (bytes of its own, and
#                                  still a whole archive), and
#   sig-<case>.sigstore.json       its bundle under 9.0.0's name with ONE signature broken and all else
#                                  right (digest, name, version, identity): other-key (the envelope
#                                  signed by a key that is not the certificate's), other-payload (the
#                                  certificate's key signed another statement than the envelope
#                                  carries), forged-cert (the certificate not signed by the
#                                  intermediate). Only the signature check can refuse them.
#
# Bytes, not names, are what the agent remembers of a refused archive (seven days, by its SHA-256):
# every refusal of the scenario uses bytes of its own, and none of them is 9.0.0's or 9.0.1's,
# which must still be installed (and rolled back) after the refusals.
#   build-<version>-<b>.json       ci/package.sh's record of each (code hashes, checksum)
#   e2e.json                       what is here and which openssl made the trust; or, when no
#                                  openssl could, status "not run: no usable openssl" (z3 then
#                                  records its update checks as not run: visible, never skipped)
#
# The trust's private keys stay in a temporary folder of this job and are removed at its end.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
cd "$ZC_ROOT" || exit 1

builder="${1:-local}"
# This build under the release's version: "0.4.1-dev" is made as 0.4.1.
self_version="$(tr -d '[:space:]' <VERSION)"
self_version="${self_version%-dev}"
out=dist/e2e
work=dist/e2e-work
rm -rf "$out" "$work"
mkdir -p "$out" "$work" || exit 1
keys="$(mktemp -d "${RUNNER_TEMP:-/tmp}/zc-e2e-trust.XXXXXX")" || exit 1
# shellcheck disable=SC2317,SC2329  # called from the EXIT trap
e2e_clean_up() { rm -rf "$keys" "$work"; }
trap e2e_clean_up EXIT

# e2e_status STATUS [OPENSSL]  Writes e2e.json: the status, the openssl, and each archive's facts.
e2e_status() {
  python3 - "$out" "$builder" "$1" "${2:-}" "$self_version" <<'PY'
import glob, hashlib, json, os, subprocess, sys
out, builder, status, openssl, self_version = sys.argv[1:6]
archives = {}
for version in ("9.0.0", "8.9.9", "9.1.0-dev", "9.0.1", self_version):
    name = "ZoneCloak-%s-%s.zip" % (version, builder)
    path = os.path.join(out, name)
    if not os.path.isfile(path):
        continue
    record = {}
    try:
        record = json.load(open(os.path.join(out, "build-%s-%s.json" % (version, builder))))
    except (OSError, ValueError):
        pass
    archives[version] = {"zip": name, "size": os.path.getsize(path),
                         "sha256": hashlib.sha256(open(path, "rb").read()).hexdigest(),
                         "cdhash": record.get("cdhash", {}),
                         "bundle": os.path.exists(path + ".sigstore.json")}
version = ""
if openssl:
    try:
        version = subprocess.run([openssl, "version"], capture_output=True, text=True, timeout=20).stdout.strip()
    except Exception as error:
        version = "unavailable: %s" % type(error).__name__
facts = {"schema": 1, "builder": builder, "status": status, "openssl": openssl, "opensslVersion": version,
         "self": self_version,
         "archives": archives,
         "bundles": sorted(os.path.basename(p) for p in glob.glob(os.path.join(out, "*.sigstore.json")))}
json.dump(facts, open(os.path.join(out, "e2e.json"), "w"), indent=1, sort_keys=True)
print(json.dumps(facts, indent=1, sort_keys=True))
PY
}

# --- the archives ------------------------------------------------------------------------------------
for version in 9.0.0 8.9.9 9.1.0-dev 9.0.1 "$self_version"; do
  helper=""
  [ "$version" = 9.0.1 ] && helper=/usr/bin/false
  log "packaging $version"
  if ! ZC_PACKAGE_VERSION="$version" ZC_PACKAGE_OUT="$work/$version" ZC_PACKAGE_HELPER="$helper" ci/package.sh "$builder"; then
    echo "the archive of $version could not be made"
    e2e_status "not run: the archive of $version could not be made"
    exit 1
  fi
  mv "$work/$version/ZoneCloak-$version-$builder.zip" "$out/" || exit 1
  mv "$work/$version/build-$builder.json" "$out/build-$version-$builder.json" || exit 1
done
zip_of() { printf '%s/ZoneCloak-%s-%s.zip' "$out" "$1" "$builder"; }

# The archive of the update with one byte more: the same name, other bytes.
cp "$(zip_of 9.0.0)" "$out/tampered.zip" && printf 'x' >>"$out/tampered.zip" || exit 1
# Bytes of their own for the bundle of another artifact.
cp "$(zip_of 9.0.0)" "$out/other-bytes.zip" && printf 'zc' >>"$out/other-bytes.zip" || exit 1

# zip_variant SOURCE OUT COMMENT  The archive with COMMENT as its zip comment: other bytes, and
# still an archive any unzip reads as the same files (the comment is the last field of the end
# record, after which nothing follows).
zip_variant() {
  python3 - "$@" <<'PY'
import struct, sys
source, out, comment = sys.argv[1], sys.argv[2], sys.argv[3].encode()
data = open(source, "rb").read()
end = data.rfind(b"PK\x05\x06")
if end < 0 or len(data) - end - 22 != struct.unpack("<H", data[end + 20:end + 22])[0]:
    sys.exit("%s: no end record that ends the archive" % source)
open(out, "wb").write(data[:end + 20] + struct.pack("<H", len(comment)) + comment)
PY
}
for sig_case in other-key other-payload forged-cert; do
  zip_variant "$(zip_of 9.0.0)" "$out/sig-$sig_case.zip" "zonecloak-ci $sig_case" || exit 1
done

# --- the throw-away trust and the bundles -------------------------------------------------------------
# The first openssl that can make the trust and sign with it is used for everything.
used=""
for candidate in $(openssl_candidates); do
  rm -rf "${keys:?}"/*
  if ZC_OPENSSL="$candidate" python3 ci/mkattest.py init "$keys" >"$work/init.txt" 2>&1 \
     && ZC_OPENSSL="$candidate" python3 ci/mkattest.py sign "$keys" "$(zip_of 9.0.0)" --out "$(zip_of 9.0.0).sigstore.json" >/dev/null 2>>"$work/init.txt"; then
    used="$candidate"
    break
  fi
  echo "$candidate could not make the test trust:"
  tail -n 5 "$work/init.txt"
done
if [ -z "$used" ]; then
  # Not a failure of the build: the release's own archive is fine. z3 says what was not run.
  e2e_status "not run: no usable openssl"
  exit 0
fi
cp "$keys/trust.json" "$out/trust.json" || exit 1
sign() { # sign ARCHIVE OUT [mkattest knobs...]
  local archive="$1" bundle="$2"
  shift 2
  ZC_OPENSSL="$used" python3 ci/mkattest.py sign "$keys" "$archive" --out "$bundle" "$@" >/dev/null || { echo "could not sign $bundle"; return 1; }
}
ok=1
for version in 8.9.9 9.1.0-dev 9.0.1 "$self_version"; do
  sign "$(zip_of "$version")" "$(zip_of "$version").sigstore.json" || ok=0
done
sign "$(zip_of 8.9.9)" "$out/wrong-subject.sigstore.json" || ok=0
sign "$(zip_of 8.9.9)" "$out/older-as-newer.sigstore.json" --subject-name "ZoneCloak-9.0.5-$builder.zip" || ok=0
sign "$(zip_of 9.1.0-dev)" "$out/dev-as-release.sigstore.json" --subject-name "ZoneCloak-9.1.0-$builder.zip" || ok=0
sign "$out/sig-other-key.zip" "$out/sig-other-key.sigstore.json" --subject-name "ZoneCloak-9.0.0-$builder.zip" --sign-with-other-key || ok=0
sign "$out/sig-other-payload.zip" "$out/sig-other-payload.sigstore.json" --subject-name "ZoneCloak-9.0.0-$builder.zip" --sign-other-payload || ok=0
sign "$out/sig-forged-cert.zip" "$out/sig-forged-cert.sigstore.json" --subject-name "ZoneCloak-9.0.0-$builder.zip" --forge-certificate-signature || ok=0
if [ "$ok" -ne 1 ]; then
  e2e_status "not run: the bundles could not all be signed" "$used"
  exit 1
fi
e2e_status ok "$used"
ls -la "$out"
