#!/usr/bin/env bash
# The smallest end-to-end check of a built app: start it through LaunchServices, with and
# without a time zone in the environment, and look at what it reports about itself.
#
# Needs ZC_APP (path of ZoneCloak.app). ZC_BUILD_ID names the outputs.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
only_on_a_throwaway_machine

app="${ZC_APP:?ZC_APP is not set}"
id="${ZC_BUILD_ID:-local}"
zone="${ZC_TEST_ZONE:-Asia/Tokyo}"

# hello NAME [open options...]  Starts the app and waits for the JSON it writes.
hello() {
  local name="$1"; shift
  local out="$ZC_RESULTS/data/hello-$id-$name.json"
  rm -f "$out"
  # -n: a new instance every time, -g: do not bring it to the foreground.
  open -n -g "$app" "$@" --args hello --out "$out" || return 1
  local waited=0
  while [ ! -s "$out" ] && [ "$waited" -lt 60 ]; do sleep 0.5; waited=$((waited + 1)); done
  [ -s "$out" ] || { echo "no output after 30 s: $out"; return 1; }
  cat "$out"
}

step "hello plain ($id)" hello plain || exit 1
step "hello with zone ($id)" hello zone --env "TZ=$zone" --env "__XPC_TZ=$zone" --env ZC_HELLO=1 || exit 1

python3 - "$ZC_RESULTS/data/hello-$id-plain.json" "$ZC_RESULTS/data/hello-$id-zone.json" "$zone" "$id" <<'PY' >"$ZC_RESULTS/data/smoke-$id.json"
import json, sys

plain, zoned = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
zone, build = sys.argv[3], sys.argv[4]
summary = {
    "build": build,
    "version": zoned.get("version"),
    "os": zoned.get("os"),
    # `open --env` delivered a variable to the launched app.
    "openEnvWorks": zoned["environment"].get("ZC_HELLO") == "1",
    # The zone passed in the environment is what Foundation and libc use.
    "foundationFollowsTZ": zoned.get("foundationZone") == zone,
    "libcFollowsTZ": zoned["libc"].get("gmtoffSeconds") == zoned.get("foundationOffsetSeconds")
                     and zoned.get("foundationZone") == zone,
    # Control: without the variable the app sees the system zone.
    "controlZone": plain.get("foundationZone"),
    "controlHasNoTZ": plain["environment"].get("TZ") is None,
    "launchedByLaunchd": zoned.get("parentPid") == 1,
}
json.dump(summary, sys.stdout, indent=1, sort_keys=True)
PY
cat "$ZC_RESULTS/data/smoke-$id.json" >&2

check() { python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get(sys.argv[2]) else 1)' "$ZC_RESULTS/data/smoke-$id.json" "$1"; }
step "open --env reaches the app ($id)" check openEnvWorks
step "Foundation follows TZ ($id)" check foundationFollowsTZ
step "libc follows TZ ($id)" check libcFollowsTZ

# --- the real app -----------------------------------------------------------------------------
# Started by its own command line, with a state directory of its own, and asked a few things.
# Outside the results directory: everything in there is published.
home="${RUNNER_TEMP:-/tmp}/zc-smoke-home-$id"
rm -rf "$home" && mkdir -p "$home"
cli() { ZC_HOME="$home" ZC_LANG=en "$app/Contents/MacOS/zonecloak" "$@"; }
# cli_to FILE ARGS...  Runs a command and keeps its output as data.
cli_to() {
  local file="$1"; shift
  cli "$@" >"$file" 2>&1
  local code=$?
  cat "$file"
  return "$code"
}
app_running() { pgrep -f "$app/Contents/MacOS/zonecloak" >/dev/null 2>&1; }

step "command line: version ($id)" cli version
step "command line: usage error is exit 2 ($id)" sh -c "ZC_HOME='$home' '$app/Contents/MacOS/zonecloak' frobnicate; [ \$? -eq 2 ]"
step "the app starts on demand and answers ($id)" cli_to "$ZC_RESULTS/data/status-first-$id.txt" status
step "the app is running ($id)" app_running
step "zone ($id)" cli zone "$zone"
step "status as JSON ($id)" cli_to "$ZC_RESULTS/data/status-$id.json" status --json
step "self-check ($id)" cli_to "$ZC_RESULTS/data/doctor-$id.txt" doctor --session
step "the self-check verified everything it looked at ($id)" doctor_verified "$ZC_RESULTS/data/doctor-$id.txt"

# The same with a look at every installed browser. The runner images carry Chrome, Edge and
# Firefox still in quarantine, which would stop their first start at a dialog nobody can answer.
for browser in "/Applications/Google Chrome.app" "/Applications/Microsoft Edge.app" "/Applications/Firefox.app"; do
  [ -d "$browser" ] || continue
  sudo -n xattr -dr com.apple.quarantine "$browser" 2>/dev/null || xattr -dr com.apple.quarantine "$browser" 2>/dev/null || true
