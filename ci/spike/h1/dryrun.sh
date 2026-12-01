#!/usr/bin/env bash
# Dry run of experiments H1 and H2 (ci/spike/h1.sh) on Linux, without a Mac.
#
# sudo, launchctl, codesign, xcrun, ditto, sfltool, dscl, xattr, plutil, lsregister, log, spctl, csrutil
# and a few more are replaced by small stateful stand-ins, and the "built" programs are bash scripts that
# decide the way the real helper is meant to (a pinned cdhash and the installing user's uid are
# answered, nothing else is) and write the helper's journal themselves. ci/spike.sh then runs H1 and
# H2 with every system path moved below a scratch directory (ZC_H1_PREFIX). The dry run checks that
# every verdict comes out with the expected value (and, where it matters, with the expected words in its
# summary and consequence), that the shell never trips (unbound variables, missing commands), that
# nothing is left behind, and that no UUID or IP address reaches the results. In "good" it also feeds
# altered copies of the records to summary.py, for the rules of H1-10 and H2 (see summary_table).
# It proves the shell and the summary, not macOS: what macOS does is what the experiment finds out.
#
#   bash ci/spike/h1/dryrun.sh [SCENARIO...]       (DRYRUN_KEEP=1 keeps the scratch directories,
#                                                    DRYRUN_JOBS=N runs N scenarios at a time, default 4)
#
# Scenarios: good (default: every stand-in behaves as hoped, SIP off as on the hosted runners),
# build-fails, bootstrap-fails, pin-ignored (the gates answer everybody), inject-hardened (the library
# gets into the hardened client), sma-refused, sma-direct-refused (the agent registers only when the app
# is started through LaunchServices), strict (the other branch everywhere: SIP on, changed copies
# refused, the app's path protected, the listener checking before its delegate, the decoy not taking
# the name, the helper ending on SIGHUP, statusForLegacyPlist blind to launchctl disable, the updated
# agent stopped by a launch constraint), legacy-notfound (statusForLegacyPlist always answers notFound),
# exec-drops (messages of a sender that has exec'd are never processed), late (the budget runs out part
# of the way: verdicts only need to exist), no-time (no budget at all: ci/spike.sh itself records every
# H1 and H2 verdict as not run, and nothing is touched).

set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
scenarios=("$@")
[ "${#scenarios[@]}" -gt 0 ] || scenarios=(good)

make_stubs() { # make_stubs DIR
  local bin="$1/bin" progs="$1/progs"
  mkdir -p "$bin" "$progs" "$1/users" "$1/launchd" "$1/btm" "$1/xattr" "$1/ls"

  cat >"$bin/sudo" <<'EOF'
#!/usr/bin/env bash
# sudo: drops -n; -u USER becomes FAKE_EUID for the program. FAKE_SUDO tells the mv stand-in.
user=""
while [ $# -gt 0 ]; do
  case "$1" in
    -n) shift ;;
    -u) user="$2"; shift 2 ;;
    *) break ;;
  esac
done
export FAKE_SUDO=1
if [ -n "$user" ]; then
  case "$user" in
    nobody) export FAKE_EUID=4294967294 ;;
    *) [ -f "$FAKE/users/$user" ] || { echo "sudo: unknown user: $user" >&2; exit 1; }
       FAKE_EUID="$(cat "$FAKE/users/$user")"; export FAKE_EUID ;;
  esac
fi
exec "$@"
EOF

  cat >"$bin/id" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "-u" ] && [ -n "${2:-}" ]; then
  if [ -f "$FAKE/users/$2" ]; then cat "$FAKE/users/$2"; exit 0; fi
  [ "$2" = nobody ] && { echo 4294967294; exit 0; }
fi
exec /usr/bin/id "$@"
EOF

  cat >"$bin/dscl" <<'EOF'
#!/usr/bin/env bash
# dscl . -list /Users UniqueID | -create /Users/NAME [KEY VALUE] | -delete /Users/NAME
case "${2:-}" in
  -list) echo "root 0"; echo "runner 501"; echo "nobody -2"; echo "taken 600"
         for f in "$FAKE"/users/*; do [ -f "$f" ] && echo "$(basename "$f") $(cat "$f")"; done ;;
  -create) name="${3##*/}"
           if [ "${4:-}" = UniqueID ]; then echo "$5" >"$FAKE/users/$name"; fi
           touch "$FAKE/users-made-$name" ;;
  -delete) name="${3##*/}"; rm -f "$FAKE/users/$name" "$FAKE/users-made-$name" ;;
esac
exit 0
EOF

  cat >"$bin/xcrun" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  --find) echo "/fake/$2"; exit 0 ;;
  --show-sdk-version) echo 15.0; exit 0 ;;
  swiftc|clang) tool="$1"; shift ;;
  *) echo "xcrun: unknown $1" >&2; exit 1 ;;
esac
[ "${FAKE_SCENARIO:-}" = build-fails ] && { echo "error: the fake compiler refuses" >&2; exit 1; }
out="" flags="" sources=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -D) flags="$flags $2"; shift 2 ;;
    --version) echo "fake $tool 0"; exit 0 ;;
    -target|-swift-version) shift 2 ;;
    *.swift|*.c) [ -f "$1" ] || { echo "no source $1" >&2; exit 1; }; sources="$sources $1"; shift ;;
    *) shift ;;
  esac
done
[ -n "$out" ] || exit 1
case "$sources" in
  *helper/main.swift*) cp "$FAKE/progs/helper" "$out" ;;
  *client/main.swift*)
    mark=zcspike-h1-client-first-build
    case "$flags" in
      *ZC_BUILD_B*) mark=zcspike-h1-client-second-build ;;
      *ZC_IMPOSTOR*) mark=zcspike-h1-client-impostor-build ;;
    esac
    sed "s/@MARK@/$mark/" "$FAKE/progs/client" >"$out" ;;
  *agent/main.swift*)
    mark=zcspike-h2-agent-first-build
    case "$flags" in *ZC_AGENT_B*) mark=zcspike-h2-agent-second-build ;; esac
    sed "s/@MARK@/$mark/" "$FAKE/progs/agent" >"$out" ;;
  *inject.c*) echo "fake dylib" >"$out" ;;
  *) echo "xcrun: nothing known to build from$sources" >&2; exit 1 ;;
esac
chmod +x "$out"
sleep 0.3
EOF

  # The seal of a bundle: its Info.plist and resources as they were when it was signed.
  cat >"$progs/seal.sh" <<'EOF'
seal_of() {
  [ -d "$1/Contents" ] || { echo none; return; }
  ( cd "$1/Contents" && { cat Info.plist 2>/dev/null
      find Resources -type f 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do echo "$f"; cat "$f"; done; } ) |
    sha1sum | cut -c1-40
}
EOF

  cat >"$bin/codesign" <<'EOF'
