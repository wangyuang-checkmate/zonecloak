#!/usr/bin/env bash
# The main window, checked on a machine nobody sits at. The app is asked through its own command
# line to show its window, to say what is on the screen and to draw the window into a picture;
# controls are "pressed" by their identifiers, which goes the way a click goes. The pictures
# are published for a person to look at; what the script itself judges is said in words.
#
# Needs ZC_APP (path of ZoneCloak.app). ZC_BUILD_ID names the outputs.
# ci/plan.json may narrow the parts down: "ui": ["shell"], ["gallery"], ["scenes"] or any two;
# all three by default.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
cd "$ZC_ROOT" || exit 1
only_on_a_throwaway_machine

app="${ZC_APP:?ZC_APP is not set}"
id="${ZC_BUILD_ID:-local}"
data="$ZC_RESULTS/data"
tool="$app/Contents/MacOS/zonecloak"
# Outside the results directory: everything in there is published.
work="${RUNNER_TEMP:-/tmp}/zc-ui-$id"
home="$work/home"
# Pictures of the window are kept at the size they were drawn in (ci/report.sh shrinks the rest).
shots="$ZC_RESULTS/shots/win"
mkdir -p "$shots" "$ZC_RESULTS/shots/icon"
parts="$(python3 -c 'import json; print(" ".join(json.load(open("ci/plan.json")).get("ui", ["shell", "gallery", "scenes"])))')"

# The fixture of the scenes: an app of its own, under a name of its own, so that the fixture
# the end-to-end run builds in the same job is another app as far as the system is concerned.
scene_dir="${RUNNER_TEMP:-/tmp}/zc-ui-fixture-$id"
fixture="$scene_dir/ZCWindowFixture.app"
fixture_id="test.zcfixture.Window"
fixture_exe="zcwinfixture"
fixture_name="ZCWindowFixture"
report="$scene_dir/fixture-report.json"
# shellcheck source=ci/fixturelib.sh
. "$ZC_ROOT/ci/fixturelib.sh"

cli() { ZC_HOME="$home" ZC_LANG=en "$tool" "$@"; }

# The app has no arguments; its command line client always has some.
tool_pids() { pgrep -f "$tool\$" | tr '\n' ' ' | sed 's/ *$//'; }
tool_pid() { pgrep -f "$tool\$" | head -n 1; }

stop_tool() {
  cli quit >/dev/null 2>&1
  local waited=0
  while [ -n "$(tool_pid)" ] && [ "$waited" -lt 60 ]; do sleep 0.5; waited=$((waited + 1)); done
  [ -z "$(tool_pid)" ] && return 0
  echo "the app did not quit within 30 s; killing it"
  kill -9 "$(tool_pid)" 2>/dev/null
  sleep 1
  return 1
}

