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
  look_at_the_app "the app did not quit"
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
  # Recorded, not judged: the dark window as the screen shows it, next to the app's own picture.
  if window opendark --page settings --lang zh --dark >/dev/null; then
    number="$(fact "$data/ui-$id-opendark.json" window)"
    screencapture -x -o -l "$number" "$shots/open-$id-dark-captured.png" 2>/dev/null || echo "no dark screen picture"
    window open --page overview --lang en >/dev/null || return 1
  fi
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
  # Not `cli … | grep -q`: with pipefail, grep leaving at its match can end the writer with SIGPIPE.
  cli debug dump >"$data/ui-$id-show-apps.txt" 2>&1
  grep -q '^# Apps$' "$data/ui-$id-show-apps.txt" || { echo "show apps did not open the Apps page"; return 1; }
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
    apps-en)     echo "# Apps" ;;      apps-zh)     echo "# App" ;;
    zone-en)     echo "# Time Zone" ;; zone-zh)     echo "# 时区" ;;
    check-en)    echo "# Privacy Check" ;; check-zh) echo "# 隐私检查" ;;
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
  for sample in fresh frozen thawing frozenByAgent connecting off needsRestart unstable stoppedFollowing manualZone \
                direct notAccepted locationServices clientLocked loginNeedsApproval fixes migrated waitingForAdmin \
                zoneSearch checkRunning checkPassed checkFailed environmentFound manyApps longNames \
                notInstalled helperSilent sessionEnding exitNotTaken agentJobMissing checkingNow \
                dnsFollowWaiting dnsFollowInEffect dnsFollowRestored; do
    picture "$sample-zh" "$sample" --lang zh || failed=1
  done
  for sample in fresh frozen direct checkFailed environmentFound longNames notInstalled agentJobMissing dnsFollowInEffect; do
    picture "$sample-en" "$sample" --lang en || failed=1
  done
  # The dark appearance: every page once.
  for sample in configured frozen checkPassed environmentClean manualZone zoneSearch; do
    picture "$sample-zh-dark" "$sample" --lang zh --dark || failed=1
    is "$sample-zh-dark" dark true || failed=1
  done
  picture "settings-en-dark" configured --page settings --lang en --dark || failed=1
  # A question covers the page: nothing behind it can be used until it is answered.
  picture "confirm-zh" confirm --lang zh || failed=1
  picture "confirm-en-dark" confirm --lang en --dark || failed=1
  if cli debug press nav.apps >/dev/null 2>&1; then echo "a control behind an open question could be pressed"; failed=1; fi
  cli debug press confirm.cancel || failed=1
  cli debug press nav.apps || failed=1
  cli debug dump --sample confirm --lang en >"$data/ui-$id-confirm.txt" 2>&1
  grep -q '^? Restart Google Chrome?$' "$data/ui-$id-confirm.txt" || { echo "the text of the sample has no question"; failed=1; }
  # Back to the real state for whatever comes next.
  window "real-again" --page overview --lang en >/dev/null || failed=1
  return "$failed"
}

# --- About ZoneCloak (0.4.2) ---------------------------------------------------------------------

# about_window SHOT [options of `debug about`...]
# Asks the app for its About window, keeps the answer as data/ui-<build>-SHOT.json and the
# picture the app drew of the window (title bar and all) as shots/win/SHOT-<build>-frame.png.
about_window() {
  local shot="$1"; shift
  local out="$data/ui-$id-$shot.json"
  if ! cli debug about "$@" >"$out" 2>"$out.err"; then
    echo "debug about $* failed:"; cat "$out" "$out.err"
    return 1
  fi
  rm -f "$out.err"
  cat "$out"; echo
  python3 - "$out" "$shots" "$shot-$id" <<'PY'
import json, os, shutil, sys
path = (json.load(open(sys.argv[1])).get("pictures") or {}).get("frame")
if path and os.path.isfile(path):
    shutil.copy(path, os.path.join(sys.argv[2], "%s-frame.png" % sys.argv[3]))
PY
}

# about_shot SHOT [options...]  The About window, shown and drawn.
about_shot() {
  local shot="$1"; shift
  about_window "$shot" "$@" >/dev/null || { echo "$shot: the About window did not answer"; return 1; }
  is "$shot" visible true || return 1
  [ -s "$shots/$shot-$id-frame.png" ] || { echo "no picture of $shot"; return 1; }
}

