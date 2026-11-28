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

app="${ZC_APP:?ZC_APP is not set}"
id="${ZC_BUILD_ID:-local}"
data="$ZC_RESULTS/data"
# shellcheck source=ci/pagelib.sh
. "$ZC_ROOT/ci/pagelib.sh"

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
# A new state directory with short timings, the app started, zone A chosen, the fixture under a rule.
fresh_tool() {
  stop_tool
  stop_fixture
  rm -rf "$home"
  (
    umask 077
    mkdir -p "$home"
    python3 - "$home/config.json" "$system_zone" <<'PY'
import json, sys
timing = {"quitTimeout": 6, "reopenDelay": 2, "observeInterval": 5, "launchTimeout": 20, "repairWindow": 10,
          "guardWindow": 120, "guardLimit": 3, "crashIntentGrace": 60}
json.dump({"manualZone": sys.argv[2], "timing": timing}, open(sys.argv[1], "w"))
PY
  ) || return 1
  unreadable="${2:-}"
  expect 0 zone "$zone_a" || return 1
  expect 0 rule set "$fixture_id" follow "--$1" || return 1
}

# app_field FIELD  One field of the fixture's row in the JSON status ("absent" without a row).
app_field() {
  cli status --json | python3 -c '
import json, sys
try:
    status = json.load(sys.stdin)
except ValueError:
    print("no-status"); sys.exit(0)
row = next((a for a in status.get("apps", []) if a.get("bundleID") == sys.argv[1]), None)
print("absent" if row is None else row.get(sys.argv[2]))' "$fixture_id" "$1"
}

# wait_state STATE [SECONDS]
wait_state() {
  local waited=0 limit=$(( ${2:-20} * 2 )) now=""
  while [ "$waited" -lt "$limit" ]; do
    now="$(app_field state)"
    [ "$now" = "$1" ] && { echo "state: $now"; return 0; }
    sleep 0.5; waited=$((waited + 1))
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
  local waited=0
  while [ "$waited" -lt "$2" ]; do
    [ "$(fixture_pids)" = "$1" ] || { echo "expected process $1 to stay; running now: $(fixture_pids)"; return 1; }
    sleep 1; waited=$((waited + 1))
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

# --- running them --------------------------------------------------------------------------------

# shellcheck disable=SC2317,SC2329  # called from the EXIT trap
clean_up() {
  stop_beacon
  cli quit >/dev/null 2>&1
  sleep 1
  [ -n "$(tool_pid)" ] && kill -9 "$(tool_pid)" 2>/dev/null
  stop_fixture
  defaults delete "$fixture_id" >/dev/null 2>&1
  rm -rf "$work"
}
trap clean_up EXIT

# run NAME FUNCTION  One scenario as a step; the app's own log of it is kept either way.
run() {
  scenario="$1"
  step "e2e: $1 ($id)" "$2"
  local status=$?
  {
    echo "=== $scenario (exit $status)"
    cat "$home"/logs/*.log 2>/dev/null
  } >>"$ZC_RESULTS/logs/e2e-app-$id.txt"
  if [ "$status" -ne 0 ]; then
    cp "$home/state.json" "$data/e2e-$(slug "$scenario")-state-$id.json" 2>/dev/null
    cli status >"$data/e2e-$(slug "$scenario")-status-$id.txt" 2>&1
  fi
  return 0
}

step "e2e: fixture ($id)" make_fixture || exit 1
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
[ "$ZC_FAILED" -eq 0 ]
