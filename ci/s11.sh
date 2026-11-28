#!/usr/bin/env bash
# Experiment S11: the installer and the uninstaller of this build, run for real. The app goes
# into /Applications with its default state directory, as on a user's Mac, and after each way
# of uninstalling nothing of the tool may be left: no file, no preference domain, no session
# variable, no process.
#
# Needs ZC_DIST (the directory holding the zip, install.sh and uninstall.sh of one build).
# ZC_BUILD_ID names the outputs.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
cd "$ZC_ROOT" || exit 1

dist="${ZC_DIST:?ZC_DIST is not set}"
id="${ZC_BUILD_ID:-local}"
data="$ZC_RESULTS/data"
installed="/Applications/ZoneCloak.app"
zc="$installed/Contents/MacOS/zonecloak"
state="$HOME/Library/Application Support/ZoneCloak"
work="${RUNNER_TEMP:-/tmp}/zc-s11-$id"
zip=""
for candidate in "$dist"/ZoneCloak-*.zip; do
  [ -f "$candidate" ] && zip="$candidate"
done

# traces  Everything of the tool outside the results directory, one line each, sorted: files in
# the user's Library, the installed app, preference domains, session variables, processes.
traces() {
  {
    find "$HOME/Library" -maxdepth 4 \( -iname '*zonecloak*' -o -iname '*zcprobe*' \) 2>/dev/null | sed "s|^$HOME|~|"
    [ -e "$installed" ] && echo "$installed"
    [ -e "$HOME/Applications/ZoneCloak.app" ] && echo "(home)/Applications/ZoneCloak.app"
    defaults domains 2>/dev/null | tr ',' '\n' | sed 's/^ *//' | grep -i -e zonecloak -e zcprobe | sed 's/^/preference domain: /'
    [ -n "$(launchctl getenv TZ)" ] && echo "session variable: TZ"
    [ -n "$(launchctl getenv __XPC_TZ)" ] && echo "session variable: __XPC_TZ"
    pgrep -f "ZoneCloak.app/Contents/" >/dev/null 2>&1 && echo "process: something from ZoneCloak.app is running"
  } | sort
  return 0
}

# nothing_left NAME  The traces now are the ones from before the first install.
nothing_left() {
  traces >"$data/s11-traces-$1-$id.txt"
  if diff "$data/s11-traces-baseline-$id.txt" "$data/s11-traces-$1-$id.txt"; then
    echo "nothing is left"
  else
    echo "left behind (lines marked >)"
    return 1
  fi
}

# The login item as the system's own database shows it. Recorded, not judged: what the database
# keeps about an item that was unregistered is the system's business.
login_items() {
  # shellcheck disable=SC2024  # the file is meant to be written by the unprivileged shell
  sudo -n sfltool dumpbtm 2>/dev/null | grep -i -B2 -A8 "zonecloak" >"$data/s11-btm-$1-$id.txt" 2>&1 || true
  echo "$(grep -c -i "zonecloak" "$data/s11-btm-$1-$id.txt" 2>/dev/null || echo 0) lines about ZoneCloak in the background-items database ($1)"
}

install() { ZC_INSTALL_ZIP="$zip" bash "$dist/install.sh"; }
uninstall() { bash "$dist/uninstall.sh"; }

# What earlier steps of this job left on the runner (the same app, run from where it was
# unpacked) is cleared away first, so that the baseline is an untouched account.
scrub() {
  pkill -f "ZoneCloak.app/Contents/" 2>/dev/null
  sleep 1
  find "$HOME/Library" -maxdepth 4 \( -iname '*zonecloak*' -o -iname '*zcprobe*' \) -prune -exec rm -rf {} + 2>/dev/null
  local domain
  for domain in app.zonecloak.ZoneCloak app.zonecloak.ZCProbe app.zonecloak.ZCProbeSandboxed; do
    defaults delete "$domain" >/dev/null 2>&1
  done
  /bin/launchctl unsetenv TZ 2>/dev/null
  /bin/launchctl unsetenv __XPC_TZ 2>/dev/null
  rm -rf "$installed" "$HOME/Applications/ZoneCloak.app"
  traces >"$data/s11-traces-baseline-$id.txt"
  cat "$data/s11-traces-baseline-$id.txt"
  # A domain the preference daemon still remembers, or a container the system protects, may
  # survive the scrub; whatever is listed here is not held against the uninstaller.
  return 0
}

t_install() {
  install || return 1
  [ -x "$zc" ] || { echo "no command line tool at $zc"; return 1; }
  codesign --verify --deep --strict "$installed" || return 1
  local version
  version="$("$zc" version)" || return 1
  [ "$version" = "$(tr -d '[:space:]' <VERSION)" ] || { echo "installed version is $version"; return 1; }
  "$zc" status || return 1
  pgrep -f "$installed/Contents/MacOS/zonecloak\$" >/dev/null || { echo "the app is not running after the install"; return 1; }
}

