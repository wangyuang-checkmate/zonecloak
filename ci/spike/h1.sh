# shellcheck shell=bash disable=SC2024
# (SC2024: every redirect after a sudo here is meant to be written by the job's own user, into the job's results.)
# Experiments H1 and H2 of U8.8 (0.3.0). Sourced by ci/spike.sh, which runs `h1` and `h2` and calls
# `h1_cleanup` from its EXIT trap.
#
# H1  The root helper, installed the way the 0.3.0 install script would: the payload's SHA-256 checked
#     in a root-owned staging directory, the client's cdhash computed by root on that staged copy, the
#     app put in /Applications and checked against that cdhash, the binary root-owned in
#     /Library/PrivilegedHelperTools, a root-owned plist with MachServices in /Library/LaunchDaemons,
#     `launchctl bootstrap system`. Its XPC gates accept only the pinned client: a code-signing
#     requirement `cdhash H"..."` (per connection on .conn, on the listener on .lsnr) plus the
#     installing user's euid; .open checks the euid only (a positive control). Verdicts:
#       install   bootstrap with root alone; the BTM record, Login Items, statusForLegacyPlist, and what
#                 bootstrap makes of a quarantined or group-writable plist and a quarantined program
#       1         the genuine client (ad hoc, hardened runtime) is answered by both gates
#       2         an impostor with the same identifier is refused (control: an unchanged copy of the
#                 genuine build run from the same place as the impostor is answered)
#       2t        copies of the genuine build with a changed sealed resource or Info.plist key
#       3         DYLD_INSERT_LIBRARIES into the hardened client (control: the same build without it)
#       4         the genuine client run by other local users is refused
#       5         a new build is refused until re-pinned, the old one afterwards; whether a running
#                 listener takes a new requirement (SIGHUP)
#       6         the uninstall leaves nothing that matters
#       7, 7l     send-then-exec into the genuine client, per gate, with the uid-only service as the
#                 control that such a message is processed at all
#       8         can the user, without sudo, put other code at the root-owned app's path?
#       9         does .privileged keep the client off a same-user agent that claims the service name?
#       10        `launchctl disable` as a stand-in for the Login Items switch: statusForLegacyPlist,
#                 SIGTERM, kickstart
#       keepalive launchd brings the daemon back after kill -9
# H2  A per-user agent without UI: SMAppService.agent from an ad-hoc app (registered? running? back after
#     kill -9? still started after the app is updated in place?), and a ~/Library/LaunchAgents plist
#     bootstrapped into gui/<uid>.
#
# The hosted runners have SIP off, and both experiments record `csrutil status` (sip.txt). What a runner
# with SIP off lets through may be refused on the user's Mac, so these outcomes must be repeated there with
# SIP on (U2) before 0.3.0 relies on them; summary.py marks them in the verdict text and lists them in
# data/h1-summary.json and data/h2-summary.json under sip.repeatWithSipOn:
#   H1-3 FAIL (the library got into the hardened client), H1-8 FAIL (the user replaced the app),
#   H1-install's rule q3 when the quarantined program started, H2-smappservice PASS (an ad-hoc
#   SMAppService agent registered and ran), H2-update PASS (the rebuilt agent ran without a new
#   registration: no launch constraint enforced). Refusals carry over.
#
# The programs are built on the runner from ci/spike/h1/ into $RUNNER_TEMP, never into the published
# results. Everything installed is taken away again by h1_cleanup, also when a step fails. Each step
# starts only when its worst case still fits into the job's budget; a step that does not fit is
# recorded, and its verdicts are INCONCLUSIVE. Output of system tools is published only after
# h1_redact (UUIDs, addresses).

: "${data:=$ZC_RESULTS/data}"

# ZC_H1_PREFIX moves every system path below one directory. It exists for the dry run of this file on
# Linux (ci/spike/h1/dryrun.sh) and is never set on a Mac.
H1_PREFIX="${ZC_H1_PREFIX:-}"
H1_LABEL="zcspike.h1"
H1_CONN="$H1_LABEL.conn"
H1_LSNR="$H1_LABEL.lsnr"
H1_OPEN="$H1_LABEL.open"
H1_DAEMONS="$H1_PREFIX/Library/LaunchDaemons"
H1_TOOLS="$H1_PREFIX/Library/PrivilegedHelperTools"
H1_PLIST="$H1_DAEMONS/$H1_LABEL.plist"
H1_BINARY="$H1_TOOLS/$H1_LABEL"
H1_STATE="$H1_PREFIX/Library/Application Support/$H1_LABEL"
H1_APP="$H1_PREFIX/Applications/ZCSpikeH1.app"
H1_ASIDE="$H1_PREFIX/Applications/ZCSpikeH1.aside.app"
H1_EXE="zcspikeclient"
H1_CLIENT="$H1_APP/Contents/MacOS/$H1_EXE"
H1_ID="zcspike.h1.client"
H1_HELPER_ID="zcspike.h1.helper"
H1_DECOY="zcspike.h1decoy"
H1_USER="zcspikeh1u"
H1_STAGES="$H1_PREFIX/private/var/tmp/zcspike-h1"
H1_HOLD_MS=400
H2_APP="$H1_PREFIX/Applications/ZCSpikeH2.app"
H2_EXE="zcspikeh2"
H2_SMA="zcspike.h2.sma"
H2_LA="zcspike.h2.la"
H2_AGENTS="$HOME/Library/LaunchAgents"
H2_LA_PLIST="$H2_AGENTS/$H2_LA.plist"
H1_WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/zcspike-h1"
H1_DATA="$data/h1"
H2_DATA="$data/h2"
H1_LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
# Seconds kept back from every step for the uninstall, the cleanup and the summary.
H1_RESERVE=90

h1_touched=""      # set once H1 or H2 has started to change the machine: h1_cleanup has work to do
h1_built=""        # "", ok or failed
h1_bootstrapped="" # the helper's job was bootstrapped: the uninstall has something to take away
h1_user_made=""    # the throw-away local user of case 4 exists
h1_tools_made=""   # this job created /Library/PrivilegedHelperTools (the cleanup takes it away again)
h2_agents_made=""  # this job created ~/Library/LaunchAgents
h1_me="$(id -un)"
h1_dir="$H1_DATA"  # where facts and runs of the experiment in progress go
h1_stage_dir=""
h1_sum_a=""
h1_sum_b=""
h1_pin_v1=""       # the genuine client's cdhash, computed by root on the staged copy
h1_pin_v2=""       # the same for the second build (the update)
h1_cdhash_nohr=""
h1_cdhash_helper=""
h2_route=""        # how the H2 app's SMAppService calls are made: direct, or open (LaunchServices)

# h1_fact KEY [key=value | key:=json]...  One fact for the summary (see json_line in ci/lib.sh).
h1_fact() { json_line "$h1_dir/facts.jsonl" "key=$1" "${@:2}"; }

h1_seconds_left() { echo $(( ${budget:-1380} - ( $(date +%s) - ${started_at:-$(date +%s)} ) )); }

# h1_budget NEED STEP  Whether STEP, NEED seconds at worst, still fits into the job's budget with
# H1_RESERVE seconds kept back. A step that does not fit is recorded as skipped.
h1_budget() {
  local left=""
  left="$(h1_seconds_left)"
  [ "$left" -ge $(( $1 + H1_RESERVE )) ] && return 0
  h1_fact skipped "step=$2" "left:=$left" "needed:=$1"
  log "H1/H2: step $2 skipped, ${left}s of the budget left"
  return 1
}

# h1_step NEED STEP COMMAND...  Runs COMMAND if the step fits into the budget; returns its status.
h1_step() {
  local need="$1" name="$2"
  shift 2
  h1_budget "$need" "$name" || return 1
  "$@"
}

# h1_limit SECONDS OUT ERR COMMAND...  Runs COMMAND from / with its output in OUT and ERR and returns
# its status. A command still running after SECONDS is killed, whatever user it runs as. Safe to use
# from several background subshells at once (each run has its own flag file).
h1_limit() {
  local limit="$1" out="$2" err="$3"
  shift 3
  local flag="" pid="" watchdog="" status=0
  mkdir -p "$H1_WORK/flags"
  flag="$(mktemp "$H1_WORK/flags/run.XXXXXX")" || return 1
  ( cd / && exec "$@" ) >"$out" 2>"$err" &
  pid=$!
  (
    ticks=0
    while [ -e "$flag" ]; do
      if [ "$ticks" -ge $((limit * 10)) ]; then
        echo "h1: still running after ${limit}s, killed" >>"$err"
        sudo -n pkill -9 -P "$pid" 2>/dev/null
        sudo -n kill -9 "$pid" 2>/dev/null
        exit 0
      fi
      sleep 0.1
      ticks=$((ticks + 1))
    done
  ) &
  watchdog=$!
  wait "$pid"
  status=$?
  rm -f "$flag"
  wait "$watchdog" 2>/dev/null
  return "$status"
}

# h1_bounded SECONDS LOG COMMAND...  h1_limit with stdout and stderr appended to LOG.
h1_bounded() {
  local limit="$1" logfile="$2" tmp="" status=0
  shift 2
  mkdir -p "$H1_WORK/flags"
  tmp="$(mktemp "$H1_WORK/flags/out.XXXXXX")" || return 1
  h1_limit "$limit" "$tmp" "$tmp.err" "$@"
  status=$?
  cat "$tmp" "$tmp.err" >>"$logfile" 2>/dev/null
  rm -f "$tmp" "$tmp.err"
  return "$status"
}

# The patterns h1_redact and h1_redact_tree replace: the results branch is public, so nothing published
# may single out a machine or a person (UUIDs of background items and of the machine, IP and MAC
# addresses, e-mail addresses). cdhashes, pids, uids and times stay.
H1_REDACT_PY='
import os, re, sys
RULES = [
    (re.compile(r"(?<![0-9A-Za-z])[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}(?![0-9A-Za-z])"), "<uuid>"),
    (re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}"), "<email>"),
    (re.compile(r"(?<![0-9A-Za-z:])(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}(?![0-9A-Za-z:])"), "<address>"),
    (re.compile(r"(?<![0-9A-Za-z:])(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?::(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?(?![0-9A-Za-z:])"), "<address>"),
    (re.compile(r"(?<![0-9.])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9.])"), "<ipv4>"),
]
def redact(text):
    for pattern, mark in RULES:
        text = pattern.sub(mark, text)
    return text
'

# h1_redact  Filter: stdin to stdout with the patterns above replaced.
h1_redact() {
  python3 -c "$H1_REDACT_PY"'
sys.stdout.write(redact(sys.stdin.buffer.read().decode("utf-8", "replace")))
'
}

