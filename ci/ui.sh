#!/usr/bin/env bash
# The main window, checked on a machine nobody sits at. The app is asked through its own command
# line to show its window, to say what is on the screen and to draw the window into a picture;
# controls are "pressed" by their identifiers, which goes the way a click goes. The pictures
# are published for a person to look at; what the script itself judges is said in words.
#
# Needs ZC_APP (path of ZoneCloak.app). ZC_BUILD_ID names the outputs.
# ci/plan.json may narrow the parts down: "ui": ["shell"], ["gallery"] or both (the default).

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
parts="$(python3 -c 'import json; print(" ".join(json.load(open("ci/plan.json")).get("ui", ["shell", "gallery"])))')"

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
  rm -rf "$work"
  ( umask 077; mkdir -p "$home" ) || return 1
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
# Asks the app for its window, keeps the answer as data/ui-<build>-NAME.json and the pictures
# the app drew of itself as shots/win/NAME-<build>-content.png and -frame.png.
window() {
  local name="$1"; shift
  local file="$data/ui-$id-$name.json"
  if ! cli debug window "$@" >"$file" 2>"$file.err"; then
    echo "debug window $* failed:"; cat "$file" "$file.err"
    return 1
  fi
  rm -f "$file.err"
  cat "$file"; echo
  python3 - "$file" "$shots" "$name-$id" <<'PY'
import json, os, shutil, sys
facts = json.load(open(sys.argv[1]))
for kind, path in sorted((facts.get("pictures") or {}).items()):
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
  window "$name" --sample "$sample" "$@" >/dev/null || { echo "$name: the window did not answer"; return 1; }
  is "$name" visible true || return 1
  [ -s "$shots/$name-$id-content.png" ] || { echo "no picture of $name"; return 1; }
}

s_gallery() {
  local page lang sample failed=0
  # A tool that is in use, on every page, in both languages.
  for page in overview apps zone check settings; do
    for lang in en zh; do
      picture "configured-$page-$lang" configured --page "$page" --lang "$lang" || failed=1
    done
  done
  # The states that make a page look different, each on the page it is about.
  for sample in fresh needsRestart waitingQuit paused question zoneSearch pickingZone checkRunning checkPassed checkFailed \
                loginNeedsApproval off notices manyApps longNames; do
    picture "$sample-zh" "$sample" --lang zh || failed=1
  done
  for sample in fresh needsRestart checkFailed longNames; do
    picture "$sample-en" "$sample" --lang en || failed=1
  done
  # The dark appearance.
  for sample in configured needsRestart checkPassed paused; do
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

# The app's icon as the system shows it for the bundle.
s_icon() {
  local icns="$app/Contents/Resources/ZoneCloak.icns"
  [ -s "$icns" ] || { echo "the bundle has no icon file"; return 1; }
  defaults read "$app/Contents/Info" CFBundleIconFile || { echo "Info.plist names no icon file"; return 1; }
  sips -s format png "$icns" --out "$ZC_RESULTS/shots/icon/icns-$id.png" >/dev/null 2>&1 || true
  qlmanage -t -s 256 -o "$work" "$app" >/dev/null 2>&1 || true
  [ -f "$work/ZoneCloak.app.png" ] && cp "$work/ZoneCloak.app.png" "$ZC_RESULTS/shots/icon/quicklook-$id.png"
  ls -la "$ZC_RESULTS/shots/icon"
}

# --- run ---------------------------------------------------------------------------------------

has() { case " $parts " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

fresh_home || exit 1
step "ui: this machine's screen and capture tool ($id)" s_host
step "ui: the bundle has its icon ($id)" s_icon
if has shell; then
  step "ui: the window opens and the app gets a Dock icon ($id)" s_open
  step "ui: a picture of the window can be had ($id)" s_pictures
  step "ui: controls are pressed by name ($id)" s_press
  step "ui: closing the window leaves the app in the menu bar ($id)" s_close
  step "ui: opening the app again shows the window ($id)" s_reopen
  step "ui: a second process hands over and leaves ($id)" s_second
  step "ui: started by hand, the window comes ($id)" s_started_by_hand
  step "ui: started for a command, it does not ($id)" s_started_for_a_command
  step "ui: the menu-bar item ($id)" s_menu
fi
if has gallery; then
  step "ui: every page in both languages ($id)" s_gallery
fi
cli debug window --close >/dev/null 2>&1
step "ui: the app quits when asked ($id)" stop_tool
step "ui: no crash reports ($id)" no_crash_reports
# Under a name of its own: the app's log is named after the day, and other steps of the same
# job publish theirs next to it.
cat "$home"/logs/*.log >"$ZC_RESULTS/logs/ui-app-$id.txt" 2>/dev/null || true
# For the uninstaller: what showing a window leaves outside the state directory.
{
  find "$HOME/Library" -maxdepth 4 \( -iname '*zonecloak*' -o -iname '*zcprobe*' \) 2>/dev/null | sed "s|^$HOME|~|" | sort
  echo "--- preference domains"
  defaults domains 2>/dev/null | tr ',' '\n' | grep -i -e zonecloak -e zcprobe || true
  echo "--- the app's preferences"
  defaults read app.zonecloak.ZoneCloak 2>&1 | head -n 40 || true
} >"$data/ui-library-traces-$id.txt" 2>&1
[ "$ZC_FAILED" -eq 0 ]