t_doctor() {
  "$zc" doctor --session >"$data/s11-doctor-$id.txt" 2>&1
  local code=$?
  cat "$data/s11-doctor-$id.txt"
  [ "$code" -eq 0 ] || { echo "doctor: exit $code"; return 1; }
  grep -q "in-applications-folder=yes" "$data/s11-doctor-$id.txt" || { echo "the report does not see the app in /Applications"; return 1; }
}

t_autostart() {
  "$zc" autostart on >"$data/s11-autostart-$id.txt" 2>&1
  local code=$?
  cat "$data/s11-autostart-$id.txt"
  "$zc" doctor 2>&1 | grep -i "login item" | tee -a "$data/s11-autostart-$id.txt"
  login_items registered
  [ "$code" -eq 0 ] || { echo "autostart on: exit $code"; return 1; }
}

# Installing over a running installation: the old version hands over, the new one answers.
t_update() {
  local before after
  before="$(pgrep -f "$installed/Contents/MacOS/zonecloak\$" | head -n 1)"
  [ -n "$before" ] || { echo "the app is not running before the update"; return 1; }
  "$zc" zone Asia/Tokyo || return 1
  install || return 1
  "$zc" status || return 1
  after="$(pgrep -f "$installed/Contents/MacOS/zonecloak\$" | head -n 1)"
  [ -n "$after" ] && [ "$after" != "$before" ] || { echo "the app was not replaced (process $before, now ${after:-none})"; return 1; }
  [ "$("$zc" status --json | python3 -c 'import json, sys; print(json.load(sys.stdin).get("activeZone"))')" = "Asia/Tokyo" ] \
    || { echo "the settings did not survive the update"; return 1; }
  [ ! -e "$HOME/Applications/ZoneCloak.app" ] || { echo "a second copy was installed"; return 1; }
  find /Applications -maxdepth 1 -name 'ZoneCloak.app*' 2>/dev/null | tee "$data/s11-after-update-$id.txt"
  [ "$(wc -l <"$data/s11-after-update-$id.txt" | tr -d ' ')" = 1 ] || { echo "the old bundle was left next to the new one"; return 1; }
}

t_uninstall_running() {
  uninstall || { echo "uninstall: exit $?"; return 1; }
  sleep 2
  login_items after-uninstall
  nothing_left running
}

t_uninstall_stopped() {
  install >/dev/null 2>&1 || { echo "reinstall failed"; return 1; }
  "$zc" autostart on >/dev/null 2>&1
  "$zc" quit || return 1
  sleep 1
  uninstall || { echo "uninstall: exit $?"; return 1; }
  sleep 2
  nothing_left stopped
}

# The app was dragged to the Trash before anybody thought of the uninstaller.
t_uninstall_trashed() {
  install >/dev/null 2>&1 || { echo "reinstall failed"; return 1; }
  "$zc" zone Asia/Tokyo >/dev/null 2>&1
  "$zc" quit || return 1
  sleep 1
  mkdir -p "$work/trash" && mv "$installed" "$work/trash/" || return 1
  uninstall
  local code=$?
  echo "uninstall without the app: exit $code"
  [ "$code" -eq 0 ] || [ "$code" -eq 3 ] || return 1
  [ ! -e "$state" ] || { echo "the state directory is still there"; return 1; }
  sleep 2
  nothing_left trashed
}

# shellcheck disable=SC2317,SC2329  # called from the EXIT trap
clean_up() {
  "$zc" quit >/dev/null 2>&1
  pkill -f "ZoneCloak.app/Contents/" 2>/dev/null
  rm -rf "$installed" "$work"
}
trap clean_up EXIT

if [ -z "$zip" ] || [ ! -f "$dist/install.sh" ] || [ ! -f "$dist/uninstall.sh" ]; then
  # Not a failure of this job: a release without them is refused where the assets are collected.
  skip "s11 ($id)" "the build carries no installer"
  verdict S11 INCONCLUSIVE "the build carries no installer"
  exit 0
fi
mkdir -p "$work"
step "s11: clear what earlier steps left ($id)" scrub
failed=0
step "s11: install ($id)" t_install || failed=1
step "s11: self-check of the installed app ($id)" t_doctor || failed=1
step "s11: login item ($id)" t_autostart || failed=1
step "s11: update in place ($id)" t_update || failed=1
step "s11: uninstall while running ($id)" t_uninstall_running || failed=1
step "s11: uninstall while not running ($id)" t_uninstall_stopped || failed=1
step "s11: uninstall after the app went to the Trash ($id)" t_uninstall_trashed || failed=1
if [ "$failed" -eq 0 ]; then
  verdict S11 PASS "install, update in place, login item, and three ways of uninstalling that leave nothing behind" "data/s11-traces-baseline-$id.txt"
else
  verdict S11 FAIL "see the s11 steps" "data/s11-traces-baseline-$id.txt"
fi
[ "$ZC_FAILED" -eq 0 ]
