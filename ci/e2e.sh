#!/usr/bin/env bash
# End-to-end checks of a built app: the real app, started through its own command line with a
# state directory of its own and shortened timings, managing a fixture. The fixture is a copy of
# the probe under another identity whose behaviour the script sets: it can refuse to quit, or
# come back by itself after quitting. Every scenario starts from a fresh state directory.
#
# Needs ZC_APP (path of ZoneCloak.app). ZC_BUILD_ID names the outputs.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
cd "$ZC_ROOT" || exit 1
only_on_a_throwaway_machine

app="${ZC_APP:?ZC_APP is not set}"
id="${ZC_BUILD_ID:-local}"
data="$ZC_RESULTS/data"
# shellcheck source=ci/pagelib.sh
. "$ZC_ROOT/ci/pagelib.sh"
# The pages here are only asked for their zone. Left to make a WebRTC connection, a browser's
# first one brings up the system's question about devices on the local network.
export ZC_PAGE_STUN=0

tool="$app/Contents/MacOS/zonecloak"
# Outside the results directory: everything in there is published.
work="${RUNNER_TEMP:-/tmp}/zc-e2e-$id"
home="$work/home"
fixture="$work/ZCFixture.app"
fixture_id="test.zcfixture.Target"
report="$work/fixture-report.json"
zone_a="Asia/Tokyo"
zone_b="America/New_York"
system_zone="$(readlink /etc/localtime | sed 's|.*/zoneinfo/||')"
unreadable=""
scenario=""
# Seconds between the quit of an app and its reopen; a scenario that needs room in between sets more.
reopen_delay=2
# Seconds an app is given to quit before the tool waits for its user instead. Short for the
# fixture, which quits at once or not at all. A real browser gets the product's own twenty:
# Firefox once took more than six with a second instance next to it (measured on macOS 26.7.2).
quit_timeout=6
# What a browser scenario adds to its verdict when the cold start was not repaired by the tool alone.
cold_start_note=""
# The app the helpers below ask about: the fixture, or a browser.
subject="$fixture_id"
# Which parts run: ci/plan.json may narrow them down ("e2e": ["fixture"] or ["browsers"]).
parts="$(python3 -c 'import json; print(" ".join(json.load(open("ci/plan.json")).get("e2e", ["fixture", "browsers"])))')"

# --- the app under test --------------------------------------------------------------------------

cli() {
  if [ -n "$unreadable" ]; then
    ZC_HOME="$home" ZC_LANG=en ZC_DEBUG_ENV_UNREADABLE=1 "$tool" "$@"
  else
    ZC_HOME="$home" ZC_LANG=en "$tool" "$@"
  fi
}

# expect CODE ARGS...  Runs a command of the tool and compares its exit code.
expect() {
  local want="$1" got; shift
  cli "$@"
  got=$?
  [ "$got" -eq "$want" ] || { echo "exit $got, expected $want: zonecloak $*"; return 1; }
}

# The app has no arguments; its command line client always has some.
tool_pid() { pgrep -f "$tool\$" | head -n 1; }

stop_tool() {
  cli quit >/dev/null 2>&1
  local waited=0
  while [ -n "$(tool_pid)" ] && [ "$waited" -lt 80 ]; do sleep 0.5; waited=$((waited + 1)); done
  [ -z "$(tool_pid)" ] && return 0
  echo "the app did not quit within 40 s; killing it"
  kill -9 "$(tool_pid)" 2>/dev/null
  sleep 1
  return 1
}

# fresh_tool auto|ask [unreadable]
# A new state directory with short timings, the app started, zone A chosen, the subject under a rule.
fresh_tool() {
  # A scenario can pass although the app it leaves behind will not quit. That is a failure of
  # its own, and it must not go by unnoticed because the next scenario starts a new app.
  stop_tool || step "e2e: the app of the scenario before quit when it was asked ($id)" false
  stop_fixture
  rm -rf "$home"
  (
    umask 077
    mkdir -p "$home"
    python3 - "$home/config.json" "$system_zone" "$reopen_delay" "$quit_timeout" <<'PY'
import json, sys
timing = {"quitTimeout": float(sys.argv[4]), "reopenDelay": float(sys.argv[3]), "observeInterval": 5, "launchTimeout": 20,
          "repairWindow": 10, "guardWindow": 120, "guardLimit": 3, "crashIntentGrace": 60}
json.dump({"manualZone": sys.argv[2], "timing": timing}, open(sys.argv[1], "w"))
PY
  ) || return 1
  unreadable="${2:-}"
  expect 0 zone "$zone_a" || return 1
  expect 0 rule set "$subject" follow "--$1" || return 1
}

# starts_expected NAME  How often the app is started in a scenario: once, except where the
# scenario itself kills it or quits it and has it started again.
starts_expected() {
  case "$1" in
    "tool dies mid-restart") echo 2 ;;
    "quit through the system, idle") echo 2 ;;
    "session variable left by a tool that died") echo 2 ;;
    # Two starts here as well, but the first instance's log goes with the directory the
    # scenario removes: what can be counted is the one start after the removal.
    "state directory removed under the app") echo 1 ;;
    *) echo 1 ;;
  esac
}