# h1_redact_tree PATH...  The same, in place, for every text file at or below the paths.
h1_redact_tree() {
  python3 -c "$H1_REDACT_PY"'
def files(top):
    if os.path.isfile(top):
        yield top
    for folder, _, names in os.walk(top):
        for name in names:
            yield os.path.join(folder, name)
for top in sys.argv[1:]:
    for path in files(top):
        if not path.endswith((".txt", ".json", ".jsonl", ".tsv", ".err", ".rc", ".plist", ".log")):
            continue
        try:
            with open(path, encoding="utf-8", errors="surrogateescape") as handle:
                text = handle.read()
        except OSError:
            continue
        changed = redact(text)
        if changed != text:
            with open(path, "w", encoding="utf-8", errors="surrogateescape") as handle:
                handle.write(changed)
' "$@"
}

# h1_sip  Records what `csrutil status` says (sip.txt and a fact): whether what the runner lets through
# carries over to a Mac with SIP on is judged from it in summary.py.
h1_sip() {
  local rc=0
  : >"$h1_dir/sip.txt"
  h1_bounded 10 "$h1_dir/sip.txt" csrutil status
  rc=$?
  h1_fact sip "rc:=$rc" "csrutil=$(head -n 1 "$h1_dir/sip.txt" 2>/dev/null)"
}

# h1_run LABEL SECONDS COMMAND...  One recorded run: runs/LABEL.json (stdout), .err and .rc.
h1_run() {
  local label="$1" limit="$2" status=0
  shift 2
  mkdir -p "$h1_dir/runs"
  h1_limit "$limit" "$h1_dir/runs/$label.json" "$h1_dir/runs/$label.err" "$@"
  status=$?
  echo "$status" >"$h1_dir/runs/$label.rc"
  return "$status"
}

h1_index() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >>"$h1_dir/runs.tsv"; }

# h1_bin NAME  Path of one of the client builds: the installed one, or a copy in the job's directory
# (v1 genuine, v2 second build, nohr genuine without hardened runtime, impostor, and the copies of v1
# made in case 2: copy unchanged, res and plist changed after signing).
h1_bin() {
  case "$1" in
    installed) echo "$H1_CLIENT" ;;
    *) echo "$H1_WORK/$1/ZCSpikeH1.app/Contents/MacOS/$H1_EXE" ;;
  esac
}

# h1_call LABEL CASE USER BUILD EXPECT SERVICE [client options...]  One call to the helper.
# EXPECT: accept, reject, client-refuses (the client refuses the server), record (not judged). The
# client waits 6 s for an answer that is expected and 4 s otherwise (a refusal can mean no answer).
h1_call() {
  local label="$1" kase="$2" who="$3" build="$4" expect="$5" service="$6" wait=4
  shift 6
  local prefix=()
  [ "$who" = "$h1_me" ] || prefix=(sudo -n -u "$who")
  [ "$expect" = accept ] && wait=6
  h1_run "$label" $((wait + 4)) ${prefix[@]+"${prefix[@]}"} "$(h1_bin "$build")" call \
    --service "$service" --tag "$label" --timeout "$wait" "$@"
  h1_index "$label" "$kase" "$service" "$who" "$build" "$expect"
}

# h1_inject LABEL CASE BUILD SERVICE  The client started with the test library in DYLD_INSERT_LIBRARIES.
h1_inject() {
  local label="$1" kase="$2" build="$3" service="$4" mark="$H1_WORK/marks/$1"
  rm -f "$mark"
  h1_run "$label" 10 env "DYLD_INSERT_LIBRARIES=$H1_WORK/bin/inject.dylib" "ZC_INJECT_MARK=$mark" \
    "$(h1_bin "$build")" call --service "$service" --tag "$label" --timeout 6
  h1_index "$label" "$kase" "$service" "$h1_me" "$build" inject
  if [ -s "$mark" ]; then
    h1_fact injectMark "label=$label" "present:=true"
  else
    h1_fact injectMark "label=$label" "present:=false"
  fi
}

# h1_race LABEL SERVICE CASE  The impostor sends one call and, once it has left, execs the genuine
# client in the same process, which lingers 1 s and reports when it started.
h1_race() {
  h1_run "$1" 10 "$(h1_bin impostor)" race --service "$2" --tag "$1" --exec "$H1_CLIENT"
  h1_index "$1" "$3" "$2" "$h1_me" impostor race
}

h1_info_plist() { # h1_info_plist IDENTIFIER EXECUTABLE NAME
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$1</string>
  <key>CFBundleExecutable</key><string>$2</string>
  <key>CFBundleName</key><string>$3</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
}

# The helper's launchd plist, as the 0.3.0 install script would write it.
h1_daemon_plist() {
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$H1_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$H1_BINARY</string>
    <string>--state</string><string>$H1_STATE</string>
    <string>--label</string><string>$H1_LABEL</string>
  </array>
  <key>MachServices</key>
  <dict>
    <key>$H1_CONN</key><true/>
    <key>$H1_LSNR</key><true/>
    <key>$H1_OPEN</key><true/>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardErrorPath</key><string>$H1_STATE/stderr.log</string>
  <key>AssociatedBundleIdentifiers</key>
  <array><string>$H1_ID</string></array>
</dict>
</plist>
EOF
}

# h1_job_plist LABEL PROGRAM RUN_AT_LOAD KEEP_ALIVE [BUNDLE [MARK_FILE]]  A plain job plist (the
# bootstrap rules of H1, the agents of H2). BUNDLE "bundle" gives the program as BundleProgram
# (SMAppService plists only); MARK_FILE is handed to the agent, which notes there which build started.
h1_job_plist() {
  local program="<key>ProgramArguments</key><array><string>$2</string></array>" environment=""
  [ "${5:-}" = bundle ] && program="<key>BundleProgram</key><string>$2</string>"
  [ -n "${6:-}" ] && environment="<key>EnvironmentVariables</key><dict><key>ZC_AGENT_MARK_FILE</key><string>$6</string></dict>"
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$1</string>
  $program
  $environment
  <key>RunAtLoad</key><$3/>
  <key>KeepAlive</key><$4/>
</dict>
</plist>
EOF
}

# The decoy of H1-9: a user agent that claims the helper's per-connection service name in gui/<uid>.
h1_decoy_plist() {
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$H1_DECOY</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(h1_bin v1)</string>
    <string>decoy</string>
    <string>--service</string><string>$H1_CONN</string>
    <string>--seconds</string><string>120</string>
  </array>
  <key>MachServices</key>
  <dict><key>$H1_CONN</key><true/></dict>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF
}

# h1_client_app DIR BINARY runtime|plain  One build of the client as an app bundle; every build has the
# same identifier, Info.plist and sealed resource, so that only the code (or the hardened-runtime flag)
# differs.
h1_client_app() {
  local app="$1/ZCSpikeH1.app"
  rm -rf "$1" && mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" || return 1
  cp "$2" "$app/Contents/MacOS/$H1_EXE" || return 1
  h1_info_plist "$H1_ID" "$H1_EXE" ZCSpikeH1 >"$app/Contents/Info.plist" || return 1
  echo "a sealed resource of the H1 client" >"$app/Contents/Resources/zc.txt" || return 1
  if [ "$3" = runtime ]; then
    codesign -f -s - --options runtime --identifier "$H1_ID" "$app"
  else
    codesign -f -s - --identifier "$H1_ID" "$app"
  fi
}

# h1_h2_app APP CLIENT AGENT  The H2 app: an ad-hoc app that carries its agent (SMAppService.agent).
h1_h2_app() {
  rm -rf "$1" && mkdir -p "$1/Contents/MacOS" "$1/Contents/Library/LaunchAgents" &&
    cp "$2" "$1/Contents/MacOS/$H2_EXE" &&
    cp "$3" "$1/Contents/MacOS/zch2agent" &&
    h1_info_plist zcspike.h2.app "$H2_EXE" ZCSpikeH2 >"$1/Contents/Info.plist" &&
    h1_job_plist "$H2_SMA" Contents/MacOS/zch2agent true true bundle "$H1_WORK/marks/h2-sma.txt" \
      >"$1/Contents/Library/LaunchAgents/$H2_SMA.plist" &&
    codesign -f -s - --options runtime --identifier zcspike.h2.agent "$1/Contents/MacOS/zch2agent" &&
    codesign -f -s - --options runtime --identifier zcspike.h2.app "$1"
}

# h1_cdhash PATH [sudo]  The CDHash codesign reports for PATH (as root with "sudo").
h1_cdhash() {
  local runner=()
  [ "${2:-}" = sudo ] && runner=(sudo -n)
  ${runner[@]+"${runner[@]}"} codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p' | head -n 1
}

# h1_valid_cdhash VALUE  Exactly 40 lowercase hex digits.
h1_valid_cdhash() {
  case "$1" in
    "" | *[!0-9a-f]*) return 1 ;;
  esac
  [ "${#1}" -eq 40 ]
}

# h1_signature NAME PATH  Writes what codesign says about one built piece, for the summary.
h1_signature() {
  local info="" cdhash="" flags="" identifier="" designated=""
  info="$(codesign -dvvv "$2" 2>&1)"
  cdhash="$(printf '%s\n' "$info" | sed -n 's/^CDHash=//p' | head -n 1)"
  flags="$(printf '%s\n' "$info" | sed -n 's/^CodeDirectory .*flags=\([^ ]*\).*/\1/p' | head -n 1)"
  identifier="$(printf '%s\n' "$info" | sed -n 's/^Identifier=//p' | head -n 1)"
  designated="$(codesign -d -r- "$2" 2>&1 | sed -n 's/^#* *designated => //p' | head -n 1)"
  printf '== %s\n%s\ndesignated => %s\n\n' "$1" "$info" "$designated" >>"$H1_DATA/build/signatures.txt"
  h1_fact artifact "name=$1" "identifier=$identifier" "cdhash=$cdhash" "flags=$flags" "designated=$designated"
}

