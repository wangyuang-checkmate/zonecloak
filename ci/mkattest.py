#!/usr/bin/env python3
"""Makes Sigstore bundles for tests: a throw-away certificate authority and transparency-log key,
and build attestations signed under them that have the shape of what GitHub's actions/attest
writes for a release zip.

The update check (Sources/ZCCore/SigstoreVerify.swift) believes a bundle only under a trust: an
authority, a log and the numbers of a repository and its owner. The real trust is Sigstore's and
is built in; nobody can sign under it at will, so tests cannot either. This makes a trust of its
own and signs under that:

  mkattest.py init <dir> [--repository-id N --owner-id N ...]
      A root and an intermediate CA (P-384), a log key (P-256), and <dir>/trust.json in the
      format SigstoreTrust reads. The private keys stay in <dir>; it is the whole secret.

  mkattest.py sign <dir> <artifact> --out <bundle.json> [knobs]
      A signing certificate laid out as Fulcio lays it out, an in-toto statement about the
      artifact, the DSSE envelope, the log's record and its signed entry timestamp, in a bundle
      of format v0.3. Every knob defaults to what the release workflow would produce; set one to
      a wrong value and the bundle is still validly signed, and must still be refused. Three
      knobs break one signature and nothing else (--sign-with-other-key, --sign-other-payload,
      --forge-certificate-signature): a verifier whose signature check said yes to everything
      would believe those bundles, so only the check itself can refuse them.

  mkattest.py alter <bundle.json> --out <bundle.json> --change WHAT
      Any bundle (a real one of GitHub's too) with exactly one signature broken, all else as it
      was: envelope-key (the envelope signed again by a key that is not the certificate's),
      envelope-payload (the same statement written with other bytes: the signature is over
      another body), certificate-signature (one bit of the certificate's own signature changed:
      not what its issuer signed). Each is refused by the signature check before the log's record
      is compared, so the verifier names that signature as the reason.

Needs Python 3 and the openssl command line, nothing else: `$ZC_OPENSSL` if set, else the one on
PATH (`alter` needs it for envelope-key only). Only `ecparam -genkey`, `ec -pubout` and `dgst -sign` are asked of it, which OpenSSL 1.1/3
and the LibreSSL that macOS ships as /usr/bin/openssl all have alike. The certificates are
written here, byte by byte, and only signed by openssl: its certificate commands differ between
the two families (dates to the second, an empty subject, arbitrary extensions), and a test needs
all three.

Nothing this writes is of any use against the built-in trust."""

import argparse
import base64
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time

OPENSSL = os.environ.get("ZC_OPENSSL") or "openssl"

FORMAT = "zonecloak-sigstore-trust-1"
MEDIA_TYPE = "application/vnd.dev.sigstore.bundle.v0.3+json"
FULCIO = "1.3.6.1.4.1.57264.1."
ECDSA_SHA384 = None  # set below, once the encoder exists


# ---- DER, as much as a certificate needs

def tlv(tag, content):
    n = len(content)
    if n < 0x80:
        head = bytes([n])
    else:
        size = (n.bit_length() + 7) // 8
        head = bytes([0x80 | size]) + n.to_bytes(size, "big")
    return bytes([tag]) + head + content


def seq(*items):
    return tlv(0x30, b"".join(items))


def der_set(*items):
    return tlv(0x31, b"".join(items))


