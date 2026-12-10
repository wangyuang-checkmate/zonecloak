#!/usr/bin/env bash
# Runs the experiments listed in ci/plan.json ("experiments") against one built app.
# Each experiment ends in a verdict (PASS, FAIL or INCONCLUSIVE) with the data it rests on.
#
# Needs ZC_APP (path of ZoneCloak.app). ZC_BUILD_ID names the outputs.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
cd "$ZC_ROOT" || exit 1
only_on_a_throwaway_machine

app="${ZC_APP:?ZC_APP is not set}"
id="${ZC_BUILD_ID:-local}"
zone="${ZC_TEST_ZONE:-Asia/Tokyo}"
probe_app="$app/Contents/Helpers/ZCProbe.app"
sandbox_app="$app/Contents/Helpers/ZCProbeSandboxed.app"
sandbox_tmp="$HOME/Library/Containers/app.zonecloak.ZCProbeSandboxed/Data/tmp"
data="$ZC_RESULTS/data"
experiments="$(python3 -c 'import json; print(" ".join(json.load(open("ci/plan.json")).get("experiments", [])))')"

flag() { python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get(sys.argv[2]) else 1)' "$1" "$2"; }

# The job is cut off at its timeout and then publishes nothing, so the script stops by itself
# first: an experiment that would start after the budget is used up is recorded as not run.
started_at=$(date +%s)
budget="${ZC_BUDGET_SECONDS:-$(python3 -c 'import json; print(int(json.load(open("ci/plan.json")).get("spike_budget", 1380)))')}"
out_of_time() { [ $(( $(date +%s) - started_at )) -ge "$budget" ]; }

# shellcheck source=ci/pagelib.sh
. "$ZC_ROOT/ci/pagelib.sh"
# The system-zone experiments of 0.3.0 (E1, E2, E3, E5) and what they put back (zs_cleanup).
# shellcheck source=ci/spike/zone.sh
. "$ZC_ROOT/ci/spike/zone.sh"
# H1 and H2: the root helper of 0.3.0 and its XPC gate, a per-user agent without UI.
# shellcheck source=ci/spike/h1.sh
. "$ZC_ROOT/ci/spike/h1.sh"
# K1: finding the VPN client's control interface with nothing from the user, against a real mihomo.
# shellcheck source=ci/spike/k1.sh
. "$ZC_ROOT/ci/spike/k1.sh"
# W1 and E1b: WebKit's processes and whom they work for; refreshing the Preboot copy of the zone.
# shellcheck source=ci/spike/round2.sh
. "$ZC_ROOT/ci/spike/round2.sh"
# U1, U2 and U3: what the updater of 0.4.0 needs from launchd, Mullvad as its installer leaves it,
# and the hosts a release download goes through.
# shellcheck source=ci/spike/u1.sh
. "$ZC_ROOT/ci/spike/u1.sh"
# L1 and L2: what an app can read of where the Mac is (0.4.4); System Settings as the window's reference.
# shellcheck source=ci/spike/l1.sh
. "$ZC_ROOT/ci/spike/l1.sh"
# P1 to P6: what 0.4.5's privacy fixes would write and what the Mac does with it.
# shellcheck source=ci/spike/p1.sh
. "$ZC_ROOT/ci/spike/p1.sh"
# Q1 to Q4: 0.4.6's captive probe, the physical interface by process and pf outside the tunnel,
# DHCP lease files, router advertisements' DNS (q1_cleanup puts back what they changed).
# shellcheck source=ci/spike/q1.sh
. "$ZC_ROOT/ci/spike/q1.sh"
# Q5 to Q8 and Q10 to Q13: browser profiles, WebRTC policies, SMB names, Wi-Fi, names, printers,
# root certificates and Bonjour for 0.4.6 (what they change, q2_cleanup puts back).
# shellcheck source=ci/spike/q2.sh
. "$ZC_ROOT/ci/spike/q2.sh"
# Q2L and Q15: round 3 (pf on loopback aliases, kern.willshutdown).
# shellcheck source=ci/spike/q3.sh
. "$ZC_ROOT/ci/spike/q3.sh"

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