# h1_build  Compiles the helper, the three client builds, two agent builds and the test library (in
# parallel), signs them ad hoc, and packs the two payloads the "install script" takes: payload-a (helper,
# plist, app) and payload-b (the second build of the app). Once per job.
h1_build() {
  case "$h1_built" in
    ok) return 0 ;;
    failed) return 1 ;;
  esac
  h1_built=failed
  local src="$ZC_ROOT/ci/spike/h1" w="$H1_WORK" logs="$H1_DATA/build" target="" started=""
  local p1="" p2="" p3="" p4="" p5="" p6="" p7="" bad=0 watchdog="" flag=""
  started="$(date +%s)"
  target="$(uname -m)-apple-macos13.0"
  rm -rf "$w" && mkdir -p "$w/bin" "$w/marks" "$w/flags" "$logs" || return 1
  # A first start of Xcode's tools can stop at a prompt: bounded like everything else, and if the tools
  # do not even answer this, the compilers would not either.
  : >"$logs/toolchain.txt"
  h1_bounded 30 "$logs/toolchain.txt" sh -c 'xcrun --find swiftc; xcrun swiftc --version; xcrun --show-sdk-version'
  if [ "$?" -ge 128 ]; then
    h1_fact compile "ok:=false" "seconds:=$(( $(date +%s) - started ))" "why=the toolchain did not answer within 30 s"
    return 1
  fi
  echo "target $target" >>"$logs/toolchain.txt"
  local swiftc=(xcrun swiftc -O -swift-version 5 -target "$target")
  "${swiftc[@]}" -o "$w/bin/zch1helper" "$src/ZCH1Protocol.swift" "$src/helper/main.swift" >"$logs/helper.txt" 2>&1 &
  p1=$!
  "${swiftc[@]}" -o "$w/bin/client-a" "$src/ZCH1Protocol.swift" "$src/client/main.swift" >"$logs/client-a.txt" 2>&1 &
  p2=$!
  "${swiftc[@]}" -D ZC_BUILD_B -o "$w/bin/client-b" "$src/ZCH1Protocol.swift" "$src/client/main.swift" >"$logs/client-b.txt" 2>&1 &
  p3=$!
  "${swiftc[@]}" -D ZC_IMPOSTOR -o "$w/bin/client-impostor" "$src/ZCH1Protocol.swift" "$src/client/main.swift" >"$logs/client-impostor.txt" 2>&1 &
  p4=$!
  "${swiftc[@]}" -o "$w/bin/zch2agent" "$src/agent/main.swift" >"$logs/agent.txt" 2>&1 &
  p5=$!
  "${swiftc[@]}" -D ZC_AGENT_B -o "$w/bin/zch2agent-b" "$src/agent/main.swift" >"$logs/agent-b.txt" 2>&1 &
  p6=$!
  xcrun clang -O1 -Wall -dynamiclib -target "$target" -o "$w/bin/inject.dylib" "$src/inject.c" >"$logs/inject.txt" 2>&1 &
  p7=$!
  # A compiler that hangs must not take the job with it.
  flag="$(mktemp "$w/flags/build.XXXXXX")"
  (
    ticks=0
    while [ -e "$flag" ] && [ "$ticks" -lt 2400 ]; do sleep 0.1; ticks=$((ticks + 1)); done
    if [ -e "$flag" ]; then
      echo "build: still running after 240 s, killed" >>"$logs/toolchain.txt"
      kill -9 "$p1" "$p2" "$p3" "$p4" "$p5" "$p6" "$p7" 2>/dev/null
      pkill -9 -f "$w/bin/" 2>/dev/null
    fi
  ) &
  watchdog=$!
  wait "$p1" || bad=1
  wait "$p2" || bad=1
  wait "$p3" || bad=1
  wait "$p4" || bad=1
  wait "$p5" || bad=1
  wait "$p6" || bad=1
  wait "$p7" || bad=1
  rm -f "$flag"
  wait "$watchdog" 2>/dev/null
  h1_fact compile "ok:=$([ "$bad" -eq 0 ] && echo true || echo false)" "seconds:=$(( $(date +%s) - started ))"
  [ "$bad" -eq 0 ] || return 1

  {
    h1_client_app "$w/v1" "$w/bin/client-a" runtime &&
      h1_client_app "$w/nohr" "$w/bin/client-a" plain &&
      h1_client_app "$w/v2" "$w/bin/client-b" runtime &&
      h1_client_app "$w/impostor" "$w/bin/client-impostor" runtime &&
      codesign -f -s - --options runtime --identifier "$H1_HELPER_ID" "$w/bin/zch1helper" &&
      codesign -f -s - --options runtime --identifier zcspike.h2.agent "$w/bin/zch2agent" &&
      codesign -f -s - "$w/bin/inject.dylib"
  } >"$logs/sign.txt" 2>&1 || return 1

  # H2: the ad-hoc app that carries its agent (SMAppService.agent), its update (other client and agent
  # builds, same identifiers), and a plain copy of the agent (~/Library/LaunchAgents).
  {
    h1_h2_app "$w/h2/ZCSpikeH2.app" "$w/bin/client-a" "$w/bin/zch2agent" &&
      h1_h2_app "$w/h2b/ZCSpikeH2.app" "$w/bin/client-b" "$w/bin/zch2agent-b" &&
      cp "$w/bin/zch2agent" "$w/h2/zch2agent-la" &&
      codesign -f -s - --options runtime --identifier zcspike.h2.la "$w/h2/zch2agent-la"
  } >>"$logs/sign.txt" 2>&1 || return 1

  # The payloads, zipped the way a release asset would be.
  {
    mkdir -p "$w/payload-a/payload" "$w/payload-b/payload" &&
      ditto "$w/v1/ZCSpikeH1.app" "$w/payload-a/payload/ZCSpikeH1.app" &&
      cp "$w/bin/zch1helper" "$w/payload-a/payload/zch1helper" &&
      h1_daemon_plist >"$w/payload-a/payload/$H1_LABEL.plist" &&
      plutil -lint "$w/payload-a/payload/$H1_LABEL.plist" "$w/h2/ZCSpikeH2.app/Contents/Library/LaunchAgents/$H2_SMA.plist" &&
      ditto "$w/v2/ZCSpikeH1.app" "$w/payload-b/payload/ZCSpikeH1.app" &&
      (cd "$w/payload-a" && ditto -c -k --norsrc --keepParent payload "$w/payload-a.zip") &&
      (cd "$w/payload-b" && ditto -c -k --norsrc --keepParent payload "$w/payload-b.zip")
  } >"$logs/payload.txt" 2>&1 || return 1
  cp "$w/payload-a/payload/$H1_LABEL.plist" "$H1_DATA/daemon.plist"
  h1_sum_a="$(shasum -a 256 "$w/payload-a.zip" | awk '{print $1}')"
  h1_sum_b="$(shasum -a 256 "$w/payload-b.zip" | awk '{print $1}')"

  : >"$logs/signatures.txt"
  h1_signature client-genuine "$w/v1/ZCSpikeH1.app"
  h1_signature client-no-runtime "$w/nohr/ZCSpikeH1.app"
  h1_signature client-second-build "$w/v2/ZCSpikeH1.app"
  h1_signature client-impostor "$w/impostor/ZCSpikeH1.app"
  h1_signature helper "$w/bin/zch1helper"
  h1_signature inject-dylib "$w/bin/inject.dylib"
  h1_signature h2-app "$w/h2/ZCSpikeH2.app"
  h1_signature h2-agent "$w/h2/ZCSpikeH2.app/Contents/MacOS/zch2agent"
  h1_signature h2-agent-update "$w/h2b/ZCSpikeH2.app/Contents/MacOS/zch2agent"
  h1_cdhash_nohr="$(h1_cdhash "$w/nohr/ZCSpikeH1.app")"
  h1_fact payload "a=$h1_sum_a" "b=$h1_sum_b" "seconds:=$(( $(date +%s) - started ))"
  h1_built=ok
}

# h1_root_write NAME VALUE  Replaces a root-only file of the helper's state directory in one step.
h1_root_write() {
  printf '%s\n' "$2" | sudo -n tee "$H1_STATE/.$1.new" >/dev/null &&
    sudo -n chmod 600 "$H1_STATE/.$1.new" &&
    sudo -n mv -f "$H1_STATE/.$1.new" "$H1_STATE/$1"
}

# h1_pin CDHASH WHAT  Pins the client: the helper reads the pin only from a root-owned file.
h1_pin() {
  h1_valid_cdhash "$1" || { echo "no usable cdhash: '$1'" >&2; return 1; }
  h1_root_write pin "$1" || return 1
  h1_fact pin "cdhash=$1" "what=$2"
}

# h1_stage ZIP SHA256  Copies a payload into a fresh root-owned staging directory, checks its checksum
# there and unpacks it there, as root. Sets h1_stage_dir to the unpacked payload.
h1_stage() {
  local stage="" have=""
  h1_stage_dir=""
  stage="$(sudo -n mktemp -d "$H1_STAGES.XXXXXX")" || return 1
  sudo -n cp "$1" "$stage/payload.zip" || return 1
  have="$(sudo -n shasum -a 256 "$stage/payload.zip" | awk '{print $1}')"
  if [ "$have" != "$2" ]; then
    echo "checksum of the staged payload is $have, expected $2" >&2
    return 1
  fi
  sudo -n ditto -x -k --norsrc "$stage/payload.zip" "$stage/x" || return 1
  sudo -n chown -R root:wheel "$stage/x" && sudo -n chmod -R go-w "$stage/x" || return 1
  sudo -n xattr -dr com.apple.quarantine "$stage/x" 2>/dev/null
  h1_stage_dir="$stage/x/payload"
}

h1_unstage() {
  local stage=""
  for stage in "$H1_STAGES".*; do
    [ -e "$stage" ] && sudo -n rm -rf "$stage"
  done
  h1_stage_dir=""
  return 0
}

# h1_place SRC DEST  Puts an app at DEST, root-owned and not writable by others, by a rename. Fails when
# something takes the place of DEST between the two renames (a directory planted there would otherwise
# receive the new app inside it).
h1_place() {
  local src="$1" dest="$2"
  sudo -n rm -rf "$dest.new" "$dest.old" &&
    sudo -n ditto "$src" "$dest.new" &&
    sudo -n chown -R root:wheel "$dest.new" &&
    sudo -n chmod -R go-w "$dest.new" || return 1
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    sudo -n mv "$dest" "$dest.old" || return 1
  fi
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    echo "something appeared at $dest while the app was being replaced" >&2
    return 1
  fi
  sudo -n mv "$dest.new" "$dest" || return 1
  if [ -e "$dest.new" ] || [ -e "$dest/$(basename "$dest").new" ]; then
    echo "the new app did not land at $dest" >&2
    return 1
  fi
  sudo -n rm -rf "$dest.old"
}

# h1_verify_app CDHASH  The installed client is what root staged: its main executable has CDHASH, the
# bundle is no symbolic link, and every file in it is root's and writable by root alone.
h1_verify_app() {
  local have="" loose=""
  have="$(h1_cdhash "$H1_APP" sudo)"
  if [ "$have" != "$1" ]; then
    echo "the installed client has cdhash '$have', the staged one '$1'" >&2
    return 1
  fi
  if [ -L "$H1_APP" ]; then
    echo "$H1_APP is a symbolic link" >&2
    return 1
  fi
  loose="$(sudo -n find "$H1_APP" \( ! -user root -o -perm -0020 -o -perm -0002 \) -print 2>&1 | head -n 5)"
  if [ -n "$loose" ]; then
    printf 'not root-owned or writable by others:\n%s\n' "$loose" >&2
    return 1
  fi
}

