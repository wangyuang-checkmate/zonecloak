#!/usr/bin/env bash
# Runs the experiments listed in ci/plan.json ("experiments") against one built app.
# Each experiment ends in a verdict (PASS, FAIL or INCONCLUSIVE) with the data it rests on.
#
# Needs ZC_APP (path of ZoneCloak.app). ZC_BUILD_ID names the outputs.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
cd "$ZC_ROOT" || exit 1

app="${ZC_APP:?ZC_APP is not set}"
id="${ZC_BUILD_ID:-local}"
zone="${ZC_TEST_ZONE:-Asia/Tokyo}"
probe_app="$app/Contents/Helpers/ZCProbe.app"
sandbox_app="$app/Contents/Helpers/ZCProbeSandboxed.app"
sandbox_tmp="$HOME/Library/Containers/app.zonecloak.ZCProbeSandboxed/Data/tmp"
data="$ZC_RESULTS/data"
experiments="$(python3 -c 'import json; print(" ".join(json.load(open("ci/plan.json")).get("experiments", [])))')"

flag() { python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get(sys.argv[2]) else 1)' "$1" "$2"; }

# wait_for FILE [SECONDS]
wait_for() {
  local waited=0 limit=$(( ${2:-30} * 2 ))
  while [ ! -s "$1" ] && [ "$waited" -lt "$limit" ]; do sleep 0.5; waited=$((waited + 1)); done
  [ -s "$1" ]
}

# run_probe APP NAME [open options...] -- [probe arguments...]
# Starts a probe through LaunchServices and waits for data/NAME.json.
# A sandboxed probe cannot write there; its file is fetched from its container.
run_probe() {
  local target="$1" name="$2"; shift 2
  local out="$data/$name.json"
  local options=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do options+=("$1"); shift; done
  [ "$#" -gt 0 ] && shift
  rm -f "$out" "$sandbox_tmp/$name.json"
  open -n -g "$target" ${options[@]+"${options[@]}"} --args "$@" --out "$out" || return 1
  local waited=0
  while [ "$waited" -lt 80 ]; do
    [ -s "$out" ] && return 0
    if [ -s "$sandbox_tmp/$name.json" ]; then cp "$sandbox_tmp/$name.json" "$out"; return 0; fi
    sleep 0.5; waited=$((waited + 1))
  done
  echo "no output for $name" >&2
  return 1
}

probe() { run_probe "$probe_app" "$@"; }

# --- S0: the delivery loop -------------------------------------------------------------------
s0() {
  if ZC_APP="$app" ZC_BUILD_ID="$id" bash ci/smoke.sh; then
    verdict "S0-run-$id" PASS "the $id build starts here and reports back" "data/smoke-$id.json"
  else
    verdict "S0-run-$id" FAIL "the $id build did not start or did not report" "data/smoke-$id.json"
  fi
  local shot="$ZC_RESULTS/shots/screen-$id.png"
  if screencapture -x "$shot" 2>"$ZC_RESULTS/logs/screencapture-$id.txt" && [ -s "$shot" ]; then
    verdict "S0-screenshot-$id" PASS "screencapture works from the job shell" "shots/screen-$id.png"
  else
    verdict "S0-screenshot-$id" INCONCLUSIVE "screencapture produced nothing" "logs/screencapture-$id.txt"
  fi
}

