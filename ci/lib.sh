#!/usr/bin/env bash
# Shared helpers for the CI scripts. Source this file; do not run it.
#
# Every job collects what it wants to report under $ZC_RESULTS:
#   steps.jsonl        one JSON object per step (written by `step`)
#   experiments.jsonl  one JSON object per experiment verdict (written by `verdict`)
#   host.json          facts about the runner (written by `record_host`)
#   logs/ shots/ data/ files referenced from the above
# `finish_result` folds these into result.json, and ci/report.sh publishes the directory.

set -uo pipefail

ZC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ZC_RESULTS="${ZC_RESULTS:-${RUNNER_TEMP:-/tmp}/zc-results}"
ZC_JOB="${ZC_JOB:-local}"
ZC_FAILED=0
export ZC_ROOT ZC_RESULTS ZC_JOB

mkdir -p "$ZC_RESULTS/logs" "$ZC_RESULTS/shots" "$ZC_RESULTS/data"

log() { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }

# Turns an arbitrary step name into a file-name-safe slug.
slug() { printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '-' | sed -e 's/--*/-/g' -e 's/^-//' -e 's/-$//'; }

# json_line FILE key=value...  Appends one JSON object; values are strings unless written as key:=raw.
json_line() {
  local file="$1"; shift
  python3 - "$file" "$@" <<'PY'
import json, sys
path, pairs = sys.argv[1], sys.argv[2:]
obj = {}
for pair in pairs:
    if ":=" in pair and ("=" not in pair.split(":=", 1)[0]):
        key, raw = pair.split(":=", 1)
        try:
            obj[key] = json.loads(raw)
        except ValueError:
            obj[key] = raw
    else:
        key, value = pair.split("=", 1)
        obj[key] = value
with open(path, "a", encoding="utf-8") as handle:
    handle.write(json.dumps(obj, ensure_ascii=False, sort_keys=True) + "\n")
PY
}

# step NAME COMMAND...
# Runs the command with its output captured in logs/<slug>.txt, records status and duration,
# and keeps going on failure so that later steps and the report still run. Returns the command's status.
step() {
  local name="$1"; shift
  local file started status code
  file="logs/$(slug "$name").txt"
  started=$(date +%s)
  log "step: $name"
  if "$@" >"$ZC_RESULTS/$file" 2>&1; then
    status=pass; code=0
  else
    code=$?; status=fail; ZC_FAILED=1
    log "step FAILED ($code): $name"
    tail -n 25 "$ZC_RESULTS/$file" >&2 || true
  fi
  json_line "$ZC_RESULTS/steps.jsonl" "name=$name" "status=$status" "seconds:=$(( $(date +%s) - started ))" "log=$file"
  return "$code"
}

# skip NAME REASON  Records a step that was not run.
skip() {
  json_line "$ZC_RESULTS/steps.jsonl" "name=$1" "status=skip" "seconds:=0" "note=$2"
  log "skip: $1 ($2)"
}

# verdict ID PASS|FAIL|INCONCLUSIVE SUMMARY [DATA_FILE...]
# Records the outcome of one experiment. A FAIL does not fail the job: an experiment that
# answers "no" has done its work.
verdict() {
  local id="$1" value="$2" summary="$3"; shift 3
  local data="[]"
  if [ "$#" -gt 0 ]; then
    data=$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "$@")
  fi
  json_line "$ZC_RESULTS/experiments.jsonl" "id=$id" "verdict=$value" "summary=$summary" "data:=$data"
  log "verdict: $id = $value ($summary)"
}

# record_host  Writes host.json. Only version facts; never environment variables.
record_host() {
  python3 - "$ZC_RESULTS/host.json" <<'PY'
import json, platform, subprocess, sys

def run(*cmd):
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
        return (out.stdout or out.stderr).strip()
    except Exception as error:  # the tool may simply not exist on this platform
        return "unavailable: %s" % type(error).__name__

host = {"system": platform.system(), "machine": platform.machine()}
if platform.system() == "Darwin":
    host["sw_vers"] = run("sw_vers", "-productVersion")
    host["build"] = run("sw_vers", "-buildVersion")
    sip = run("csrutil", "status").lower()
    host["sip"] = "enabled" if "enabled" in sip else "disabled" if "disabled" in sip else "unknown"
    host["sip_raw"] = sip[:200]
    host["managername"] = run("launchctl", "managername")
    host["xcode"] = run("xcodebuild", "-version").replace("\n", " ")
    browsers = {}
    for name, path in {
        "chrome": "/Applications/Google Chrome.app",
        "edge": "/Applications/Microsoft Edge.app",
        "firefox": "/Applications/Firefox.app",
        "safari": "/Applications/Safari.app",
    }.items():
        browsers[name] = run("defaults", "read", path + "/Contents/Info", "CFBundleShortVersionString")
    host["browsers"] = browsers
else:
    host["os"] = run("sh", "-c", ". /etc/os-release && echo \"$NAME $VERSION_ID\"")
host["swift"] = run("swift", "--version").split("\n")[0]
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(host, handle, indent=1, sort_keys=True)
PY
}