# --- state the EXIT trap puts back --------------------------------------------------------------
# Set by S10 while the system zone is changed, so that it is put back whatever happens.
restore_zone=""
# shellcheck disable=SC2317,SC2329  # called from the EXIT trap below
restore_system_zone() {
  [ -n "$restore_zone" ] || return 0
  local name
  # The runners start in "UTC", a name systemsetup may not take back; GMT is the same zone for every purpose here.
  for name in "$restore_zone" GMT UTC; do
    # shellcheck disable=SC2024  # the log file is meant to be written by the unprivileged shell
    sudo -n /usr/sbin/systemsetup -settimezone "$name" >>"$data/zone-restore.txt" 2>&1
    sleep 1
    case "$(readlink /etc/localtime)" in
      */"$restore_zone"|*/GMT|*/UTC) break ;;
    esac
  done
  printf 'wanted %s, now %s\n' "$restore_zone" "$(readlink /etc/localtime)" >>"$data/zone-restore.txt"
  restore_zone=""
}
# zs_cleanup comes after restore_system_zone: it puts the link back to its exact first text (UTC on
# the runners), which systemsetup cannot, and it thaws, stops and removes what E1-E5 started.
# H1 and H2 take away what they installed last, in a subshell: nothing in there can keep the zone from
# being put back. K1 stops the cores it started.
trap 'stop_beacon; restore_system_zone; zs_cleanup; /bin/launchctl unsetenv TZ 2>/dev/null; /bin/launchctl unsetenv __XPC_TZ 2>/dev/null; (h1_cleanup); (k1_cleanup); (u1_cleanup); (l1_cleanup); (p1_cleanup); (q1_cleanup); (q2_cleanup); (q3_cleanup)' EXIT