# --- S1a: does a zone passed at launch reach libc and Foundation? -------------------------------
# Three ways of starting the probe (the `open` tool, NSWorkspace from another LaunchServices-started
# process, and a sandboxed copy), each compared with a control started without any variable.
s1a() {
  probe "s1a-control" -- report --no-web
  probe "s1a-open" --env "TZ=$zone" --env "__XPC_TZ=$zone" -- report --no-web
  rm -f "$data/s1a-workspace.json"
  probe "s1a-workspace-launcher" -- launch --app "$probe_app" --new-instance --no-activate \
    --env "TZ=$zone" --env "__XPC_TZ=$zone" \
    --arg report --arg --no-web --arg --out --arg "$data/s1a-workspace.json"
  wait_for "$data/s1a-workspace.json" 30
  run_probe "$sandbox_app" "s1a-sandbox-control" -- report --no-web
  run_probe "$sandbox_app" "s1a-sandbox" --env "TZ=$zone" --env "__XPC_TZ=$zone" -- report --no-web

  python3 - "$data" "$zone" <<'PY' >"$data/s1a-summary.json"
import json, os, sys
from datetime import datetime
from zoneinfo import ZoneInfo

folder, zone = sys.argv[1], sys.argv[2]
expected_offset = int(datetime.now(ZoneInfo(zone)).utcoffset().total_seconds())

def load(name):
    path = os.path.join(folder, name + ".json")
    try:
        return json.load(open(path))
    except (OSError, ValueError):
        return None

def follows(report):
    if not report:
        return None
    return {
        "tzInEnvironment": report["environment"].get("TZ"),
        "foundation": report["foundation"]["zone"],
        "foundationOffset": report["foundation"]["offsetSeconds"],
        "libcOffset": report["libc"]["gmtoffSeconds"],
        "libcAbbreviation": report["libc"]["abbreviation"],
        "parentPid": report.get("parentPid"),
        "sandboxed": report.get("sandboxed"),
        "foundationOK": report["foundation"]["zone"] == zone,
        "libcOK": report["libc"]["gmtoffSeconds"] == expected_offset,
    }

cases = {name: follows(load(name)) for name in
         ["s1a-control", "s1a-open", "s1a-workspace", "s1a-sandbox-control", "s1a-sandbox"]}
ok = lambda name: bool(cases[name] and cases[name]["foundationOK"] and cases[name]["libcOK"])
control_clean = bool(cases["s1a-control"] and cases["s1a-control"]["tzInEnvironment"] is None
                     and cases["s1a-control"]["foundation"] != zone)
summary = {
    "zone": zone, "expectedOffsetSeconds": expected_offset, "cases": cases,
    "openToolWorks": ok("s1a-open"), "workspaceWorks": ok("s1a-workspace"), "sandboxedWorks": ok("s1a-sandbox"),
    "controlClean": control_clean,
    "pass": ok("s1a-open") and ok("s1a-workspace") and control_clean,
}
json.dump(summary, sys.stdout, indent=1, sort_keys=True)
PY
  if flag "$data/s1a-summary.json" pass; then
    if flag "$data/s1a-summary.json" sandboxedWorks; then
      verdict S1a PASS "TZ given at launch is used by libc and Foundation (open, NSWorkspace, sandboxed app)" data/s1a-summary.json
    else
      verdict S1a PASS "TZ given at launch is used by libc and Foundation (open, NSWorkspace); the sandboxed copy differs, see data" data/s1a-summary.json
    fi
  else
    verdict S1a FAIL "TZ given at launch did not reach libc and Foundation on every path" data/s1a-summary.json
  fi
}