# The gallery's About window: both languages, light and dark. It is a window of one size, it
# says its own name in the language asked for, and the licence it offers is the one in the bundle.
s_about() {
  local lang failed=0
  for lang in en zh; do
    about_shot "about-$lang" --lang "$lang" || failed=1
    is "about-$lang" dark false || failed=1
    about_shot "about-$lang-dark" --lang "$lang" --dark || failed=1
    is "about-$lang-dark" dark true || failed=1
  done
  is about-en title "About ZoneCloak" || failed=1
  is about-zh title "关于 ZoneCloak" || failed=1
  is about-en resizable false || failed=1
  is about-en license true || failed=1
  cli debug about --close >/dev/null 2>&1 || failed=1
  return "$failed"
}

# --- the real thing, used through the window's own controls ------------------------------------
# The app as this job runs it: unpacked, with no system helper installed (z3 installs one and
# goes through the protection itself). What the window can do without the helper is used here
# through its own controls, and judged by what the app then says and does.

# Without the system helper: nothing that needs it can be used, and the window goes on working.
# A copy that was never installed says so on the Overview, with no frozen apps and no Login Items
# to allow (field review INST-1), and on every other page: none of them waits for a helper that
# does not exist, and Settings shows nothing that only an installed copy has (review WINDOW-5).
s_scene_without_helper() {
  local said page="$data/ui-$id-page.txt"
  local not_installed="This copy of ZoneCloak is not installed"
  fresh_home || return 1
  window scene-start --page overview --lang en >/dev/null || return 1
  page_line '^~ problem: ZoneCloak Is Not Installed$' 20 || return 1
  page_has "can't change your time zone or pause apps" 10 || return 1
  if grep -q -e "Login Items" -e "are frozen" -e "Are Paused" "$page"; then
    echo "a copy that was never installed speaks of Login Items or frozen apps:"; cat "$page"; return 1
  fi
  # A released version shows the command that installs it. A -dev build has no release to name,
  # and then no text points at a command the page does not show (review WINDOW-6).
  case "$(tr -d '[:space:]' <VERSION)" in
    *-*)
      if grep -q -e "command below" -e "Copy the install command" -e "| curl" "$page"; then
        echo "a build without an install command speaks of one:"; cat "$page"; return 1
      fi ;;
    *) page_has "/install.sh | bash" || return 1 ;;
  esac
  press nav.apps || return 1
  page_has "$not_installed" 10 || return 1
  s_not_waiting_for_a_helper || return 1
  # The list of protected apps is the helper's: adding one cannot even be asked for.
  if said="$(cli debug press apps.other 2>&1)"; then
    echo "adding an app could be pressed without the system helper"; return 1
  fi
  case "$said" in
    *disabled*) echo "apps.other: $said" ;;
    *) echo "pressing apps.other: $said"; return 1 ;;
  esac
  window scene-apps >/dev/null || return 1
  press nav.zone || return 1
  page_has "# Time Zone" || return 1
  page_has "$not_installed" || return 1
  s_not_waiting_for_a_helper || return 1
  press nav.settings || return 1
  page_has "# Settings" || return 1
  page_has "$not_installed" || return 1
  s_not_waiting_for_a_helper || return 1
  # No helper that freezes, nothing to uninstall, no launchd job that starts the app again.
  if grep -q -e "freezes the protected apps" -e "uninstall.sh" -e "uninstall command" -e "Uninstalling puts back" -e "starts ZoneCloak again" \
       -e "removes ZoneCloak Helper" -e "reopens automatically" "$page"; then
    echo "the Settings of a copy that was never installed show what only an installed copy has:"; cat "$page"; return 1
  fi
  # The helper alone switches the protection: without one the switch is not there to press.
  if said="$(cli debug press settings.enabled 2>&1)"; then
    echo "the protection could be switched without the system helper"; return 1
  fi
  window scene-settings >/dev/null
}

# For s_scene_without_helper: the page just read does not tell a copy that was never installed
# to wait for the answer of a helper it does not have.
s_not_waiting_for_a_helper() {
  if grep -q -e "has not answered yet" -e "does not answer" -e "isn't responding" "$data/ui-$id-page.txt"; then
    echo "a copy that was never installed waits for a system helper that does not exist:"; cat "$data/ui-$id-page.txt"; return 1
  fi
}

# The leak test (the environment check) from its page, and its report on the clipboard. On a
# runner there is no VPN, which is what its VPN line has to say. Each line is a short title after
# its state word (Passed, Info, Warning, Issue); what passed is folded, indented, under one row.
s_scene_environment() {
  press nav.check || return 1
  # Coming to the page runs the check by itself (0.4.0); while it runs its button is dimmed.
  page_line '^ *\[(Passed|Info|Warning|Issue)\] VPN ' 30 || return 1
  # Run again by hand: the button is there and answers.
  press check.env.run || return 1
  page_line '^ *\[(Passed|Info|Warning|Issue)\] VPN ' 30 || return 1
  page_line '^ *\[Info\] System Integrity Protection ' || return 1
  window scene-environment >/dev/null || return 1
  press check.env.copy || return 1
  pbpaste >"$data/ui-$id-copied-environment.txt" 2>&1
  grep -q "leak test" "$data/ui-$id-copied-environment.txt" \
    || { echo "the report is not on the clipboard:"; head -n 5 "$data/ui-$id-copied-environment.txt"; return 1; }
  page_has "cleared after 60 seconds" || return 1
  press message.dismiss || return 1
}