# Directories this job may have to create, and takes away again if it did.
h1_ensure_tools() {
  [ -d "$H1_TOOLS" ] && return 0
  sudo -n mkdir -p "$H1_TOOLS" && sudo -n chown root:wheel "$H1_TOOLS" && sudo -n chmod 755 "$H1_TOOLS" || return 1
  h1_tools_made=1
}

h2_ensure_agents() {
  [ -d "$H2_AGENTS" ] && return 0
  mkdir -p "$H2_AGENTS" || return 1
  h2_agents_made=1
}

# h1_journal_count ERE  How many lines of the helper's journal match ERE.
h1_journal_count() {
  local count=""
  count="$(sudo -n grep -c -E "$1" "$H1_STATE/helper.log" 2>/dev/null)"
  echo "${count:-0}"
}

# How often the helper has become ready (one READY line per start, after all three listeners).
h1_ready_count() { h1_journal_count '^[0-9.]+ READY '; }

# h1_wait_journal ERE BEFORE SECONDS  Waits until more than BEFORE journal lines match ERE.
h1_wait_journal() {
  local deadline=$((SECONDS + $3))
  while [ "$(h1_journal_count "$1")" -le "$2" ]; do
    [ "$SECONDS" -ge "$deadline" ] && return 1
    sleep 0.2
  done
  return 0
}

# h1_wait_ready BEFORE [SECONDS]  Waits until the helper has become ready once more than BEFORE.
h1_wait_ready() { h1_wait_journal '^[0-9.]+ READY ' "$1" "${2:-15}"; }

# h1_job_pid TARGET [sudo]  The pid launchctl reports for a job, empty when none is running.
h1_job_pid() {
  local runner=()
  [ "${2:-}" = sudo ] && runner=(sudo -n)
  ${runner[@]+"${runner[@]}"} launchctl print "$1" 2>/dev/null | awk '$1 == "pid" && $2 == "=" { print $3; exit }'
}

# h1_wait_pid TARGET NOT_PID SECONDS [sudo]  Waits for a running instance other than NOT_PID; prints its pid.
h1_wait_pid() {
  local deadline=$((SECONDS + $3)) pid=""
  while [ "$SECONDS" -lt "$deadline" ]; do
    pid="$(h1_job_pid "$1" "${4:-}")"
    if [ -n "$pid" ] && [ "$pid" != "$2" ]; then
      echo "$pid"
      return 0
    fi
    sleep 0.2
  done
  return 1
}

# h1_print_job FILE [TARGET [sudo]]  What launchctl says about a job (the helper by default), redacted.
h1_print_job() {
  local target="${2:-system/$H1_LABEL}" how="${3:-sudo}" runner=()
  [ "$how" = sudo ] && runner=(sudo -n)
  ${runner[@]+"${runner[@]}"} launchctl print "$target" 2>&1 | h1_redact >"$1"
}

# h1_disabled_lines FILE  The helper's line of `launchctl print-disabled system`, if there is one.
h1_disabled_lines() {
  sudo -n launchctl print-disabled system 2>&1 | grep -F "\"$H1_LABEL\"" | h1_redact >"$1"
}

# h1_relaunch NAME TARGET [sudo]  kill -9 the running instance of a KeepAlive job; records whether and
# how soon launchd starts it again (up to 20 s: its default throttle is 10 s).
h1_relaunch() {
  local name="$1" target="$2" how="${3:-}" old="" new="" killed_at=""
  old="$(h1_job_pid "$target" "$how")"
  if [ -z "$old" ]; then
    h1_fact relaunch "name=$name" "ran:=false"
    return 1
  fi
  sudo -n kill -9 "$old"
  killed_at="$(date +%s)"
  if new="$(h1_wait_pid "$target" "$old" 20 "$how")"; then
    h1_fact relaunch "name=$name" "ran:=true" "relaunched:=true" "seconds:=$(( $(date +%s) - killed_at ))" "old:=$old" "new:=$new"
    return 0
  fi
  h1_fact relaunch "name=$name" "ran:=true" "relaunched:=false" "old:=$old"
  return 1
}

# h1_restart WHY  `launchctl kickstart -k` (what the install script does after re-pinning), then waits
# for the new instance to be ready.
h1_restart() {
  local before="" rc=0
  before="$(h1_ready_count)"
  sudo -n launchctl kickstart -k "system/$H1_LABEL" >>"$H1_DATA/kickstart.txt" 2>&1
  rc=$?
  if h1_wait_ready "$before" 15; then
    h1_fact restart "why=$1" "rc:=$rc" "ok:=true"
    return 0
  fi
  h1_fact restart "why=$1" "rc:=$rc" "ok:=false"
  return 1
}

# h1_btm FILE PATTERN  Our own records of the background-items database, whole records only (the record
# next to ours can belong to an agent of the runner image: see ci/s11.sh), redacted; prints how many
# there are. A record starts at a line that is only "#N:"; the indented "#N: identifier" lines under
# "Embedded Item Identifiers" belong to the record they are in, so the record of the developer or app
# our item is filed under is kept whole when it lists our identifier.
h1_btm() {
  # The whole dump stays outside the results (it lists every background item of the machine).
  local raw="$H1_WORK/btm-dump.txt"
  h1_limit 15 "$raw" /dev/null sudo -n sfltool dumpbtm
  awk -v want="$2" '
    function flush() { if (entry != "" && index(tolower(entry), want) > 0) { printf "%s\n", entry } entry = "" }
    /^[[:space:]]*#[0-9]+:[[:space:]]*$/ { flush() }
    /^[[:space:]]*$/ { flush(); next }
    { entry = entry $0 "\n" }
    END { flush() }
  ' "$raw" | h1_redact >"$1"
  rm -f "$raw"
  grep -c -E '^[[:space:]]*#[0-9]+:[[:space:]]*$' "$1" 2>/dev/null
}

# h1_btm_wait FILE PATTERN TRIES  The database is written by a daemon of its own: give it a moment.
h1_btm_wait() {
  local try=0 count=0
  while [ "$try" -lt "$3" ]; do
    count="$(h1_btm "$1" "$2")"
    [ "${count:-0}" -gt 0 ] && break
    try=$((try + 1))
    sleep 2
  done
  echo "${count:-0}"
}

# h1_log_lines FILE SPAN PREDICATE  Lines of the unified log (read as root, bounded) that match, redacted.
h1_log_lines() {
  local raw="$H1_WORK/log-lines.txt"
  h1_limit 30 "$raw" /dev/null sudo -n log show --last "$2" --style compact --predicate "$3"
  head -n 200 "$raw" | h1_redact >"$1"
  rm -f "$raw"
}

# h1_lsregister ARGUMENT...  LaunchServices' registration tool (not on PATH; bounded).
h1_lsregister() {
  local tool="$H1_LSREGISTER"
  [ -x "$tool" ] || tool=lsregister
  h1_bounded 20 "$H1_WORK/lsregister.txt" "$tool" "$@"
}

# h1_ls_known PATTERN FILE  The lines of the LaunchServices database that mention PATTERN, redacted.
h1_ls_known() {
  local tool="$H1_LSREGISTER" raw="$H1_WORK/ls-dump.txt"
  [ -x "$tool" ] || tool=lsregister
  h1_limit 30 "$raw" /dev/null "$tool" -dump
  grep -i -E "$1" "$raw" 2>/dev/null | head -n 40 | h1_redact >"$2"
  rm -f "$raw"
  [ -s "$2" ]
}

# h1_shot NAME  A screenshot into the results (bounded).
h1_shot() { h1_bounded 15 "$h1_dir/screencapture.txt" screencapture -x "$ZC_RESULTS/shots/$1.png"; }

# h1_login_items_shot NAME  What System Settings shows under Login Items, as a picture.
h1_login_items_shot() {
  h1_bounded 10 "$h1_dir/settings.txt" open "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
  sleep 5
  h1_shot "$1"
  pkill -x "System Settings" 2>/dev/null
  sleep 1
  pkill -9 -x "System Settings" 2>/dev/null
  return 0
}

# h1_make_user  A throw-away local user (standard, no password, no home) for case 4.
h1_make_user() {
  local uid=600 used="" ticks=0 logfile="$H1_DATA/user.txt"
  h1_limit 15 "$H1_WORK/users.txt" /dev/null dscl . -list /Users UniqueID
  used="$(awk '{ print $2 }' "$H1_WORK/users.txt")"
  while printf '%s\n' "$used" | grep -qx "$uid"; do
    uid=$((uid + 1))
    [ "$uid" -lt 700 ] || return 1
  done
  h1_user_made=1
  h1_bounded 10 "$logfile" sudo -n dscl . -create "/Users/$H1_USER" &&
    h1_bounded 10 "$logfile" sudo -n dscl . -create "/Users/$H1_USER" UniqueID "$uid" &&
    h1_bounded 10 "$logfile" sudo -n dscl . -create "/Users/$H1_USER" PrimaryGroupID 20 &&
    h1_bounded 10 "$logfile" sudo -n dscl . -create "/Users/$H1_USER" UserShell /usr/bin/false &&
    h1_bounded 10 "$logfile" sudo -n dscl . -create "/Users/$H1_USER" NFSHomeDirectory /var/empty &&
    h1_bounded 10 "$logfile" sudo -n dscl . -create "/Users/$H1_USER" RealName "zcspike throw-away" || return 1
  until id -u "$H1_USER" >/dev/null 2>&1; do
    [ "$ticks" -ge 25 ] && return 1
    sleep 0.2
    ticks=$((ticks + 1))
  done
  h1_fact user "name=$H1_USER" "uid:=$uid"
}

h1_drop_user() {
  [ -n "$h1_user_made" ] || return 0
  h1_bounded 10 /dev/null sudo -n dscl . -delete "/Users/$H1_USER"
  h1_user_made=""
}

# h1_copy_journal  The helper's journal and stderr into the results (pids, uids, tags and our own
# cdhashes only).
h1_copy_journal() {
  sudo -n cat "$H1_STATE/helper.log" >"$H1_DATA/helper-log.txt" 2>/dev/null
  sudo -n cat "$H1_STATE/stderr.log" 2>/dev/null | h1_redact >"$H1_DATA/helper-stderr.txt"
  return 0
}

# --- install -----------------------------------------------------------------------------------------

