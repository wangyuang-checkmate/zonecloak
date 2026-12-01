# shellcheck shell=bash disable=SC2154,SC2024
# Round 2 of the 0.3.0 experiments. Sourced by ci/spike.sh, which provides $app, $data, verdict and
# log, and (from ci/spike/zone.sh) zs_preboot_find. Outputs of commands run with sudo belong to the
# runner's user: the redirections are meant to stay outside sudo (SC2024).
#
# W1   Which app WebKit's page and network processes work for. They are launchd's children, so a
#      freeze of an app's process tree misses them (E2-freeze-webkit). Compared for Safari's WebKit
#      services: the resource coalition (proc_pidinfo flavor 20), the system library's responsible
#      pid, and what `launchctl procinfo` says (as root; slow, so only a few). Chrome is the control:
#      its helpers are its children.
# E1b  Whether `diskutil apfs updatePreboot /` brings the Preboot volume's copy of the zone up to date.
#      tzlinkd's own copy fails on the runners ("fchmodx_np on destination readonly fd"), the Preboot
#      volume needs Apple's rootless entitlement (com.apple.rootless.volume.Preboot) to be written, and
#      every app, sandboxed or not, can read the copy (E5): diskutil carries that entitlement.

r2_dir=""

r2_prepare() {
  [ -n "$r2_dir" ] || r2_dir="$(mktemp -d /tmp/zc-r2.XXXXXX)"
}

# r2_bounded SECONDS COMMAND...  Runs COMMAND, but never for longer than SECONDS: a launch that waits
# on a dialog nobody can answer must not take the job's whole time (round 2's first run hung there).
r2_bounded() {
  local limit="$1" pid waited=0; shift
  "$@" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$limit" ]; then
      kill "$pid" 2>/dev/null
      log "W1/E1b: gave up after ${limit}s: $*"
      return 124
    fi
    sleep 1
    waited=$((waited + 1))
  done
  wait "$pid"
}

# r2_wait_for NAME SECONDS  Waits until a process of this user with that name runs.
r2_wait_for() {
  local tries=0 limit=$(( $2 * 5 ))
  while [ "$tries" -lt "$limit" ]; do
    pgrep -x -u "$(id -u)" "$1" >/dev/null 2>&1 && return 0
    sleep 0.2
    tries=$((tries + 1))
  done
  return 1
}

w1() {
  r2_prepare
  printf '<!doctype html><title>w1</title><p>w1</p><script>new Worker(URL.createObjectURL(new Blob(["setInterval(()=>{},1000)"])));</script>\n' >"$r2_dir/w1.html"
  # The runner images ship the browsers quarantined; their first launch waits on Gatekeeper.
  prepare_browsers
  r2_bounded 30 open -g -a Safari "file://$r2_dir/w1.html" || true
  r2_bounded 30 open -g -na "Google Chrome" --args --user-data-dir="$r2_dir/chrome" --no-first-run \
    --no-default-browser-check "file://$r2_dir/w1.html" 2>/dev/null || true
  r2_wait_for Safari 20 || true
  sleep 8   # let Safari start its page and network processes
  r2_bounded 60 "$app/Contents/MacOS/zonecloak" probe-coalitions >"$data/w1-user.jsonl" 2>"$data/w1-user.err" || true
  r2_bounded 60 sudo -n "$app/Contents/MacOS/zonecloak" probe-coalitions >"$data/w1-root.jsonl" 2>"$data/w1-root.err" || true
  # launchctl's view, for up to six WebKit services (about 4 s each).
  local pid count=0
  : >"$data/w1-procinfo.txt"
  for pid in $(python3 -c '
import json, sys
for line in open(sys.argv[1]):
    try: entry = json.loads(line)
    except Exception: continue
    if entry.get("name", "").startswith("com.apple.WebKit"): print(entry["pid"])
' "$data/w1-root.jsonl" 2>/dev/null); do
    [ "$count" -ge 6 ] && break
    count=$((count + 1))
    printf 'pid %s\n' "$pid" >>"$data/w1-procinfo.txt"
    r2_bounded 20 sudo -n /bin/launchctl procinfo "$pid" >"$r2_dir/procinfo.txt" 2>&1 || true
    grep -E '^[[:space:]]*responsible (pid|path) =' "$r2_dir/procinfo.txt" >>"$data/w1-procinfo.txt" || true
  done
  r2_bounded 20 osascript -e 'tell application "Safari" to quit' >/dev/null 2>&1 || pkill -x Safari 2>/dev/null || true
  pkill -f "$r2_dir/chrome" 2>/dev/null || true

  local outcome
  outcome="$(python3 - "$data" <<'PY'
import json, os, re, sys
data = sys.argv[1]

def rows(name):
    found = []
    try:
        with open(os.path.join(data, name)) as handle:
            for line in handle:
                try: found.append(json.loads(line))
                except Exception: pass
    except Exception:
        pass
    return found

root = rows("w1-root.jsonl")
user = rows("w1-user.jsonl")
me = os.getuid()
by_pid = {r["pid"]: r for r in root}
safari = [r for r in root if r.get("name") == "Safari" and r.get("uid") == me]
procinfo = {}
current = None
try:
    for line in open(os.path.join(data, "w1-procinfo.txt")):
        m = re.match(r"pid (\d+)", line)
        if m: current = int(m.group(1)); continue
        m = re.search(r"responsible pid = (\d+)", line)
        if m and current is not None: procinfo[current] = int(m.group(1))
except Exception:
    pass

summary = {"rows": len(root), "userRows": len(user), "safari": len(safari)}
verdict, why = "INCONCLUSIVE", "Safari or its WebKit services were not seen"
if safari:
    app = safari[0]
    coalition = app.get("resource")
    tree = {app["pid"]}
    changed = True
    while changed:
        changed = False
        for r in root:
            if r.get("ppid") in tree and r["pid"] not in tree:
                tree.add(r["pid"]); changed = True
    services = [r for r in root if r.get("name", "").startswith("com.apple.WebKit") and r.get("uid") == me]
    rows_out = []
    for s in services:
        rows_out.append({"name": s.get("name"), "ppid": s.get("ppid"), "sameCoalition": s.get("resource") == coalition,
                         "responsibleIsSafari": (s.get("responsible") == app["pid"]) if s.get("responsible") is not None else None,
                         "launchctlSaysSafari": (procinfo[s["pid"]] == app["pid"]) if s["pid"] in procinfo else None})
    sharing = [r for r in root if r.get("resource") == coalition and r["pid"] not in tree
               and not r.get("name", "").startswith("com.apple.WebKit")]
    user_sees = sum(1 for r in user if r.get("resource") is not None)
    summary.update({"services": rows_out, "othersInSafarisCoalition": sorted({r.get("name", "") for r in sharing}),
                    "userSeesCoalitions": user_sees, "responsibleAvailable": any(r.get("responsible") is not None for r in root)})
    # Chrome: its helpers are children; do they share its coalition too?
    chrome = [r for r in root if r.get("name") == "Google Chrome" and r.get("uid") == me]
    if chrome:
        kids = [r for r in root if r.get("ppid") == chrome[0]["pid"]]
        summary["chromeChildrenSameCoalition"] = sum(1 for r in kids if r.get("resource") == chrome[0].get("resource"))
        summary["chromeChildren"] = len(kids)
    asked = [r for r in rows_out if r["launchctlSaysSafari"] is not None]
    if services and asked:
        agree = all(r["sameCoalition"] == r["launchctlSaysSafari"] for r in asked)
        mine = all(r["sameCoalition"] for r in rows_out if r["launchctlSaysSafari"])
        if agree and mine and not sharing:
            verdict, why = "PASS", "every WebKit service launchd holds Safari responsible for shares Safari's resource coalition, and nothing else does"
        else:
            verdict, why = "FAIL", "the resource coalition does not match whom launchd holds responsible (see w1-summary.json)"
with open(os.path.join(data, "w1-summary.json"), "w") as handle:
    json.dump(summary, handle, indent=2, sort_keys=True)
print(verdict + "\t" + why)
PY
)"
  verdict W1 "${outcome%%	*}" "${outcome#*	}" data/w1-summary.json
}