# --- S1b: which variable does a WKWebView's web content process use? ----------------------------
# The page runs in an XPC service. The four combinations of TZ and __XPC_TZ show which one matters,
# and one more case shows what TZFILE does when both are present.
s1b() {
  probe "s1b-none" -- report
  probe "s1b-tz-only" --env "TZ=$zone" -- report
  probe "s1b-xpc-only" --env "__XPC_TZ=$zone" -- report
  probe "s1b-both" --env "TZ=$zone" --env "__XPC_TZ=$zone" -- report
  probe "s1b-tzfile" --env "TZ=$zone" --env "__XPC_TZ=$zone" \
    --env "TZFILE=/usr/share/zoneinfo/America/New_York" --env "__XPC_TZFILE=/usr/share/zoneinfo/America/New_York" -- report
  rm -f "$data/s1b-workspace.json"
  probe "s1b-workspace-launcher" -- launch --app "$probe_app" --new-instance --no-activate \
    --env "TZ=$zone" --env "__XPC_TZ=$zone" --arg report --arg --out --arg "$data/s1b-workspace.json"
  wait_for "$data/s1b-workspace.json" 40
  run_probe "$sandbox_app" "s1b-sandbox" --env "TZ=$zone" --env "__XPC_TZ=$zone" -- report

  python3 - "$data" "$zone" <<'PY' >"$data/s1b-summary.json"
import json, os, sys

folder, zone = sys.argv[1], sys.argv[2]

def load(name):
    try:
        return json.load(open(os.path.join(folder, name + ".json")))
    except (OSError, ValueError):
        return None

cases = {}
for name in ["s1b-none", "s1b-tz-only", "s1b-xpc-only", "s1b-both", "s1b-tzfile", "s1b-workspace", "s1b-sandbox"]:
    report = load(name)
    if not report:
        cases[name] = None
        continue
    web = report.get("webkit") or {}
    cases[name] = {
        "webZone": web.get("zone"), "webOffsetMinutes": web.get("offsetMinutes"), "webError": web.get("error"),
        "foundation": report["foundation"]["zone"], "libcAbbreviation": report["libc"]["abbreviation"],
    }
web = lambda name: (cases.get(name) or {}).get("webZone")
summary = {
    "zone": zone, "cases": cases,
    "bothWorks": web("s1b-both") == zone,
    "workspaceWorks": web("s1b-workspace") == zone,
    "sandboxedWorks": web("s1b-sandbox") == zone,
    "tzAloneIsEnough": web("s1b-tz-only") == zone,
    "xpcAloneIsEnough": web("s1b-xpc-only") == zone,
    "controlClean": web("s1b-none") not in (None, zone),
    "webViewRan": web("s1b-none") is not None,
}
summary["pass"] = summary["bothWorks"] and summary["workspaceWorks"] and summary["controlClean"]
json.dump(summary, sys.stdout, indent=1, sort_keys=True)
PY
  if ! flag "$data/s1b-summary.json" webViewRan; then
    verdict S1b INCONCLUSIVE "the off-screen web view did not report a zone at all" data/s1b-summary.json
  elif flag "$data/s1b-summary.json" pass; then
    verdict S1b PASS "the web content process of a WKWebView uses the zone given at launch" data/s1b-summary.json
  else
    verdict S1b FAIL "the web content process of a WKWebView does not use the zone given at launch" data/s1b-summary.json
  fi
}

# --- S3: whose environment can be read back? ---------------------------------------------------
# Record only. With SIP off (the hosted runners) the kernel shows everything; the interesting
# answers come from a Mac with SIP on, through the app's own self-check.
s3() {
  rm -f "$data/s3-target.json"
  open -n -g "$probe_app" --env "TZ=$zone" --env "__XPC_TZ=$zone" --args stay --seconds 25 --out "$data/s3-target.json"
  wait_for "$data/s3-target.json" 20
  local own finder dock
  own="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["pid"])' "$data/s3-target.json" 2>/dev/null || true)"
  finder="$(pgrep -x Finder | head -n 1 || true)"
  dock="$(pgrep -x Dock | head -n 1 || true)"
  [ -n "$own" ] && probe "s3-probe" -- procenv --pid "$own"
  [ -n "$finder" ] && probe "s3-finder" -- procenv --pid "$finder"
  [ -n "$dock" ] && probe "s3-dock" -- procenv --pid "$dock"
  python3 - "$data" <<'PY' >"$data/s3-summary.json"
import json, os, sys
folder = sys.argv[1]
out = {}
for name in ["s3-probe", "s3-finder", "s3-dock"]:
    try:
        report = json.load(open(os.path.join(folder, name + ".json")))
    except (OSError, ValueError):
        out[name] = None
        continue
    out[name] = {"environment": report.get("environment"), "TZ": report.get("TZ"), "parentPid": report.get("parentPid"),
                 "argc": len(report.get("argv") or [])}
json.dump(out, sys.stdout, indent=1, sort_keys=True)
PY
  verdict S3 PASS "environment read-back recorded (see data; SIP state is in host)" data/s3-summary.json
}