done
browsers_left() {
  local name left=""
  for name in "Google Chrome" "Microsoft Edge" firefox Safari; do
    if pgrep -x "$name" >/dev/null 2>&1; then left="$left $name;"; fi
  done
  [ -z "$left" ] || { echo "still running:$left"; return 1; }
}
# Safari cannot be given a profile of its own, so the self-check starts it the way a user does.
# Under a rule with automatic repair the engine would take that for a cold start outside the
# tool, quit it and open Safari again. "real" is a zone the self-check never tests with.
step "a rule with automatic repair for Safari ($id)" cli rule set com.apple.Safari real --auto
# The command the installer recommends, as it recommends it: both options in one run.
step "self-check with session and browsers ($id)" cli_to "$ZC_RESULTS/data/doctor-browsers-$id.txt" doctor --session --browsers
step "the self-check verified all four browsers ($id)" doctor_verified "$ZC_RESULTS/data/doctor-browsers-$id.txt" browsers
step "the same report has the session check ($id)" grep -q '^\[PASS\] session variables' "$ZC_RESULTS/data/doctor-browsers-$id.txt"
engine_left_safari_alone() {
  local acted
  acted="$(cat "$home"/logs/*.log 2>/dev/null | grep -E 'asking com\.apple\.Safari to quit|com\.apple\.Safari is still starting' || true)"
  [ -z "$acted" ] || { echo "the engine acted on the Safari the self-check started:"; echo "$acted"; return 1; }
}
step "the engine left the self-check's own Safari alone ($id)" engine_left_safari_alone
step "the rule for Safari is removed again ($id)" cli rule remove com.apple.Safari
sleep 2
screencapture -x "$ZC_RESULTS/shots/after-browsers-$id.png" 2>/dev/null || true
# The self-check asks each browser to quit and never forces one. A browser that would not quit
# may therefore stay (measured: Safari 27.0.1 now and then ignores the request), but only if the
# report says so: a browser left running in silence is a failure.
leftover_is_reported() {
  local name label failed=0
  for name in "Google Chrome" "Microsoft Edge" firefox Safari; do
    pgrep -x "$name" >/dev/null 2>&1 || continue
    case "$name" in
      "Google Chrome") label="Chrome" ;;
      "Microsoft Edge") label="Edge" ;;
      firefox) label="Firefox" ;;
      *) label="$name" ;;
    esac
    if grep -q "^\[[A-Z]*\] $label:.*instance=left-running" "$ZC_RESULTS/data/doctor-browsers-$id.txt"; then
      echo "$label is still running, and the report says that it would not quit"
    else
      echo "$label is still running, and the report does not say so"
      failed=1
    fi
  done
  return "$failed"
}
step "the self-check left no browser running without saying so ($id)" leftover_is_reported
if ! browsers_left >/dev/null; then
  # For the record: what the browser that stayed is doing, and whether it goes away by itself.
  for name in "Google Chrome" "Microsoft Edge" firefox Safari; do
    pid="$(pgrep -x "$name" | head -n 1)"
    [ -n "$pid" ] && /usr/bin/sample "$pid" 2 -file "$ZC_RESULTS/logs/browser-left-$(slug "$name")-$id.txt" >/dev/null 2>&1
  done
  waited=0
  while [ "$waited" -lt 30 ] && ! browsers_left >/dev/null; do sleep 1; waited=$((waited + 1)); done
  printf 'after %s more seconds: %s\n' "$waited" "$(browsers_left 2>&1 || true)" >"$ZC_RESULTS/data/browsers-left-$id.txt"
  cat "$ZC_RESULTS/data/browsers-left-$id.txt" >&2
  # The steps that follow start from browsers that are not running; this is the test's own tidying.
  for name in "Google Chrome" "Microsoft Edge" firefox Safari; do pkill -x "$name" 2>/dev/null; done
  sleep 2
fi
step "the self-check left no files behind ($id)" sh -c "ls -A '$home/canary'; [ -z \"\$(ls -A '$home/canary')\" ]"
for name in "Google Chrome" "Microsoft Edge" firefox Safari; do pkill -x "$name" 2>/dev/null || true; done
# The menu, for a look at it: opened by the app itself, captured, closed again.
cli debug show-menu --hold 5 >/dev/null 2>&1 &
sleep 2.5
screencapture -x "$ZC_RESULTS/shots/menu-$id.png" 2>/dev/null || true
wait
step "quit ($id)" cli quit
sleep 1
step "the app is gone ($id)" sh -c "! pgrep -f '$app/Contents/MacOS/zonecloak' >/dev/null 2>&1"
cp "$home"/logs/*.log "$ZC_RESULTS/logs/" 2>/dev/null || true
# For the uninstaller: what running the app and its canary leaves outside the state directory.
{
  find "$HOME/Library" -maxdepth 4 \( -iname '*zonecloak*' -o -iname '*zcprobe*' \) 2>/dev/null | sed "s|^$HOME|~|" | sort
  echo "--- preference domains"
  defaults domains 2>/dev/null | tr ',' '\n' | grep -i -e zonecloak -e zcprobe || true
} >"$ZC_RESULTS/data/library-traces-$id.txt" 2>&1
for file in config.json state.json manifest.json; do
  [ -f "$home/$file" ] && cp "$home/$file" "$ZC_RESULTS/data/$id-$file"
done
[ "$ZC_FAILED" -eq 0 ]