# Route lookups (0.4.2) are made on the routing socket, never with a socket connected to the
# destination: that is what set off macOS's Local Network prompt. The app's hidden probe-routes
# says, for the default routes, every DNS server and the two internet addresses, which interface
# the lookup found and which one `route -n get` names; the two have to agree wherever route(8)'s
# output can be read, and are only recorded where it cannot. For the two internet addresses the
# old way's answer (a connected UDP socket) is recorded next to them.
s_routes() {
  local out="$data/ui-$id-routes.jsonl"
  cli probe-routes >"$out" 2>&1 || { echo "probe-routes failed:"; cat "$out"; return 1; }
  python3 - "$out" <<'PY'
import json, sys
entries, failed = [], False
for line in open(sys.argv[1]).read().splitlines():
    if not line.strip():
        continue
    try:
        entry = json.loads(line)
    except ValueError:
        entry = None
    if not isinstance(entry, dict) or "destination" not in entry or "lookup" not in entry:
        print("not a line of probe-routes: %s" % line)
        failed = True
        continue
    entries.append(entry)
seen = [entry["destination"] for entry in entries]
for wanted in ("default", "default6", "1.1.1.1", "2606:4700:4700::1111"):
    if wanted not in seen:
        print("no lookup for %s" % wanted)
        failed = True
for entry in entries:
    said = "%s: lookup %s, route -n get %s" % (entry["destination"], entry["lookup"], entry.get("route"))
    if "connected" in entry:
        said += ", connected socket %s" % entry["connected"]
    if entry.get("agree") is True:
        print(said + ": agree")
    elif entry.get("agree") is False:
        print(said + ": DISAGREE")
        failed = True
    else:
        print(said + ": recorded only, route -n get said: %r" % entry.get("routeOutput", ""))
sys.exit(1 if failed else 0)
PY
}