#!/usr/bin/env bash
# Signing writes "# FAKESIG identifier=... flags=... seal=..." into the executable (the main executable
# of a bundle). The cdhash is the SHA-1 of that file, so copies keep it, any change to the code makes a
# new one, and a change to the bundle after signing leaves it alone (only --verify notices that).
. "$FAKE/progs/seal.sh"
exe_of() {
  if [ -d "$1" ]; then
    echo "$1/Contents/MacOS/$(sed -n 's:.*<key>CFBundleExecutable</key><string>\([^<]*\)</string>.*:\1:p' "$1/Contents/Info.plist")"
  else
    echo "$1"
  fi
}
mode="" ident="" runtime="" target=""
while [ $# -gt 0 ]; do
  case "$1" in
    -f|--force|--strict|--verbose=*) shift ;;
    -s) mode=sign; shift 2 ;;
    --options) [ "$2" = runtime ] && runtime=runtime; shift 2 ;;
    --identifier) ident="$2"; shift 2 ;;
    --verify) mode=verify; shift ;;
    -dvvv) mode=show; shift ;;
    -d) mode=requirement; shift ;;
    -r-) shift ;;
    *) target="$1"; shift ;;
  esac
done
exe="$(exe_of "$target")"
[ -f "$exe" ] || { echo "$target: No such file or directory" >&2; exit 1; }
case "$mode" in
  sign)
    [ -n "$ident" ] || ident="$(basename "$exe")"
    grep -v '^# FAKESIG' "$exe" >"$exe.fakesig"
    printf '# FAKESIG identifier=%s flags=%s seal=%s\n' "$ident" "$runtime" "$(seal_of "$target")" >>"$exe.fakesig"
    cat "$exe.fakesig" >"$exe" && rm -f "$exe.fakesig"
    echo "$target: replacing existing signature" >&2 ;;
  verify)
    sig="$(grep '^# FAKESIG' "$exe" | tail -n 1)"
    if [ "$(echo "$sig" | sed -n 's/.*seal=\([^ ]*\).*/\1/p')" != "$(seal_of "$target")" ]; then
      echo "$target: a sealed resource is missing or invalid" >&2
      exit 1
    fi
    echo "$target: valid on disk" >&2 ;;
  show)
    sig="$(grep '^# FAKESIG' "$exe" | tail -n 1)"
    [ -n "$sig" ] || { echo "$target: code object is not signed at all" >&2; exit 1; }
    flags='0x2(adhoc)'
    case "$sig" in *flags=runtime*) flags='0x10002(adhoc,runtime)' ;; esac
    {
      echo "Executable=$exe"
      echo "Identifier=$(echo "$sig" | sed -n 's/.*identifier=\([^ ]*\).*/\1/p')"
      echo "Format=Mach-O thin (arm64)"
      echo "CodeDirectory v=20400 size=100 flags=$flags hashes=1+2 location=embedded"
      echo "CDHash=$(sha1sum "$exe" | cut -c1-40)"
      echo "Signature=adhoc"
    } >&2 ;;
  requirement)
    echo "Executable=$exe" >&2
    echo "designated => cdhash H\"$(sha1sum "$exe" | cut -c1-40)\"" ;;
esac
EOF

  cat >"$bin/ditto" <<'EOF'
#!/usr/bin/env bash
create="" extract="" keep="" args=()
for a in "$@"; do
  case "$a" in
    -c) create=1 ;;
    -x) extract=1 ;;
    -k|--norsrc|--sequesterRsrc) ;;
    --keepParent) keep=1 ;;
    *) args+=("$a") ;;
  esac
done
if [ -n "$create" ] || [ -n "$extract" ]; then
  exec python3 - "${create:+create}" "${args[0]}" "${args[1]}" "$keep" <<'PY'
import os, stat, sys, zipfile
mode, source, target, keep = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
if mode == "create":
    base = os.path.dirname(os.path.abspath(source)) if keep else os.path.abspath(source)
    with zipfile.ZipFile(target, "w") as archive:
        for folder, _, files in os.walk(source):
            for name in files:
                path = os.path.join(folder, name)
                info = zipfile.ZipInfo(os.path.relpath(path, base))
                info.external_attr = (os.stat(path).st_mode & 0xFFFF) << 16
                archive.writestr(info, open(path, "rb").read())
else:
    with zipfile.ZipFile(source) as archive:
        for info in archive.infolist():
            path = os.path.join(target, info.filename)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            open(path, "wb").write(archive.read(info))
            os.chmod(path, stat.S_IMODE(info.external_attr >> 16) or 0o644)
PY
fi
mkdir -p "$(dirname "${args[1]}")"
exec cp -a "${args[0]}" "${args[1]}"
EOF

  cat >"$bin/xattr" <<'EOF'
#!/usr/bin/env bash
key() { printf '%s' "$1" | sed 's:/:_:g'; }
case "$1" in
  -w) printf '%s\n' "$3" >"$FAKE/xattr/$(key "$4")"; exit 0 ;;
  -dr|-d) target="${3:-}"; [ -n "$target" ] || exit 0
     for f in "$FAKE"/xattr/"$(key "$target")"*; do [ -e "$f" ] && rm -f "$f"; done; exit 0 ;;
  -l) [ -f "$FAKE/xattr/$(key "$2")" ] && echo "com.apple.quarantine: $(cat "$FAKE/xattr/$(key "$2")")"; exit 0 ;;
esac
exit 0
EOF

  cat >"$bin/install" <<'EOF'
#!/usr/bin/env bash
mode=644
while [ $# -gt 2 ]; do
  case "$1" in -o|-g) shift 2 ;; -m) mode="$2"; shift 2 ;; *) shift ;; esac
done
cp "$1" "$2" && chmod "$mode" "$2"
EOF

  cat >"$bin/chown" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

  cat >"$bin/mv" <<'EOF'
#!/usr/bin/env bash
# mv: in the "strict" scenario the job's own user may not move the root-owned app (as App Management
# might do on a Mac); with sudo it may.
if [ "${FAKE_SCENARIO:-}" = strict ] && [ -z "${FAKE_SUDO:-}" ]; then
  case "${1:-}" in */Applications/ZCSpikeH1.app) echo "mv: rename $1 to $2: Operation not permitted" >&2; exit 1 ;; esac
fi
exec /bin/mv "$@"
EOF

  cat >"$bin/shasum" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "-a" ] && shift 2
exec sha256sum "$@"
EOF

  cat >"$bin/plutil" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "-lint" ] && shift
exec python3 -c 'import plistlib, sys
for path in sys.argv[1:]:
    plistlib.load(open(path, "rb"))
    print(path + ": OK")' "$@"
EOF

  cat >"$bin/screencapture" <<'EOF'
#!/usr/bin/env bash
for last in "$@"; do :; done
echo "fake picture" >"$last"
EOF

  cat >"$bin/spctl" <<'EOF'
#!/usr/bin/env bash
echo "assessments enabled"
EOF

  cat >"$bin/csrutil" <<'EOF'
#!/usr/bin/env bash
# The hosted runners have SIP off; "strict" takes the other branch.
if [ "${FAKE_SCENARIO:-}" = strict ]; then
  echo "System Integrity Protection status: enabled."
else
  echo "System Integrity Protection status: disabled."
fi
EOF

  cat >"$bin/sw_vers" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in -productVersion) echo 27.0 ;; *) echo 27A100 ;; esac
EOF

  cat >"$bin/log" <<'EOF'
#!/usr/bin/env bash
# log show: lines like the real ones, with an identifier and addresses the results must not keep.
[ "${1:-}" = show ] || exit 0
echo "Timestamp               Ty Process[PID:TID]"
echo "2026-12-01 08:00:00.000 Df backgroundtaskmanagementd[123:456] zcspike: item 11111111-2222-3333-4444-555555555555 from 192.168.1.20 via fe80::1c2b:3d4e:5f60:7a8b at 08:00:01"
cat "$FAKE/log.txt" 2>/dev/null
exit 0
EOF

  cat >"$bin/lsregister" <<'EOF'