# --- helpers for experiments that use the verify page ---------------------------------------------
beacon_pid=""
start_beacon() {
  [ -n "$beacon_pid" ] && return 0
  rm -f "$data/beacon-state.json"
  python3 ci/beacon.py --state-file "$data/beacon-state.json" --log "$data/beacon-log.jsonl" --stun &
  beacon_pid=$!
  wait_for "$data/beacon-state.json" 15 || { echo "beacon server did not start" >&2; return 1; }
}
# shellcheck disable=SC2317,SC2329  # called from the EXIT trap below
stop_beacon() {
  [ -n "$beacon_pid" ] && kill "$beacon_pid" 2>/dev/null
  beacon_pid=""
}
trap 'stop_beacon; /bin/launchctl unsetenv TZ 2>/dev/null; /bin/launchctl unsetenv __XPC_TZ 2>/dev/null' EXIT

# page_url LABEL  The verify page address for one run.
page_url() {
  python3 - "$data/beacon-state.json" "$1" <<'PY'
import json, sys, time, urllib.parse
state = json.load(open(sys.argv[1]))
query = urllib.parse.urlencode({"run": sys.argv[2], "alt": state["altPort"],
                                "stun": "%s:%s" % (state["stunHost"], state["stunPort"]), "lm": int(time.time())})
print("http://127.0.0.1:%d/%s/?%s" % (state["port"], state["token"], query))
PY
}

# wait_result LABEL [SECONDS]  Waits until the page of that run has posted its result.
wait_result() {
  python3 - "$data/beacon-log.jsonl" "$1" "${2:-60}" <<'PY'
import json, sys, time
path, label, limit = sys.argv[1], sys.argv[2], float(sys.argv[3])
deadline = time.time() + limit
while time.time() < deadline:
    try:
        for line in open(path, encoding="utf-8"):
            entry = json.loads(line)
            if entry.get("kind") == "result" and entry.get("run") == label:
                sys.exit(0)
    except (OSError, ValueError):
        pass
    time.sleep(0.5)
sys.exit(1)
PY
}

browser_path() {
  case "$1" in
    chrome) echo "/Applications/Google Chrome.app" ;;
    edge) echo "/Applications/Microsoft Edge.app" ;;
    firefox) echo "/Applications/Firefox.app" ;;
    safari) echo "/Applications/Safari.app" ;;
  esac
}
browser_id() {
  case "$1" in
    chrome) echo "com.google.Chrome" ;;
    edge) echo "com.microsoft.edgemac" ;;
    firefox) echo "org.mozilla.firefox" ;;
    safari) echo "com.apple.Safari" ;;
  esac
}

# launch_browser BROWSER LABEL ZONE URL [extra probe launch options...]
# Starts a browser the way the tool will (NSWorkspace, explicit environment) with a throw-away
# profile where the browser allows one. ZONE may be empty for a control run.
launch_browser() {
  local browser="$1" label="$2" tz="$3" url="$4"; shift 4
  local profile="$ZC_RESULTS/profiles/$label"
  mkdir -p "$profile"
  local arguments=()
  case "$browser" in
    chrome|edge)
      arguments=(--arg "--user-data-dir=$profile" --arg --no-first-run --arg --no-default-browser-check
                 --arg --use-mock-keychain --arg --disable-search-engine-choice-screen) ;;
    firefox)
      cat >"$profile/user.js" <<'JS'