# "Quit" asks first; cancelled, nothing happens; confirmed, the app is gone.
s_scene_quit() {
  press nav.settings || return 1
  press settings.quit || return 1
  page_has "? Quit ZoneCloak?" || return 1
  press confirm.cancel || return 1
  [ -n "$(tool_pid)" ] || { echo "a question that was cancelled ended the app"; return 1; }
  page_has "# Settings" || return 1
  press settings.quit || return 1
  press confirm.ok || return 1
  local waited=0
  while [ -n "$(tool_pid)" ] && [ "$waited" -lt 40 ]; do sleep 0.5; waited=$((waited + 1)); done
  [ -z "$(tool_pid)" ] || { echo "the app is still running 20 s after its quit was confirmed"; look_at_the_app "quit from the window"; return 1; }
  # Gone by AppKit's own terminate, not by the app's last resort a few seconds later: a sheet
  # still on the window (the question's alert) makes AppKit decline to quit without a word.
  if grep -h "the process ends itself" "$home"/logs/*.log 2>/dev/null; then
    echo "the app only ended by its own last resort: AppKit declined to terminate"; return 1
  fi
}

# The app's icon as the system shows it for the bundle. Run after the window has opened, so the
# Dock with the app in it is on the picture of the screen taken then.
s_icon() {
  local icon_file icns icon_name layered=no
  # The file Info.plist names is the one that has to be there: a name that points nowhere
  # gives the app the generic icon although an icon file is in the bundle.
  icon_file="$(defaults read "$app/Contents/Info" CFBundleIconFile)" && [ -n "$icon_file" ] || { echo "Info.plist names no icon file"; return 1; }
  icns="$app/Contents/Resources/${icon_file%.icns}.icns"
  [ -s "$icns" ] || { echo "the bundle has no icon file of the name Info.plist gives: $icns"; return 1; }
  sips -s format png "$icns" --out "$ZC_RESULTS/shots/icon/icns-$id.png" >/dev/null 2>&1
  [ -s "$ZC_RESULTS/shots/icon/icns-$id.png" ] || { echo "the icon file cannot be read as a picture"; return 1; }
  # The layered icon of macOS 26 and later: Assets.car, which the system finds through
  # CFBundleIconName. ci/package.sh ships both or neither (neither when actool failed at build
  # time); one without the other is a packaging mistake. Which of the two the bundle has is a
  # verdict, not a failure: the plain .icns works everywhere, only it looks dated on 26 and later.
  [ -s "$app/Contents/Resources/Assets.car" ] && layered=yes
  icon_name="$(defaults read "$app/Contents/Info" CFBundleIconName 2>/dev/null)" || icon_name=""
  printf '%s\n' "assets_car=$layered" "icon_name=$icon_name" "icon_file=$icon_file" \
    "macos=$(sw_vers -productVersion 2>/dev/null)" >"$data/ui-$id-icon.txt"
  cat "$data/ui-$id-icon.txt"
  case "$layered:$icon_name" in
    yes:ZoneCloak) verdict "UI-layered-icon" PASS "Assets.car and CFBundleIconName ZoneCloak are in the bundle" "data/ui-$id-icon.txt" ;;
    no:) verdict "UI-layered-icon" FAIL "the bundle has the plain .icns only: actool made no Assets.car at build time" "data/ui-$id-icon.txt" ;;
    *) echo "Assets.car: $layered, CFBundleIconName: ${icon_name:-none}: the two go together"; return 1 ;;
  esac
  dock_picture
  # How the system shows the icon is drawn by the app itself with its first picture of the
  # window (shots/win/open-*-icon.png), and the Dock's own drawing is cut out of the picture of
  # the screen (shots/icon/dock-*.png). Not by the system's thumbnail tool: on a machine nobody
  # sits at it never came back (measured on macOS 15, 26 and 27: the job ran into its limit).
  ls -la "$ZC_RESULTS/shots/icon"
}

# dock_picture  Cuts the strip the Dock is in out of the picture of the screen taken while the
# window was open (shots/ui-open-ID.png, kept whole as well): the app's icon as the Dock draws
# it, for a person to look at. A seventh of the screen along the Dock's edge (bottom unless the
# Dock's settings say left or right). Says why when there is no crop; never fails the step.
# [unverified] sips -c HEIGHT WIDTH --cropOffset Y X (the offset of the crop's top left corner).
dock_picture() {
  local shot="$ZC_RESULTS/shots/ui-open-$id.png" crop="$ZC_RESULTS/shots/icon/dock-$id.png" side high wide band
  [ -s "$shot" ] || { echo "no picture of the screen with the window open: no Dock picture"; return 0; }
  side="$(defaults read com.apple.dock orientation 2>/dev/null)" || side=bottom
  high="$(sips -g pixelHeight "$shot" 2>/dev/null | awk '$1 == "pixelHeight:" { print $2 }')"
  wide="$(sips -g pixelWidth "$shot" 2>/dev/null | awk '$1 == "pixelWidth:" { print $2 }')"
  case "$high:$wide" in
    :* | *: | *[!0123456789:]*) echo "the size of $shot cannot be read: no Dock picture"; return 0 ;;
  esac
  case "$side" in
    left) band=$((wide / 7)); sips -c "$high" "$band" --cropOffset 0 0 "$shot" --out "$crop" >/dev/null 2>&1 ;;
    right) band=$((wide / 7)); sips -c "$high" "$band" --cropOffset 0 $((wide - band)) "$shot" --out "$crop" >/dev/null 2>&1 ;;
    *) band=$((high / 7)); sips -c "$band" "$wide" --cropOffset $((high - band)) 0 "$shot" --out "$crop" >/dev/null 2>&1 ;;
  esac
  if [ -s "$crop" ]; then
    echo "the Dock ($side) cut out of a ${wide}x${high} picture of the screen: $crop"
  else
    echo "sips made no crop of $shot; the whole picture is kept"
  fi
}

# --- run ---------------------------------------------------------------------------------------

has() { case " $parts " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

fresh_home || exit 1
step "ui: this machine's screen and capture tool ($id)" s_host
# First of all, whatever the parts: a window that does not come up is the answer to every
# question below, and is said once instead of being waited for forty times.
if ! step "ui: the window opens and the app gets a Dock icon ($id)" s_open; then
  look_at_the_app "the window did not open"
  broken="the window does not open"
fi
# Whether or not the window came: the bundle's icon does not depend on it, and the picture of
# the screen with the Dock in it is there by now if it is to be had at all.
step "ui: the bundle has its icon ($id)" s_icon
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
  in_time "ui: About ZoneCloak in both languages, light and dark ($id)" s_about
fi
if has scenes; then
  # Needs no window: the lookups are the command line's own.
  step "ui: route lookups agree with route -n get ($id)" s_routes
  if [ -z "$broken" ]; then
    in_time "ui: scene, the window without the system helper ($id)" s_scene_without_helper
    in_time "ui: scene, the environment check and its report ($id)" s_scene_environment
    in_time "ui: scene, quit from the window ($id)" s_scene_quit
  else
    step "ui: the scenes ($id)" not_run "$broken"
  fi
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