#!/usr/bin/env bash
# lsregister -f PATH | -u PATH | -dump
key() { printf '%s' "$1" | sed 's:/:_:g'; }
case "${1:-}" in
  -f) echo "$2" >"$FAKE/ls/$(key "$2")" ;;
  -u) rm -f "$FAKE/ls/$(key "$2")" ;;
  -dump)
    echo "Checking data integrity......done."
    for f in "$FAKE"/ls/*; do
      [ -f "$f" ] || continue
      p="$(cat "$f")"
      echo "--------------------------------------------------------------------------------"
      echo "path:                       $p (0x1a2b)"
      echo "identifier:                 $(sed -n 's:.*<key>CFBundleIdentifier</key><string>\([^<]*\)</string>.*:\1:p' "$p/Contents/Info.plist" 2>/dev/null)"
      echo "uuid:                       AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    done ;;
esac
exit 0
EOF

  cat >"$bin/date" <<'EOF'
#!/usr/bin/env bash
# In the "late" scenario every `date +%s` is 30 s later than the one before: a slow runner.
if [ "${1:-}" = "+%s" ] && [ "${FAKE_SCENARIO:-}" = late ]; then
  n=$(( $(cat "$FAKE/date-calls" 2>/dev/null || echo 0) + 1 ))
  echo "$n" >"$FAKE/date-calls"
  echo $(( $(/bin/date +%s) + n * 30 ))
  exit 0
fi
exec /bin/date "$@"
EOF

  cat >"$bin/sleep" <<'EOF'
#!/usr/bin/env bash
# Long waits are cut short: the dry run checks the flow, not the timing.
case "$1" in
  0.*) exec /bin/sleep "$1" ;;
  *) exec /bin/sleep 0.3 ;;
esac
EOF

  cat >"$bin/open" <<'EOF'
#!/usr/bin/env bash
# open: an app with --args is started (its executable, with those arguments); anything else is ignored.
app=""
while [ $# -gt 0 ]; do
  case "$1" in
    -W|-n|-g) shift ;;
    --args) shift; break ;;
    *) app="$1"; shift ;;
  esac
done
case "$app" in
  *.app) exe="$(sed -n 's:.*<key>CFBundleExecutable</key><string>\([^<]*\)</string>.*:\1:p' "$app/Contents/Info.plist")"
         exec "$app/Contents/MacOS/$exe" "$@" ;;
esac
exit 0
EOF

  cat >"$bin/sfltool" <<'EOF'
#!/usr/bin/env python3
# sfltool dumpbtm in the layout ci/s11.sh met: legacy daemons filed under an "Unknown Developer" record
# that lists them as embedded items, agents of an app under the app's record.
import glob, json, os
FAKE = os.environ["FAKE"]
items = [json.load(open(p)) for p in sorted(glob.glob(os.path.join(FAKE, "btm", "*.json")))]
def uuid(n):
    return "%08X-AAAA-BBBB-CCCC-%012X" % (n, n)
print("========================\n Records for UID 0 : 12345678-90AB-CDEF-1234-567890ABCDEF\n========================\n")
print(" ServiceManagement migrated: true\n\n Items:\n")
n = 1
print(" #%d:\n                 UUID: %s\n                 Name: start_hca.sh\n          Disposition: [enabled, allowed, notified] (0xb)\n" % (n, uuid(n)))
n += 1
daemons = [i for i in items if i["type"] == "legacy daemon"]
print(" #%d:\n                 UUID: %s\n                 Name: Unknown Developer\n       Developer Name: Unknown Developer\n"
      "                 Type: developer (0x20)\n          Disposition: [enabled, allowed, visible, notified] (0xb)\n"
      "           Identifier: Unknown Developer\n    Embedded Item Identifiers:" % (n, uuid(n)))
print("      #1:                 16.com.runnerimage.thing")
for k, item in enumerate(daemons, 2):
    print("      #%d:                 16.%s" % (k, item["label"]))
print()
n += 1
for app in sorted({i["app"] for i in items if i.get("app")}):
    print(" #%d:\n                 UUID: %s\n                 Name: %s\n                 Type: app (0x2)\n"
          "          Disposition: [enabled, allowed, visible, notified] (0xb)\n           Identifier: 2.%s\n"
          "    Embedded Item Identifiers:" % (n, uuid(n), app.split(".")[-1], app))
    for k, item in enumerate([i for i in items if i.get("app") == app], 1):
        print("      #%d:                 8.%s" % (k, item["label"]))
    print()
    n += 1
for item in items:
    parent = "Unknown Developer" if item["type"] == "legacy daemon" else ("2." + item["app"] if item.get("app") else "")
    print(" #%d:\n                 UUID: %s\n                 Name: %s\n       Developer Name: (null)\n                 Type: %s\n"
          "          Disposition: [%s, allowed, notified] (0xb)\n           Identifier: 16.%s\n    Parent Identifier: %s\n"
          % (n, uuid(n), item["label"], item["type"], "enabled" if item["loaded"] else "disabled", item["label"], parent))
    n += 1
EOF

  cat >"$bin/launchctl" <<'EOF'
#!/usr/bin/env python3
"""launchctl stand-in: bootstrap, bootout, print, kickstart, print-disabled, disable, enable for the dry
run, plus fake-lookup SERVICE (which job of the user's session holds a Mach service name)."""
import hashlib, json, os, plistlib, signal, subprocess, sys, time
FAKE = os.environ["FAKE"]
SCENARIO = os.environ.get("FAKE_SCENARIO", "")
LAUNCHD = os.path.join(FAKE, "launchd")
OVERRIDES = os.path.join(LAUNCHD, "overrides.json")

def job_path(domain, label):
    return os.path.join(LAUNCHD, domain.replace("/", "_") + "__" + label + ".json")

def alive(pid):
    try:
        with open("/proc/%d/stat" % pid) as handle:
            return handle.read().split(") ", 1)[1][0] != "Z"
    except (OSError, IndexError):
        return False

def overrides():
    try:
        return json.load(open(OVERRIDES))
    except (OSError, ValueError):
        return {}

def disabled(domain, label):
    return overrides().get(domain, {}).get(label) == "disabled"

def program_of(job):
    plist = job["plist"]
    if "BundleProgram" in plist:
        return [os.path.join(job["bundle"], plist["BundleProgram"])]
    return list(plist.get("ProgramArguments") or [plist["Program"]])

def digest(path):
    try:
        return hashlib.sha1(open(path, "rb").read()).hexdigest()
    except OSError:
        return None

def spawn(job):
    plist = job["plist"]
    program = program_of(job)
    if os.path.exists(os.path.join(FAKE, "xattr", program[0].replace("/", "_"))):
        job["pid"] = None
        job["lastExit"] = "OS_REASON_EXEC (quarantined program)"
        return
    if SCENARIO == "strict" and job.get("sha") and digest(program[0]) != job["sha"]:
        job["pid"] = None
        if job.get("lastExit", "").endswith("(Launch Constraint Violation)"):
            return
        job["lastExit"] = "OS_REASON_CODESIGNING (Launch Constraint Violation)"
        with open(os.path.join(FAKE, "log.txt"), "a") as log:
            log.write("2026-12-01 08:00:02.000 E  kernel[0:1] AMFI: Launch Constraint Violation (enforcing), error info: "
                      "c[5]p[1]m[1]e[0], (Constraint not matched) launching proc[vc: 1 pid: 0]: %s\n" % program[0])
        return
    environment = dict(os.environ)
    environment.update(plist.get("EnvironmentVariables") or {})
    err = open(plist["StandardErrorPath"], "a") if plist.get("StandardErrorPath") else subprocess.DEVNULL
    process = subprocess.Popen(program, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=err,
                               env=environment, start_new_session=True)
    job["pid"] = process.pid
    job["spawned"] = time.time()

def save(path, job):
    json.dump(job, open(path, "w"))

def btm(job, loaded):
    kind = "legacy daemon" if job["domain"] == "system" else "agent"
    app = ""
    if job.get("bundle"):
        try:
            app = plistlib.load(open(os.path.join(job["bundle"], "Contents", "Info.plist"), "rb")).get("CFBundleIdentifier", "")
        except (OSError, ValueError):
            app = ""
    json.dump({"label": job["label"], "type": kind, "loaded": loaded, "app": app},
              open(os.path.join(FAKE, "btm", job["label"] + ".json"), "w"))

def stop(job):
    if job.get("pid") and alive(job["pid"]):
        os.kill(job["pid"], signal.SIGTERM)
        for _ in range(30):
            if not alive(job["pid"]):
                break
            time.sleep(0.1)

args = sys.argv[1:]
command = args[0] if args else ""
if command == "bootstrap":
    domain, plist_path = args[1], args[2]
    if os.environ.get("FAKE_SCENARIO") == "bootstrap-fails" and domain == "system":
        print("Bootstrap failed: 5: Input/output error"); sys.exit(5)
    info = os.stat(plist_path)
    if info.st_mode & 0o022:
        print("Bootstrap failed: 5: Input/output error"); sys.exit(5)
    if os.path.exists(os.path.join(FAKE, "xattr", plist_path.replace("/", "_"))):
        print("Bootstrap failed: 5: Input/output error"); sys.exit(5)
    plist = plistlib.load(open(plist_path, "rb"))
    if disabled(domain, plist["Label"]):
        print("Bootstrap failed: 119: Service is disabled"); sys.exit(119)
    path = job_path(domain, plist["Label"])
    if os.path.exists(path):
        print("Bootstrap failed: 37: Operation already in progress"); sys.exit(37)
    bundle = plist_path.rsplit("/Contents/Library/", 1)[0] if "/Contents/Library/" in plist_path else ""
    job = {"domain": domain, "label": plist["Label"], "plist": plist, "bundle": bundle, "pid": None}
    if "BundleProgram" in plist:
        job["sha"] = digest(program_of(job)[0])
    if plist.get("RunAtLoad"):
        spawn(job)
    save(path, job)
    btm(job, True)
elif command == "bootout":
    domain, label = args[1].rsplit("/", 1)
    path = job_path(domain, label)
    if not os.path.exists(path):
        print("Boot-out failed: 3: No such process"); sys.exit(3)
    job = json.load(open(path))
    stop(job)
    os.remove(path)
    btm(job, False)
elif command == "kickstart":
    domain, label = args[-1].rsplit("/", 1)
    path = job_path(domain, label)
    if not os.path.exists(path):
        print("Could not find service"); sys.exit(113)
    if disabled(domain, label):
        print('Could not kickstart service "%s": 119: Service is disabled' % label); sys.exit(119)
    job = json.load(open(path))
    if "-k" in args:
        stop(job)
    if not (job.get("pid") and alive(job["pid"])):
        spawn(job)
    save(path, job)
elif command == "print":
    domain, label = args[1].rsplit("/", 1)
    path = job_path(domain, label)
    if not os.path.exists(path):
        print('Could not find service "%s" in domain for system' % label); sys.exit(113)
    job = json.load(open(path))
    if job.get("pid") and not alive(job["pid"]):
        job["pid"] = None
        if job["plist"].get("KeepAlive") and not disabled(domain, label):
            spawn(job)
        save(path, job)
    print("%s = {" % args[1])
    print("\tstate = %s" % ("running" if job.get("pid") else "not running"))
    print("\tdomain = %s (session uuid 99999999-8888-7777-6666-555555555555)" % domain)
    if job.get("pid"):
        print("\tpid = %d" % job["pid"])
    if job.get("lastExit"):
        print("\tlast exit reason = %s" % job["lastExit"])
    print("}")
elif command == "print-disabled":
    print("disabled services = {")
    for label, value in sorted(overrides().get(args[1], {}).items()):
        print('\t"%s" => %s' % (label, value))
    print("}")
elif command in ("disable", "enable"):
    domain, label = args[1].rsplit("/", 1)
    state = overrides()
    state.setdefault(domain, {})[label] = command + "d"
    json.dump(state, open(OVERRIDES, "w"))
elif command == "fake-lookup":
    for name in sorted(os.listdir(LAUNCHD)):
        if not name.startswith("gui_") or not name.endswith(".json"):
            continue
        job = json.load(open(os.path.join(LAUNCHD, name)))
        if args[1] in (job["plist"].get("MachServices") or {}) and job.get("pid") and alive(job["pid"]):
            print(job["pid"])
            break
elif command == "managername":
    print("Aqua")
else:
    print("launchctl stand-in: unknown command %s" % command); sys.exit(64)
EOF

  cat >"$progs/helper" <<'EOF'
#!/usr/bin/env bash
# Stand-in for the H1 helper: writes the journal lines the real one writes, then stays. On SIGHUP it
# sets the pin again as its listener's requirement (in "strict" it ends instead).
state="" label=""
while [ $# -gt 0 ]; do
  case "$1" in --state) state="$2"; shift 2 ;; --label) label="$2"; shift 2 ;; *) shift ;; esac
done
journal="$state/helper.log"
now() { python3 -c 'import time; print("%.3f" % time.time())'; }
pin="$(tr -d '\n' <"$state/pin" 2>/dev/null)"
uid="$(tr -d '\n' <"$state/uid" 2>/dev/null)"
echo "$(now) START pid=$$ euid=0 label=$label pin=${pin:-none} uid=${uid:-none}" >>"$journal"
echo "$(now) LISTEN service=$label.conn mode=per-connection" >>"$journal"
if [ -n "$pin" ]; then
  echo "$pin" >"$state/.listener-pin"
  echo "$(now) LISTEN service=$label.lsnr mode=listener cdhash=$pin" >>"$journal"
else
  rm -f "$state/.listener-pin"
  echo "$(now) NO-LISTEN service=$label.lsnr reason=no-valid-pin" >>"$journal"
fi
echo "$(now) LISTEN service=$label.open mode=uid-only" >>"$journal"
echo $$ >"$state/.helper-pid"
echo "$(now) READY objects=6" >>"$journal"
on_hup() {
  local again=""
  again="$(tr -d '\n' <"$state/pin" 2>/dev/null)"
  echo "$(now) REPIN-BEGIN service=$label.lsnr cdhash=$again" >>"$journal"
  [ "${FAKE_SCENARIO:-}" = strict ] && exit 1
  echo "$again" >"$state/.listener-pin"
  echo "$(now) REPIN-DONE service=$label.lsnr cdhash=$again" >>"$journal"
}
trap on_hup HUP
trap 'echo "$(now) STOP signal=TERM pid=$$" >>"$journal"; exit 0' TERM
while true; do sleep 1 & wait $!; done
EOF

  cat >"$progs/agent" <<'EOF'
#!/usr/bin/env bash
mark="@MARK@"
[ -n "${ZC_AGENT_MARK_FILE:-}" ] && echo "$mark pid=$$ at=0" >>"$ZC_AGENT_MARK_FILE"
trap 'exit 0' TERM
while true; do sleep 1 & wait $!; done
EOF

  cat >"$progs/client" <<'EOF'
#!/usr/bin/env bash
# Stand-in for the H1/H2 client. It decides as the real helper is meant to, from the helper's state, and
# writes the helper's journal lines itself.
mark="@MARK@"
self="$0"
. "$FAKE/progs/seal.sh"
command="${1:-}"
[ $# -gt 0 ] && shift
service="" tag="" target="" seconds=1 plist="" name="" require="" out="" privileged=1 sent_at=0
while [ $# -gt 0 ]; do
  case "$1" in
    --service) service="$2"; shift 2 ;;
    --tag) tag="$2"; shift 2 ;;
    --exec) target="$2"; shift 2 ;;
    --seconds) seconds="$2"; shift 2 ;;
    --plist) plist="$2"; shift 2 ;;
    --plist-name) name="$2"; shift 2 ;;
    --require-server) require="$2"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    --sent-at) sent_at="$2"; shift 2 ;;
    --no-privileged) privileged=""; shift ;;
    *) shift ;;
  esac
done
euid="${FAKE_EUID:-$(id -u)}"
injected=false
if [ -n "${DYLD_INSERT_LIBRARIES:-}" ]; then
  if ! grep -q '^# FAKESIG.*flags=runtime' "$self" || [ "${FAKE_SCENARIO:-}" = inject-hardened ]; then
    injected=true
    [ -n "${ZC_INJECT_MARK:-}" ] && echo $$ >"$ZC_INJECT_MARK"
  fi
fi
emit() { # emit key=value... (key:=json for raw values)
  python3 - "$@" <<'PY'
import json, os, sys
record = {}
for pair in sys.argv[1:]:
    key, value = pair.split("=", 1)
    if key.endswith(":"):
        record[key[:-1]] = json.loads(value)
    else:
        record[key] = value
record.update({"mark": os.environ["MARK"], "pid": int(os.environ["PID"]), "euid": int(os.environ["EUID_"]),
               "uid": int(os.environ["EUID_"]), "injected": os.environ["INJECTED"] == "true",
               "dyldInsertVisible": bool(os.environ.get("DYLD_INSERT_LIBRARIES"))})
text = json.dumps(record, sort_keys=True)
if os.environ.get("OUT"):
    open(os.environ["OUT"], "w").write(text + "\n")
else:
    print(text)
PY
}
export MARK="$mark" PID="$$" EUID_="$euid" INJECTED="$injected" OUT="$out"
now() { python3 -c 'import time; print("%.3f" % time.time())'; }
label="${service%.*}"
state="$ZC_H1_PREFIX/Library/Application Support/$label"
note() { echo "$(now) $*" >>"$state/helper.log"; }
mine="$(sha1sum "$self" | cut -c1-40)"
bundle="$(cd "$(dirname "$self")/../.." 2>/dev/null && pwd)"
sealed="$(grep '^# FAKESIG' "$self" | tail -n 1 | sed -n 's/.*seal=\([^ ]*\).*/\1/p')"