# doctor_verified FILE [browsers]  Whether a self-check report verified everything it looked at.
# The command itself exits 0 as soon as the core mechanism works, also when a browser could not
# be checked: right for a person, not enough for a gate. On the hosted Macs every check is known
# to pass, so every line has to be PASS or INFO, and with "browsers" each of the four browsers
# has to have its PASS line. (The scripts ask for English reports with ZC_LANG=en.)
doctor_verified() {
  local file="$1" bad name
  [ -s "$file" ] || { echo "there is no report in $file"; return 1; }
  bad="$(grep -E '^\[(FAIL|INCONCLUSIVE|SKIPPED)\]' "$file" || true)"
  [ -z "$bad" ] || { echo "the report has checks that did not pass:"; echo "$bad"; return 1; }
  grep -q '^\[PASS\]' "$file" || { echo "the report has no check that passed"; return 1; }
  [ "${2:-}" = browsers ] || return 0
  for name in Chrome Edge Firefox Safari; do
    grep -q "^\[PASS\] $name:" "$file" || { echo "the report has no passed check for $name"; return 1; }
  done
}

# no_crash_reports  Fails when the app, its probe or the test fixture left a crash report (other
# kinds of diagnostic report, about energy or disk use for instance, are not crashes).
no_crash_reports() {
  local found
  found="$(find "$HOME/Library/Logs/DiagnosticReports" -maxdepth 1 \( -iname 'zonecloak*' -o -iname 'zcprobe*' -o -iname 'zcfixture*' -o -iname 'zcwinfixture*' \) \
    \( -name '*.ips' -o -name '*.crash' \) 2>/dev/null)"
  [ -z "$found" ] && return 0
  echo "crash reports:"
  echo "$found"
  find "$HOME/Library/Logs/DiagnosticReports" -maxdepth 1 \( -iname 'zonecloak*' -o -iname 'zcprobe*' -o -iname 'zcfixture*' -o -iname 'zcwinfixture*' \) \
    \( -name '*.ips' -o -name '*.crash' \) -exec cp {} "$ZC_RESULTS/logs/" \; 2>/dev/null
  return 1
}

# only_on_a_throwaway_machine  The scripts that drive real apps are written for hosted machines
# that are thrown away after the job: they quit and kill browsers, write into browser profiles,
# and remove an installed ZoneCloak with its settings. On anybody's own Mac that is damage, so
# they stop unless this is a CI job or somebody says in so many words that the machine is theirs
# to wreck.
only_on_a_throwaway_machine() {
  [ "${GITHUB_ACTIONS:-}" = true ] && return 0
  [ "${ZC_ALLOW_LOCAL_RUN:-}" = 1 ] && return 0
  echo "$(basename "$0") quits browsers, changes their profiles and may remove an installed ZoneCloak with its settings." >&2
  echo "It is meant for throw-away CI machines. To run it here all the same, set ZC_ALLOW_LOCAL_RUN=1." >&2
  exit 2
}

# not_run REASON  A step that stands for something that did not happen. In a run that gates a
# release, what was not run has not passed.
not_run() { echo "not run: $1"; return 1; }

# openssl_candidates  The openssl programs to try for test certificates, best first, one per line:
# the one $ZC_OPENSSL names, Homebrew's OpenSSL 3, then the system's (LibreSSL on a Mac). Which one
# worked is recorded by whoever uses it.
openssl_candidates() {
  local path
  for path in "${ZC_OPENSSL:-}" /opt/homebrew/opt/openssl@3/bin/openssl /usr/local/opt/openssl@3/bin/openssl /usr/bin/openssl; do
    [ -n "$path" ] && [ -x "$path" ] && printf '%s\n' "$path"
  done
  return 0
}

# finish_result  Folds the collected pieces into result.json. Call once, at the end of the job.
finish_result() {
  ZC_FINAL_FAILED="$ZC_FAILED" python3 - "$ZC_RESULTS" <<'PY'
import json, os, sys

root = sys.argv[1]

def lines(name):
    path = os.path.join(root, name)
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as handle:
        return [json.loads(line) for line in handle if line.strip()]

def obj(name):
    path = os.path.join(root, name)
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)

steps = lines("steps.jsonl")
failed = os.environ.get("ZC_FINAL_FAILED", "0") != "0" or any(s.get("status") == "fail" for s in steps)
result = {
    "job": os.environ.get("ZC_JOB", "local"),
    "commit": os.environ.get("GITHUB_SHA", ""),
    "mode": os.environ.get("ZC_MODE", ""),
    "status": "fail" if failed else "pass",
    "host": obj("host.json"),
    "steps": steps,
    "experiments": {e["id"]: {k: v for k, v in e.items() if k != "id"} for e in lines("experiments.jsonl")},
}
with open(os.path.join(root, "result.json"), "w", encoding="utf-8") as handle:
    json.dump(result, handle, indent=1, sort_keys=True, ensure_ascii=False)
print("result: %s (%d steps, %d experiments)" % (result["status"], len(steps), len(result["experiments"])))
PY
}
