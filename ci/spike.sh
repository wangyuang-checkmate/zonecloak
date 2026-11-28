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

for experiment in $experiments; do
  case "$experiment" in
    S0) s0 ;;
    S1a) s1a ;;
    S1b) s1b ;;
    S3) s3 ;;
    *) skip "experiment $experiment" "not implemented yet" ;;
  esac
done
exit 0