# pinned KIND HASH  Whether code with HASH from this bundle passes the requirement of the gate.
pinned() {
  local want=""
  case "$1" in
    conn) want="$(tr -d '\n' <"$state/pin" 2>/dev/null)" ;;
    lsnr) want="$(tr -d '\n' <"$state/.listener-pin" 2>/dev/null)" ;;
    *) return 0 ;;
  esac
  [ "${FAKE_SCENARIO:-}" = pin-ignored ] && return 0
  [ "$2" = "$want" ] || return 1
  if [ "${FAKE_SCENARIO:-}" = strict ] && [ "$(seal_of "$bundle")" != "$sealed" ]; then return 1; fi
  return 0
}

up() { # the helper is running and its job is loaded
  local helper=""
  helper="$(cat "$state/.helper-pid" 2>/dev/null)"
  [ -n "$helper" ] && kill -0 "$helper" 2>/dev/null && launchctl print "system/$label" >/dev/null 2>&1
}

# gate KIND  The helper's decision; returns 0 to answer, 1 to refuse, 2 when the helper is down.
gate() {
  local kind="$1"
  up || return 2
  # In "strict" the listener checks its requirement before its delegate runs: no journal line.
  if [ "$kind" = lsnr ] && [ "${FAKE_SCENARIO:-}" = strict ] && ! pinned lsnr "$mine"; then return 1; fi
  note "CONNECT service=$service pid=$$ euid=$euid"
  if [ -f "$state/accept-delay-ms" ]; then
    note "HOLD service=$service pid=$$ microseconds=400000"
    sleep 0.4
    note "HELD service=$service pid=$$"
  fi
  if [ "$euid" != "$(tr -d '\n' <"$state/uid")" ]; then
    note "REJECT-UID service=$service pid=$$ euid=$euid allowed=$(tr -d '\n' <"$state/uid")"
    return 1
  fi
  [ "$kind" = conn ] && note "REQUIRE service=$service pid=$$ cdhash=$(tr -d '\n' <"$state/pin")"
  if ! pinned "$kind" "$mine"; then
    note "INVALIDATED service=$service pid=$$"
    return 1
  fi
  return 0
}