h1_install() {
  local rc=0 before=0 started="" from=""
  if ! h1_stage "$H1_WORK/payload-a.zip" "$h1_sum_a" >"$H1_DATA/stage.txt" 2>&1; then
    h1_unstage
    h1_fact install "ok:=false" "step=stage"
    return 1
  fi
  from="$h1_stage_dir"
  # The pin is the cdhash root computes on the staged copy, which nobody but root can reach, before
  # anything is put where another process of the user could (/Applications is writable by admins).
  h1_pin_v1="$(h1_cdhash "$from/ZCSpikeH1.app" sudo)"
  if ! h1_valid_cdhash "$h1_pin_v1"; then
    echo "no usable cdhash in the staged copy: '$h1_pin_v1'" >>"$H1_DATA/stage.txt"
    h1_unstage
    h1_fact install "ok:=false" "step=staged-cdhash"
    return 1
  fi
  if ! {
    h1_ensure_tools &&
      sudo -n mkdir -p "$H1_STATE" &&
      sudo -n chown root:wheel "$H1_STATE" && sudo -n chmod 700 "$H1_STATE" &&
      h1_place "$from/ZCSpikeH1.app" "$H1_APP"
  } >"$H1_DATA/install.txt" 2>&1; then
    h1_unstage
    h1_fact install "ok:=false" "step=place"
    return 1
  fi
  # What was placed is what was staged, and only root can change it (else the install stops here).
  if ! h1_verify_app "$h1_pin_v1" >>"$H1_DATA/install.txt" 2>&1; then
    h1_unstage
    h1_fact install "ok:=false" "step=verify"
    return 1
  fi
  if ! {
    sudo -n install -o root -g wheel -m 755 "$from/zch1helper" "$H1_BINARY" &&
      sudo -n install -o root -g wheel -m 644 "$from/$H1_LABEL.plist" "$H1_PLIST" &&
      h1_pin "$h1_pin_v1" staged &&
      h1_root_write uid "$(id -u)"
  } >>"$H1_DATA/install.txt" 2>&1; then
    h1_unstage
    h1_fact install "ok:=false" "step=files"
    return 1
  fi
  h1_unstage
  sudo -n ls -ld@eO "$H1_STATE" "$H1_APP" "$H1_BINARY" "$H1_PLIST" 2>&1 | h1_redact >"$H1_DATA/installed-files.txt"
  h1_cdhash_helper="$(h1_cdhash "$H1_BINARY" sudo)"
  h1_fact install "ok:=true" "helperCdhash=$h1_cdhash_helper" "pin=$h1_pin_v1"
  # AssociatedBundleIdentifiers is resolved through LaunchServices: register the app with it first, so
  # that "not attributed" cannot just mean "unknown to LaunchServices".
  h1_lsregister -f "$H1_APP"
  if h1_ls_known zcspike "$H1_DATA/launchservices.txt"; then
    h1_fact launchServices "known:=true"
  else
    h1_fact launchServices "known:=false"
  fi

  before="$(h1_ready_count)"
  started="$(date +%s)"
  sudo -n launchctl bootstrap system "$H1_PLIST" >"$H1_DATA/bootstrap.txt" 2>&1
  rc=$?
  h1_fact bootstrap "rc:=$rc"
  if [ "$rc" -ne 0 ]; then
    h1_print_job "$H1_DATA/print-after-bootstrap.txt"
    return 1
  fi
  h1_bootstrapped=1
  if h1_wait_ready "$before" 15; then
    h1_fact helperStarted "ok:=true" "seconds:=$(( $(date +%s) - started ))"
  else
    h1_fact helperStarted "ok:=false"
    h1_print_job "$H1_DATA/print-after-bootstrap.txt"
    return 1
  fi
  h1_print_job "$H1_DATA/print-after-bootstrap.txt"
  return 0
}

# What the system shows of the installed helper: the background-items record, the notification and
# Login Items, the status an app gets from statusForLegacyPlist, and what the BTM daemons logged.
h1_after_install() {
  local count=0
  count="$(h1_btm_wait "$H1_DATA/btm-after-install.txt" "$H1_LABEL" 3)"
  h1_fact btm "when=after-install" "records:=${count:-0}"
  # The "Background Items Added" notification follows the record: the picture is taken now.
  h1_shot h1-after-bootstrap
  h1_login_items_shot h1-login-items
  h1_run 1-legacy-status 10 "$H1_CLIENT" legacy-status --plist "$H1_PLIST"
  h1_log_lines "$H1_DATA/btm-log.txt" 3m \
    'eventMessage CONTAINS[c] "zcspike" AND (subsystem CONTAINS[c] "backgroundtask" OR process CONTAINS[c] "backgroundtask" OR process == "smd")'
  h1_disabled_lines "$H1_DATA/print-disabled-after-install.txt"
  return 0
}

# --- the cases ---------------------------------------------------------------------------------------

h1_case1() {
  h1_call 1-conn-genuine 1 "$h1_me" installed accept "$H1_CONN"
  h1_call 1-lsnr-genuine 1 "$h1_me" installed accept "$H1_LSNR"
  h1_call 1-open-genuine 1 "$h1_me" installed accept "$H1_OPEN"
  # The other direction, recorded: the client pins the helper's cdhash on its own connection.
  if [ -n "$h1_cdhash_helper" ]; then
    h1_call 1s-conn-serverpin-right 1s "$h1_me" installed accept "$H1_CONN" --require-server "cdhash H\"$h1_cdhash_helper\""
  fi
  h1_call 1s-conn-serverpin-wrong 1s "$h1_me" installed client-refuses "$H1_CONN" \
    --require-server "cdhash H\"0000000000000000000000000000000000000000\""
}

# h1_copy_v1 NAME HOW  A copy of the genuine build in the job's own directory, owned by the job's user:
# HOW "none" changes nothing, "res" changes the sealed resource, "plist" adds an Info.plist key; the
# copy is not signed again.
h1_copy_v1() {
  local app="$H1_WORK/$1/ZCSpikeH1.app"
  rm -rf "${H1_WORK:?}/$1" && mkdir -p "$H1_WORK/$1" && ditto "$H1_WORK/v1/ZCSpikeH1.app" "$app" || return 1
  case "$2" in
    res) echo "changed after signing" >>"$app/Contents/Resources/zc.txt" ;;
    plist)
      sed 's:</dict>:<key>ZCTampered</key><string>yes</string></dict>:' "$app/Contents/Info.plist" >"$app/Contents/Info.plist.new" &&
        mv "$app/Contents/Info.plist.new" "$app/Contents/Info.plist" ;;
  esac
}

# h1_static_check NAME  What a check of that copy on disk says (codesign --verify --strict).
h1_static_check() {
  local rc=0
  h1_bounded 20 "$H1_DATA/static-check-$1.txt" codesign --verify --strict --verbose=2 "$H1_WORK/$1/ZCSpikeH1.app"
  rc=$?
  h1_fact staticCheck "copy=$1" "rc:=$rc"
}

h1_case2() {
  local how=""
  h1_call 2-conn-control 2 "$h1_me" installed accept "$H1_CONN"
  # Positive control: the pinned build itself, run from the job's directory and owned by the job's
  # user, like the impostor. If this is refused, the impostor's refusal says nothing about its code.
  if h1_copy_v1 copy none >>"$H1_DATA/copies.txt" 2>&1; then
    h1_call 2-conn-copy 2 "$h1_me" copy accept "$H1_CONN"
    h1_call 2-lsnr-copy 2 "$h1_me" copy accept "$H1_LSNR"
  else
    h1_fact copy "name=copy" "ok:=false"
  fi
  h1_call 2-conn-impostor 2 "$h1_me" impostor reject "$H1_CONN"
  h1_call 2-lsnr-impostor 2 "$h1_me" impostor reject "$H1_LSNR"
  # 2t: the genuine executable in a bundle changed after signing (recorded; judged in H1-2t).
  for how in res plist; do
    if h1_copy_v1 "$how" "$how" >>"$H1_DATA/copies.txt" 2>&1; then
      h1_static_check "$how"
      h1_call "2t-conn-$how" 2t "$h1_me" "$how" record "$H1_CONN"
      h1_call "2t-lsnr-$how" 2t "$h1_me" "$how" record "$H1_LSNR"
    else
      h1_fact copy "name=$how" "ok:=false"
    fi
  done
}

# H1-8: can the job's user, without sudo, take the root-owned app away from its path and put its own
# copy there? (/Applications is root:admin 0775 and the runner account is an administrator, like most
# single-user Macs.) The copy is the genuine build, so the pin still matches it. Undone at once.
h1_app_path() {
  local mv_rc=0 plant_rc=1 undo_rc=1 owner="" restored=false
  mv "$H1_APP" "$H1_ASIDE" >"$H1_DATA/app-path.txt" 2>&1
  mv_rc=$?
  if [ "$mv_rc" -eq 0 ]; then
    ditto "$H1_WORK/v1/ZCSpikeH1.app" "$H1_APP" >>"$H1_DATA/app-path.txt" 2>&1
    plant_rc=$?
    # shellcheck disable=SC2012  # one known path; stat takes different options on macOS and Linux
    owner="$(ls -ld "$H1_APP" 2>/dev/null | awk '{ print $3 ":" $4 }')"
    [ "$plant_rc" -eq 0 ] && h1_call 8-conn-planted 8 "$h1_me" installed record "$H1_CONN"
    rm -rf "$H1_APP" 2>/dev/null || sudo -n rm -rf "$H1_APP"
    sudo -n mv "$H1_ASIDE" "$H1_APP" >>"$H1_DATA/app-path.txt" 2>&1
    undo_rc=$?
  fi
  h1_verify_app "$h1_pin_v1" >>"$H1_DATA/app-path.txt" 2>&1 && restored=true
  h1_fact appPath "mvRc:=$mv_rc" "plantRc:=$plant_rc" "plantOwner=$owner" "undoRc:=$undo_rc" "restored:=$restored"
}

# H1-9: a user agent that claims the helper's service name in the user's own session. With .privileged
# the client should still reach the root helper; without it, the decoy.
h1_decoy() {
  local uid="" plist="$H1_WORK/$H1_DECOY.plist" rc=0 pid=""
  uid="$(id -u)"
  h1_decoy_plist >"$plist"
  launchctl bootstrap "gui/$uid" "$plist" >"$H1_DATA/decoy.txt" 2>&1
  rc=$?
  pid="$(h1_wait_pid "gui/$uid/$H1_DECOY" "" 5)"
  h1_fact decoy "bootstrapRc:=$rc" "running:=$([ -n "$pid" ] && echo true || echo false)"
  h1_call 9-conn-privileged 9 "$h1_me" installed accept "$H1_CONN"
  h1_call 9-conn-unprivileged 9 "$h1_me" installed record "$H1_CONN" --no-privileged
  launchctl bootout "gui/$uid/$H1_DECOY" >>"$H1_DATA/decoy.txt" 2>&1
  rm -f "$plist"
}

