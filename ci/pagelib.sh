#!/usr/bin/env bash
# Helpers shared by the scripts that open the verify page in real browsers: the loopback beacon
# server (ci/beacon.py), page addresses, waiting for results, and facts about the browsers on
# the runner. Source this file after ci/lib.sh; it expects $data to name the data directory.
# shellcheck shell=bash

: "${data:=$ZC_RESULTS/data}"

# wait_for FILE [SECONDS]
wait_for() {
  local waited=0 limit=$(( ${2:-30} * 2 ))
  while [ ! -s "$1" ] && [ "$waited" -lt "$limit" ]; do sleep 0.5; waited=$((waited + 1)); done
  [ -s "$1" ]
}

beacon_pid=""
# Starts the beacon server and waits until it has written its ports. It did once not come up
# within 15 seconds on a hosted Mac, with nothing to show why: what it says is kept now, and a
# server that did not come up is given a second chance.
start_beacon() {
  [ -n "$beacon_pid" ] && return 0
  local attempt said="$ZC_RESULTS/logs/beacon-server.txt"
  for attempt in 1 2; do
    rm -f "$data/beacon-state.json"
    python3 ci/beacon.py --state-file "$data/beacon-state.json" --log "$data/beacon-log.jsonl" --stun >>"$said" 2>&1 &
    beacon_pid=$!
    wait_for "$data/beacon-state.json" 20 && return 0
    echo "beacon server did not start (attempt $attempt)" | tee -a "$said" >&2
    kill "$beacon_pid" 2>/dev/null
    beacon_pid=""
  done
  return 1
}
# shellcheck disable=SC2317,SC2329  # called from the callers' EXIT traps
stop_beacon() {
  [ -n "$beacon_pid" ] && kill "$beacon_pid" 2>/dev/null
  beacon_pid=""
}

# page_url LABEL [AGAIN_SECONDS]  The verify page address for one run. With AGAIN_SECONDS the
# page reports a second time, that many seconds later, under the label LABEL-again.
# With ZC_PAGE_STUN=0 the page is not pointed at the STUN logger and makes no WebRTC connection.
page_url() {
  python3 - "$data/beacon-state.json" "$1" "${2:-}" "${ZC_PAGE_STUN:-1}" <<'PY'
import json, sys, time, urllib.parse
state = json.load(open(sys.argv[1]))
query = {"run": sys.argv[2], "alt": state["altPort"], "ft": state["frameToken"], "lm": int(time.time())}
if sys.argv[4] != "0":
    query["stun"] = "%s:%s" % (state["stunHost"], state["stunPort"])
if sys.argv[3]:
    query["again"] = sys.argv[3]
print("http://127.0.0.1:%d/%s/?%s" % (state["port"], state["token"], urllib.parse.urlencode(query)))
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

# The runner images install Chrome, Edge and Firefox with the quarantine flag still set, so their
# very first launch stops at "… is an app downloaded from the Internet. Are you sure you want to
# open it?" and waits for a click nobody can make. On a real Mac that click happened long ago.
browsers_ready=""
prepare_browsers() {
  [ -n "$browsers_ready" ] && return 0
  local browser path
  : >"$data/browser-quarantine.txt"
  for browser in chrome edge firefox; do
    path="$(browser_path "$browser")"
    [ -d "$path" ] || continue
    printf '%s before: %s\n' "$browser" "$(xattr -p com.apple.quarantine "$path" 2>&1 | head -n 1)" >>"$data/browser-quarantine.txt"
    sudo xattr -dr com.apple.quarantine "$path" 2>/dev/null || xattr -dr com.apple.quarantine "$path" 2>/dev/null || true
    printf '%s after: %s\n' "$browser" "$(xattr -p com.apple.quarantine "$path" 2>&1 | head -n 1)" >>"$data/browser-quarantine.txt"
  done
  browsers_ready=1
}