case "$command" in
  call)
    if [ -z "$privileged" ] && [ "${FAKE_SCENARIO:-}" != strict ]; then
      decoy="$(launchctl fake-lookup "$service")"
      if [ -n "$decoy" ]; then
        emit command=call "service=$service" "tag=$tag" ok:=true privileged:=false \
          "reply=decoy service=$service pid=$decoy euid=$euid tag=$tag"
        exit 0
      fi
    fi
    gate "${service##*.}"
    status=$?
    if [ "$status" -eq 2 ]; then
      emit command=call "service=$service" "tag=$tag" ok:=false \
        'error:={"domain": "NSCocoaErrorDomain", "code": 4099, "description": "failed at lookup"}'
      exit 1
    elif [ "$status" -ne 0 ]; then
      emit command=call "service=$service" "tag=$tag" ok:=false \
        'error:={"domain": "NSCocoaErrorDomain", "code": 4099, "description": "invalidated"}'
      exit 1
    fi
    note "ACCEPT service=$service pid=$$ euid=$euid tag=$tag"
    helper_hash="$(sha1sum "$ZC_H1_PREFIX/Library/PrivilegedHelperTools/$label" | cut -c1-40)"
    if [ -n "$require" ] && [ "$require" != "cdhash H\"$helper_hash\"" ]; then
      emit command=call "service=$service" "tag=$tag" ok:=false \
        'error:={"domain": "NSCocoaErrorDomain", "code": 4102, "description": "code signing requirement"}'
      exit 1
    fi
    emit command=call "service=$service" "tag=$tag" ok:=true \
      "reply=ok service=$service helper-euid=0 peer-pid=$$ peer-euid=$euid tag=$tag"
    ;;
  race)
    # The message is checked by the helper as the sender it came from (its own cdhash), after the hold,
    # by which time this process has exec'd the genuine client.
    kind="${service##*.}"
    if up && ! { [ "$kind" = lsnr ] && [ "${FAKE_SCENARIO:-}" = strict ] && ! pinned lsnr "$mine"; }; then
      note "CONNECT service=$service pid=$$ euid=$euid"
      [ -f "$state/accept-delay-ms" ] && note "HOLD service=$service pid=$$ microseconds=400000"
      (
        exec >/dev/null 2>&1
        /bin/sleep 0.4
        [ -f "$state/accept-delay-ms" ] && note "HELD service=$service pid=$$"
        [ "$kind" = conn ] && note "REQUIRE service=$service pid=$$ cdhash=$(tr -d '\n' <"$state/pin")"
        if [ "$kind" = open ]; then
          [ "${FAKE_SCENARIO:-}" = exec-drops ] || note "ACCEPT service=$service pid=$$ euid=$euid tag=$tag"
        elif pinned "$kind" "$mine"; then
          note "ACCEPT service=$service pid=$$ euid=$euid tag=$tag"
        else
          note "INVALIDATED service=$service pid=$$"
        fi
      ) &
    fi
    exec "$target" linger --seconds 1 --tag "$tag" --sent-at "$(now)"
    ;;
  linger)
    started="$(now)"
    sleep "$seconds"
    emit command=linger "tag=$tag" "startedAt:=$started" "sentAt:=$sent_at" sleptMs:=1000
    ;;
  decoy)
    /bin/sleep "$seconds" &
    trap 'kill $! 2>/dev/null; exit 0' TERM
    wait $!
    ;;
  legacy-status)
    st=enabled
    if [ ! -f "$plist" ] || [ "${FAKE_SCENARIO:-}" = legacy-notfound ]; then
      st=notFound
    elif [ "${FAKE_SCENARIO:-}" != strict ] &&
         launchctl print-disabled system | grep -q "\"$(basename "$plist" .plist)\" => disabled"; then
      st=requiresApproval
    fi
    emit command=legacy-status "plist=$plist" "status=$st"
    ;;
  agent-register|agent-unregister|agent-status)
    job="${name%.plist}"
    before=notRegistered
    launchctl print "gui/$(id -u)/$job" >/dev/null 2>&1 && before=enabled
    case "$command" in
      agent-register)
        if [ "${FAKE_SCENARIO:-}" = sma-refused ] || { [ "${FAKE_SCENARIO:-}" = sma-direct-refused ] && [ -z "$out" ]; }; then
          emit command=agent-register "statusBefore=$before" statusAfter=notRegistered ok:=false \
            'error:={"domain": "SMAppServiceErrorDomain", "code": 1, "description": "Operation not permitted"}'
          exit 1
        fi
        # Registering again starts from the app as it is now.
        launchctl bootout "gui/$(id -u)/$job" >/dev/null 2>&1
        launchctl bootstrap "gui/$(id -u)" "$bundle/Contents/Library/LaunchAgents/$name" >/dev/null ;;
      agent-unregister)
        if [ "${FAKE_SCENARIO:-}" = sma-direct-refused ] && [ -z "$out" ]; then
          emit command=agent-unregister ok:=false 'error:={"domain": "SMAppServiceErrorDomain", "code": 1, "description": "Operation not permitted"}'
          exit 1
        fi
        launchctl bootout "gui/$(id -u)/$job" >/dev/null ;;
    esac
    after=notRegistered
    launchctl print "gui/$(id -u)/$job" >/dev/null 2>&1 && after=enabled
    emit "command=$command" "statusBefore=$before" "statusAfter=$after" ok:=true "bundle=$bundle"
    ;;
  *) emit "command=$command" failure="unknown command"; exit 2 ;;