# launch_browser BROWSER LABEL ZONE URL [extra probe launch options...]
# Starts a browser the way the tool will (NSWorkspace, explicit environment) with a throw-away
# profile where the browser allows one. ZONE may be empty for a control run.
launch_browser() {
  local browser="$1" label="$2" tz="$3" url="$4"; shift 4
  prepare_browsers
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
      if out_of_time; then echo "out of time before $label" >&2; break; fi
      if launch_browser "$browser" "$label" "$tz" "$(page_url "$label")"; then
        wait_result "$label" 45 || echo "no result: $label" >&2
      else
        echo "launch failed: $label" >&2
      fi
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

  # By its full path: "log" by itself is the function of ci/lib.sh, which prints its arguments.
  /usr/bin/log show --last 6m --style compact --predicate 'subsystem == "com.apple.TCC"' 2>/dev/null \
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

# --- S2b: an Electron app (Node main process, Chromium renderer) --------------------------------
s2b() {
  start_beacon || { verdict S2b INCONCLUSIVE "the beacon server did not start"; return 0; }
  local dir="$ZC_RESULTS/electron"
  rm -rf "$dir" && cp -R ci/fixtures/electron-app "$dir"
  # Since the package stopped downloading its binary from an install script, the download is a
  # separate step: its own "install-electron" command.
  if ! ( cd "$dir" && node --version && npm --version && npm install --no-audit --no-fund --loglevel=error \
         && node node_modules/electron/install.js ) >"$ZC_RESULTS/logs/electron-install.txt" 2>&1; then
    rm -rf "$dir"
    verdict S2b INCONCLUSIVE "Electron could not be installed on this runner" logs/electron-install.txt
    return 0
  fi
  local electron="$dir/node_modules/electron/dist/Electron.app"
  if [ ! -d "$electron" ]; then
    rm -rf "$dir"
    verdict S2b INCONCLUSIVE "the Electron package has no Electron.app" logs/electron-install.txt
    return 0
  fi
  defaults read "$electron/Contents/Info" CFBundleShortVersionString >"$data/s2b-electron-version.txt" 2>&1 || true
  local tz label environment
  for tz in "" "$zone"; do
    label="s2b-$(printf '%s' "${tz:-control}" | tr -c 'A-Za-z0-9' '-')"
    environment=()
    if [ -n "$tz" ]; then environment=(--env "TZ=$tz" --env "__XPC_TZ=$tz"); fi
    if probe "launch-$label" -- launch --app "$electron" --new-instance ${environment[@]+"${environment[@]}"} \
        --arg "$dir" --arg "$(page_url "$label")"; then
      wait_result "$label" 45 || echo "no result: $label" >&2
    else
      echo "launch failed: $label" >&2
    fi
    pkill -f "$electron/Contents/MacOS/Electron" 2>/dev/null || true
    sleep 2
  done
  rm -rf "$dir"

  python3 - "$data" "$zone" <<'PY' >"$data/s2b-summary.json"
import json, os, sys, urllib.parse
from datetime import datetime
from zoneinfo import ZoneInfo
folder, zone = sys.argv[1], sys.argv[2]
want = -int(datetime.now(ZoneInfo(zone)).utcoffset().total_seconds() // 60)
mains, results = {}, {}
try:
    for line in open(os.path.join(folder, "beacon-log.jsonl"), encoding="utf-8"):
        entry = json.loads(line)
        run = entry.get("run", "")
        if not run.startswith("s2b-"):
            continue
        name = urllib.parse.unquote(str(entry.get("name", "")))     # the server logs the path as it was sent
        if entry.get("kind") == "beacon" and name.startswith("electron-main|"):
            _, seen_zone, offset, env = name.split("|", 3)
            mains[run] = {"zone": seen_zone, "offsetMinutes": int(offset), "tzEnv": None if env == "null" else env}
        elif entry.get("kind") == "result":
            results[run] = entry["result"]
except OSError:
    pass
tag = "s2b-" + "".join(c if c.isalnum() else "-" for c in zone)
main, renderer = mains.get(tag), results.get(tag)
view = lambda r: None if r is None else {
    "main": r.get("main"), "dedicated": r["workers"].get("dedicated"), "service": r["workers"].get("service"),
    "nativeOffsetMinutes": r["native"].get("lastModifiedOffsetMinutes"), "userAgent": r.get("userAgent")}
summary = {
    "zone": zone, "wantOffsetMinutes": want,
    "control": {"main": mains.get("s2b-control"), "renderer": view(results.get("s2b-control"))},
    "withZone": {"main": main, "renderer": view(renderer)},
    "mainFollows": bool(main and main["zone"] == zone and main["offsetMinutes"] == want),
    "rendererFollows": bool(renderer and (renderer.get("main") or {}).get("zone") == zone
                            and (renderer["workers"].get("dedicated") or {}).get("zone") == zone
                            and renderer["native"].get("lastModifiedOffsetMinutes") == want),
    "ran": bool(main or renderer),
}
summary["pass"] = summary["mainFollows"] and summary["rendererFollows"]
json.dump(summary, sys.stdout, indent=1, sort_keys=True)
PY
  if flag "$data/s2b-summary.json" pass; then
    verdict S2b PASS "an Electron app follows the zone given at launch in its main process and in a renderer" data/s2b-summary.json
  elif flag "$data/s2b-summary.json" ran; then
    verdict S2b FAIL "an Electron app does not fully follow the zone given at launch (see data)" data/s2b-summary.json
  else
    verdict S2b INCONCLUSIVE "the Electron fixture never reported back" data/s2b-summary.json logs/electron-install.txt
  fi
}

# --- S10: the system zone changes while apps are running ------------------------------------------
# Scope C. Does a process pinned with TZ keep its zone when the system zone moves? Does a process
# without TZ follow the move live, or does it keep what it read at start? Hosted runners only.
system_zone_name() { readlink /etc/localtime | sed 's|.*/zoneinfo/||'; }
set_system_zone() { # set_system_zone ZONE LABEL
  # shellcheck disable=SC2024  # the log file is meant to be written by the unprivileged shell
  sudo -n /usr/sbin/systemsetup -settimezone "$1" >"$data/s10-set-$2.txt" 2>&1
  local waited=0
  while [ "$(system_zone_name)" != "$1" ] && [ "$waited" -lt 20 ]; do sleep 0.5; waited=$((waited + 1)); done
  [ "$(system_zone_name)" = "$1" ]
}
s10() {
  local original home="America/New_York" target="$zone" browser
  original="$(system_zone_name)"
  printf '%s\n' "$original" >"$data/s10-original-zone.txt"
  restore_zone="$original"
  if ! set_system_zone "$home" home; then
    restore_system_zone
    verdict S10 INCONCLUSIVE "the system zone could not be changed on this runner" data/s10-set-home.txt
    return 0
  fi
  sleep 2

  # Two long-lived probes started before the change: one plain, one pinned to the home zone.
  rm -f "$data/s10-plain.json" "$data/s10-pinned.json"
  open -n -g "$probe_app" --args stay --seconds 150 --report-every 2 --out "$data/s10-plain.json"
  open -n -g "$probe_app" --env "TZ=$home" --env "__XPC_TZ=$home" --args stay --seconds 150 --report-every 2 --out "$data/s10-pinned.json"
  wait_for "$data/s10-plain.json" 20
  wait_for "$data/s10-pinned.json" 20
  cp "$data/s10-plain.json" "$data/s10-plain-before.json" 2>/dev/null || true
  cp "$data/s10-pinned.json" "$data/s10-pinned-before.json" 2>/dev/null || true

  set_system_zone "$target" target || echo "could not move the system zone to $target" >&2
  sleep 8
  cp "$data/s10-plain.json" "$data/s10-plain-after.json" 2>/dev/null || true
  cp "$data/s10-pinned.json" "$data/s10-pinned-after.json" 2>/dev/null || true
  probe "s10-new-plain" -- report
  probe "s10-new-pinned" --env "TZ=$home" --env "__XPC_TZ=$home" -- report
  pkill -x zcprobe 2>/dev/null || true

  # Browsers: a page opened before the change reports again afterwards, and a new tab is opened
  # in the instance that was already running.
  if start_beacon; then
    for browser in chrome firefox safari; do
      [ -d "$(browser_path "$browser")" ] || continue
      if out_of_time; then echo "out of time before s10-$browser" >&2; break; fi
      set_system_zone "$home" "home-$browser" || continue
      sleep 2
      if launch_browser "$browser" "s10-$browser" "" "$(page_url "s10-$browser" 22)"; then
        if wait_result "s10-$browser" 45; then
          set_system_zone "$target" "target-$browser" || true
          wait_result "s10-$browser-again" 45 || echo "no second report: s10-$browser" >&2
          probe "launch-s10-$browser-newtab" -- launch --app "$(browser_path "$browser")" --url "$(page_url "s10-$browser-newtab")" || true
          wait_result "s10-$browser-newtab" 30 || echo "no new-tab report: s10-$browser" >&2
        fi
      else
        echo "launch failed: s10-$browser" >&2
      fi
      quit_browser "$browser" "s10-$browser"
    done
    rm -rf "$ZC_RESULTS/profiles"
  fi
  restore_system_zone
  printf '%s\n' "$(system_zone_name)" >"$data/s10-restored-zone.txt"

  python3 - "$data" "$home" "$target" <<'PY' >"$data/s10-summary.json"
import json, os, sys
from datetime import datetime, timezone
from zoneinfo import ZoneInfo
folder, home, target = sys.argv[1:4]

def load(name):
    try:
        return json.load(open(os.path.join(folder, name + ".json")))
    except (OSError, ValueError):
        return None

SAMPLES = [datetime(2026, month, 15, 12, tzinfo=timezone.utc) for month in range(1, 13)]
def same(a, b):
    try:
        return all(t.astimezone(ZoneInfo(a)).utcoffset() == t.astimezone(ZoneInfo(b)).utcoffset() for t in SAMPLES)
    except Exception:
        return False
def offset(zone):
    return int(datetime.now(ZoneInfo(zone)).utcoffset().total_seconds())

def view(name):
    r = load(name)
    if not r:
        return None
    return {"foundation": r["foundation"]["zone"], "autoupdating": r["foundation"].get("autoupdatingZone"),
            "libcOffset": r["libc"]["gmtoffSeconds"], "tz": r["environment"].get("TZ"),
            "web": (r.get("webkit") or {}).get("zone")}

cases = {name: view(name) for name in ["s10-plain-before", "s10-plain-after", "s10-pinned-before", "s10-pinned-after",
                                       "s10-new-plain", "s10-new-pinned"]}
get = lambda name, key: (cases.get(name) or {}).get(key)
results = {}
try:
    for line in open(os.path.join(folder, "beacon-log.jsonl"), encoding="utf-8"):
        entry = json.loads(line)
        if entry.get("kind") == "result" and str(entry.get("run", "")).startswith("s10-"):
            results[entry["run"]] = entry["result"]
except OSError:
    pass
browsers = {}
for browser in ["chrome", "firefox", "safari"]:
    first, again, newtab = (results.get("s10-%s%s" % (browser, suffix)) for suffix in ("", "-again", "-newtab"))
    zone_of = lambda r, path: None if r is None else ((r.get(path[0]) or {}) if len(path) == 1 else ((r.get(path[0]) or {}).get(path[1]) or {})).get("zone")
    entry = {
        "before": zone_of(first, ["main"]),
        "samePageAfter": zone_of(again, ["main"]), "samePageNewWorkerAfter": zone_of(again, ["workers", "dedicated"]),
        "newTabAfter": zone_of(newtab, ["main"]),
    }
    entry["startedInHome"] = bool(entry["before"] and same(entry["before"], home))
    entry["samePageFollows"] = None if entry["samePageAfter"] is None else same(entry["samePageAfter"], target)
    entry["newTabFollows"] = None if entry["newTabAfter"] is None else same(entry["newTabAfter"], target)
    browsers[browser] = entry
summary = {
    "home": home, "target": target, "cases": cases, "browsers": browsers,
    "zoneChanged": bool(get("s10-new-plain", "foundation") and same(get("s10-new-plain", "foundation"), target)),
    "newPinnedKeepsHome": bool(get("s10-new-pinned", "foundation") and same(get("s10-new-pinned", "foundation"), home)
                               and get("s10-new-pinned", "libcOffset") == offset(home)
                               and get("s10-new-pinned", "web") and same(get("s10-new-pinned", "web"), home)),
    "runningPinnedKeepsHome": bool(get("s10-pinned-after", "foundation") and same(get("s10-pinned-after", "foundation"), home)
                                   and get("s10-pinned-after", "libcOffset") == offset(home)),
    "runningPlainFoundationFollows": bool(get("s10-plain-after", "foundation") and same(get("s10-plain-after", "foundation"), target)),
    "runningPlainLibcFollows": get("s10-plain-after", "libcOffset") == offset(target),
}
summary["pass"] = summary["zoneChanged"] and summary["newPinnedKeepsHome"] and summary["runningPinnedKeepsHome"]
json.dump(summary, sys.stdout, indent=1, sort_keys=True)
PY
  if ! flag "$data/s10-summary.json" zoneChanged; then
    verdict S10 INCONCLUSIVE "the system zone did not change as asked" data/s10-summary.json data/s10-set-target.txt
  elif flag "$data/s10-summary.json" pass; then
    verdict S10 PASS "a process pinned with TZ keeps its zone across a system zone change; what follows live is in the data" data/s10-summary.json
  else
    verdict S10 FAIL "pinning with TZ did not hold across a system zone change" data/s10-summary.json
  fi
}

# --- S2c: does a zone given at launch look the same as that zone set on the system? ----------------
# Some zones have two names (Europe/Kyiv and Europe/Kiev). A page sees a name, so which one is
# passed matters: the aim is the name a browser shows for somebody whose Mac really is in that zone.
# For each pair: what each browser reports with either name in TZ, and what it reports natively
# when the system zone itself is set to that zone.
s2c() {
  start_beacon || { verdict S2c INCONCLUSIVE "the beacon server did not start"; return 0; }
  local original home="America/New_York" pair new old system browser name tag label
  original="$(system_zone_name)"
  restore_zone="$original"
  # shellcheck disable=SC2024  # the list is meant to be written by the unprivileged shell
  sudo -n /usr/sbin/systemsetup -listtimezones >"$data/s2c-system-list.txt" 2>&1 || true
  grep -c . "$data/s2c-system-list.txt" >"$data/s2c-system-list-count.txt" 2>/dev/null || true
  # Which of the two names of each pair exists in the system's own zone directory, and as what.
  ls -la /var/db/timezone/zoneinfo/Europe/Kyiv /var/db/timezone/zoneinfo/Europe/Kiev \
    /var/db/timezone/zoneinfo/Asia/Kolkata /var/db/timezone/zoneinfo/Asia/Calcutta \
    /var/db/timezone/zoneinfo/Asia/Ho_Chi_Minh /var/db/timezone/zoneinfo/Asia/Saigon >"$data/s2c-zoneinfo-entries.txt" 2>&1 || true
  probe "s2c-foundation-names" -- zones --name Europe/Kyiv --name Europe/Kiev --name Asia/Kolkata --name Asia/Calcutta \
    --name Asia/Ho_Chi_Minh --name Asia/Saigon --name America/Nuuk --name America/Godthab || true

  : >"$data/s2c-system-names.txt"
  for pair in "Europe/Kyiv Europe/Kiev" "Asia/Kolkata Asia/Calcutta"; do
    new="${pair%% *}"; old="${pair##* }"
    if out_of_time; then echo "out of time before $pair" >&2; break; fi
    # Spoofed: the system stays in the home zone, the browser gets one of the two names.
    set_system_zone "$home" "s2c-home" || true
    for browser in chrome firefox safari; do
      [ -d "$(browser_path "$browser")" ] || continue
      for name in "$new" "$old"; do
        tag="$(printf '%s' "$name" | tr -c 'A-Za-z0-9' '-')"
        label="s2c-$browser-tz-$tag"
        if launch_browser "$browser" "$label" "$name" "$(page_url "$label")"; then
          wait_result "$label" 45 || echo "no result: $label" >&2
        fi
        quit_browser "$browser" "$label"
      done
    done
    # Native: the system itself is put into that zone, under whichever name it accepts.
    system=""
    if set_system_zone "$new" "s2c-native-new"; then system="$new"
    elif set_system_zone "$old" "s2c-native-old"; then system="$old"
    fi
    printf '%s %s -> %s (link: %s)\n' "$new" "$old" "${system:-none}" "$(readlink /etc/localtime)" >>"$data/s2c-system-names.txt"
    if [ -n "$system" ]; then
      tag="$(printf '%s' "$new" | tr -c 'A-Za-z0-9' '-')"
      for browser in chrome firefox safari; do
        [ -d "$(browser_path "$browser")" ] || continue
        label="s2c-$browser-native-$tag"
        if launch_browser "$browser" "$label" "" "$(page_url "$label")"; then
          wait_result "$label" 45 || echo "no result: $label" >&2
        fi
        quit_browser "$browser" "$label"
      done
    fi
  done
  rm -rf "$ZC_RESULTS/profiles"
  restore_system_zone

  python3 - "$data" <<'PY' >"$data/s2c-summary.json"
import json, os, sys
folder = sys.argv[1]
results = {}
try:
    for line in open(os.path.join(folder, "beacon-log.jsonl"), encoding="utf-8"):
        entry = json.loads(line)
        if entry.get("kind") == "result" and str(entry.get("run", "")).startswith("s2c-"):
            results[entry["run"]] = entry["result"]
except OSError:
    pass
accepted = {}
try:
    for line in open(os.path.join(folder, "s2c-system-names.txt"), encoding="utf-8"):
        parts = line.split()
        if len(parts) >= 4:
            accepted[parts[0]] = None if parts[3] == "none" else parts[3]
except OSError:
    pass
try:
    foundation = json.load(open(os.path.join(folder, "s2c-foundation-names.json"))).get("zones")
except (OSError, ValueError):
    foundation = None
try:
    listed = set(open(os.path.join(folder, "s2c-system-list.txt"), encoding="utf-8").read().split())
except OSError:
    listed = set()

tag = lambda name: "".join(c if c.isalnum() else "-" for c in name)
def seen(label):
    r = results.get(label)
    if r is None:
        return None
    return {"main": (r.get("main") or {}).get("zone"), "worker": ((r.get("workers") or {}).get("dedicated") or {}).get("zone"),
            "offsetMinutes": (r.get("main") or {}).get("offsetMinutes"),
            "nativeOffsetMinutes": (r.get("native") or {}).get("lastModifiedOffsetMinutes")}

pairs = {}
parity_all, measured = True, False
for new, old in [("Europe/Kyiv", "Europe/Kiev"), ("Asia/Kolkata", "Asia/Calcutta")]:
    system = accepted.get(new)
    rows = {}
    for browser in ["chrome", "firefox", "safari"]:
        with_new = seen("s2c-%s-tz-%s" % (browser, tag(new)))
        with_old = seen("s2c-%s-tz-%s" % (browser, tag(old)))
        native = seen("s2c-%s-native-%s" % (browser, tag(new)))
        row = {"tzNew": with_new, "tzOld": with_old, "native": native}
        if native and system:
            same_as_system_name = with_new if system == new else with_old
            row["nameWithSystemsOwnName"] = (same_as_system_name or {}).get("main")
            row["parityWithSystemsOwnName"] = bool(same_as_system_name and same_as_system_name["main"] == native["main"]
                                                   and same_as_system_name["worker"] == native["worker"])
            row["parityWithNewName"] = bool(with_new and with_new["main"] == native["main"])
            row["parityWithOldName"] = bool(with_old and with_old["main"] == native["main"])
            measured = True
            parity_all = parity_all and row["parityWithSystemsOwnName"]
        rows[browser] = row
    pairs[new] = {"old": old, "systemAccepted": system, "listedNew": new in listed, "listedOld": old in listed, "browsers": rows}
json.dump({"pairs": pairs, "foundation": foundation, "systemListCount": len(listed), "measured": measured,
           "pass": measured and parity_all}, sys.stdout, indent=1, sort_keys=True)
PY
  if ! flag "$data/s2c-summary.json" measured; then
    verdict S2c INCONCLUSIVE "no native comparison could be made (see data)" data/s2c-summary.json data/s2c-system-names.txt
  elif flag "$data/s2c-summary.json" pass; then
    verdict S2c PASS "with the system's own name in TZ, every browser reports the same zone name as natively in that zone" data/s2c-summary.json
  else
    verdict S2c FAIL "a browser reports a different zone name when the zone comes from TZ than natively (see data)" data/s2c-summary.json
  fi
}

# --- S12: what the IP echo and IP geolocation services answer ---------------------------------------
# Record only: status, content type and body of each candidate endpoint as seen from the runner,
# which address families each host has, and which fields carry the zone and the network number.
s12() {
  python3 - "$data/s12-responses.json" <<'PY' >"$data/s12-summary.json"
import ipaddress, json, socket, sys, time, urllib.error, urllib.request
from zoneinfo import ZoneInfo

AGENT = "curl/8.7.1"
ECHO = {
    "amazon": "https://checkip.amazonaws.com/",
    "cloudflare-trace": "https://www.cloudflare.com/cdn-cgi/trace",
    "cloudflare-v4-literal": "https://1.1.1.1/cdn-cgi/trace",
    "cloudflare-v6-literal": "https://[2606:4700:4700::1111]/cdn-cgi/trace",
    "akamai": "https://whatismyip.akamai.com/",
    "ipify": "https://api.ipify.org/",
    "ipify-json": "https://api.ipify.org/?format=json",
    "ipify-v6": "https://api6.ipify.org/",
    "icanhazip-v4": "https://ipv4.icanhazip.com/",
    "icanhazip-v6": "https://ipv6.icanhazip.com/",
}
GEO = {
    "geojs": "https://get.geojs.io/v1/ip/geo/{ip}.json",
    "freeipapi": "https://free.freeipapi.com/api/json/{ip}",
    "reallyfreegeoip": "https://reallyfreegeoip.org/json/{ip}",
    "ipinfo": "https://ipinfo.io/{ip}/json",
    "ipwho": "https://ipwho.is/{ip}",
    "ipapi": "https://ipapi.co/{ip}/json/",
}

def fetch(url):
    started = time.time()
    request = urllib.request.Request(url, headers={"User-Agent": AGENT, "Accept": "*/*"})
    try:
        with urllib.request.urlopen(request, timeout=10) as response:
            body = response.read(4096)
            return {"status": response.status, "type": response.headers.get("Content-Type"),
                    "body": body.decode("utf-8", "replace"), "ms": int((time.time() - started) * 1000)}
    except urllib.error.HTTPError as error:
        return {"status": error.code, "type": error.headers.get("Content-Type"),
                "body": error.read(600).decode("utf-8", "replace"), "ms": int((time.time() - started) * 1000)}
    except Exception as error:
        return {"error": "%s: %s" % (type(error).__name__, str(error)[:160]), "ms": int((time.time() - started) * 1000)}

def families(url):
    host = url.split("/")[2]
    if host.startswith("["):
        return ["literal-v6"]
    try:
        ipaddress.ip_address(host)
        return ["literal-v4"]
    except ValueError:
        pass
    found = set()
    try:
        for family, *_ in socket.getaddrinfo(host, 443, proto=socket.IPPROTO_TCP):
            found.add("v4" if family == socket.AF_INET else "v6" if family == socket.AF_INET6 else str(family))
    except OSError as error:
        return ["dns-error: %s" % error]
    return sorted(found)

def ip_from(text):
    text = (text or "").strip()
    candidates = [text]
    try:
        value = json.loads(text)
        if isinstance(value, dict) and isinstance(value.get("ip"), str):
            candidates.insert(0, value["ip"])
    except ValueError:
        pass
    for line in text.splitlines():
        if line.startswith("ip="):
            candidates.insert(0, line[3:].strip())
    for candidate in candidates:
        try:
            return str(ipaddress.ip_address(candidate))
        except ValueError:
            continue
    return None

def walk(value, prefix=""):
    """Flattens a JSON value into dotted paths, so the interesting fields can be found whatever the nesting."""
    if isinstance(value, dict):
        for key, inner in value.items():
            yield from walk(inner, prefix + "." + key if prefix else key)
    elif isinstance(value, list):
        for index, inner in enumerate(value[:3]):
            yield from walk(inner, "%s[%d]" % (prefix, index))
    else:
        yield prefix, value

def is_zone(value):
    if not isinstance(value, str) or "/" not in value:
        return False
    try:
        ZoneInfo(value)
        return True
    except Exception:
        return False

raw, echo, geo = {}, {}, {}
address = None
for name, url in ECHO.items():
    answer = fetch(url)
    raw["echo:" + name] = dict(answer, url=url)
    ip = ip_from(answer.get("body")) if answer.get("status") == 200 else None
    echo[name] = {"families": families(url), "status": answer.get("status"), "error": answer.get("error"),
                  "type": answer.get("type"), "ms": answer.get("ms"), "decoded": ip is not None,
                  "version": None if ip is None else ipaddress.ip_address(ip).version}
    if ip and ipaddress.ip_address(ip).version == 4 and address is None:
        address = ip
for name, template in GEO.items():
    if address is None:
        geo[name] = {"error": "no address to look up"}
        continue
    answer = fetch(template.format(ip=address))
    raw["geo:" + name] = dict(answer, url=template)
    entry = {"families": families(template), "status": answer.get("status"), "error": answer.get("error"),
             "type": answer.get("type"), "ms": answer.get("ms"), "zoneFields": {}, "networkFields": {}, "keys": []}
    try:
        value = json.loads(answer.get("body") or "")
        flat = dict(walk(value))
        entry["keys"] = sorted(flat)[:60]
        entry["zoneFields"] = {path: v for path, v in flat.items() if is_zone(v)}
        entry["networkFields"] = {path: v for path, v in flat.items()
                                  if any(word in path.lower() for word in ("asn", "org", "isp", "as_", "connection"))
                                  and isinstance(v, (str, int))}
    except ValueError:
        entry["error"] = entry["error"] or "not JSON"
    geo[name] = entry

# The runner's own addresses are of no interest; what is kept is the shape of each answer.
seen = sorted({ip for ip in (ip_from(r.get("body")) for r in raw.values()) if ip}, key=len, reverse=True)
text = json.dumps(raw, indent=1, sort_keys=True)
for ip in seen:
    text = text.replace(ip, "2001:db8::7" if ":" in ip else "203.0.113.7")
open(sys.argv[1], "w").write(text)
usable_echo = sorted(name for name, e in echo.items() if e["decoded"])
usable_geo = sorted(name for name, g in geo.items() if g.get("zoneFields"))
json.dump({"echo": echo, "geo": geo, "usableEcho": usable_echo, "usableGeo": usable_geo,
           "anyAnswer": any(e.get("status") for e in echo.values()),
           "pass": len(usable_echo) >= 2 and len(usable_geo) >= 2}, sys.stdout, indent=1, sort_keys=True)
PY
  if flag "$data/s12-summary.json" pass; then
    verdict S12 PASS "at least two echo and two geolocation services answer in a form that can be decoded" data/s12-summary.json data/s12-responses.json
  elif flag "$data/s12-summary.json" anyAnswer; then
    verdict S12 FAIL "fewer than two echo or two geolocation services could be decoded" data/s12-summary.json data/s12-responses.json
  else
    verdict S12 INCONCLUSIVE "no service could be reached from this runner" data/s12-summary.json
  fi
}

for experiment in $experiments; do
  # E2 and E3 share one run (zs_lab): the first of them records both, and its verdicts must not be
  # overwritten by a "budget used up" line for the second.
  case " $zs_done " in *" $experiment "*) continue ;; esac
  if out_of_time; then
    case "$experiment" in
      # H1 and H2 answer several questions each: every one of them is recorded as not answered.
      H1) h1_not_run h1 "not run: the job's time budget was used up by earlier experiments" ;;
      H2) h1_not_run h2 "not run: the job's time budget was used up by earlier experiments" ;;
      *) verdict "$experiment" INCONCLUSIVE "not run: the job's time budget was used up by earlier experiments" ;;
    esac
    continue
  fi
  case "$experiment" in
    S0) s0 ;;
    S1a) s1a ;;
    S1b) s1b ;;
    S2) s2 ;;
    S2b) s2b ;;
    S2c) s2c ;;
    S3) s3 ;;
    S4) s4 ;;
    S5) s5 ;;
    S10) s10 ;;
    S12) s12 ;;
    E1) zs_e1 ;;
    E2|E3) zs_lab ;;
    E5) zs_e5 ;;
    H1) h1 ;;
    H2) h2 ;;
    K1) k1 ;;
    W1) w1 ;;
    E1b) e1b ;;
    U1) u1 ;;
    U2) u2 ;;
    U3) u3 ;;
    L1) l1 ;;
    L2) l2 ;;
    P1) p1 ;;
    P2) p2 ;;
    P3) p3 ;;
    P4) p4 ;;
    P5) p5 ;;
    P6) p6 ;;
    P7) p7 ;;
    Q1) q1 ;;
    Q2) q2 ;;
    Q3) q3 ;;
    Q4) q4 ;;
    Q2L) q2l ;;
    Q15) q15 ;;
    Q5) q5 ;;
    Q6) q6 ;;
    Q7) q7 ;;
    Q8) q8 ;;
    Q10) q10 ;;
    Q11) q11 ;;
    Q12) q12 ;;
    Q13) q13 ;;
    *) skip "experiment $experiment" "not implemented yet" ;;
  esac
done
exit 0