user_pref("browser.aboutwelcome.enabled", false);
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("startup.homepage_welcome_url", "");
user_pref("startup.homepage_welcome_url.additional", "");
user_pref("datareporting.policy.dataSubmissionPolicyBypassNotification", true);
user_pref("browser.tabs.warnOnClose", false);
user_pref("browser.warnOnQuit", false);
JS
      arguments=(--arg -profile --arg "$profile" --arg -no-remote) ;;
    safari) arguments=() ;;
  esac
  local environment=()
  if [ -n "$tz" ]; then environment=(--env "TZ=$tz" --env "__XPC_TZ=$tz"); fi
  probe "launch-$label" -- launch --app "$(browser_path "$browser")" --new-instance \
    ${environment[@]+"${environment[@]}"} ${arguments[@]+"${arguments[@]}"} --url "$url" "$@"
}

# quit_browser BROWSER LABEL  Graceful quit through the probe, then make sure nothing is left for the next run.
quit_browser() {
  local browser="$1" label="$2" name
  probe "quit-$label" -- terminate --bundle-id "$(browser_id "$browser")" --timeout 15 || true
  case "$browser" in
    chrome) name="Google Chrome" ;;
    edge) name="Microsoft Edge" ;;
    firefox) name="firefox" ;;
    safari) name="Safari" ;;
  esac
  if pgrep -x "$name" >/dev/null 2>&1; then
    pkill -x "$name" 2>/dev/null || true
    sleep 2
    pkill -9 -x "$name" 2>/dev/null || true
  fi
  return 0
}

# --- S2: every channel of every browser follows the zone given at launch ---------------------------
s2() {
  start_beacon || { verdict S2 INCONCLUSIVE "the beacon server did not start"; return 0; }
  local browser tz tag label
  for browser in chrome edge firefox safari; do
    if [ ! -d "$(browser_path "$browser")" ]; then
      echo "$browser is not installed" >&2
      continue
    fi
    for tz in "" "$zone" "Europe/Kyiv" "America/New_York"; do
      tag="$(printf '%s' "${tz:-control}" | tr -c 'A-Za-z0-9' '-')"
      label="s2-$browser-$tag"
      launch_browser "$browser" "$label" "$tz" "$(page_url "$label")" || echo "launch failed: $label" >&2
      wait_result "$label" 60 || echo "no result: $label" >&2
      screencapture -x "$ZC_RESULTS/shots/$label.png" 2>/dev/null || true
      quit_browser "$browser" "$label"
    done
  done
  rm -rf "$ZC_RESULTS/profiles"

  python3 - "$data" <<'PY' >"$data/s2-summary.json"
import json, os, sys
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

folder = sys.argv[1]
results = {}
try:
    for line in open(os.path.join(folder, "beacon-log.jsonl"), encoding="utf-8"):
        entry = json.loads(line)
        if entry.get("kind") == "result":
            results[entry.get("run")] = entry["result"]
except OSError:
    pass

SAMPLES = [datetime(2026, month, 15, 12, tzinfo=timezone.utc) for month in range(1, 13)]

def same_zone(a, b):
    """Two names are the same zone when they agree on the offset all year (Europe/Kiev and Europe/Kyiv, for example)."""
    try:
        return all(t.astimezone(ZoneInfo(a)).utcoffset() == t.astimezone(ZoneInfo(b)).utcoffset() for t in SAMPLES)
    except Exception:
        return False

def expected_minutes(zone):
    return -int(datetime.now(ZoneInfo(zone)).utcoffset().total_seconds() // 60)

def launch_of(label):
    try:
        return json.load(open(os.path.join(folder, "launch-%s.json" % label)))
    except (OSError, ValueError):
        return None

summary = {"browsers": {}}
for browser in ["chrome", "edge", "firefox", "safari"]:
    rows = {}
    for zone in ["", "Asia/Tokyo", "Europe/Kyiv", "America/New_York"]:
        tag = "".join(c if c.isalnum() else "-" for c in (zone or "control"))
        label = "s2-%s-%s" % (browser, tag)
        result = results.get(label)
        launch = launch_of(label)
        row = {"gotResult": result is not None,
               "launchOK": bool(launch and launch.get("ok")),
               "environmentReadBack": (launch or {}).get("environment"),
               "tzReadBack": (launch or {}).get("TZ"),
               "parentPid": (launch or {}).get("parentPid")}
        if result is not None:
            channels = {
                "early": result.get("early"), "main": result.get("main"), "frame": result.get("frame"),
                "dedicated": result["workers"].get("dedicated"), "blob": result["workers"].get("blob"),
                "shared": result["workers"].get("shared"), "service": result["workers"].get("service"),
            }
            row["zones"] = {name: (value or {}).get("zone") or value for name, value in channels.items()}
            row["nativeOffsetMinutes"] = result["native"].get("lastModifiedOffsetMinutes")
            row["userAgent"] = result.get("userAgent")
            if zone:
                want = expected_minutes(zone)
                bad = []
                for name, value in channels.items():
                    if not isinstance(value, dict) or "zone" not in value:
                        if isinstance(value, dict) and value.get("unsupported"):
                            continue
                        bad.append(name + ":missing")
                    elif not same_zone(value["zone"], zone) or value.get("offsetMinutes") != want:
                        bad.append("%s:%s" % (name, value["zone"]))
                if row["nativeOffsetMinutes"] != want:
                    bad.append("native:%s" % row["nativeOffsetMinutes"])
                row["mismatches"] = bad
                row["follows"] = not bad
        rows[zone or "control"] = row
    zoned = [rows[z] for z in rows if z != "control"]
    summary["browsers"][browser] = {
        "rows": rows,
        "ran": any(r["gotResult"] for r in rows.values()),
        "pass": bool(zoned) and all(r.get("follows") for r in zoned),
    }
json.dump(summary, sys.stdout, indent=1, sort_keys=True)
PY
  local browser state
  for browser in chrome edge firefox safari; do
    state="$(python3 -c 'import json,sys; b=json.load(open(sys.argv[1]))["browsers"][sys.argv[2]]; print("PASS" if b["pass"] else ("FAIL" if b["ran"] else "INCONCLUSIVE"))' "$data/s2-summary.json" "$browser" 2>/dev/null || echo INCONCLUSIVE)"
    case "$state" in
      PASS) verdict "S2-$browser" PASS "every channel follows the zone given at launch (three zones)" data/s2-summary.json ;;
      FAIL) verdict "S2-$browser" FAIL "at least one channel does not follow the zone given at launch" data/s2-summary.json ;;
      *) verdict "S2-$browser" INCONCLUSIVE "the verify page never reported back" data/s2-summary.json ;;
    esac
  done
}

