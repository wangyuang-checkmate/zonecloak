#!/usr/bin/env bash
# The test fixture: a copy of the probe under another identity, which stays when it is started
# plainly (as from the Dock) and writes what it sees into a file. Source this file; do not run it.
#
# Whoever sources it sets:
#   app          the ZoneCloak.app under test (the probe is taken from it)
#   fixture      where the copy goes (a path ending in .app, in a directory that exists)
#   fixture_id   its bundle identifier
#   report       the file it writes
# and may set, when two scripts of one job each need a fixture of their own:
#   fixture_exe   the name of its executable, which is also its process name (default zcfixture)
#   fixture_name  its bundle name (default ZCFixture)

fixture_exe="${fixture_exe:-zcfixture}"
fixture_name="${fixture_name:-ZCFixture}"
# Said here, where the file is read, so that a script that forgot one stops at once.
: "${app:?}" "${fixture:?}" "${fixture_id:?}" "${report:?}"

build_fixture() {
  ditto "$app/Contents/Helpers/ZCProbe.app" "$fixture" || return 1
  mv "$fixture/Contents/MacOS/zcprobe" "$fixture/Contents/MacOS/$fixture_exe" || return 1
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $fixture_id" -c "Set :CFBundleExecutable $fixture_exe" \
    -c "Set :CFBundleName $fixture_name" "$fixture/Contents/Info.plist" || return 1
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

fixture_pids() { pgrep -x "$fixture_exe" | tr '\n' ' ' | sed 's/ *$//'; }

stop_fixture() {
  defaults delete "$fixture_id" refuseQuit >/dev/null 2>&1
  defaults delete "$fixture_id" respawnClean >/dev/null 2>&1
  pkill -x "$fixture_exe" 2>/dev/null
  local waited=0
  while pgrep -x "$fixture_exe" >/dev/null 2>&1 && [ "$waited" -lt 20 ]; do sleep 0.25; waited=$((waited + 1)); done
  pkill -9 -x "$fixture_exe" 2>/dev/null
  rm -f "$report"
  return 0
}

# An ordinary start from outside the tool: through LaunchServices, no arguments, no zone.
cold_start() { open -g "$fixture"; }

# fixture_sees ZONE [SECONDS [OTHER_PID]]
# Exactly one instance is running (not counting OTHER_PID) and it reads ZONE. An empty ZONE
# means: it was started without a zone in its environment.
fixture_sees() {
  python3 - "$report" "$1" "${2:-20}" "${3:-}" "$fixture_exe" <<'PY'
import json, subprocess, sys, time
report, zone, limit, other, exe = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4], sys.argv[5]
deadline = time.time() + limit
last = "nothing"
while time.time() < deadline:
    pids = [p for p in subprocess.run(["pgrep", "-x", exe], capture_output=True, text=True).stdout.split() if p != other]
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