h1_case7() {
  local n=1 blocker=""
  # Each new connection is held before anything is checked or set on it, so that its first message is
  # looked at after the sender has had time to exec: the order that favours the attacker.
  h1_root_write accept-delay-ms "$H1_HOLD_MS" >>"$H1_DATA/install.txt" 2>&1
  while [ "$n" -le 3 ]; do
    h1_race "7-open-race-$n" "$H1_OPEN" 7
    h1_race "7-conn-race-$n" "$H1_CONN" 7
    h1_race "7-lsnr-race-$n" "$H1_LSNR" 7
    n=$((n + 1))
  done
  # The listener gate may check before its delegate runs, where the hold cannot reach. The only other
  # way to delay that check is to keep the listener busy with a genuine call held in its delegate and to
  # race 50 ms later. 7s: does a second connection wait for a held one at all?
  ( h1_call 7s-lsnr-blocker 7s "$h1_me" installed accept "$H1_LSNR" ) &
  blocker=$!
  sleep 0.05
  h1_call 7s-lsnr-second 7s "$h1_me" installed accept "$H1_LSNR"
  wait "$blocker"
  n=1
  while [ "$n" -le 2 ]; do
    ( h1_call "7b-lsnr-blocker-$n" 7b "$h1_me" installed accept "$H1_LSNR" ) &
    blocker=$!
    sleep 0.05
    h1_race "7b-lsnr-race-$n" "$H1_LSNR" 7b
    wait "$blocker"
    n=$((n + 1))
  done
  sudo -n rm -f "$H1_STATE/accept-delay-ms"
  h1_call 7-conn-control 7 "$h1_me" installed accept "$H1_CONN"
  h1_call 7-lsnr-control 7 "$h1_me" installed accept "$H1_LSNR"
  h1_call 7-open-control 7 "$h1_me" installed accept "$H1_OPEN"
}

h1_case4() {
  h1_call 4-conn-control 4 "$h1_me" installed accept "$H1_CONN"
  h1_call 4-conn-nobody 4 nobody installed reject "$H1_CONN"
  h1_call 4-lsnr-nobody 4 nobody installed reject "$H1_LSNR"
  if h1_make_user >>"$H1_DATA/user.txt" 2>&1; then
    h1_call 4-conn-localuser 4 "$H1_USER" installed reject "$H1_CONN"
    h1_call 4-lsnr-localuser 4 "$H1_USER" installed reject "$H1_LSNR"
  else
    h1_fact user "name=$H1_USER" "made:=false"
  fi
  h1_drop_user
}

h1_case3() {
  h1_call 3-conn-control 3 "$h1_me" installed accept "$H1_CONN"
  h1_inject 3-conn-hardened-inject 3 installed "$H1_CONN"
  h1_inject 3-lsnr-hardened-inject 3 installed "$H1_LSNR"
}

# The control of case 3, late because it pins the build without hardened runtime: does the same library
# get into that build, and does the helper then answer it?
h1_case3_control() {
  if ! h1_pin "$h1_cdhash_nohr" no-runtime >>"$H1_DATA/install.txt" 2>&1; then
    h1_fact control "ok:=false" "step=pin"
    return 1
  fi
  if ! h1_restart case3-control; then
    h1_fact control "ok:=false" "step=restart"
    return 1
  fi
  h1_fact control "ok:=true"
  h1_inject 3c-conn-plain-inject 3c nohr "$H1_CONN"
  h1_inject 3c-lsnr-plain-inject 3c nohr "$H1_LSNR"
}

# h1_repin_listener  SIGHUP to the helper, which sets the pin once more as its running listener's
# requirement; waits until it says it has done so, or has been started again (if that ends the process,
# KeepAlive brings it back with the pin it reads at start).
h1_repin_listener() {
  local pid="" now="" done_before="" ready_before="" deadline=$((SECONDS + 12)) outcome=timeout
  pid="$(h1_job_pid "system/$H1_LABEL" sudo)"
  if [ -z "$pid" ]; then
    h1_fact repin "sent:=false"
    return 1
  fi
  done_before="$(h1_journal_count '^[0-9.]+ REPIN-DONE ')"
  ready_before="$(h1_ready_count)"
  sudo -n kill -HUP "$pid"
  while [ "$SECONDS" -lt "$deadline" ]; do
    if [ "$(h1_journal_count '^[0-9.]+ REPIN-DONE ')" -gt "$done_before" ]; then
      outcome="set"
      break
    fi
    now="$(h1_job_pid "system/$H1_LABEL" sudo)"
    if [ "$(h1_ready_count)" -gt "$ready_before" ] || { [ -n "$now" ] && [ "$now" != "$pid" ]; }; then
      outcome=restarted
      h1_wait_ready "$ready_before" 10
      break
    fi
    sleep 0.2
  done
  h1_fact repin "sent:=true" "outcome=$outcome" "oldPid:=$pid" "newPid=$(h1_job_pid "system/$H1_LABEL" sudo)"
}

h1_case5() {
  # 5a: the update script stages the new build, computes its pin there and puts it in place; until the
  # pin file is rewritten the helper still has the old pin.
  if ! h1_stage "$H1_WORK/payload-b.zip" "$h1_sum_b" >>"$H1_DATA/stage.txt" 2>&1; then
    h1_unstage
    h1_fact update "ok:=false" "step=stage"
    return 1
  fi
  h1_pin_v2="$(h1_cdhash "$h1_stage_dir/ZCSpikeH1.app" sudo)"
  if ! h1_valid_cdhash "$h1_pin_v2" || ! h1_place "$h1_stage_dir/ZCSpikeH1.app" "$H1_APP" >>"$H1_DATA/install.txt" 2>&1 ||
     ! h1_verify_app "$h1_pin_v2" >>"$H1_DATA/install.txt" 2>&1; then
    h1_unstage
    h1_fact update "ok:=false" "step=place"
    return 1
  fi
  h1_unstage
  h1_fact update "ok:=true" "cdhash=$h1_pin_v2"
  # Positive control: the build that is still pinned is answered at this very moment.
  h1_call 5a-conn-control 5a "$h1_me" v1 accept "$H1_CONN"
  h1_call 5a-conn-newbuild 5a "$h1_me" installed reject "$H1_CONN"
  h1_call 5a-lsnr-newbuild 5a "$h1_me" installed reject "$H1_LSNR"
  # 5p: the new pin written, the helper not told. What each gate does now follows from how the test
  # helper is written (the per-connection gate reads the pin file for each connection, the listener's
  # requirement is set at start): recorded, not a measurement.
  if ! h1_pin "$h1_pin_v2" re-pinned >>"$H1_DATA/install.txt" 2>&1; then
    h1_fact update "ok:=false" "step=re-pin"
    return 1
  fi
  h1_call 5p-conn-newbuild 5p "$h1_me" installed record "$H1_CONN"
  h1_call 5p-lsnr-newbuild 5p "$h1_me" installed record "$H1_LSNR"
  # 5r (measured): setConnectionCodeSigningRequirement once more on the running listener (SIGHUP).
  h1_repin_listener
  h1_call 5r-lsnr-newbuild 5r "$h1_me" installed record "$H1_LSNR"
  h1_call 5r-lsnr-oldbuild 5r "$h1_me" v1 record "$H1_LSNR"
  # 5b: restarted, as the install script will do after re-pinning.
  h1_restart case5 || return 1
  h1_call 5b-conn-newbuild 5b "$h1_me" installed accept "$H1_CONN"
  h1_call 5b-lsnr-newbuild 5b "$h1_me" installed accept "$H1_LSNR"
  # 5c: the old genuine build, run from anywhere, is not accepted any more (one pin, no list).
  h1_call 5c-conn-oldbuild 5c "$h1_me" v1 reject "$H1_CONN"
  h1_call 5c-lsnr-oldbuild 5c "$h1_me" v1 reject "$H1_LSNR"
}

# H1-10, a stand-in for the switch in Login Items (which needs a person or System Events automation,
# research E0): `launchctl disable`. What does statusForLegacyPlist say then, does the running helper
# get SIGTERM, can root's kickstart still start it? Undone at the end (launchctl enable).
h1_switched_off() {
  local pid="" stops="" ready="" rc=0 ticks=0 termed=false running=false kick=0 started=false
  local enable_rc=0 back=false
  pid="$(h1_job_pid "system/$H1_LABEL" sudo)"
  if [ -z "$pid" ]; then
    h1_fact switchedOff "ran:=false"
    return 1
  fi
  stops="$(h1_journal_count '^[0-9.]+ STOP ')"
  sudo -n launchctl disable "system/$H1_LABEL" >"$H1_DATA/switched-off.txt" 2>&1
  rc=$?
  while [ "$ticks" -lt 15 ]; do
    if [ "$(h1_journal_count '^[0-9.]+ STOP ')" -gt "$stops" ]; then
      termed=true
      break
    fi
    sleep 0.2
    ticks=$((ticks + 1))
  done
  [ -n "$(h1_job_pid "system/$H1_LABEL" sudo)" ] && running=true
  h1_print_job "$H1_DATA/print-while-disabled.txt"
  h1_disabled_lines "$H1_DATA/print-disabled-while-disabled.txt"
  h1_run 10-legacy-disabled 10 "$H1_CLIENT" legacy-status --plist "$H1_PLIST"
  ready="$(h1_ready_count)"
  sudo -n launchctl kickstart -k "system/$H1_LABEL" >>"$H1_DATA/switched-off.txt" 2>&1
  kick=$?
  h1_wait_ready "$ready" 12 && started=true
  # Undo: enabled again and running again.
  sudo -n launchctl enable "system/$H1_LABEL" >>"$H1_DATA/switched-off.txt" 2>&1
  enable_rc=$?
  if [ -z "$(h1_job_pid "system/$H1_LABEL" sudo)" ]; then
    ready="$(h1_ready_count)"
    sudo -n launchctl kickstart "system/$H1_LABEL" >>"$H1_DATA/switched-off.txt" 2>&1
    h1_wait_ready "$ready" 15
  fi
  [ -n "$(h1_job_pid "system/$H1_LABEL" sudo)" ] && back=true
  h1_run 10-legacy-enabled 10 "$H1_CLIENT" legacy-status --plist "$H1_PLIST"
  h1_fact switchedOff "ran:=true" "disableRc:=$rc" "sigterm:=$termed" "runningWhileDisabled:=$running" \
    "kickstartRc:=$kick" "startedWhileDisabled:=$started" "enableRc:=$enable_rc" "runningAgain:=$back"
}