def integer(n):
    return tlv(0x02, n.to_bytes(n.bit_length() // 8 + 1, "big"))


def oid(dotted):
    arcs = [int(a) for a in dotted.split(".")]
    out = bytearray()
    for arc in [arcs[0] * 40 + arcs[1]] + arcs[2:]:
        chunk = [arc & 0x7F]
        arc >>= 7
        while arc:
            chunk.append(0x80 | (arc & 0x7F))
            arc >>= 7
        out += bytes(reversed(chunk))
    return tlv(0x06, bytes(out))


def octets(content):
    return tlv(0x04, content)


def bits(content):
    return tlv(0x03, b"\x00" + content)


def utf8(text):
    return tlv(0x0C, text.encode())


def der_time(epoch):
    t = time.gmtime(epoch)
    if 1950 <= t.tm_year < 2050:
        return tlv(0x17, time.strftime("%y%m%d%H%M%SZ", t).encode())
    return tlv(0x18, time.strftime("%Y%m%d%H%M%SZ", t).encode())


def name(organization, common_name):
    return seq(der_set(seq(oid("2.5.4.10"), tlv(0x13, organization.encode()))),
               der_set(seq(oid("2.5.4.3"), tlv(0x13, common_name.encode()))))


def extension(dotted, value, critical=False):
    return seq(oid(dotted), *([tlv(0x01, b"\xff")] if critical else []), octets(value))


ECDSA_SHA384 = seq(oid("1.2.840.10045.4.3.3"))


def der_item(data, at):
    """(tag, first byte of the content, end of the content) of the DER item at this offset."""
    tag, first = data[at], data[at + 1]
    if first < 0x80:
        return tag, at + 2, at + 2 + first
    size = first & 0x7F
    return tag, at + 2 + size, at + 2 + size + int.from_bytes(data[at + 2:at + 2 + size], "big")


def der_children(data, start, end):
    items = []
    while start < end:
        item = der_item(data, start)
        items.append(item)
        start = item[2]
    return items


def flip_certificate_signature(certificate_der):
    """The certificate with the last bit of its signature's r changed: the same length and form
    (r stays a positive integer of its size), and no longer what its issuer signed."""
    _, start, end = der_item(certificate_der, 0)
    signature = der_children(certificate_der, start, end)[2]
    if signature[0] != 0x03:
        sys.exit("mkattest: the certificate's signature is not a BIT STRING")
    _, inner, inner_end = der_item(certificate_der, signature[1] + 1)  # after the unused-bits byte
    r = der_children(certificate_der, inner, inner_end)[0]
    changed = bytearray(certificate_der)
    changed[r[2] - 1] ^= 0x01
    return bytes(changed)


# ---- openssl, three commands of it

def run(*args):
    done = subprocess.run([OPENSSL, *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if done.returncode != 0:
        sys.exit("mkattest: %s %s failed: %s" % (OPENSSL, args[0], done.stderr.decode(errors="replace").strip()))
    return done.stdout


def new_key(path, curve):
    run("ecparam", "-name", curve, "-genkey", "-noout", "-out", path)
    os.chmod(path, 0o600)


def public_key(path):
    """The key's SubjectPublicKeyInfo, DER."""
    return run("ec", "-in", path, "-pubout", "-outform", "DER")


def sign(key, digest, message):
    """An ECDSA signature (DER) by the key at this path over the message."""
    with tempfile.TemporaryDirectory() as work:
        data = os.path.join(work, "message")
        with open(data, "wb") as f:
            f.write(message)
        return run("dgst", "-" + digest, "-sign", key, data)


def key_id(spki):
    """The subject key identifier: SHA-1 of the public point (the BIT STRING's bytes)."""
    point_length = 97 if len(spki) > 100 else 65
    return hashlib.sha1(spki[-point_length:]).digest()


def certificate(issuer, subject, spki, not_before, not_after, extensions, signing_key):
    serial = int.from_bytes(os.urandom(19), "big") | 1
    tbs = seq(tlv(0xA0, integer(2)), integer(serial), ECDSA_SHA384, issuer,
              seq(der_time(not_before), der_time(not_after)), subject, spki,
              tlv(0xA3, seq(*extensions)))
    return seq(tbs, ECDSA_SHA384, bits(sign(signing_key, "sha384", tbs)))


def pem(der):
    text = base64.b64encode(der).decode()
    lines = [text[i:i + 64] for i in range(0, len(text), 64)]
    return "-----BEGIN CERTIFICATE-----\n" + "\n".join(lines) + "\n-----END CERTIFICATE-----\n"


def b64(data):
    return base64.b64encode(data).decode()


def pae(payload_type, body):
    """DSSE's pre-authentication encoding: what an envelope's signature is over."""
    kind = payload_type.encode()
    return b"DSSEv1 %d %s %d %s" % (len(kind), kind, len(body), body)


def canonical(value):
    """JSON with the keys in order and no space: what the log signs and records."""
    return json.dumps(value, sort_keys=True, separators=(",", ":")).encode()


def read(path):
    with open(path, "rb") as f:
        return f.read()


def write(path, data):
    with open(path, "wb") as f:
        f.write(data)


# ---- init

ROOT_NAME = name("zonecloak.test", "test-root")
INTERMEDIATE_NAME = name("zonecloak.test", "test-intermediate")


def init(args):
    os.makedirs(args.dir, exist_ok=True)
    now = int(time.time())
    not_before = args.not_before if args.not_before is not None else now - 86400
    not_after = args.not_after if args.not_after is not None else now + 3650 * 86400
    inter_before = args.intermediate_not_before if args.intermediate_not_before is not None else not_before
    inter_after = args.intermediate_not_after if args.intermediate_not_after is not None else not_after

    def path(leaf):
        return os.path.join(args.dir, leaf)

    new_key(path("root.key.pem"), "secp384r1")
    new_key(path("intermediate.key.pem"), "secp384r1")
    new_key(path("log.key.pem"), "prime256v1")
    root_spki = public_key(path("root.key.pem"))
    inter_spki = public_key(path("intermediate.key.pem"))
    log_spki = public_key(path("log.key.pem"))

    ca_usage = extension("2.5.29.15", tlv(0x03, b"\x01\x06"), critical=True)  # keyCertSign, cRLSign
    root = certificate(ROOT_NAME, ROOT_NAME, root_spki, not_before, not_after, [
        ca_usage,
        extension("2.5.29.19", seq(tlv(0x01, b"\xff")), critical=True),
        extension("2.5.29.14", octets(key_id(root_spki))),
        extension("2.5.29.35", seq(tlv(0x80, key_id(root_spki)))),
    ], path("root.key.pem"))
    intermediate = certificate(ROOT_NAME, INTERMEDIATE_NAME, inter_spki, inter_before, inter_after, [
        ca_usage,
        extension("2.5.29.37", seq(oid("1.3.6.1.5.5.7.3.3"))),
        extension("2.5.29.19", seq(tlv(0x01, b"\xff"), integer(0)), critical=True),
        extension("2.5.29.14", octets(key_id(inter_spki))),
        extension("2.5.29.35", seq(tlv(0x80, key_id(root_spki)))),
    ], path("root.key.pem"))

    write(path("root.der"), root)
    write(path("intermediate.der"), intermediate)
    write(path("log.pub.der"), log_spki)
    authority = {"certificates": [b64(intermediate), b64(root)],
                 "validFrom": args.valid_from if args.valid_from is not None else not_before}
    log = {"publicKey": b64(log_spki), "logID": b64(hashlib.sha256(log_spki).digest()),
           "validFrom": args.valid_from if args.valid_from is not None else not_before}
    if args.valid_until is not None:
        authority["validUntil"] = args.valid_until
        log["validUntil"] = args.valid_until
    trust = {"format": FORMAT, "certificateAuthority": authority, "transparencyLog": log,
             "identity": {"repositoryID": args.repository_id, "ownerID": args.owner_id}}
    write(path("trust.json"), json.dumps(trust, indent=2).encode() + b"\n")


# ---- sign

def sign_bundle(args):
    def path(leaf):
        return os.path.join(args.dir, leaf)

    trust = json.loads(read(path("trust.json")))
    issuer_dir = args.issuer_dir or args.dir
    issuer_key = os.path.join(issuer_dir, "intermediate.key.pem")
    issuer_spki = public_key(issuer_key)
    log_key = path("log.key.pem")
    log_id = hashlib.sha256(public_key(log_key)).digest()

    when = args.integrated_time if args.integrated_time is not None else int(time.time())
    # Fulcio issues for ten minutes, and the log records the signing a moment after.
    not_before = args.leaf_not_before if args.leaf_not_before is not None else when - 1
    not_after = args.leaf_not_after if args.leaf_not_after is not None else not_before + 600

    repository_id = args.repository_id or trust["identity"]["repositoryID"]
    owner_id = args.owner_id or trust["identity"]["ownerID"]
    repo = args.repo_uri
    owner_uri = repo.rsplit("/", 1)[0]
    workflow_path = ".github/workflows/" + args.workflow
    workflow_uri = "%s/%s@%s" % (repo, workflow_path, args.ref)
    signer_uri = args.signer_uri or workflow_uri
    build_config_uri = args.build_config_uri or signer_uri
    san = args.san or signer_uri
    run_uri = repo + "/actions/runs/1/attempts/1"

    artifact = read(args.artifact)
    digest = args.subject_digest or hashlib.sha256(artifact).hexdigest()
    subject_name = args.subject_name or os.path.basename(args.artifact)

    with tempfile.TemporaryDirectory() as work:
        leaf_key = os.path.join(work, "leaf.key.pem")
        new_key(leaf_key, "prime256v1")
        leaf_spki = public_key(leaf_key)

        def raw(number, text):
            return [extension(FULCIO + str(number), text.encode())]

        def wrapped(number, text):
            if number in args.omit:
                return []
            one = extension(FULCIO + str(number), text.encode() if number in args.unwrapped else utf8(text))
            return [one, one] if number in args.duplicate else [one]

        basic = [extension("2.5.29.19", seq(tlv(0x01, b"\xff")), critical=True)] if args.leaf_is_ca else []
        # The certificate names the intermediate as its issuer, by name and key identifier, and is
        # signed as it would sign it; with the knob, by a key of the same kind that is not its.
        certificate_key = issuer_key
        if args.forge_certificate_signature:
            certificate_key = os.path.join(work, "forger.key.pem")
            new_key(certificate_key, "secp384r1")
        # The order and the content of what Fulcio issues to a GitHub workflow run, less the
        # certificate-transparency timestamp (nothing here could sign one).
        leaf = certificate(INTERMEDIATE_NAME, seq(), leaf_spki, not_before, not_after, [
            extension("2.5.29.15", tlv(0x03, b"\x07\x80"), critical=True),  # digitalSignature
            extension("2.5.29.37", seq(oid(args.leaf_usage))),  # code signing
            *basic,
            extension("2.5.29.35", seq(tlv(0x80, key_id(issuer_spki)))),
            extension("2.5.29.17", seq(tlv(0x86, san.encode()), *[tlv(0x86, extra.encode()) for extra in args.extra_san]),
                      critical=not args.san_not_critical),
            *raw(1, args.issuer), *raw(2, args.trigger), *raw(3, args.commit), *raw(4, "ci"),
            *raw(5, repo[len("https://github.com/"):] if repo.startswith("https://github.com/") else repo),
            *raw(6, args.ref),
            *wrapped(8, args.issuer), *wrapped(9, signer_uri), *wrapped(10, args.commit),
            *wrapped(11, args.runner), *wrapped(12, repo), *wrapped(13, args.commit),
            *wrapped(14, args.ref), *wrapped(15, repository_id), *wrapped(16, owner_uri),
            *wrapped(17, owner_id), *wrapped(18, build_config_uri), *wrapped(19, args.commit),
            *wrapped(20, args.trigger), *wrapped(21, run_uri), *wrapped(22, "public"),
        ], certificate_key)

        statement = {
            "_type": args.statement_type,
            "subject": [{"name": subject_name, "digest": {"sha256": digest}}],
            "predicateType": args.predicate_type,
            "predicate": {
                "buildDefinition": {
                    "buildType": "https://actions.github.io/buildtypes/workflow/v1",
                    "externalParameters": {"workflow": {"ref": args.ref, "repository": repo, "path": workflow_path}},
                    "internalParameters": {"github": {
                        "event_name": args.trigger, "repository_id": repository_id,
                        "repository_owner_id": owner_id, "runner_environment": args.runner}},
                    "resolvedDependencies": [{"uri": "git+%s@%s" % (repo, args.ref),
                                              "digest": {"gitCommit": args.commit}}],
                },
                "runDetails": {"builder": {"id": workflow_uri}, "metadata": {"invocationId": run_uri}},
            },
        }
        payload = json.dumps(statement, separators=(",", ":")).encode()

        signing_key = leaf_key
        if args.sign_with_other_key:
            signing_key = os.path.join(work, "other.key.pem")
            new_key(signing_key, "prime256v1")
        signed_payload = payload
        if args.sign_other_payload:
            # The certificate's own key, over the statement about another file; the envelope and
            # the log's record carry this statement and that signature.
            signed_payload = payload.replace(digest.encode(), hashlib.sha256(b"another file").hexdigest().encode())
        signature = sign(signing_key, "sha256", pae(args.payload_type, signed_payload))

        # What the log recorded: by default this envelope; with the knob, a signing of something
        # else by the same certificate (a record that is genuine, and not about this bundle).
        recorded_payload, recorded_signature = payload, signature
        if args.body_for_other_envelope:
            recorded_payload = payload.replace(digest.encode(), hashlib.sha256(b"another file").hexdigest().encode())
            recorded_signature = sign(leaf_key, "sha256", pae(args.payload_type, recorded_payload))
        envelope = {"payload": b64(recorded_payload), "payloadType": args.payload_type,
                    "signatures": [{"sig": b64(recorded_signature)}]}
        body = canonical({"apiVersion": "0.0.1", "kind": "dsse", "spec": {
            "envelopeHash": {"algorithm": "sha256", "value": hashlib.sha256(canonical(envelope)).hexdigest()},
            "payloadHash": {"algorithm": "sha256", "value": hashlib.sha256(recorded_payload).hexdigest()},
            "signatures": [{"signature": b64(recorded_signature), "verifier": b64(pem(leaf).encode())}],
        }})
        entry_timestamp = sign(log_key, "sha256", canonical({
            "body": b64(body), "integratedTime": when, "logID": log_id.hex(), "logIndex": args.log_index}))

    bundle = {
        "mediaType": args.media_type,
        "verificationMaterial": {
            "tlogEntries": [{
                "logIndex": str(args.log_index),
                "logId": {"keyId": b64(log_id)},
                "kindVersion": {"kind": "dsse", "version": "0.0.1"},
                "integratedTime": str(when),
                "inclusionPromise": {"signedEntryTimestamp": b64(entry_timestamp)},
                "canonicalizedBody": b64(body),
            }],
            "timestampVerificationData": {},
            "certificate": {"rawBytes": b64(leaf)},
        },
        "dsseEnvelope": {"payload": b64(payload), "payloadType": args.payload_type,
                         "signatures": [{"sig": b64(signature)}]},
    }
    write(args.out, json.dumps(bundle, separators=(",", ":")).encode() + b"\n")
    print(hashlib.sha256(artifact).hexdigest())


# ---- alter

def alter(args):
    bundle = json.loads(read(args.bundle))
    envelope = bundle["dsseEnvelope"]
    payload = base64.b64decode(envelope["payload"])
    if args.change == "envelope-key":
        with tempfile.TemporaryDirectory() as work:
            other = os.path.join(work, "other.key.pem")
            new_key(other, "prime256v1")
            envelope["signatures"][0]["sig"] = b64(sign(other, "sha256", pae(envelope["payloadType"], payload)))
    elif args.change == "envelope-payload":
        rewritten = json.dumps(json.loads(payload), indent=1).encode()
        envelope["payload"] = b64(rewritten if rewritten != payload else payload + b"\n")
    else:
        material = bundle["verificationMaterial"]["certificate"]
        material["rawBytes"] = b64(flip_certificate_signature(base64.b64decode(material["rawBytes"])))
    write(args.out, json.dumps(bundle, separators=(",", ":")).encode() + b"\n")


def main():
    parser = argparse.ArgumentParser(description="Test trust and test attestations for the update check.")
    commands = parser.add_subparsers(dest="command", required=True)

    p = commands.add_parser("init", help="make a throw-away authority, log key and trust.json")
    p.add_argument("dir")
    p.add_argument("--repository-id", default="1001")
    p.add_argument("--owner-id", default="2002")
    p.add_argument("--not-before", type=int, help="the CA certificates' first second (default: a day ago)")
    p.add_argument("--not-after", type=int, help="their last second (default: in ten years)")
    p.add_argument("--intermediate-not-before", type=int)
    p.add_argument("--intermediate-not-after", type=int)
    p.add_argument("--valid-from", type=int, help="the trust's own span (default: from --not-before, no end)")
    p.add_argument("--valid-until", type=int)
    p.set_defaults(run=init)

    p = commands.add_parser("sign", help="attest an artifact under the trust in <dir>")
    p.add_argument("dir")
    p.add_argument("artifact")
    p.add_argument("--out", required=True)
    p.add_argument("--repo-uri", default="https://github.com/example-owner/example-repo")
    p.add_argument("--ref", default="refs/heads/main")
    p.add_argument("--trigger", default="push")
    p.add_argument("--runner", default="github-hosted")
    p.add_argument("--workflow", default="ci.yml", help="the workflow's file name")
    p.add_argument("--issuer", default="https://token.actions.githubusercontent.com")
    p.add_argument("--subject-name", help="default: the artifact's file name")
    p.add_argument("--integrated-time", type=int, help="when the log recorded it (default: now)")
    p.add_argument("--repository-id", help="default: the trust's")
    p.add_argument("--owner-id", help="default: the trust's")
    p.add_argument("--commit", default="0123456789abcdef0123456789abcdef01234567")
    p.add_argument("--log-index", type=int, default=1)
    p.add_argument("--signer-uri", help="the build signer URI (default: the workflow at the ref)")
    p.add_argument("--build-config-uri", help="default: the build signer URI")
    p.add_argument("--san", help="the subject alternative name (default: the build signer URI)")
    p.add_argument("--leaf-not-before", type=int, help="default: a second before --integrated-time")
    p.add_argument("--leaf-not-after", type=int, help="default: ten minutes after --leaf-not-before")
    p.add_argument("--issuer-dir", help="issue the certificate from the authority of another init directory")
    p.add_argument("--subject-digest", help="the SHA-256 the statement names (default: the artifact's)")
    p.add_argument("--predicate-type", default="https://slsa.dev/provenance/v1")
    p.add_argument("--statement-type", default="https://in-toto.io/Statement/v1")
    p.add_argument("--payload-type", default="application/vnd.in-toto+json")
    p.add_argument("--media-type", default=MEDIA_TYPE)
    p.add_argument("--omit", type=int, action="append", default=[], metavar="N",
                   help="leave Fulcio's extension 1.3.6.1.4.1.57264.1.N (8 to 22) out of the certificate")
    p.add_argument("--duplicate", type=int, action="append", default=[], metavar="N",
                   help="state that extension twice")
    p.add_argument("--unwrapped", type=int, action="append", default=[], metavar="N",
                   help="write that extension's value as bare text, as the old extensions 1 to 6 are")
    p.add_argument("--leaf-is-ca", action="store_true", help="mark the signing certificate as a CA")
    p.add_argument("--leaf-usage", default="1.3.6.1.5.5.7.3.3", metavar="OID",
                   help="the certificate's extended key usage (default: code signing)")
    p.add_argument("--san-not-critical", action="store_true")
    p.add_argument("--extra-san", action="append", default=[], metavar="URI",
                   help="a further URI in the subject alternative name")
    p.add_argument("--sign-with-other-key", action="store_true",
                   help="sign the envelope with a key that is not the certificate's")
    p.add_argument("--body-for-other-envelope", action="store_true",
                   help="have the log's record be of another signing by the same certificate")
    p.add_argument("--sign-other-payload", action="store_true",
                   help="sign, with the certificate's key, a statement about another file; the envelope carries this one")
    p.add_argument("--forge-certificate-signature", action="store_true",
                   help="sign the certificate with a key that is not the intermediate's (its names still say the intermediate)")
    p.set_defaults(run=sign_bundle)

    p = commands.add_parser("alter", help="break exactly one signature of an existing bundle")
    p.add_argument("bundle")
    p.add_argument("--out", required=True)
    p.add_argument("--change", required=True, choices=["envelope-key", "envelope-payload", "certificate-signature"])
    p.set_defaults(run=alter)

    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