# --- S4: variables written into the login session with launchctl setenv --------------------------
# Does an app started afterwards, with no explicit environment, inherit them? Does an explicit
# value given at launch win over the session's? Is everything gone after unsetenv?
s4_cleanup() {
  /bin/launchctl unsetenv TZ 2>/dev/null
  /bin/launchctl unsetenv __XPC_TZ 2>/dev/null
  return 0
}
s4() {
  local other="America/New_York"
  probe "s4-before" -- report
  # The variables are set by a LaunchServices-started process, as the app will do it.
  probe "s4-set-tz" -- session-env set TZ "$zone"
  probe "s4-set-xpc" -- session-env set __XPC_TZ "$zone"
  /bin/launchctl getenv TZ >"$data/s4-shell-getenv.txt" 2>&1 || true
  probe "s4-inherit" -- report
  probe "s4-explicit" --env "TZ=$other" --env "__XPC_TZ=$other" -- report
  rm -f "$data/s4-workspace.json" "$data/s4-workspace-explicit.json"
  probe "s4-workspace-launcher" -- launch --app "$probe_app" --new-instance --no-activate \
    --arg report --arg --out --arg "$data/s4-workspace.json"
  wait_for "$data/s4-workspace.json" 40
  probe "s4-workspace-explicit-launcher" -- launch --app "$probe_app" --new-instance --no-activate \
    --env "TZ=$other" --env "__XPC_TZ=$other" --arg report --arg --out --arg "$data/s4-workspace-explicit.json"
  wait_for "$data/s4-workspace-explicit.json" 40
  run_probe "$sandbox_app" "s4-sandbox" -- report --no-web
  probe "s4-unset-tz" -- session-env unset TZ
  probe "s4-unset-xpc" -- session-env unset __XPC_TZ
  s4_cleanup
  probe "s4-after" -- report

  python3 - "$data" "$zone" "$other" <<'PY' >"$data/s4-summary.json"
import json, os, sys
folder, zone, other = sys.argv[1:4]

def load(name):
    try:
        return json.load(open(os.path.join(folder, name + ".json")))
    except (OSError, ValueError):
        return None

def view(name):
    report = load(name)
    if not report:
        return None
    web = report.get("webkit") or {}
    return {"tzInEnvironment": report["environment"].get("TZ"), "xpcInEnvironment": report["environment"].get("__XPC_TZ"),
            "foundation": report["foundation"]["zone"], "web": web.get("zone"), "webError": web.get("error")}

cases = {name: view(name) for name in ["s4-before", "s4-inherit", "s4-explicit", "s4-workspace",
                                       "s4-workspace-explicit", "s4-sandbox", "s4-after"]}
setter = load("s4-set-tz") or {}
got = lambda name, key: (cases.get(name) or {}).get(key)
summary = {
    "zone": zone, "other": other, "cases": cases,
    "setenvStatus": setter.get("status"), "setenvOutput": setter.get("output"),
    "shellSeesVariable": open(os.path.join(folder, "s4-shell-getenv.txt")).read().strip() == zone
                         if os.path.exists(os.path.join(folder, "s4-shell-getenv.txt")) else False,
    "inherits": got("s4-inherit", "foundation") == zone,
    "webInherits": got("s4-inherit", "web") == zone,
    "workspaceInherits": got("s4-workspace", "foundation") == zone and got("s4-workspace", "web") == zone,
    "sandboxInherits": got("s4-sandbox", "foundation") == zone,
    "explicitWins": got("s4-explicit", "foundation") == other and got("s4-explicit", "web") == other,
    "workspaceExplicitWins": got("s4-workspace-explicit", "foundation") == other and got("s4-workspace-explicit", "web") == other,
    "cleanAfterUnset": got("s4-after", "foundation") == got("s4-before", "foundation")
                       and got("s4-after", "tzInEnvironment") is None and got("s4-after", "web") == got("s4-before", "web"),
}
summary["pass"] = all(summary[k] for k in ["inherits", "webInherits", "workspaceInherits", "explicitWins",
                                           "workspaceExplicitWins", "cleanAfterUnset"])
json.dump(summary, sys.stdout, indent=1, sort_keys=True)
PY
  if [ "$(launchctl managername 2>/dev/null)" != "Aqua" ]; then
    verdict S4 INCONCLUSIVE "the job is not running in the graphical session" data/s4-summary.json
  elif flag "$data/s4-summary.json" pass; then
    verdict S4 PASS "session variables are inherited, an explicit value wins, and unsetenv leaves nothing behind" data/s4-summary.json
  else
    verdict S4 FAIL "session variables do not behave as scope B needs (see data)" data/s4-summary.json
  fi
}