# Case 6: the uninstall the 0.3.0 script would do, then a look for anything left.
h1_uninstall() {
  local rc=0 ticks=0 print_rc=0 user_print_rc=0 left="" path="" processes="" count=0
  local new_lines="" new_disabled="" new_enabled=""
  sudo -n launchctl bootout "system/$H1_LABEL" >"$H1_DATA/bootout.txt" 2>&1
  rc=$?
  while sudo -n launchctl print "system/$H1_LABEL" >/dev/null 2>&1; do
    [ "$ticks" -ge 50 ] && break
    sleep 0.2
    ticks=$((ticks + 1))
  done
  h1_copy_journal
  h1_lsregister -u "$H1_APP"
  sudo -n rm -f "$H1_PLIST" "$H1_BINARY"
  sudo -n rm -rf "$H1_STATE" "$H1_APP" "$H1_ASIDE"
  sudo -n launchctl print "system/$H1_LABEL" 2>&1 | h1_redact >"$H1_DATA/print-after-uninstall.txt"
  print_rc="${PIPESTATUS[0]}"
  launchctl print "system/$H1_LABEL" >/dev/null 2>&1
  user_print_rc=$?
  for path in "$H1_PLIST" "$H1_BINARY" "$H1_STATE" "$H1_APP" "$H1_ASIDE"; do
    if sudo -n test -e "$path"; then left="$left $path"; fi
  done
  processes="$(pgrep -f "$H1_BINARY" 2>/dev/null | tr '\n' ' ')"
  # Only entries that are new since before the install count; launchctl keeps an override once one was
  # written ("enabled" after `launchctl enable`) and has no command that deletes it.
  h1_disabled_lines "$H1_DATA/print-disabled-after-uninstall.txt"
  new_lines="$(awk 'FILENAME == ARGV[1] { seen[$0] = 1; next } !($0 in seen)' \
    "$H1_DATA/print-disabled-before.txt" "$H1_DATA/print-disabled-after-uninstall.txt" 2>/dev/null)"
  new_disabled="$(printf '%s\n' "$new_lines" | grep -F '=> disabled' | tr -s ' \t' ' ')"
  new_enabled="$(printf '%s\n' "$new_lines" | grep -F '=> enabled' | tr -s ' \t' ' ')"
  count="$(h1_btm "$H1_DATA/btm-after-uninstall.txt" "$H1_LABEL")"
  h1_fact uninstall "bootoutRc:=$rc" "printRc:=$print_rc" "userPrintRc:=$user_print_rc" "leftover=$left" \
    "processes=$processes" "newDisabled=$new_disabled" "newEnabled=$new_enabled" "btmRecords:=${count:-0}"
  h1_run 6-legacy-status 10 "$(h1_bin v1)" legacy-status --plist "$H1_PLIST"
}

# h1_rule SUFFIX KIND  What `launchctl bootstrap system` makes of a plist that is quarantined or
# group-writable, or of a quarantined program. Loaded? Started? Taken away again either way. Whether
# Gatekeeper assessments are on is recorded with it (the quarantine rules may depend on it).
h1_rule() {
  local name="$H1_LABEL$1" kind="$2" plist="$H1_DAEMONS/$H1_LABEL$1.plist" file="$H1_DATA/rule-$2.txt"
  local program="/usr/bin/true" run=false rc=0 print_rc=0 running=false ticks=0
  local quarantine
  quarantine="0081;$(printf '%x' "$(date +%s)");zcspike;"
  {
    echo "quarantine value written: $quarantine"
    printf 'spctl --status: '
  } >"$file"
  h1_bounded 10 "$file" spctl --status
  if [ "$kind" = quarantined-binary ]; then
    program="$H1_TOOLS/$name"
    run=true
    h1_ensure_tools &&
      sudo -n install -o root -g wheel -m 755 "$H1_WORK/bin/zch2agent" "$program" &&
      sudo -n xattr -w com.apple.quarantine "$quarantine" "$program" || return 1
  fi
  h1_job_plist "$name" "$program" "$run" false >"$H1_WORK/$name.plist"
  sudo -n install -o root -g wheel -m 644 "$H1_WORK/$name.plist" "$plist" || return 1
  case "$kind" in
    quarantined-plist) sudo -n xattr -w com.apple.quarantine "$quarantine" "$plist" ;;
    group-writable-plist) sudo -n chmod 664 "$plist" ;;
  esac
  sudo -n ls -l@ "$plist" "$program" >>"$file" 2>&1
  sudo -n launchctl bootstrap system "$plist" >>"$file" 2>&1
  rc=$?
  sudo -n launchctl print "system/$name" >/dev/null 2>&1
  print_rc=$?
  if [ "$kind" = quarantined-binary ] && [ "$print_rc" -eq 0 ]; then
    while [ "$ticks" -lt 30 ]; do
      if [ -n "$(h1_job_pid "system/$name" sudo)" ]; then running=true; break; fi
      sleep 0.2
      ticks=$((ticks + 1))
    done
    sudo -n launchctl print "system/$name" 2>&1 | h1_redact >>"$file"
  fi
  sudo -n launchctl bootout "system/$name" >/dev/null 2>&1
  sudo -n rm -f "$plist"
  [ "$kind" = quarantined-binary ] && sudo -n rm -f "$program"
  h1_fact rule "kind=$kind" "bootstrapRc:=$rc" "loaded:=$([ "$print_rc" -eq 0 ] && echo true || echo false)" "running:=$running"
  return 0
}

h1_rules() {
  h1_rule q1 quarantined-plist
  h1_rule q2 group-writable-plist
  h1_rule q3 quarantined-binary
}

# h1_verdicts KIND  Folds the records into data/KIND-summary.json and records one verdict per line.
h1_verdicts() {
  local kind="$1" id="" value="" text="" files=""
  [ -d "$h1_dir" ] && h1_redact_tree "$h1_dir"
  python3 "$ZC_ROOT/ci/spike/h1/summary.py" "$kind" "$h1_dir" "$data/$kind-summary.json" "$ZC_RESULTS" \
    >"$h1_dir/verdicts.tsv" 2>"$h1_dir/summary-errors.txt"
  [ -f "$data/$kind-summary.json" ] && h1_redact_tree "$data/$kind-summary.json"
  if [ ! -s "$h1_dir/verdicts.tsv" ]; then
    verdict "$(echo "$kind" | tr '[:lower:]' '[:upper:]')" INCONCLUSIVE "the records could not be summarised" "data/$kind/summary-errors.txt"
    return 0
  fi
  while IFS=$'\t' read -r id value text files; do
    [ -n "$id" ] || continue
    if [ "$files" = "-" ]; then
      verdict "$id" "$value" "$text" "data/$kind-summary.json"
    else
      # shellcheck disable=SC2086  # a list of file names without spaces, one argument each
      verdict "$id" "$value" "$text" "data/$kind-summary.json" $files
    fi
  done <"$h1_dir/verdicts.tsv"
}

H1_IDS="H1-install H1-1-genuine H1-2-impostor H1-2t-tampered-copy H1-3-dyld H1-4-other-user H1-5-new-build
H1-6-uninstall H1-7-exec-race H1-7l-exec-race-listener H1-8-app-path H1-9-privileged-lookup
H1-10-switched-off H1-keepalive"
H2_IDS="H2-smappservice H2-update H2-launchctl"

# h1_not_run KIND REASON [DATA_FILE...]  Every verdict of an experiment that could not be carried out.
h1_not_run() {
  local kind="$1" reason="$2" id="" ids="$H1_IDS"
  shift 2
  [ "$kind" = h1 ] || ids="$H2_IDS"
  for id in $ids; do
    verdict "$id" INCONCLUSIVE "$reason" "$@"
  done
}

h1() {
  # At worst about 5 minutes for the build, the install, the uninstall and the cleanup; every step
  # in between checks the budget again.
  if [ "$(h1_seconds_left)" -lt 600 ]; then
    h1_not_run h1 "not run: less than 10 minutes of the job's budget left"
    return 0
  fi
  h1_dir="$H1_DATA"
  mkdir -p "$H1_DATA/runs" "$ZC_RESULTS/shots"
  : >"$H1_DATA/runs.tsv"
  h1_touched=1
  h1_sip
  if ! h1_build; then
    h1_not_run h1 "the helper and its clients could not be built on this runner (see data/h1/build)" "data/h1/build/toolchain.txt"
    h1_cleanup
    return 0
  fi
  h1_btm "$H1_DATA/btm-before.txt" "$H1_LABEL" >/dev/null
  h1_disabled_lines "$H1_DATA/print-disabled-before.txt"
  # Each number is the step's worst case: the sum of the bounds of what it runs.
  if h1_step 85 install h1_install; then
    h1_step 140 after-install h1_after_install
    h1_step 50 case1 h1_case1
    h1_step 125 case2 h1_case2
    h1_step 20 app-path h1_app_path
    h1_step 30 privileged h1_decoy
    h1_step 155 case7 h1_case7
    h1_step 135 case4 h1_case4
    h1_step 35 case3 h1_case3
    h1_step 150 case5 h1_case5
    h1_step 40 case3-control h1_case3_control
    h1_step 55 switched-off h1_switched_off
    h1_step 25 keepalive h1_relaunch helper "system/$H1_LABEL" sudo
  fi
  if [ -n "$h1_bootstrapped" ]; then
    h1_uninstall
  else
    h1_copy_journal
  fi
  h1_step 60 rules h1_rules
  h1_cleanup
  h1_verdicts h1
}

# h2_app LABEL COMMAND  The H2 app does COMMAND for its agent: run directly, or (once a direct run was
# refused) started through LaunchServices, which gives it no stdout, so it writes runs/LABEL.out.json.
h2_app() {
  if [ "$h2_route" = open ]; then
    h1_run "$1" 40 open -W -n -g "$H2_APP" --args "$2" --plist-name "$H2_SMA.plist" --out "$H2_DATA/runs/$1.out.json"
  else
    h1_run "$1" 30 "$H2_APP/Contents/MacOS/$H2_EXE" "$2" --plist-name "$H2_SMA.plist"
  fi
}

h2_target() { echo "gui/$(id -u)/$H2_SMA"; }

# h2_mark_of PID FILE  Which agent build noted that pid in its mark file. launchctl can report the pid
# before the agent has written its line: waits for it up to 3 s.
h2_mark_of() {
  local ticks=0
  while ! grep -q " pid=$1 " "$2" 2>/dev/null && [ "$ticks" -lt 15 ]; do
    sleep 0.2
    ticks=$((ticks + 1))
  done
  grep " pid=$1 " "$2" 2>/dev/null | tail -n 1 | awk '{ print $1 }'
}

# (a) SMAppService.agent, registered by the ad-hoc app that carries it, the app root-owned in
# /Applications. Registered (directly, else through LaunchServices)? Running? Back after kill -9?
h2_sma() {
  local target="" pid="" count=0
  target="$(h2_target)"
  if ! h1_place "$H1_WORK/h2/ZCSpikeH2.app" "$H2_APP" >"$H2_DATA/place.txt" 2>&1; then
    h1_fact sma-install "ok:=false"
    return 1
  fi
  h1_lsregister -f "$H2_APP"
  h2_route=direct
  h2_app sma-register agent-register
  if [ "$(cat "$H2_DATA/runs/sma-register.rc" 2>/dev/null)" != 0 ]; then
    # Once more through LaunchServices, the way the app itself runs, in case it matters how it started;
    # if that works, the later calls go the same way.
    h2_route=open
    h2_app sma-register-open agent-register
  fi
  if pid="$(h1_wait_pid "$target" "" 10)"; then
    h1_fact sma "running:=true" "pid:=$pid" "build=$(h2_mark_of "$pid" "$H1_WORK/marks/h2-sma.txt")"
  else
    h1_fact sma "running:=false"
  fi
  h1_print_job "$H2_DATA/sma-print.txt" "$target" user
  # zcspike.h2 rather than the agent's label: the record of the app that carries it counts too.
  count="$(h1_btm_wait "$H2_DATA/btm-sma.txt" zcspike.h2 3)"
  h1_fact btm "when=sma-registered" "records:=${count:-0}"
  h1_shot h2-after-register
  h1_relaunch sma "$target"
}