e1b() {
  local base before after system started ended rc
  if ! base="$(zs_preboot_find)"; then
    verdict E1b INCONCLUSIVE "no Preboot volume found for this system"
    return 0
  fi
  # A zone neither the runner nor its Preboot copy has: then "followed" cannot be a coincidence.
  # zs_cleanup puts the runner's own link back at the end.
  zs_touch_zone
  sudo -n /usr/sbin/systemsetup -settimezone Pacific/Auckland >"$data/e1b-set.txt" 2>&1 || true
  sleep 2
  system="$(readlink /etc/localtime)"
  before="$(sudo -n /usr/bin/readlink "$base/etc/localtime" 2>/dev/null || true)"
  started=$(date +%s)
  sudo -n /usr/sbin/diskutil apfs updatePreboot / >"$data/e1b-diskutil.txt" 2>&1 &
  local pid=$! waited=0
  while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 240 ]; do sleep 1; waited=$((waited + 1)); done
  if kill -0 "$pid" 2>/dev/null; then
    sudo -n kill "$pid" 2>/dev/null
    rc="timeout"
  else
    wait "$pid"; rc=$?
  fi
  ended=$(date +%s)
  after="$(sudo -n /usr/bin/readlink "$base/etc/localtime" 2>/dev/null || true)"
  python3 - "$data/e1b-summary.json" "$system" "$before" "$after" "$rc" "$((ended - started))" <<'PY'
import json, sys
path, system, before, after, rc, seconds = sys.argv[1:7]
def zone(link):
    return link.split("/zoneinfo/", 1)[1] if "/zoneinfo/" in link else link
json.dump({"system": zone(system), "prebootBefore": zone(before), "prebootAfter": zone(after),
           "diskutilExit": rc, "seconds": int(seconds), "followed": zone(after) == zone(system),
           "wasStale": zone(before) != zone(system)}, open(path, "w"), indent=2, sort_keys=True)
PY
  if [ "$rc" = "timeout" ] || [ "$rc" != 0 ]; then
    verdict E1b INCONCLUSIVE "diskutil apfs updatePreboot did not finish cleanly ($rc)" data/e1b-summary.json data/e1b-diskutil.txt
  elif [ "${after##*/zoneinfo/}" = "${system##*/zoneinfo/}" ]; then
    verdict E1b PASS "diskutil apfs updatePreboot brought the Preboot copy of the zone up to date ($((ended - started)) s)" data/e1b-summary.json data/e1b-diskutil.txt
  else
    verdict E1b FAIL "diskutil apfs updatePreboot ran but the Preboot copy of the zone stayed as it was" data/e1b-summary.json data/e1b-diskutil.txt
  fi
}