# app_starts COUNT  The app's own log of this scenario's state directory has that many starts.
app_starts() {
  local found
  found="$(cat "$home"/logs/*.log 2>/dev/null | grep -c 'started.*, version ')"
  [ "$found" = "$1" ] || { echo "the app was started $found time(s), expected $1:"; cat "$home"/logs/*.log 2>/dev/null | grep 'started'; return 1; }
}

# app_field FIELD  One field of the subject's row in the JSON status ("absent" without a row).
app_field() {
  cli status --json | python3 -c '
import json, sys
try:
    status = json.load(sys.stdin)
except ValueError:
    print("no-status"); sys.exit(0)
row = next((a for a in status.get("apps", []) if a.get("bundleID") == sys.argv[1]), None)
print("absent" if row is None else row.get(sys.argv[2]))' "$subject" "$1"
}

# wait_state STATE [SECONDS]  Bounded by the clock, not by the number of questions: a question
# to an app that does not answer takes as long as the command line is willing to wait.
wait_state() {
  local deadline=$(( SECONDS + ${2:-20} )) now=""
  while :; do
    now="$(app_field state)"
    [ "$now" = "$1" ] && { echo "state: $now"; return 0; }
    [ "$SECONDS" -lt "$deadline" ] || break
    sleep 0.5
  done
  echo "state is $now, expected $1"
  return 1
}

# --- the fixture ---------------------------------------------------------------------------------

make_fixture() {
  rm -rf "$work"
  mkdir -p "$work" || return 1
  ditto "$app/Contents/Helpers/ZCProbe.app" "$fixture" || return 1
  mv "$fixture/Contents/MacOS/zcprobe" "$fixture/Contents/MacOS/zcfixture" || return 1
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $fixture_id" -c "Set :CFBundleExecutable zcfixture" \
    -c "Set :CFBundleName ZCFixture" "$fixture/Contents/Info.plist" || return 1
  codesign --force --sign - --timestamp=none "$fixture" || return 1
  codesign --verify --strict "$fixture" || return 1
  # The system must know the app by its identifier before a rule can name it.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$fixture" \
    || echo "lsregister failed; the first start will register the app"
  # Started plainly, as from the Dock, it stays, and says what it sees in this file.
  defaults write "$fixture_id" plainMode -string stay || return 1
  defaults write "$fixture_id" plainSeconds -float 1800 || return 1
  defaults write "$fixture_id" plainOut -string "$report" || return 1
  # One start by hand: it registers the app if the tool above did not, and shows that the copy runs.
  cold_start || return 1
  fixture_sees "" 20 || return 1
  stop_fixture
}

fixture_pids() { pgrep -x zcfixture | tr '\n' ' ' | sed 's/ *$//'; }

stop_fixture() {
  defaults delete "$fixture_id" refuseQuit >/dev/null 2>&1
  defaults delete "$fixture_id" respawnClean >/dev/null 2>&1
  pkill -x zcfixture 2>/dev/null
  local waited=0
  while pgrep -x zcfixture >/dev/null 2>&1 && [ "$waited" -lt 20 ]; do sleep 0.25; waited=$((waited + 1)); done
  pkill -9 -x zcfixture 2>/dev/null
  rm -f "$report"
  return 0
}

# An ordinary start from outside the tool: through LaunchServices, no arguments, no zone.
cold_start() { open -g "$fixture"; }

# fixture_sees ZONE [SECONDS [OTHER_PID]]
# Exactly one instance is running (not counting OTHER_PID) and it reads ZONE. An empty ZONE
# means: it was started without a zone in its environment.
fixture_sees() {
  python3 - "$report" "$1" "${2:-20}" "${3:-}" <<'PY'
import json, subprocess, sys, time
report, zone, limit, other = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4]
deadline = time.time() + limit
last = "nothing"
while time.time() < deadline:
    pids = [p for p in subprocess.run(["pgrep", "-x", "zcfixture"], capture_output=True, text=True).stdout.split() if p != other]
    try:
        seen = json.load(open(report))
    except (OSError, ValueError):
        seen = {}
    name = (seen.get("foundation") or {}).get("zone")
    variable = (seen.get("environment") or {}).get("TZ")
    last = "pids=%s, report: pid=%s zone=%s TZ=%s" % (pids, seen.get("pid"), name, variable)
    if len(pids) == 1 and str(seen.get("pid")) == pids[0] and ((name == zone and variable == zone) if zone else variable is None):
        print(last)
        sys.exit(0)
    time.sleep(0.25)
print("not reached (%s): %s" % (zone or "no zone", last))
sys.exit(1)
PY
}

# stays PID SECONDS  The fixture keeps running as exactly that process.
stays() {
  local deadline=$(( SECONDS + $2 ))
  while [ "$SECONDS" -lt "$deadline" ]; do
    [ "$(fixture_pids)" = "$1" ] || { echo "expected process $1 to stay; running now: $(fixture_pids)"; return 1; }
    sleep 1
  done
  echo "process $1 stayed for $2 s"
}

# --- scenarios -----------------------------------------------------------------------------------

# The tool starts the app with the zone, and leaves what it started itself alone.
t_launch() {
  fresh_tool ask || return 1
  expect 0 open "$fixture_id" || return 1
  fixture_sees "$zone_a" 20 || return 1
  local pid; pid="$(fixture_pids)"
  wait_state active 10 || return 1
  [ "$(app_field evidence)" = injected ] || { echo "evidence: $(app_field evidence)"; return 1; }
  stays "$pid" 8 || return 1
  # Opening it again goes to the instance that is there.
  expect 0 open "$fixture_id" || return 1
  stays "$pid" 2
}

# A change of zone never restarts anything by itself, not even under an "auto" rule.
t_zone_change() {
  fresh_tool auto || return 1
  expect 0 open "$fixture_id" || return 1
  fixture_sees "$zone_a" 20 || return 1
  local pid; pid="$(fixture_pids)"
  expect 0 zone "$zone_b" || return 1
  stays "$pid" 8 || return 1
  wait_state needsRelaunch 5 || return 1
  expect 0 relaunch "$fixture_id" || return 1
  fixture_sees "$zone_b" 20 || return 1
  [ "$(fixture_pids)" != "$pid" ] || { echo "the same process is still there"; return 1; }
  wait_state active 10
}

# An ordinary start outside the tool is repaired, once.
t_cold_auto() {
  fresh_tool auto || return 1
  local began; began=$(date +%s)
  cold_start || return 1
  fixture_sees "$zone_a" 30 || return 1
  echo "repaired within $(( $(date +%s) - began )) s"
  local pid; pid="$(fixture_pids)"
  stays "$pid" 12 || return 1
  wait_state active 5
}

# Under an "ask" rule the same start is only reported; the restart happens when asked for.
t_cold_ask() {
  fresh_tool ask || return 1
  cold_start || return 1
  fixture_sees "" 15 || return 1
  local pid; pid="$(fixture_pids)"
  wait_state needsRelaunch 10 || return 1
  stays "$pid" 8 || return 1
  # The menu with a row that offers a restart, for a look at it.
  cli debug show-menu --hold 4 >/dev/null 2>&1 &
  sleep 2
  screencapture -x "$ZC_RESULTS/shots/menu-row-$id.png" 2>/dev/null || true
  wait
  # Not handed an address while it runs in the wrong zone, unless a restart is asked for.
  expect 4 open "$fixture_id" || return 1
  expect 0 relaunch "$fixture_id" || return 1
  fixture_sees "$zone_a" 20 || return 1
  wait_state active 10
}

# An instance somebody started in their own way is labelled and never quit.
t_external() {
  fresh_tool ask || return 1
  cold_start || return 1
  fixture_sees "" 15 || return 1
  local first second; first="$(fixture_pids)"
  rm -f "$work/second.json"
  open -n -g "$fixture" --args stay --seconds 600 --out "$work/second.json" || return 1
  wait_for "$work/second.json" 15 || { echo "the second instance did not start"; return 1; }
  second="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["pid"])' "$work/second.json")"
  sleep 2
  [ "$(app_field externalInstances)" = 1 ] || { echo "externalInstances: $(app_field externalInstances)"; return 1; }
  expect 0 relaunch "$fixture_id" || return 1
  fixture_sees "$zone_a" 20 "$second" || return 1
  kill -0 "$second" 2>/dev/null || { echo "the instance started with its own arguments is gone"; return 1; }
  ! kill -0 "$first" 2>/dev/null || { echo "the ordinary instance was not replaced"; return 1; }
}

# A target that will not quit is never forced; the reopen follows when it does go.
t_refuses() {
  fresh_tool ask || return 1
  defaults write "$fixture_id" refuseQuit -bool true
  cold_start || return 1
  fixture_sees "" 15 || return 1
  local pid; pid="$(fixture_pids)"
  expect 5 relaunch "$fixture_id" || return 1
  wait_state waitingQuit 5 || return 1
  stays "$pid" 5 || return 1
  expect 0 cancel "$fixture_id" || return 1
  wait_state needsRelaunch 5 || return 1
  # Asked again; this time its user quits it. The tool keeps its promise and reopens it.
  expect 5 relaunch "$fixture_id" || return 1
  [ "$(fixture_pids)" = "$pid" ] || { echo "expected process $pid, running now: $(fixture_pids)"; return 1; }
  defaults delete "$fixture_id" refuseQuit
  kill -TERM "$pid"
  fixture_sees "$zone_a" 20 || return 1
  wait_state active 10
}

# A target that comes back by itself after every quit: the tool stops after two tries and says so.
t_respawns() {
  fresh_tool auto || return 1
  defaults write "$fixture_id" respawnClean -bool true
  cold_start || return 1
  wait_state paused 60 || return 1
  local pid; pid="$(fixture_pids)"
  case "$pid" in ""|*" "*) echo "expected one instance, running now: $pid"; return 1 ;; esac
  stays "$pid" 12 || return 1
  expect 0 resume "$fixture_id" || return 1
  sleep 1
  [ "$(app_field state)" != paused ] || { echo "still paused after resume"; return 1; }
  stays "$pid" 8
}

# The tool is killed between the quit and the reopen: its next start keeps the promise.
t_tool_dies() {
  fresh_tool ask || return 1
  cold_start || return 1
  fixture_sees "" 15 || return 1
  local pid asker waited=0; pid="$(fixture_pids)"
  cli relaunch "$fixture_id" >/dev/null 2>&1 &
  asker=$!
  while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 100 ]; do sleep 0.1; waited=$((waited + 1)); done
  if kill -0 "$pid" 2>/dev/null; then
    echo "the fixture did not quit"
    kill "$asker" 2>/dev/null
    return 1
  fi
  kill -9 "$(tool_pid)"
  kill "$asker" 2>/dev/null
  wait "$asker" 2>/dev/null
  sleep 3
  [ -z "$(fixture_pids)" ] || { echo "reopened although the tool was dead: $(fixture_pids)"; return 1; }
  expect 0 status || return 1
  fixture_sees "$zone_a" 25 || return 1
  wait_state active 10
}

# Environments cannot be read back (what System Integrity Protection does for protected apps):
# what the tool started itself is known from its ledger, and is not taken for a cold start.
t_unreadable() {
  fresh_tool auto unreadable || return 1
  expect 0 open "$fixture_id" || return 1
  fixture_sees "$zone_a" 20 || return 1
  local pid; pid="$(fixture_pids)"
  stays "$pid" 14 || return 1
  wait_state active 5 || return 1
  stop_fixture
  wait_state notRunning 10 || return 1
  cold_start || return 1
  fixture_sees "$zone_a" 30 || return 1
  pid="$(fixture_pids)"
  stays "$pid" 14 || return 1
  wait_state active 5
}

# Restore switches the tool off, says which apps still run with the zone, and quits nothing.
t_restore() {
  fresh_tool ask || return 1
  expect 0 open "$fixture_id" || return 1
  fixture_sees "$zone_a" 20 || return 1
  local pid code; pid="$(fixture_pids)"
  cli restore >"$data/e2e-restore-$id.txt" 2>&1
  code=$?
  cat "$data/e2e-restore-$id.txt"
  [ "$code" -eq 0 ] || { echo "restore: exit $code"; return 1; }
  stays "$pid" 5 || return 1
  cli status --json | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get("enabled") is False else 1)' \
    || { echo "still switched on"; return 1; }
  grep -q ZCFixture "$data/e2e-restore-$id.txt" || { echo "the answer does not name the app that still runs with the zone"; return 1; }
  # With the app not running, the command line does the restoring itself and starts nothing.
  stop_tool || return 1
  expect 0 restore || return 1
  [ -z "$(tool_pid)" ] || { echo "restore started the app"; return 1; }
}

# ask_tool_to_quit OUT [SECONDS]  The way the system asks an app to quit (Activity Monitor's
# Quit, a logout): a quit event that arrives through AppKit, not the tool's own command. Sent
# by the probe, which then watches for up to SECONDS whether the process goes.
ask_tool_to_quit() {
  rm -f "$1"
  open -n -g "$app/Contents/Helpers/ZCProbe.app" --args terminate --bundle-id app.zonecloak.ZoneCloak --timeout "${2:-15}" --out "$1"
}

# gone_within PID TENTHS  Waits for a process to go; prints how long it took.
gone_within() {
  local waited=0
  while kill -0 "$1" 2>/dev/null && [ "$waited" -lt "$2" ]; do sleep 0.1; waited=$((waited + 1)); done
  if kill -0 "$1" 2>/dev/null; then
    echo "process $1 is still running after $(( $2 / 10 )) s"
    return 1
  fi
  echo "process $1 was gone after about $(( waited / 10 )).$(( waited % 10 )) s"
}

# quit_was_sent OUT  What the probe says: there was one instance and the system took the request.
# The probe also reads twice whether the process ended: what the system says of the app, and
# whether the process is still there. Where the two disagree, that is put on record (measured
# on macOS 27: the system's word did not come for a process that was long gone).
quit_was_sent() {
  wait_for "$1" 45 || { echo "no answer from the probe"; return 1; }
  cat "$1"; echo
  python3 -c '
import json, sys
seen = json.load(open(sys.argv[1])).get("instances") or []
for one in seen:
    said, gone = one.get("exitedAfterSeconds"), one.get("goneAfterSeconds")
    if gone is not None and said is None:
        print("on record: the process was gone after %.1f s; the system had not said that the app ended when the probe stopped looking" % gone)
    elif gone is not None and said is not None and said - gone > 2:
        print("on record: the process was gone after %.1f s; the system said so after %.1f s" % (gone, said))
sys.exit(0 if len(seen) == 1 and seen[0].get("accepted") is True else 1)' "$1" \
    || { echo "the quit request did not go to exactly one instance of the app"; return 1; }
}

# The app is asked to quit by the system while nothing is under way: it goes within seconds,
# and the next command finds a state directory it can start from.
t_quit_appkit_idle() {
  fresh_tool ask || return 1
  local pid out="$work/quit-tool-idle.json" note="$data/e2e-quit-through-the-system-$id.txt" took
  pid="$(tool_pid)"
  [ -n "$pid" ] || { echo "the app is not running"; return 1; }
  ask_tool_to_quit "$out" 15
  if ! took="$(gone_within "$pid" 50)"; then
    echo "idle: $took" | tee -a "$note"
    /usr/bin/sample "$pid" 2 -file "$ZC_RESULTS/logs/e2e-sample-quit-idle-$id.txt" >/dev/null 2>&1 || true
    quit_was_sent "$out"
    return 1
  fi
  echo "idle: $took" | tee -a "$note"
  quit_was_sent "$out" || return 1
  expect 0 status
}

# The same while a restart is under way: the app that was quit for it comes back, whoever asked
# for the restart hears that it worked, and then the tool goes.
t_quit_appkit_busy() {
  reopen_delay=10
  fresh_tool ask
  local prepared=$?
  reopen_delay=2
  [ "$prepared" -eq 0 ] || return 1
  cold_start || return 1
  fixture_sees "" 15 || return 1
  local pid toolpid asker code waited=0 out="$work/quit-tool-busy.json" note="$data/e2e-quit-through-the-system-$id.txt" took asked
  pid="$(fixture_pids)"
  toolpid="$(tool_pid)"
  cli relaunch "$fixture_id" >"$work/relaunch-busy.txt" 2>&1 &
  asker=$!
  while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 100 ]; do sleep 0.1; waited=$((waited + 1)); done
  if kill -0 "$pid" 2>/dev/null; then
    echo "the fixture did not quit"
    kill "$asker" 2>/dev/null
    return 1
  fi
  # The fixture is gone and its reopen is ten seconds away: now the system asks the tool to quit.
  asked="$(date +%s)"
  ask_tool_to_quit "$out" 40
  wait "$asker"
  code=$?
  cat "$work/relaunch-busy.txt"
  echo "busy: the restart that was under way answered with exit $code" | tee -a "$note"
  [ "$code" -eq 0 ] || return 1
  fixture_sees "$zone_a" 20 || return 1
  if ! took="$(gone_within "$toolpid" 150)"; then
    echo "busy: $took" | tee -a "$note"
    /usr/bin/sample "$toolpid" 2 -file "$ZC_RESULTS/logs/e2e-sample-quit-busy-$id.txt" >/dev/null 2>&1 || true
    quit_was_sent "$out"
    return 1
  fi
  echo "busy: the tool was gone about $(( $(date +%s) - asked )) s after the question was sent" | tee -a "$note"
  quit_was_sent "$out" || return 1
  # All of the above also holds when the question came too late and found the tool idle. The
  # app says in its own log when it was asked in the middle of a restart.
  if ! grep -q 'asked to quit by the system while a restart is under way' "$home"/logs/*.log 2>/dev/null; then
    echo "busy: the question did not reach the tool while the restart was under way; this run shows nothing" | tee -a "$note"
    return 1
  fi
  echo "busy: the tool was asked while the restart was under way and answered \"later\"" | tee -a "$note"
}

# session_zone  The time zone variables of the login session, as "TZ=… __XPC_TZ=…" (empty: none).
session_zone() {
  local tz xpc
  tz="$(launchctl getenv TZ 2>/dev/null)"
  xpc="$(launchctl getenv __XPC_TZ 2>/dev/null)"
  [ -z "$tz$xpc" ] || echo "TZ=$tz __XPC_TZ=$xpc"
}

# clear_session_zone  The test's own tidying: nothing that runs after it may inherit a zone.
clear_session_zone() {
  launchctl unsetenv TZ 2>/dev/null
  launchctl unsetenv __XPC_TZ 2>/dev/null
  return 0
}

# die_during_the_session_check  Runs the self-check with its test of session variables and kills
# the tool in the seconds in which those variables are in the login session. Afterwards the
# variables are still there, and so is the tool's record of them: that is the state a crash or a
# forced quit in that moment leaves.
die_during_the_session_check() {
  local waited=0 seen="" asker
  [ -z "$(session_zone)" ] || { echo "the session has a zone before the scenario begins: $(session_zone)"; return 1; }
  cli doctor --session >"$work/doctor-session.txt" 2>&1 &
  asker=$!
  while [ "$waited" -lt 900 ]; do
    seen="$(launchctl getenv TZ 2>/dev/null)"
    [ -z "$seen" ] || break
    kill -0 "$asker" 2>/dev/null || break
    sleep 0.05
    waited=$((waited + 1))
  done
  if [ -z "$seen" ]; then
    kill "$asker" 2>/dev/null
    wait "$asker" 2>/dev/null
    echo "the self-check did not put a zone into the session:"
    cat "$work/doctor-session.txt"
    return 1
  fi
  kill -9 "$(tool_pid)" 2>/dev/null
  kill "$asker" 2>/dev/null
  wait "$asker" 2>/dev/null
  sleep 1
  pkill -x zcprobe 2>/dev/null
  echo "the tool was killed with the session at: $(session_zone)"
  [ -n "$(session_zone)" ] || { echo "the variables did not outlive the tool"; return 1; }
  grep -q sessionEnv "$home/manifest.json" 2>/dev/null || { echo "the tool left no record of the variables:"; cat "$home/manifest.json" 2>/dev/null; return 1; }
}

# session_is_clean SECONDS  The variables are gone, and so is the record of them.
session_is_clean() {
  local deadline=$(( SECONDS + $1 ))
  while [ -n "$(session_zone)" ] && [ "$SECONDS" -lt "$deadline" ]; do sleep 0.2; done
  [ -z "$(session_zone)" ] || { echo "still in the session: $(session_zone)"; return 1; }
  ! grep -q sessionEnv "$home/manifest.json" 2>/dev/null || { echo "the record still names the variables:"; cat "$home/manifest.json"; return 1; }
  echo "the session holds no zone, and the record names none"
}

# A tool that died while the self-check had a zone in the login session: its next start takes
# the variables back before anything else can inherit them for long.
t_session_leftover() {
  fresh_tool ask || return 1
  die_during_the_session_check || { clear_session_zone; return 1; }
  cp "$home/manifest.json" "$data/e2e-session-leftover-record-$id.json" 2>/dev/null
  expect 0 status || { clear_session_zone; return 1; }
  session_is_clean 10 || { clear_session_zone; return 1; }
}

# The same, taken back without the app: "restore" from the command line, as the uninstaller runs it.
t_session_leftover_offline() {
  fresh_tool ask || return 1
  die_during_the_session_check || { clear_session_zone; return 1; }
  cli restore >"$work/restore-offline.txt" 2>&1
  local code=$?
  cat "$work/restore-offline.txt"
  [ "$code" -eq 0 ] || { echo "restore: exit $code"; clear_session_zone; return 1; }
  [ -z "$(tool_pid)" ] || { echo "restore started the app"; clear_session_zone; return 1; }
  session_is_clean 5 || { clear_session_zone; return 1; }
}

# The state directory is deleted while the app runs (a reset by hand). The instance notices at
# its next look, leaves, and writes nothing more: the directory is not made anew by it. The next
# command starts afresh.
t_state_dir_removed() {
  fresh_tool ask || return 1
  local pid; pid="$(tool_pid)"
  [ -n "$pid" ] || { echo "the app is not running"; return 1; }
  # The log of the instance that is about to lose its directory, for the record.
  cat "$home"/logs/*.log >"$ZC_RESULTS/logs/e2e-app-before-the-removal-$id.txt" 2>/dev/null || true
  rm -rf "$home"
  gone_within "$pid" 120 || return 1
  if [ -e "$home" ]; then
    echo "the instance that left made the directory again:"
    ls -laR "$home"
    return 1
  fi
  expect 0 status || return 1
  [ "$(tool_pid)" != "$pid" ] || { echo "the same process answered"; return 1; }
  cli status --json | python3 -c 'import json,sys; sys.exit(0 if not json.load(sys.stdin).get("apps") else 1)' \
    || { echo "the new instance knows rules of the one before"; return 1; }
}

# --- real browsers (experiment S6) -----------------------------------------------------------------
# Each browser with its everyday profile, as on a user's Mac: started by the tool with a link,
# restarted after a change of zone, started from outside under an "auto" rule, and with a second
# instance next to it. Zones are read from the verify page, which posts to the beacon server.

browser_process() {
  case "$1" in
    chrome) echo "Google Chrome" ;;
    edge) echo "Microsoft Edge" ;;
    firefox) echo "firefox" ;;
    safari) echo "Safari" ;;
  esac
}
browser_pids() { pgrep -x "$(browser_process "$1")" | tr '\n' ' ' | sed 's/ *$//'; }

# Keeps first-run pages and questions away from the everyday profiles of a machine that has
# never run these browsers. Nothing of this exists on a user's Mac, and nothing here is done by the tool.
prepare_profiles() {
  mkdir -p "$HOME/Library/Application Support/Google/Chrome" "$HOME/Library/Application Support/Microsoft Edge"
  touch "$HOME/Library/Application Support/Google/Chrome/First Run" "$HOME/Library/Application Support/Microsoft Edge/First Run"
  defaults write com.microsoft.Edge HideFirstRunExperience -bool true
  defaults write org.mozilla.firefox EnterprisePoliciesEnabled -bool true
  defaults write org.mozilla.firefox OverrideFirstRunPage -string ""
  defaults write org.mozilla.firefox OverridePostUpdatePage -string ""
  defaults write org.mozilla.firefox DontCheckDefaultBrowser -bool true
}

# quit_browser BROWSER  A graceful quit from outside the tool (through the probe, as a user's
# Quit would arrive), then a check that nothing is left.
quit_browser() {
  local out="$work/quit-$1.json" waited=0
  rm -f "$out"
  open -n -g "$app/Contents/Helpers/ZCProbe.app" --args terminate --bundle-id "$(browser_id "$1")" --timeout 15 --out "$out"
  wait_for "$out" 25 || echo "no answer from the probe about quitting $1"
  while [ -n "$(browser_pids "$1")" ] && [ "$waited" -lt 20 ]; do sleep 0.5; waited=$((waited + 1)); done
  [ -z "$(browser_pids "$1")" ] || { echo "$1 is still running after a graceful quit: $(browser_pids "$1")"; return 1; }
}

kill_browser() {
  local name; name="$(browser_process "$1")"
  pkill -x "$name" 2>/dev/null
  sleep 1
  pkill -9 -x "$name" 2>/dev/null
  return 0
}

# page_zones LABEL  What the page of that run reported, one line per result, oldest first.
page_zones() {
  python3 - "$data/beacon-log.jsonl" "$1" <<'PY'
import json, sys
try:
    lines = open(sys.argv[1], encoding="utf-8").readlines()
except OSError:
    lines = []
for line in lines:
    try:
        entry = json.loads(line)
    except ValueError:
        continue
    if entry.get("kind") == "result" and entry.get("run") == sys.argv[2]:
        result = entry.get("result") or {}
        workers = result.get("workers") or {}
        print("main=%s worker=%s native-offset=%s" % ((result.get("main") or {}).get("zone"),
              (workers.get("dedicated") or {}).get("zone"), (result.get("native") or {}).get("lastModifiedOffsetMinutes")))
PY
}

# wait_zone LABEL ZONE [SECONDS]  A result of that run shows ZONE on the main thread and in a worker.
wait_zone() {
  python3 - "$data/beacon-log.jsonl" "$1" "$2" "${3:-45}" <<'PY'
import json, sys, time
path, label, zone, limit = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4])
deadline = time.time() + limit
seen = []
while time.time() < deadline:
    seen = []
    try:
        for line in open(path, encoding="utf-8"):
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if entry.get("kind") == "result" and entry.get("run") == label:
                result = entry.get("result") or {}
                pair = ((result.get("main") or {}).get("zone"), ((result.get("workers") or {}).get("dedicated") or {}).get("zone"))
                seen.append(pair)
                if pair == (zone, zone):
                    print("%s: %s" % (label, zone))
                    sys.exit(0)
    except OSError:
        pass
    time.sleep(0.5)
print("%s: no result with %s within %d s; results so far: %s" % (label, zone, limit, seen))
sys.exit(1)
PY
}

# fact BROWSER NAME VALUE  Something measured about a browser that is not a pass or a fail.
fact() {
  json_line "$data/s6-facts-$id.jsonl" "browser=$1" "name=$2" "value=$3"
  echo "fact: $1 $2 = $3"
}

shot() { screencapture -x "$ZC_RESULTS/shots/s6-$1-$id.png" 2>/dev/null || true; }

# stays_browser BROWSER PID SECONDS
stays_browser() {
  local deadline=$(( SECONDS + $3 ))
  while [ "$SECONDS" -lt "$deadline" ]; do
    [ "$(browser_pids "$1")" = "$2" ] || { echo "expected process $2 to stay; running now: $(browser_pids "$1")"; return 1; }
    sleep 1
  done
  echo "process $2 stayed for $3 s"
}

# repaired_or_waiting SECONDS  After a start from outside under an "auto" rule: the app is back
# in the right zone, or the tool is waiting for an app that did not quit when asked.
repaired_or_waiting() {
  local deadline=$(( SECONDS + $1 )) now="" since=""
  while :; do
    now="$(app_field state)"
    [ "$now" = active ] && { echo "state: $now"; return 0; }
    if [ "$now" = waitingQuit ]; then
      # "Waiting" has to last: for a moment the state is also passed on the way to "active".
      [ -n "$since" ] || since="$SECONDS"
      [ $(( SECONDS - since )) -lt 3 ] || { echo "state: $now"; return 0; }
    else
      since=""
    fi
    [ "$SECONDS" -lt "$deadline" ] || break
    sleep 0.5
  done
  echo "state is $now, expected active (or waitingQuit)"
  return 1
}

browser_flow() {
  local b="$1" bundle path label first repaired began second other
  cold_start_note=""
  bundle="$(browser_id "$b")"
  path="$(browser_path "$b")"
  subject="$bundle"
  kill_browser "$b"
  quit_timeout=20
  fresh_tool ask
  local prepared=$?
  quit_timeout=6
  [ "$prepared" -eq 0 ] || return 1

  # 1. Started by the tool, with a link.
  label="s6-$id-$b-open"
  expect 0 open "$bundle" "$(page_url "$label")" || return 1
  wait_zone "$label" "$zone_a" 60 || { shot "$b-open"; return 1; }
  wait_state active 10 || return 1
  first="$(browser_pids "$b")"
  shot "$b-open"

  # 2. A change of zone restarts nothing; the restart the user then asks for brings the new zone.
  expect 0 zone "$zone_b" || return 1
  wait_state needsRelaunch 10 || return 1
  [ "$(browser_pids "$b")" = "$first" ] || { echo "restarted by the change of zone alone"; return 1; }
  expect 0 relaunch "$bundle" || return 1
  wait_state active 30 || return 1
  [ "$(browser_pids "$b")" != "$first" ] || { echo "the same process is still there"; return 1; }
  # Whether the page comes back with the session is a fact about the browser and its settings.
  if wait_zone "$label" "$zone_b" 20; then fact "$b" pageBackAfterRestart yes; else fact "$b" pageBackAfterRestart no; fi
  # Whatever came back: a page handed to the restarted instance shows the new zone.
  label="s6-$id-$b-after"
  expect 0 open "$bundle" "$(page_url "$label")" || return 1
  wait_zone "$label" "$zone_b" 60 || { shot "$b-after"; return 1; }
  shot "$b-after"

  # 3. Quit by its user, then an ordinary start from outside with a link, under an "auto" rule.
  quit_browser "$b" || return 1
  wait_state notRunning 15 || return 1
  expect 0 rule set "$bundle" follow --auto || return 1
  label="s6-$id-$b-cold"
  began=$(date +%s)
  open -g -a "$path" "$(page_url "$label")" || return 1
  if ! repaired_or_waiting 60; then shot "$b-cold"; page_zones "$label"; return 1; fi
  if [ "$(app_field state)" = waitingQuit ]; then
    # The browser was asked to quit, the system took the request, and the browser stayed. The
    # tool never forces an app: it waits for its user to quit it and reopens it then.
    fact "$b" ignoredQuitAfterColdStart yes
    shot "$b-ignored-quit"
    # That is accepted only where it was measured as the browser's own doing: Safari on macOS
    # 27, now and then, when asked soon after it started. Anywhere else a quit request that
    # does not work is what this step is there to catch (Chrome on macOS 15 once never quit
    # because it was asked too early).
    if [ "$b" != safari ] || [ "$(sw_vers -productVersion | cut -d. -f1)" != 27 ]; then
      echo "$b did not quit when the tool asked it to; the cold start was not repaired"
      page_zones "$label"
      return 1
    fi
    cold_start_note="; the cold start was repaired only after the test, as the user, had ended a $b that ignored the tool's quit requests"
    # Here the test is that user; a browser that does not take a polite request is ended.
    for other in $(browser_pids "$b"); do
      /usr/bin/sample "$other" 2 -file "$ZC_RESULTS/logs/e2e-sample-$b-ignored-quit-$id.txt" >/dev/null 2>&1 || true
    done
    kill_browser "$b"
    wait_state active 60 || { shot "$b-cold"; page_zones "$label"; return 1; }
  else
    fact "$b" ignoredQuitAfterColdStart no
  fi
  fact "$b" repairSeconds "$(( $(date +%s) - began ))"
  repaired="$(browser_pids "$b")"
  if wait_zone "$label" "$zone_b" 20; then fact "$b" linkSurvivedRepair yes; else fact "$b" linkSurvivedRepair no; fi
  page_zones "$label"
  label="s6-$id-$b-cold-after"
  expect 0 open "$bundle" "$(page_url "$label")" || return 1
  wait_zone "$label" "$zone_b" 60 || { shot "$b-cold"; return 1; }
  shot "$b-cold"
  stays_browser "$b" "$repaired" 12 || return 1

  # 4. A second instance with a profile of its own is labelled and left alone when the first is restarted.
  if [ "$b" != safari ]; then
    mkdir -p "$work/second-$b"
    label="s6-$id-$b-second"
    case "$b" in
      firefox) open -n -g -a "$path" --args -profile "$work/second-$b" -no-remote "$(page_url "$label")" || return 1 ;;
      *) open -n -g -a "$path" --args "--user-data-dir=$work/second-$b" --no-first-run --no-default-browser-check \
           --use-mock-keychain "$(page_url "$label")" || return 1 ;;
    esac
    wait_result "$label" 60 || { echo "the second instance did not load its page"; shot "$b-second"; return 1; }
    second=""
    for other in $(browser_pids "$b"); do [ "$other" = "$repaired" ] || second="$other"; done
    [ -n "$second" ] || { echo "no second process: $(browser_pids "$b")"; return 1; }
    sleep 2
    [ "$(app_field externalInstances)" = 1 ] || { echo "externalInstances: $(app_field externalInstances)"; return 1; }
    expect 0 zone "$zone_a" || return 1
    expect 0 relaunch "$bundle" || return 1
    sleep 3
    kill -0 "$second" 2>/dev/null || { echo "the second instance was quit"; return 1; }
    ! kill -0 "$repaired" 2>/dev/null || { echo "the first instance was not replaced"; return 1; }
    shot "$b-second"
  fi
  return 0
}

# One browser as a step, with a verdict for the experiment table.
run_browser() {
  local b="$1"
  # This run gates a release: a browser that was not looked at has not passed.
  if [ ! -d "$(browser_path "$b")" ]; then
    step "e2e: browser $b ($id)" not_run "not installed"
    verdict "S6-$b" FAIL "not run: the browser is not installed here"
    return 0
  fi
  if out_of_time; then
    step "e2e: browser $b ($id)" not_run "out of time"
    verdict "S6-$b" FAIL "not run: out of time"
    return 0
  fi
  scenario="browser $b"
  if step "e2e: browser $b ($id)" browser_flow "$b"; then
    verdict "S6-$b" PASS "tool launch, restart after a zone change, repair of a cold start and a second instance behave as designed$cold_start_note" "data/s6-facts-$id.jsonl"
  else
    verdict "S6-$b" FAIL "see logs/$(slug "e2e: browser $b ($id)").txt" "data/s6-facts-$id.jsonl"
    shot "$b-failed"
    diagnose "browser $b"
  fi
  {
    echo "=== $scenario"
    cat "$home"/logs/*.log 2>/dev/null
  } >>"$ZC_RESULTS/logs/e2e-app-$id.txt"
  step "e2e: the app was started 1 time(s) in browser $b ($id)" app_starts 1
  kill_browser "$b"
  rm -rf "$work/second-$b"
  subject="$fixture_id"
  return 0
}

# diagnose NAME  For a scenario that failed: where the app's main thread is, and what it logged
# last. An app that no longer answers shows up here.
diagnose() {
  local pid
  pid="$(tool_pid)"
  if [ -n "$pid" ]; then
    /usr/bin/sample "$pid" 2 -file "$ZC_RESULTS/logs/e2e-sample-$(slug "$1")-$id.txt" >/dev/null 2>&1 || true
  else
    echo "the app is not running" >"$ZC_RESULTS/logs/e2e-sample-$(slug "$1")-$id.txt"
  fi
  cp "$home/state.json" "$data/e2e-$(slug "$1")-state-$id.json" 2>/dev/null
  cli status >"$data/e2e-$(slug "$1")-status-$id.txt" 2>&1
  return 0
}

# --- running them --------------------------------------------------------------------------------

# shellcheck disable=SC2317,SC2329  # called from the EXIT trap
clean_up() {
  stop_beacon
  clear_session_zone
  cli quit >/dev/null 2>&1
  sleep 1
  [ -n "$(tool_pid)" ] && kill -9 "$(tool_pid)" 2>/dev/null
  stop_fixture
  defaults delete "$fixture_id" >/dev/null 2>&1
  rm -rf "$work"
}
trap clean_up EXIT

# The job is cut off at its timeout and then publishes nothing, so the script stops starting
# new scenarios before that.
started_at=$(date +%s)
budget="${ZC_BUDGET_SECONDS:-1260}"
out_of_time() { [ $(( $(date +%s) - started_at )) -ge "$budget" ]; }

# run NAME FUNCTION  One scenario as a step; the app's own log of it is kept either way.
run() {
  if out_of_time; then
    step "e2e: $1 ($id)" not_run "out of time"
    return 0
  fi
  scenario="$1"
  step "e2e: $1 ($id)" "$2"
  local status=$?
  {
    echo "=== $scenario (exit $status)"
    cat "$home"/logs/*.log 2>/dev/null
  } >>"$ZC_RESULTS/logs/e2e-app-$id.txt"
  [ "$status" -eq 0 ] || diagnose "$scenario"
  # Every scenario begins with an empty state directory and one start of the app. A second start
  # means the app went away in between (it crashed, or was killed) and a later command started
  # it again, which the scenario itself would not notice.
  step "e2e: the app was started $(starts_expected "$1") time(s) in $1 ($id)" app_starts "$(starts_expected "$1")"
  return 0
}

# What the system's privacy service (TCC) logged while the tool asked browsers to quit and
# reopened them. Recorded, not judged: on the hosted Macs these permissions are granted in
# advance, so no prompt can appear here, but every request that involves the tool is in the log
# with the service it was about and the answer. Kept: those requests in full (all lines that
# share a message number with a line naming the tool), and the tail of the whole log of the
# window. (By its full path: "log" by itself is the function of ci/lib.sh.)
tcc_log() {
  local minutes all="$ZC_RESULTS/logs/tcc-e2e-all-$id.txt" ours="$ZC_RESULTS/logs/tcc-e2e-$id.txt"
  minutes=$(( ( $(date +%s) - started_at ) / 60 + 1 ))
  /usr/bin/log show --last "${minutes}m" --style compact --predicate 'subsystem == "com.apple.TCC"' >"$all" 2>/dev/null
  python3 - "$all" "$ours" <<'PY'
import collections, re, sys

everything, kept_path = sys.argv[1], sys.argv[2]
lines = open(everything, encoding="utf-8", errors="replace").read().splitlines()
tool = re.compile(r"zonecloak|zcprobe|zcfixture", re.I)
number = re.compile(r"msgID=([0-9]+\.[0-9]+)")
wanted = set()
for line in lines:
    found = number.search(line)
    if found and tool.search(line):
        wanted.add(found.group(1))
kept = []
for line in lines:
    found = number.search(line)
    if tool.search(line) or (found and found.group(1) in wanted):
        kept.append(line)
with open(kept_path, "w", encoding="utf-8") as handle:
    handle.write("\n".join(kept) + "\n")

services, answers = collections.Counter(), collections.Counter()
as_sender = collections.Counter()
for line in kept:
    service = re.search(r"service=(kTCCService\w+)", line)
    if service:
        services[service.group(1)] += 1
    answer = re.search(r"AUTHREQ_RESULT: .*?authValue=(\d+)", line)
    if answer:
        answers[answer.group(1)] += 1
    if "kTCCServiceAppleEvents" in line and re.search(r"(accessing|responsible)=\{TCCDProcess: identifier=app\.zonecloak", line):
        as_sender["apple events sent by the tool"] += 1
print("lines of the privacy log in this window: %d" % len(lines))
print("lines of requests that involve the tool: %d (%d requests)" % (len(kept), len(wanted)))
print("services those requests were about: %s" % (dict(services) or "none named"))
print("answers (authValue): %s" % (dict(answers) or "none"))
print("requests about Apple events with the tool as the sender: %d" % as_sender["apple events sent by the tool"])
PY
  tail -c 300000 "$all" >"$all.cut" && mv "$all.cut" "$all"
  return 0
}

step "e2e: fixture ($id)" make_fixture || exit 1
case " $parts " in *" fixture "*)
  run "tool launch" t_launch
  run "zone change" t_zone_change
  run "cold start, auto" t_cold_auto
  run "cold start, ask" t_cold_ask
  run "second instance" t_external
  run "target refuses to quit" t_refuses
  run "target comes back by itself" t_respawns
  run "tool dies mid-restart" t_tool_dies
  run "unreadable environments" t_unreadable
  run "restore" t_restore
  run "quit through the system, idle" t_quit_appkit_idle
  run "quit through the system, busy" t_quit_appkit_busy
  run "session variable left by a tool that died" t_session_leftover
  run "session variable taken back without the app" t_session_leftover_offline
  run "state directory removed under the app" t_state_dir_removed
  ;;
esac
case " $parts " in *" browsers "*)
  if start_beacon; then
    prepare_browsers
    prepare_profiles
    for browser in chrome edge firefox safari; do run_browser "$browser"; done
    step "e2e: privacy log around the quits ($id)" tcc_log
  else
    step "e2e: beacon server ($id)" false
  fi
  ;;
esac
step "e2e: the app quits at the end ($id)" stop_tool
step "e2e: no crash reports of the app, the probe or the fixture ($id)" no_crash_reports
[ "$ZC_FAILED" -eq 0 ]