# --- S5: does a graceful quit work, and does it raise anything? -----------------------------------
# Uses the quits recorded by S2 for the browsers, adds the probe as a target that complies and one
# that refuses, and keeps the privacy subsystem's log around the quits.
s5() {
  rm -f "$data/s5-target.json"
  open -n -g "$probe_app" --args stay --seconds 40 --out "$data/s5-target.json"
  wait_for "$data/s5-target.json" 20
  probe "s5-quit-probe" -- terminate --bundle-id app.zonecloak.ZCProbe --timeout 10

  # A target that says no: the caller must see "accepted" but no exit, and must not escalate.
  defaults write app.zonecloak.ZCProbe refuseQuit -bool true
  rm -f "$data/s5-stubborn.json"
  open -n -g "$probe_app" --args stay --seconds 25 --out "$data/s5-stubborn.json"
  wait_for "$data/s5-stubborn.json" 20
  probe "s5-quit-stubborn" -- terminate --bundle-id app.zonecloak.ZCProbe --timeout 6
  defaults delete app.zonecloak.ZCProbe refuseQuit 2>/dev/null || true
  pkill -x zcprobe 2>/dev/null || true

  log show --last 6m --style compact --predicate 'subsystem == "com.apple.TCC"' 2>/dev/null \
    | grep -i -E "zcprobe|zonecloak|AppleEvents|kTCCService" | tail -n 200 >"$ZC_RESULTS/logs/tcc-around-quits.txt" || true
  screencapture -x "$ZC_RESULTS/shots/s5-after-quits.png" 2>/dev/null || true

  python3 - "$data" "$ZC_RESULTS/logs/tcc-around-quits.txt" <<'PY' >"$data/s5-summary.json"
import glob, json, os, sys
folder, tcc = sys.argv[1], sys.argv[2]
quits = {}
for path in sorted(glob.glob(os.path.join(folder, "quit-s2-*.json")) + glob.glob(os.path.join(folder, "s5-quit-*.json"))):
    try:
        report = json.load(open(path))
    except (OSError, ValueError):
        continue
    name = os.path.basename(path)[:-5]
    quits[name] = {"allExited": report.get("allExited"),
                   "instances": [{"accepted": i.get("accepted"), "exitedAfterSeconds": i.get("exitedAfterSeconds")}
                                 for i in report.get("instances", [])]}
browsers = {}
for name, quit in quits.items():
    if not name.startswith("quit-s2-"):
        continue
    browser = name.split("-")[2]
    entry = browsers.setdefault(browser, {"quits": 0, "clean": 0, "slowest": 0.0})
    entry["quits"] += 1
    if quit["allExited"] and all(i["accepted"] for i in quit["instances"]):
        entry["clean"] += 1
    for i in quit["instances"]:
        if isinstance(i["exitedAfterSeconds"], (int, float)):
            entry["slowest"] = max(entry["slowest"], i["exitedAfterSeconds"])
try:
    tcc_lines = sum(1 for _ in open(tcc))
except OSError:
    tcc_lines = None
stubborn = quits.get("s5-quit-stubborn", {})
summary = {
    "quits": quits, "browsers": browsers, "tccLinesMentioningUs": tcc_lines,
    "probeQuitsCleanly": bool(quits.get("s5-quit-probe", {}).get("allExited")),
    "stubbornStaysAndIsReported": stubborn.get("allExited") is False,
    "allBrowserQuitsClean": bool(browsers) and all(b["clean"] == b["quits"] for b in browsers.values()),
}
summary["pass"] = summary["probeQuitsCleanly"] and summary["stubbornStaysAndIsReported"] and (not browsers or summary["allBrowserQuitsClean"])
json.dump(summary, sys.stdout, indent=1, sort_keys=True)
PY
  if flag "$data/s5-summary.json" pass; then
    verdict S5 PASS "graceful quits are accepted and complete; a refusing target is reported, not forced" data/s5-summary.json logs/tcc-around-quits.txt shots/s5-after-quits.png
  else
    verdict S5 FAIL "a graceful quit was refused, hung or was not reported correctly" data/s5-summary.json logs/tcc-around-quits.txt shots/s5-after-quits.png
  fi
}

for experiment in $experiments; do
  case "$experiment" in
    S0) s0 ;;
    S1a) s1a ;;
    S1b) s1b ;;
    S2) s2 ;;
    S3) s3 ;;
    S4) s4 ;;
    S5) s5 ;;
    *) skip "experiment $experiment" "not implemented yet" ;;
  esac
done
exit 0