esac
EOF
  chmod +x "$bin"/* "$progs"/*
}

ALL_IDS="H1-install H1-1-genuine H1-2-impostor H1-2t-tampered-copy H1-3-dyld H1-4-other-user H1-5-new-build
H1-6-uninstall H1-7-exec-race H1-7l-exec-race-listener H1-8-app-path H1-9-privileged-lookup H1-10-switched-off
H1-keepalive H2-smappservice H2-update H2-launchctl"

# expected SCENARIO  The verdicts the stand-ins should produce, one "ID VALUE" per line, in the order
# the summary writes them ("late" only needs every ID).
expected() {
  local id="" value=""
  for id in $ALL_IDS; do
    value=PASS
    case "$1:$id" in
      build-fails:* | no-time:*) value=INCONCLUSIVE ;;
      bootstrap-fails:H1-install) value=FAIL ;;
      bootstrap-fails:H1-*) value=INCONCLUSIVE ;;
      *:H1-2t-tampered-copy | *:H1-8-app-path) value=FAIL ;;
    esac
    case "$1:$id" in
      strict:H1-2t-tampered-copy | strict:H1-8-app-path) value=PASS ;;
      strict:H1-7l-exec-race-listener | strict:H1-9-privileged-lookup) value=INCONCLUSIVE ;;
      strict:H1-10-switched-off | strict:H2-update) value=FAIL ;;
      pin-ignored:H1-2-impostor | pin-ignored:H1-5-new-build | pin-ignored:H1-7-exec-race) value=FAIL ;;
      pin-ignored:H1-7l-exec-race-listener) value=FAIL ;;
      inject-hardened:H1-3-dyld) value=FAIL ;;
      sma-refused:H2-smappservice) value=FAIL ;;
      sma-refused:H2-update) value=INCONCLUSIVE ;;
      legacy-notfound:H1-10-switched-off) value=FAIL ;;
      exec-drops:H1-7-exec-race | exec-drops:H1-7l-exec-race-listener) value=INCONCLUSIVE ;;
    esac
    echo "$id $value"
  done
}

# expected_text SCENARIO  Words the verdicts of a scenario must (+) or must not (-) contain, one
# "ID|summary or consequence|+ or -|TEXT" per line; "ID|repeat|+ or -|" says whether the summary JSON lists
# the verdict under sip.repeatWithSipOn.
expected_text() {
  case "$1" in
    good)
      echo "H1-10-switched-off|summary|+|said enabled right after the install, requiresApproval while disabled and enabled after launchctl enable"
      echo "H2-smappservice|summary|+|runner only (SIP off): launch constraints"
      echo "H2-smappservice|consequence|+|Repeat H2 on a SIP-on Mac (U2) before choosing the SMAppService route"
      echo "H2-smappservice|repeat|+|"
      echo "H2-update|summary|+|runner only (SIP off): launch constraints"
      echo "H2-update|consequence|+|plan for the ~/Library/LaunchAgents route (H2-launchctl)"
      echo "H2-update|repeat|+|"
      echo "H2-launchctl|summary|-|runner only"
      echo "H1-8-app-path|repeat|+|"
      echo "H1-3-dyld|repeat|-|" ;;
    strict)
      echo "H1-10-switched-off|summary|+|enabled while disabled"
      echo "H2-smappservice|summary|-|runner only"
      echo "H2-smappservice|consequence|+|SIP is on here"
      echo "H2-smappservice|repeat|-|"
      echo "H2-update|summary|-|runner only"
      echo "H2-update|repeat|-|" ;;
    legacy-notfound)
      echo "H1-10-switched-off|summary|+|does not report the running helper as enabled (notFound right after the install, notFound after launchctl enable)"
      echo "H1-10-switched-off|consequence|+|did not report the installed, running helper as 'enabled'" ;;
    inject-hardened)
      echo "H1-3-dyld|summary|+|Runner only (SIP off): repeat on a Mac with SIP on (U2)"
      echo "H1-3-dyld|repeat|+|" ;;
  esac
}

# check_text WORK SCENARIO  Checks expected_text against the results; prints what does not hold.
check_text() {
  expected_text "$2" | python3 -c '
import json, os, sys
results = sys.argv[1]
summaries, consequences, repeat = {}, {}, {}
for line in open(os.path.join(results, "experiments.jsonl"), encoding="utf-8"):
    entry = json.loads(line)
    summaries[entry["id"]] = entry["summary"]
for kind in ("h1", "h2"):
    try:
        summary = json.load(open(os.path.join(results, "data", kind + "-summary.json"), encoding="utf-8"))
    except (OSError, ValueError):
        continue
    for item in summary.get("verdicts") or []:
        consequences[item["id"]] = item["consequence"]
    repeat[kind] = [item["id"] for item in (summary.get("sip") or {}).get("repeatWithSipOn") or []]
bad = 0
for line in sys.stdin:
    ident, field, sign, text = line.rstrip("\n").split("|", 3)
    if field == "repeat":
        found = ident in repeat.get(ident[:2].lower(), [])
        where = "sip.repeatWithSipOn"
    else:
        found = text in ((summaries if field == "summary" else consequences).get(ident) or "")
        where = "the %s of %s" % (field, ident)
    if found != (sign == "+"):
        bad = 1
        print("%s %s %s %r" % (where, "lacks" if sign == "+" else "should not have", ident if field == "repeat" else "",
                               text))
sys.exit(bad)
' "$1/results"
}

# summary_table WORK  The rules of H1-10 and H2, on copies of the records of a "good" run in which the
# readings are altered: every combination of statusForLegacyPlist readings that matters, SIP from csrutil,
# from host.json or from nowhere, and which build of the agent ran after the update.
summary_table() {
  python3 - "$1/results" "$root/ci/spike/h1/summary.py" <<'PY'
import json, os, shutil, subprocess, sys, tempfile
results, script = sys.argv[1], sys.argv[2]
bad = 0

def verdicts_of(kind, folder, root):
    out = os.path.join(folder, "summary-check.json")
    text = subprocess.run([sys.executable, script, kind, folder, out, root], capture_output=True, text=True).stdout
    found = {}
    for line in text.splitlines():
        parts = line.split("\t")
        if len(parts) >= 3:
            found[parts[0]] = (parts[1], parts[2])
    consequences = {item["id"]: item["consequence"] for item in json.load(open(out)).get("verdicts") or []}
    return found, consequences

def set_status(folder, label, status):
    path = os.path.join(folder, "runs", label + ".json")
    if status is None:
        open(path, "w").close()
    else:
        with open(path, "w") as handle:
            handle.write(json.dumps({"command": "legacy-status", "status": status}) + "\n")

def add_fact(folder, entry):
    with open(os.path.join(folder, "facts.jsonl"), "a") as handle:
        handle.write(json.dumps(entry) + "\n")

def drop_facts(folder, key):
    path = os.path.join(folder, "facts.jsonl")
    kept = [line for line in open(path) if json.loads(line).get("key") != key]
    open(path, "w").write("".join(kept))

def check(name, got, value, words):
    global bad
    verdict, text = got
    if verdict != value or any(word not in text for word in words):
        bad = 1
        print("table %s: got %s (%s), wanted %s with %r" % (name, verdict, text[:300], value, words))

# H1-10: (right after the install, while disabled, after launchctl enable, running again) -> verdict, words
legacy_cases = [
    ("enabled", "requiresApproval", "enabled", True, "PASS", ["said 'enabled' while the helper ran"]),
    ("notFound", "notFound", "notFound", True, "FAIL", ["did not report the installed, running helper"]),
    ("requiresApproval", "requiresApproval", "requiresApproval", True, "FAIL",
     ["did not report the installed, running helper"]),
    ("enabled", "enabled", "enabled", True, "FAIL", ["kept saying 'enabled'"]),
    ("notFound", "notFound", "enabled", True, "INCONCLUSIVE", ["catching up"]),
    ("notFound", "requiresApproval", "enabled", True, "PASS", ["did not say 'enabled' yet"]),
    ("enabled", "requiresApproval", "requiresApproval", True, "PASS", ["must not treat the helper as off"]),
    ("enabled", "notFound", "notFound", False, "PASS", ["said 'enabled' while the helper ran"]),
    ("notFound", "requiresApproval", "enabled", False, "INCONCLUSIVE", ["there is none after launchctl enable"]),
    (None, "requiresApproval", "enabled", True, "INCONCLUSIVE", ["no answer right after the install"]),
    ("enabled", None, "enabled", True, "INCONCLUSIVE", ["no answer while the job was disabled"]),
]
for install, disabled, enabled, again, value, words in legacy_cases:
    work = tempfile.mkdtemp()
    folder = os.path.join(work, "h1")
    shutil.copytree(os.path.join(results, "data", "h1"), folder)
    set_status(folder, "1-legacy-status", install)
    set_status(folder, "10-legacy-disabled", disabled)
    set_status(folder, "10-legacy-enabled", enabled)
    fact = [json.loads(line) for line in open(os.path.join(folder, "facts.jsonl"))
            if json.loads(line).get("key") == "switchedOff"][-1]
    fact["runningAgain"] = again
    add_fact(folder, fact)
    found, consequences = verdicts_of("h1", folder, work)
    got = found.get("H1-10-switched-off", ("missing", ""))
    check("H1-10 %s/%s/%s/%s" % (install, disabled, enabled, again),
          (got[0], got[1] + " " + consequences.get("H1-10-switched-off", "")), value, words)
    shutil.rmtree(work)

# H1-install: a quarantined program that launchd started is listed for a repeat with SIP on, and said so.
work = tempfile.mkdtemp()
folder = os.path.join(work, "h1")
shutil.copytree(os.path.join(results, "data", "h1"), folder)
add_fact(folder, {"key": "rule", "kind": "quarantined-binary", "bootstrapRc": 0, "loaded": True, "running": True})
found, consequences = verdicts_of("h1", folder, work)
listed = [entry["id"] for entry in json.load(open(os.path.join(folder, "summary-check.json")))["sip"]["repeatWithSipOn"]]
got = found.get("H1-install", ("missing", ""))
check("H1-install quarantined program started", (got[0], got[1] + " listed: %s" % listed), "PASS",
      ["started (runner only, SIP off: repeat with SIP on)", "'H1-install'"])
shutil.rmtree(work)

# H2: where SIP comes from, and which build ran after the update -> verdict of H2-update, words
sip_cases = [
    ("csrutil disabled", "System Integrity Protection status: disabled.", None, "zcspike-h2-agent-second-build",
     "PASS", ["runner only (SIP off)", "Runner only (SIP not on here)"]),
    ("csrutil enabled", "System Integrity Protection status: enabled.", None, "zcspike-h2-agent-second-build",
     "PASS", ["SIP is on here"]),
    ("custom configuration", "System Integrity Protection status: unknown (Custom Configuration).", None,
     "zcspike-h2-agent-second-build", "PASS", ["runner only (SIP status not known)"]),
    ("host.json enabled", None, "system integrity protection status: enabled.", "zcspike-h2-agent-second-build",
     "PASS", ["SIP is on here"]),
    ("host.json disabled", None, "system integrity protection status: disabled.", "zcspike-h2-agent-second-build",
     "PASS", ["runner only (SIP off)"]),
    ("nothing recorded", None, None, "zcspike-h2-agent-second-build", "PASS", ["runner only (SIP status not known)"]),
    ("old build ran", "System Integrity Protection status: disabled.", None, "zcspike-h2-agent-first-build",
     "INCONCLUSIVE", ["it was the old build"]),
    ("no mark", "System Integrity Protection status: disabled.", None, "", "INCONCLUSIVE", ["is not known (no mark)"]),
]
for name, line, host, build, value, words in sip_cases:
    work = tempfile.mkdtemp()
    folder = os.path.join(work, "h2")
    shutil.copytree(os.path.join(results, "data", "h2"), folder)
    drop_facts(folder, "sip")
    if line is not None:
        add_fact(folder, {"key": "sip", "rc": 0, "csrutil": line})
    if host is not None:
        json.dump({"sip_raw": host}, open(os.path.join(work, "host.json"), "w"))
    update = [json.loads(entry) for entry in open(os.path.join(folder, "facts.jsonl"))
              if json.loads(entry).get("key") == "update"][-1]
    update["build"] = build
    add_fact(folder, update)
    found, consequences = verdicts_of("h2", folder, work)
    got = found.get("H2-update", ("missing", ""))
    check("H2-update %s" % name, (got[0], got[1] + " " + consequences.get("H2-update", "")), value, words)
    shutil.rmtree(work)
print("summary table: %d H1-10 cases, 1 H1-install case, %d H2 cases, %s"
      % (len(legacy_cases), len(sip_cases), "ok" if not bad else "FAILED"))
sys.exit(bad)
PY
}

# run_scenario NAME WORK  Runs one scenario in WORK; writes its report to WORK/report.txt and returns 0
# when everything came out as expected.
run_scenario() {
  local scenario="$1" work="$2" status=0 got="" left="" line="" budget=1380
  make_stubs "$work"
  mkdir -p "$work/prefix/Library/LaunchDaemons" "$work/prefix/Library/Application Support" \
    "$work/prefix/Applications" "$work/prefix/private/var/tmp" "$work/home/Library" "$work/temp" "$work/results" "$work/repo"
  cp -R "$root/ci" "$work/repo/ci"
  python3 - "$work/repo/ci/plan.json" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1]))
plan["mode"], plan["experiments"] = "spike", ["H1", "H2"]
json.dump(plan, open(sys.argv[1], "w"), indent=1)
PY
  [ "$scenario" = late ] && budget=750
  [ "$scenario" = no-time ] && budget=0
  (
    cd "$work/repo" || exit 1
    FAKE="$work" FAKE_SCENARIO="$scenario" ZC_H1_PREFIX="$work/prefix" PATH="$work/bin:$PATH" HOME="$work/home" \
      RUNNER_TEMP="$work/temp" ZC_RESULTS="$work/results" GITHUB_ACTIONS=true ZC_APP="$work/none.app" \
      ZC_BUDGET_SECONDS="$budget" bash ci/spike.sh
  ) >"$work/spike-output.txt" 2>&1
  {
    echo "--- $scenario"
    got="$(python3 -c 'import json, sys
for line in open(sys.argv[1]):
    entry = json.loads(line)
    print(entry["id"], entry["verdict"])' "$work/results/experiments.jsonl" 2>/dev/null)"
    if [ "$scenario" = late ]; then
      if [ "$(printf '%s\n' "$got" | awk '{print $1}')" != "$(for line in $ALL_IDS; do echo "$line"; done)" ]; then
        echo "not every verdict was recorded:"
        printf '%s\n' "$got"
        status=1
      fi
      if ! grep -q -E 'out of time|not run' "$work/results/experiments.jsonl"; then
        echo "the budget never ran out, so the scenario tested nothing"
        status=1
      fi
    elif [ "$got" != "$(expected "$scenario")" ]; then
      echo "verdicts differ from what was expected (< expected, > got):"
      diff <(expected "$scenario") <(printf '%s\n' "$got")
      status=1
    fi
    if [ -n "$(expected_text "$scenario")" ] && ! check_text "$work" "$scenario"; then
      echo "the words of some verdicts differ from what was expected (above)"
      status=1
    fi
    if [ "$scenario" = good ] && ! summary_table "$work"; then
      status=1
    fi
    if grep -n -E 'unbound variable|command not found|syntax error|Traceback|invalid option|bad substitution' \
         "$work/spike-output.txt" "$work/results/data/h1/summary-errors.txt" "$work/results/data/h2/summary-errors.txt" 2>/dev/null |
         grep -v -E 'ls: invalid option'; then
      echo "the shell or the summary tripped (above)"
      status=1
    fi
    # Nothing of ours may be left: files, jobs, users, processes, registrations, created directories.
    left="$(find "$work/prefix" -mindepth 1 \( -name 'zcspike*' -o -name 'ZCSpike*' -o -name 'PrivilegedHelperTools' \) 2>/dev/null)
$(find "$work/home/Library" -mindepth 1 -name 'LaunchAgents' 2>/dev/null)
$(for line in "$work"/launchd/*.json; do case "$line" in */overrides.json | *'/*.json') ;; *) echo "$line" ;; esac; done)
$(ls "$work/users" 2>/dev/null)
$(ls "$work"/users-made-* 2>/dev/null)
$(ls "$work/ls" 2>/dev/null)
$(ls "$work/temp/zcspike-h1/marks" 2>/dev/null)
$(pgrep -f "$work/" 2>/dev/null)"
    left="$(printf '%s\n' "$left" | grep -v '^$')"
    if [ -n "$left" ]; then
      echo "left behind:"
      printf '%s\n' "$left"
      status=1
    fi
    # The results are public: no UUID, no IP address may reach them.
    if grep -r -n -E '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}|([0-9]{1,3}\.){3}[0-9]{1,3}|fe80:' \
         "$work/results" 2>/dev/null | grep -v '\.png:' | head -n 5 | grep .; then
      echo "an identifier or address reached the results (above)"
      status=1
    fi
    python3 -c 'import json, sys