fresh_home() {
  stop_tool
  # What the app wrote about itself so far is kept: the directory it is in goes.
  cat "$home"/logs/*.log >>"$ZC_RESULTS/logs/ui-app-$id.txt" 2>/dev/null || true
  rm -rf "$work"
  ( umask 077; mkdir -p "$home" ) || return 1
}

# press ID  What a click on that control does.
press() { cli debug press "$1" || { echo "pressing $1 failed"; return 1; }; }

# page_has TEXT [SECONDS]   The page that is showing has TEXT somewhere in it.
# page_line REGEX [SECONDS] The page that is showing has a line that matches.
page_has() { page_shows -F "$1" "${2:-8}"; }
page_line() { page_shows -E "$1" "${2:-8}"; }
page_shows() {
  local deadline=$(( SECONDS + $3 ))
  while :; do
    cli debug dump >"$data/ui-$id-page.txt" 2>&1
    grep -q "$1" -- "$2" "$data/ui-$id-page.txt" && return 0
    [ "$SECONDS" -lt "$deadline" ] || break
    sleep 0.5
  done
  echo "the page does not show: $2"
  cat "$data/ui-$id-page.txt"
  return 1
}

# status_is FIELD VALUE  One field of the JSON status (Python's spelling of true and false).
status_is() {
  local got
  got="$(cli status --json | python3 -c 'import json, sys; print(json.load(sys.stdin).get(sys.argv[1]))' "$1")"
  [ "$got" = "$2" ] || { echo "$1 is $got, expected $2"; return 1; }
}

# rule_is APP FIELD VALUE  What the settings on disk say about the rule of an app ("none" without one).
rule_is() {
  local got
  got="$(python3 - "$home/config.json" "$1" "$2" <<'PY'
import json, sys
try:
    rule = json.load(open(sys.argv[1])).get("rules", {}).get(sys.argv[2])
except (OSError, ValueError):
    rule = None
print("none" if rule is None else json.dumps(rule.get(sys.argv[3]), sort_keys=True))
PY
)"
  [ "$got" = "$3" ] || { echo "the rule of $1 has $2 = $got, expected $3"; return 1; }
}

# look_at_the_app TITLE  For whoever has to explain a failure without seeing the machine: what
# the app is doing right now (a sample of its stacks, at most a few of them per run), whether
# it has left a crash report, and the end of its own log.
sampled=0
look_at_the_app() {
  local pid
  {
    echo "=== $1 ($(date -u +%H:%M:%S))"
    echo "--- processes"
    # shellcheck disable=SC2009  # the start time and the state are wanted, which pgrep does not print
    ps -axo pid,ppid,stat,lstart,command | grep "[Z]oneCloak.app/Contents/" || echo "(none)"
    echo "--- crash reports so far"
    find "$HOME/Library/Logs/DiagnosticReports" -maxdepth 1 \( -iname 'zonecloak*' -o -iname 'zcprobe*' \) 2>/dev/null || true
    echo "--- the app's log, last lines"
    cat "$home"/logs/*.log 2>/dev/null | tail -n 25
    echo
  } >>"$ZC_RESULTS/logs/ui-look-$id.txt" 2>&1
  pid="$(tool_pid)"
  if [ -n "$pid" ] && [ "$sampled" -lt 3 ]; then
    sampled=$((sampled + 1))
    /usr/bin/sample "$pid" 2 -file "$ZC_RESULTS/logs/ui-sample-$sampled-$id.txt" >/dev/null 2>&1 || true
  fi
  cp "$HOME"/Library/Logs/DiagnosticReports/zonecloak* "$ZC_RESULTS/logs/" 2>/dev/null || true
  return 0
}

# in_time NAME FUNCTION  One step, unless the run is out of time or the window has already
# shown that it does not work: every step after that would only wait for an app that does not
# answer, and a job that runs into its limit publishes nothing. What is not run has not passed.
budget="${ZC_UI_BUDGET:-720}"
broken=""
in_time() {
  if [ -n "$broken" ]; then
    step "$1" not_run "$broken"
  elif [ "$SECONDS" -ge "$budget" ]; then
    step "$1" not_run "out of time after $SECONDS s (limit $budget s)"
  else
    step "$1" "$2"
  fi
}

# fact FILE KEY  One value of what `debug window` answered: a word, a number, or JSON for a list.
fact() {
  python3 - "$1" "$2" <<'PY'
import json, sys
try:
    value = json.load(open(sys.argv[1])).get(sys.argv[2])
except (OSError, ValueError):
    print("unreadable"); sys.exit(0)
if isinstance(value, bool):
    print("true" if value else "false")
elif isinstance(value, (list, dict)):
    print(json.dumps(value, sort_keys=True))
elif value is None:
    print("absent")
else:
    print(value)
PY
}

# window NAME [options of `debug window`...]
# Asks the app for its window, keeps the answer as data/ui-<build>-NAME.json and the picture the
# app drew of its window as shots/win/NAME-<build>-frame.png. The picture of the content alone
# is kept for the first window only ("open"): it is the same page without the title bar, and
# every picture stays in the results branch for good.
window() {
  local name="$1"; shift
  local file="$data/ui-$id-$name.json"
  if ! cli debug window "$@" >"$file" 2>"$file.err"; then
    echo "debug window $* failed:"; cat "$file" "$file.err"
    look_at_the_app "debug window $* ($name)"
    return 1
  fi
  rm -f "$file.err"
  cat "$file"; echo
  python3 - "$file" "$shots" "$name-$id" "$name" <<'PY'
import json, os, shutil, sys
facts = json.load(open(sys.argv[1]))
for kind, path in sorted((facts.get("pictures") or {}).items()):
    if kind == "content" and sys.argv[4] != "open":
        continue
    if os.path.isfile(path):
        shutil.copy(path, os.path.join(sys.argv[2], "%s-%s.png" % (sys.argv[3], kind)))
PY
}

# is NAME KEY VALUE  The answer kept under NAME says VALUE for KEY.
is() {
  local got
  got="$(fact "$data/ui-$id-$1.json" "$2")"
  [ "$got" = "$3" ] || { echo "$2 is $got, expected $3 ($1)"; return 1; }
  echo "$2: $got"
}

# window_is open|closed [SECONDS]  Whether the window is on the screen, asked in a way that
# neither brings it there nor changes what it shows: pressing a control that does not exist is
# refused for one reason while the window is open and for another while it is not.
window_is() {
  local want="$1" deadline=$(( SECONDS + ${2:-6} )) said="" now=""
  while :; do
    said="$(cli debug press probe.none 2>&1)"
    case "$said" in
      *"no control"*) now=open ;;
      *"not open"*) now=closed ;;
      *) now="unknown" ;;
    esac
    [ "$now" = "$want" ] && { echo "the window is $now"; return 0; }
    [ "$SECONDS" -lt "$deadline" ] || break
    sleep 0.5
  done
  echo "the window is $now, expected $want after ${2:-6} s: $said"
  return 1
}

one_instance() {
  local pids
  pids="$(tool_pids)"
  case "$pids" in
    ""|*" "*) echo "expected one instance of the app, found: ${pids:-none}"; return 1 ;;
  esac
  echo "one instance: $pids"
}

# --- how the window behaves as a window ----------------------------------------------------------

s_host() {
  # For whoever reads the results: what this machine's screen is, and what the capture tool offers.
  system_profiler SPDisplaysDataType 2>/dev/null | grep -E 'Resolution|UI Looks like|Retina|Display Type' || true
  screencapture -h 2>&1 | head -n 40 || true
}

s_open() {
  window open --page overview --lang en || return 1
  is open visible true || return 1
  is open policy regular || return 1
  is open page overview || return 1
  screencapture -x "$ZC_RESULTS/shots/ui-open-$id.png" 2>/dev/null || true
  # Recorded, not judged: whether the system made it the active app.
  echo "active: $(fact "$data/ui-$id-open.json" active), frontmost: $(fact "$data/ui-$id-open.json" frontmost)"
  echo "screen: $(fact "$data/ui-$id-open.json" screen) at scale $(fact "$data/ui-$id-open.json" screenScale)"
  lsappinfo list 2>/dev/null | grep -B6 -A6 "pid = $(tool_pid) " >"$data/ui-$id-lsappinfo-open.txt" 2>&1 || true
}

# Two ways to get a picture of the window; which of them works here is what is asked.
s_pictures() {
  local number content frame
  number="$(fact "$data/ui-$id-open.json" window)"
  content="$shots/open-$id-content.png"
  frame="$shots/open-$id-frame.png"
  if [ -s "$content" ] && [ -s "$frame" ]; then
    verdict "UI-own-picture" PASS "the app drew its window into a picture (macOS $(sw_vers -productVersion 2>/dev/null))"
  else
    verdict "UI-own-picture" FAIL "the app wrote no picture of its window"
  fi
  if screencapture -x -o -l "$number" "$shots/open-$id-captured.png" 2>"$data/ui-$id-capture.err" && [ -s "$shots/open-$id-captured.png" ]; then
    verdict "UI-window-capture" PASS "screencapture -l took a picture of window $number"
  else
    verdict "UI-window-capture" FAIL "screencapture -l gave nothing for window $number: $(head -c 200 "$data/ui-$id-capture.err" 2>/dev/null)"
  fi
  [ -s "$content" ] || [ -s "$shots/open-$id-captured.png" ] || { echo "no picture of the window either way"; return 1; }
}

s_press() {
  expect_press() { cli debug press "$1" || { echo "pressing $1 failed"; return 1; }; }
  expect_press nav.apps || return 1
  cli debug dump >"$data/ui-$id-dump-apps.txt" 2>&1 || { cat "$data/ui-$id-dump-apps.txt"; return 1; }
  grep -q '^# Apps$' "$data/ui-$id-dump-apps.txt" || { echo "after pressing nav.apps the page is not Apps:"; cat "$data/ui-$id-dump-apps.txt"; return 1; }
  if cli debug press no.such.control >"$data/ui-$id-press-missing.txt" 2>&1; then
    echo "pressing a control that does not exist succeeded"; return 1
  fi
  cat "$data/ui-$id-press-missing.txt"
  expect_press nav.overview
}

s_close() {
  window closed --close || return 1
  is closed visible false || return 1
  is closed policy accessory || return 1
  screencapture -x "$ZC_RESULTS/shots/ui-closed-$id.png" 2>/dev/null || true
  [ -n "$(tool_pid)" ] || { echo "the app ended when its window was closed"; return 1; }
  lsappinfo list 2>/dev/null | grep -B6 -A6 "pid = $(tool_pid) " >"$data/ui-$id-lsappinfo-closed.txt" 2>&1 || true
}

# Opening the app while it runs, the way the Finder, the Dock and Launchpad do.
s_reopen() {
  window_is closed 2 || return 1
  open "$app" || return 1
  window_is open 8 || return 1
  one_instance
}

# A second process of the app (another copy, or `open -n`): it must not stay, and the instance
# that runs shows its window.
s_second() {
  cli debug window --close >/dev/null 2>&1
  window_is closed 4 || return 1
  open -n "$app" --env "ZC_HOME=$home" || return 1
  window_is open 10 || return 1
  sleep 2
  one_instance
}

# Started by a person, with nothing running: the window comes by itself.
s_started_by_hand() {
  # A window that has only just come up still has its mark on disk; the quit below takes it
  # away as well, and this does not depend on it.
  local settled=0
  while [ -e "$home/window-opening" ] && [ "$settled" -lt 20 ]; do sleep 0.25; settled=$((settled + 1)); done
  stop_tool || return 1
  open "$app" --env "ZC_HOME=$home" --env ZC_LANG=en || return 1
  local waited=0
  while [ -z "$(tool_pid)" ] && [ "$waited" -lt 30 ]; do sleep 0.5; waited=$((waited + 1)); done
  [ -n "$(tool_pid)" ] || { echo "the app did not start"; return 1; }
  window_is open 12 || return 1
  grep -h 'window at start' "$home"/logs/*.log | tail -n 2
}

# Started by the command line to answer a command: no window.
s_started_for_a_command() {
  stop_tool || return 1
  cli status >/dev/null || { echo "status failed"; return 1; }
  window_is closed 3 || return 1
  grep -h 'window at start' "$home"/logs/*.log | tail -n 1
  # And when the command is "show", the window is what it starts for.
  stop_tool || return 1
  cli show apps || { echo "show failed"; return 1; }
  window_is open 8 || return 1
  cli debug dump | grep -q '^# Apps$' || { echo "show apps did not open the Apps page"; return 1; }
}

s_menu() {
  cli debug window --close >/dev/null 2>&1
  cli debug show-menu --hold 4 >/dev/null 2>&1 &
  sleep 2
  screencapture -x "$ZC_RESULTS/shots/ui-menu-$id.png" 2>/dev/null || true
  wait
  cli status | head -n 3
}

# --- every page, to look at --------------------------------------------------------------------

# picture NAME SAMPLE [options...]  One made-up state of the tool, shown and drawn.
picture() {
  local name="$1" sample="$2"; shift 2
  # After a window that did not answer, the pictures that follow are not waited for one by one.
  [ -z "$gallery_broken" ] || { echo "$name: not taken ($gallery_broken)"; return 1; }
  window "$name" --sample "$sample" "$@" >/dev/null || { gallery_broken="the window stopped answering at $name"; echo "$name: the window did not answer"; return 1; }
  is "$name" visible true || return 1
  [ -s "$shots/$name-$id-frame.png" ] || { echo "no picture of $name"; return 1; }
}

# heading PAGE LANGUAGE  What the page is called in that language: the line the text of the
# page has under its list of pages.
heading() {
  case "$1-$2" in
    overview-en) echo "# Overview" ;;  overview-zh) echo "# 概览" ;;
    apps-en)     echo "# Apps" ;;      apps-zh)     echo "# 应用" ;;
    zone-en)     echo "# Time Zone" ;; zone-zh)     echo "# 时区" ;;
    check-en)    echo "# Self-check" ;; check-zh)   echo "# 自检" ;;
    settings-en) echo "# Settings" ;;  settings-zh) echo "# 设置" ;;
  esac
}

gallery_broken=""
s_gallery() {
  local page lang sample failed=0
  # A tool that is in use, on every page, in both languages. Each picture is of the page and
  # the language it is named after: an app that showed one page forty times would have its
  # forty pictures all the same.
  for page in overview apps zone check settings; do
    for lang in en zh; do
      picture "configured-$page-$lang" configured --page "$page" --lang "$lang" || { failed=1; continue; }
      is "configured-$page-$lang" page "$page" || failed=1
      # The text of the page that is showing: its second line is what the page is called.
      cli debug dump >"$data/ui-$id-page.txt" 2>&1
      [ "$(sed -n 2p "$data/ui-$id-page.txt")" = "$(heading "$page" "$lang")" ] \
        || { echo "configured-$page-$lang does not show the page '$page' in '$lang'"; head -n 3 "$data/ui-$id-page.txt"; failed=1; }
    done
  done
  # The states that make a page look different, each on the page it is about.
  for sample in fresh needsRestart waitingQuit paused question zoneSearch pickingZone checkRunning checkPassed checkFailed \
                environmentRunning environmentFound loginNeedsApproval off notices manyApps longNames; do
    picture "$sample-zh" "$sample" --lang zh || failed=1
  done
  for sample in fresh needsRestart checkFailed environmentFound longNames; do
    picture "$sample-en" "$sample" --lang en || failed=1
  done
  # The dark appearance: every page once.
  for sample in configured needsRestart checkPassed environmentClean paused zoneSearch; do
    picture "$sample-zh-dark" "$sample" --lang zh --dark || failed=1
    is "$sample-zh-dark" dark true || failed=1
  done
  picture "settings-en-dark" loginNeedsApproval --lang en --dark || failed=1
  # A question covers the page: nothing behind it can be used until it is answered.
  picture "confirm-zh" confirm --lang zh || failed=1
  picture "confirm-en-dark" confirm --lang en --dark || failed=1
  if cli debug press nav.apps >/dev/null 2>&1; then echo "a control behind an open question could be pressed"; failed=1; fi
  cli debug press confirm.cancel || failed=1
  cli debug press nav.apps || failed=1
  cli debug dump --sample confirm --lang en | grep -q '^? Restart Google Chrome?$' || { echo "the text of the sample has no question"; failed=1; }
  # Back to the real state for whatever comes next.
  window "real-again" --page overview --lang en >/dev/null || failed=1
  return "$failed"
}

# --- the real thing, used through the window's own controls ------------------------------------
# Every change below is made by pressing a control of the window, and judged by what the tool
# then does: its status, its settings on disk, and the zone the fixture reads.

s_scene_fixture() {
  rm -rf "$scene_dir"
  mkdir -p "$scene_dir" || return 1
  build_fixture
}

# A tool nobody has set up yet: the first steps lead to the zone page, and one click chooses.
s_scene_first_steps() {
  fresh_home || return 1
  window scene-fresh --page overview --lang en >/dev/null || return 1
  page_has "## Getting started" || return 1
  page_has "[To do] Choose the target zone" || return 1
  press overview.steps.zone.go || return 1
  page_has "# Time Zone" || return 1
  press zone.pick.Asia:Tokyo || return 1
  status_is activeZone Asia/Tokyo || return 1
  page_line '^\(•\) Tokyo ' || return 1
  page_line '^= ' || return 1                     # what the tool answered is shown
  press message.dismiss || return 1
  press nav.overview || return 1
  page_has "[Done] Choose the target zone" || return 1
  window scene-zone-chosen >/dev/null
}

# An app from the list of installed ones: added with one click, its rule changed in its row,
# removed with another click.
s_scene_rules() {
  local safari=com.apple.Safari
  press nav.apps || return 1
  page_has "No managed apps yet." || return 1
  # The apps on this Mac are read in the background; the list fills in when that is done.
  page_has "Safari" 20 || return 1
  press "apps.add.$safari.add" || return 1
  rule_is "$safari" enforce '"ask"' || return 1
  page_has "Follow the target zone (Asia/Tokyo)" || return 1
  window scene-rule >/dev/null || return 1
  press "apps.row.$safari.enforce.auto" || return 1
  rule_is "$safari" enforce '"auto"' || return 1
  press "apps.row.$safari.mode.real" || return 1
  rule_is "$safari" enforce '"auto"' || { echo "changing the zone of a rule changed its other half"; return 1; }
  page_has "<Keep the real zone" || return 1
  # The zone one app is fixed to is chosen on the zone page, and the window comes back.
  press "apps.row.$safari.mode.other" || return 1
  page_has "Choosing the zone Safari always uses" || return 1
  press zone.pick.Europe:Berlin || return 1
  page_has "# Apps" || return 1
  page_has "<Always Europe/Berlin" || return 1
  status_is activeZone Asia/Tokyo || { echo "choosing a zone for one app changed the target zone"; return 1; }
  press "apps.row.$safari.remove" || return 1
  rule_is "$safari" enforce none || return 1
  page_has "No managed apps yet."
}

# An app that was started outside the tool: the window says that it needs a restart, asks
# before it restarts it, and after the restart the app reads the target zone.
s_scene_restart() {
  cli rule set "$fixture_id" follow --ask || return 1
  stop_fixture
  cold_start || return 1
  fixture_sees "" 20 || return 1
  press nav.overview || return 1
  page_has "needs a restart" 15 || return 1
  window scene-needs-restart >/dev/null || return 1
  press "overview.attention.$fixture_id.restart" || return 1
  page_line '^\? Restart ' || return 1
  window scene-question >/dev/null || return 1
  # Asked, not done: the app is untouched until the question is answered.
  fixture_sees "" 3 || return 1
  # And "cancel" leaves it at that.
  press confirm.cancel || return 1
  fixture_sees "" 3 || return 1
  press "overview.attention.$fixture_id.restart" || return 1
  press confirm.ok || return 1
  fixture_sees Asia/Tokyo 30 || return 1
  page_line '^= ' 20 || return 1
  window scene-restarted >/dev/null || return 1
  if cli debug dump | grep -q "needs a restart"; then echo "the page still says that it needs a restart"; return 1; fi
}

s_scene_switch() {
  press nav.overview || return 1
  press overview.enabled || return 1
  status_is enabled False || return 1
  page_has "(off) Protection is off" || return 1
  # While it is off the page of the apps says so, and has the switch as well.
  press nav.apps || return 1
  page_has "Protection is off: apps started now use the real zone" || return 1
  press apps.protection.on || return 1
  status_is enabled True || return 1
  press nav.overview || return 1
  page_has "(on) Protection is on"
}

# The self-check from its page, and its report on the clipboard.
s_scene_check() {
  press nav.check || return 1
  press check.run || return 1
  # The check can be over before the page is first looked at (seen on macOS 27.0.1).
  page_has "Checking" 10 || page_has "## Result" 1 || return 1
  window scene-check-running >/dev/null || return 1
  page_has "## Result" 180 || return 1
  page_has "The core mechanism works on this Mac." || return 1
  window scene-check-done >/dev/null || return 1
  press check.copy || return 1
  pbpaste >"$data/ui-$id-copied-report.txt" 2>&1
  grep -q "self-check" "$data/ui-$id-copied-report.txt" || { echo "the report is not on the clipboard:"; head -n 5 "$data/ui-$id-copied-report.txt"; return 1; }
  doctor_verified "$data/ui-$id-copied-report.txt"
}

# The environment check from its page, and its report on the clipboard. On a runner there is
# no VPN, which is what the first line has to say.
s_scene_environment() {
  press nav.check || return 1
  press check.env.run || return 1
  page_line '^\[(OK|Note|Look|Problem)\] VPN: ' 30 || return 1
  page_line '^\[Note\] System Integrity Protection: ' || return 1
  window scene-environment >/dev/null || return 1
  press check.env.copy || return 1
  pbpaste >"$data/ui-$id-copied-environment.txt" 2>&1
  grep -q "environment check" "$data/ui-$id-copied-environment.txt" \
    || { echo "the report is not on the clipboard:"; head -n 5 "$data/ui-$id-copied-environment.txt"; return 1; }
  page_has "cleared after 60 seconds" || return 1
  press message.dismiss || return 1
}

# "Restore everything" asks first and then switches the tool off; "Quit" asks first and then
# the app is gone.
s_scene_restore_and_quit() {
  press nav.settings || return 1
  press settings.restore || return 1
  page_has "? Restore everything?" || return 1
  press confirm.cancel || return 1
  status_is enabled True || { echo "a question that was cancelled changed something"; return 1; }
  press settings.restore || return 1
  press confirm.ok || return 1
  status_is enabled False || return 1
  page_line '^= ' 10 || return 1
  window scene-restored >/dev/null || return 1
  press message.dismiss || return 1
  press settings.quit || return 1
  page_has "? Quit ZoneCloak?" || return 1
  press confirm.ok || return 1
  local waited=0
  while [ -n "$(tool_pid)" ] && [ "$waited" -lt 40 ]; do sleep 0.5; waited=$((waited + 1)); done
  [ -z "$(tool_pid)" ] || { echo "the app is still running 20 s after its quit was confirmed"; return 1; }
}

# The app's icon as the system shows it for the bundle.
s_icon() {
  local name icns
  # The file Info.plist names is the one that has to be there: a name that points nowhere
  # gives the app the generic icon although an icon file is in the bundle.
  name="$(defaults read "$app/Contents/Info" CFBundleIconFile)" && [ -n "$name" ] || { echo "Info.plist names no icon file"; return 1; }
  icns="$app/Contents/Resources/${name%.icns}.icns"
  [ -s "$icns" ] || { echo "the bundle has no icon file of the name Info.plist gives: $icns"; return 1; }
  sips -s format png "$icns" --out "$ZC_RESULTS/shots/icon/icns-$id.png" >/dev/null 2>&1
  [ -s "$ZC_RESULTS/shots/icon/icns-$id.png" ] || { echo "the icon file cannot be read as a picture"; return 1; }
  # How the system shows the icon is drawn by the app itself with its first picture of the
  # window (shots/win/open-*-icon.png). Not by the system's thumbnail tool: on a machine nobody
  # sits at it never came back (measured on macOS 15, 26 and 27: the job ran into its limit).
  ls -la "$ZC_RESULTS/shots/icon"
}

# --- run ---------------------------------------------------------------------------------------

has() { case " $parts " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

fresh_home || exit 1
step "ui: this machine's screen and capture tool ($id)" s_host
step "ui: the bundle has its icon ($id)" s_icon
# First of all, whatever the parts: a window that does not come up is the answer to every
# question below, and is said once instead of being waited for forty times.
if ! step "ui: the window opens and the app gets a Dock icon ($id)" s_open; then
  look_at_the_app "the window did not open"
  broken="the window does not open"
fi
if has shell; then
  in_time "ui: a picture of the window can be had ($id)" s_pictures
  in_time "ui: controls are pressed by name ($id)" s_press
  in_time "ui: closing the window leaves the app in the menu bar ($id)" s_close
  in_time "ui: opening the app again shows the window ($id)" s_reopen
  in_time "ui: a second process hands over and leaves ($id)" s_second
  in_time "ui: started by hand, the window comes ($id)" s_started_by_hand
  in_time "ui: started for a command, it does not ($id)" s_started_for_a_command
  in_time "ui: the menu-bar item ($id)" s_menu
fi
if has gallery; then
  in_time "ui: every page in both languages ($id)" s_gallery
fi
if has scenes; then
  if [ -z "$broken" ] && step "ui: the fixture of the scenes ($id)" s_scene_fixture; then
    in_time "ui: scene, the first steps and the zone ($id)" s_scene_first_steps
    in_time "ui: scene, a rule added, changed and removed ($id)" s_scene_rules
    in_time "ui: scene, an app is restarted from the window ($id)" s_scene_restart
    in_time "ui: scene, the switch ($id)" s_scene_switch
    in_time "ui: scene, the self-check and its report ($id)" s_scene_check
    in_time "ui: scene, the environment check and its report ($id)" s_scene_environment
    in_time "ui: scene, restore everything, then quit ($id)" s_scene_restore_and_quit
  elif [ -n "$broken" ]; then
    step "ui: the scenes ($id)" not_run "$broken"
  fi
  stop_fixture
  rm -rf "$scene_dir"
fi
cli debug window --close >/dev/null 2>&1
step "ui: the app quits when asked ($id)" stop_tool
step "ui: no crash reports ($id)" no_crash_reports
# Under a name of its own: the app's log is named after the day, and other steps of the same
# job publish theirs next to it.
cat "$home"/logs/*.log >>"$ZC_RESULTS/logs/ui-app-$id.txt" 2>/dev/null || true
# For the uninstaller: what showing a window leaves outside the state directory.
{
  find "$HOME/Library" -maxdepth 4 \( -iname '*zonecloak*' -o -iname '*zcprobe*' \) 2>/dev/null | sed "s|^$HOME|~|" | sort
  echo "--- preference domains"
  defaults domains 2>/dev/null | tr ',' '\n' | grep -i -e zonecloak -e zcprobe || true
  echo "--- the app's preferences"
  defaults read app.zonecloak.ZoneCloak 2>&1 | head -n 40 || true
} >"$data/ui-library-traces-$id.txt" 2>&1
[ "$ZC_FAILED" -eq 0 ]