# H2-update: the update the install script would do. A rebuilt app (other cdhashes for the app and the
# agent, the same identifiers) is put in place root-owned, the old agent is killed and kickstarted,
# without asking the app to register again. Which build runs then? Then register() once more.
h2_update() {
  local target="" old="" new="" rc=0 again="" marks="$H1_WORK/marks/h2-sma.txt"
  target="$(h2_target)"
  old="$(h1_job_pid "$target")"
  if [ -z "$old" ]; then
    h1_fact update "ran:=false" "why=the agent was not running"
    return 1
  fi
  if ! h1_place "$H1_WORK/h2b/ZCSpikeH2.app" "$H2_APP" >>"$H2_DATA/place.txt" 2>&1; then
    h1_fact update "ran:=false" "why=the new app could not be put in place"
    return 1
  fi
  sudo -n kill -9 "$old"
  launchctl kickstart -k "$target" >"$H2_DATA/update-kickstart.txt" 2>&1
  rc=$?
  if new="$(h1_wait_pid "$target" "$old" 12)"; then
    h1_fact update "ran:=true" "kickstartRc:=$rc" "running:=true" "pid:=$new" "build=$(h2_mark_of "$new" "$marks")"
  else
    h1_fact update "ran:=true" "kickstartRc:=$rc" "running:=false"
  fi
  h1_print_job "$H2_DATA/update-print.txt" "$target" user
  h1_log_lines "$H2_DATA/update-log.txt" 2m \
    'eventMessage CONTAINS "Launch Constraint" OR (eventMessage CONTAINS[c] "zcspike.h2" AND (process == "launchd" OR process == "kernel" OR process == "amfid" OR process == "smd"))'
  h2_app sma-reregister agent-register
  if again="$(h1_wait_pid "$target" "$old" 10)"; then
    h1_fact reregister "running:=true" "pid:=$again" "build=$(h2_mark_of "$again" "$marks")"
  else
    h1_fact reregister "running:=false"
  fi
  h1_shot h2-after-reregister
}

# On 26 and later the system tells the user when an app keeps running in the background after it quit
# (research Q5c): the app here quit long ago and its agent runs on. Optional; only with time to spare.
h2_background() {
  local major=""
  major="$(sw_vers -productVersion 2>/dev/null | cut -d. -f1)"
  case "$major" in "" | *[!0-9]*) major=0 ;; esac
  if [ "$major" -lt 26 ]; then
    h1_fact background "ran:=false" "why=macOS $major"
    return 0
  fi
  if [ -z "$(h1_job_pid "$(h2_target)")" ]; then
    h1_fact background "ran:=false" "why=the agent was not running"
    return 0
  fi
  sleep 70
  h1_shot h2-background-70s
  h1_log_lines "$H2_DATA/background-log.txt" 2m \
    'eventMessage CONTAINS[c] "zcspike" AND (process CONTAINS[c] "backgroundtask" OR process == "loginwindow" OR process == "usernoted" OR process == "NotificationCenter")'
  h1_fact background "ran:=true"
}

h2_sma_remove() {
  local target="" ticks=0 count=0
  target="$(h2_target)"
  [ -e "$H2_APP" ] || return 0
  h2_app sma-status agent-status
  h2_app sma-unregister agent-unregister
  while launchctl print "$target" >/dev/null 2>&1 && [ "$ticks" -lt 25 ]; do sleep 0.2; ticks=$((ticks + 1)); done
  launchctl print "$target" >/dev/null 2>&1
  h1_fact sma-gone "printRc:=$?"
  h1_lsregister -u "$H2_APP"
  sudo -n rm -rf "$H2_APP"
  count="$(h1_btm "$H2_DATA/btm-sma-after.txt" zcspike.h2)"
  h1_fact btm "when=sma-removed" "records:=${count:-0}"
}

# (b) A plist the user writes into ~/Library/LaunchAgents, bootstrapped into gui/<uid>.
h2_la() {
  local uid="" target="" pid="" rc=0 count=0 ticks=0
  uid="$(id -u)"
  target="gui/$uid/$H2_LA"
  if ! h2_ensure_agents; then
    h1_fact la-dir "ok:=false"
    return 1
  fi
  h1_job_plist "$H2_LA" "$H1_WORK/h2/zch2agent-la" true true "" "$H1_WORK/marks/h2-la.txt" >"$H2_LA_PLIST"
  launchctl bootstrap "gui/$uid" "$H2_LA_PLIST" >"$H2_DATA/la-bootstrap.txt" 2>&1
  rc=$?
  h1_fact la "bootstrapRc:=$rc"
  if pid="$(h1_wait_pid "$target" "" 10)"; then
    h1_fact la "running:=true" "pid:=$pid"
  else
    h1_fact la "running:=false"
  fi
  h1_print_job "$H2_DATA/la-print.txt" "$target" user
  h1_relaunch la "$target"
  count="$(h1_btm "$H2_DATA/btm-la.txt" "$H2_LA")"
  h1_fact btm "when=la-loaded" "records:=${count:-0}"
  launchctl bootout "$target" >"$H2_DATA/la-bootout.txt" 2>&1
  h1_fact la-bootout "rc:=$?"
  rm -f "$H2_LA_PLIST"
  while launchctl print "$target" >/dev/null 2>&1 && [ "$ticks" -lt 25 ]; do sleep 0.2; ticks=$((ticks + 1)); done
  launchctl print "$target" >/dev/null 2>&1
  h1_fact la-gone "printRc:=$?" "processes=$(pgrep -f "$H1_WORK/h2/zch2agent-la" 2>/dev/null | tr '\n' ' ')"
}

h2() {
  # The registration with its removal and the reserve (about 7 minutes at worst), and the build if H1
  # did not build.
  local need=410
  [ "$h1_built" = ok ] || need=$((need + 285))
  if [ "$(h1_seconds_left)" -lt "$need" ]; then
    h1_not_run h2 "not run: less than $need seconds of the job's budget left"
    return 0
  fi
  h1_dir="$H2_DATA"
  mkdir -p "$H2_DATA/runs" "$H1_DATA/build" "$ZC_RESULTS/shots"
  : >"$H2_DATA/runs.tsv"
  h1_touched=1
  h1_sip
  if ! h1_build; then
    h1_not_run h2 "the agent could not be built on this runner (see data/h1/build)" "data/h1/build/toolchain.txt"
    h1_cleanup
    return 0
  fi
  mkdir -p "$H1_WORK/marks"
  # 320: the registration (about 195 s at worst) and its removal below (about 122 s), which runs whatever
  # happens. 120: the update, with the wait for the marks of the builds that start.
  if h1_step 320 sma h2_sma; then
    h1_step 120 sma-update h2_update
    h1_budget 600 background && h2_background
  fi
  h2_sma_remove
  h1_step 60 la h2_la
  h1_cleanup
  h1_verdicts h2
}

# h1_ere TEXT  TEXT as an extended regular expression that matches only itself.
h1_ere() { printf '%s' "$1" | sed 's/[][\\.*^$+?(){}|]/\\&/g'; }

# h1_cleanup  Takes away whatever H1 and H2 installed, in any state they were left in, and redacts what
# is in the results. Idempotent; also called from the EXIT trap of ci/spike.sh.
# shellcheck disable=SC2317,SC2329  # also called from the EXIT trap
h1_cleanup() {
  [ -n "$h1_touched" ] || return 0
  local uid="" name="" app=""
  uid="$(id -u)"
  mkdir -p "$H1_WORK/flags"
  if [ -x "$H2_APP/Contents/MacOS/$H2_EXE" ]; then
    h1_limit 20 /dev/null /dev/null "$H2_APP/Contents/MacOS/$H2_EXE" agent-unregister --plist-name "$H2_SMA.plist"
  fi
  for name in "$H2_SMA" "$H2_LA" "$H1_DECOY"; do
    launchctl bootout "gui/$uid/$name" >/dev/null 2>&1
  done
  rm -f "$H2_LA_PLIST" "$H1_WORK/$H1_DECOY.plist"
  for app in "$H1_APP" "$H1_ASIDE" "$H2_APP"; do
    if [ -e "$app" ]; then h1_lsregister -u "$app"; fi
  done
  sudo -n rm -rf "$H2_APP" "$H2_APP.new" "$H2_APP.old"
  for name in "$H1_LABEL" "${H1_LABEL}q1" "${H1_LABEL}q2" "${H1_LABEL}q3"; do
    sudo -n launchctl bootout "system/$name" >/dev/null 2>&1
    sudo -n rm -f "$H1_DAEMONS/$name.plist" "$H1_TOOLS/$name"
  done
  if [ -d "$H1_STATE" ] || sudo -n test -d "$H1_STATE"; then
    [ -s "$H1_DATA/helper-log.txt" ] || h1_copy_journal
  fi
  sudo -n rm -rf "$H1_STATE" "$H1_APP" "$H1_APP.new" "$H1_APP.old" "$H1_ASIDE"
  h1_unstage
  h1_drop_user
  # Whatever client or agent is left, by this job's own paths. The brackets keep each pattern from
  # matching the command line of the sudo that runs pkill, which contains the pattern itself.
  sudo -n pkill -9 -f "$(h1_ere "$H1_WORK")/(v1|v2|nohr|impostor|copy|res|plist|h2|h2b)[/]" 2>/dev/null
  sudo -n pkill -9 -f "$(h1_ere "$H1_PREFIX")/Applications/ZCSpikeH[12][.]app/Contents/MacOS/" 2>/dev/null
  rm -f "$H1_WORK/marks/"*
  if [ -n "$h1_tools_made" ]; then
    sudo -n rmdir "$H1_TOOLS" 2>/dev/null
    h1_tools_made=""
  fi
  if [ -n "$h2_agents_made" ]; then
    rmdir "$H2_AGENTS" 2>/dev/null
    h2_agents_made=""
  fi
  if [ -d "$H1_DATA" ]; then h1_redact_tree "$H1_DATA"; fi
  if [ -d "$H2_DATA" ]; then h1_redact_tree "$H2_DATA"; fi
  h1_touched=""
  return 0
}