for line in open(sys.argv[1]):
    entry = json.loads(line)
    print("  %-25s %-12s %s" % (entry["id"], entry["verdict"], entry["summary"][:400]))' "$work/results/experiments.jsonl" 2>/dev/null
    if [ "$status" -eq 0 ]; then
      echo "ok${DRYRUN_KEEP:+ (kept: $work)}"
    else
      echo "kept for a look: $work"
      while IFS= read -r line; do echo "  | $line"; done < <(tail -n 30 "$work/spike-output.txt")
    fi
  } >"$work/report.txt" 2>&1
  return "$status"
}

overall=0
jobs_max="${DRYRUN_JOBS:-4}"
names=()
works=()
pids=()
for scenario in "${scenarios[@]}"; do
  work="$(mktemp -d)"
  names+=("$scenario")
  works+=("$work")
  run_scenario "$scenario" "$work" &
  pids+=("$!")
  while [ "$(jobs -rp | wc -l)" -ge "$jobs_max" ]; do sleep 0.5; done
done
i=0
while [ "$i" -lt "${#names[@]}" ]; do
  if wait "${pids[$i]}"; then
    cat "${works[$i]}/report.txt"
    [ -n "${DRYRUN_KEEP:-}" ] || rm -rf "${works[$i]}"
  else
    cat "${works[$i]}/report.txt"
    overall=1
  fi
  i=$((i + 1))
done
exit "$overall"
