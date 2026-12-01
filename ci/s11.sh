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
only_on_a_throwaway_machine

dist="${ZC_DIST:?ZC_DIST is not set}"
id="${ZC_BUILD_ID:-local}"
data="$ZC_RESULTS/data"
installed="/Applications/ZoneCloak.app"
zc="$installed/Contents/MacOS/zonecloak"
state="$HOME/Library/Application Support/ZoneCloak"
work="${RUNNER_TEMP:-/tmp}/zc-s11-$id"
# The bash every Mac has. "bash" by itself may be a newer one from a package manager, and the
# bash that "curl ... | bash" finds on a user's Mac is usually this one.
shell=/bin/bash
zip=""
for candidate in "$dist"/ZoneCloak-*.zip; do
  [ -f "$candidate" ] && zip="$candidate"
done
failed=0

# traces  Everything of the tool outside the results directory, one line each, sorted: files in
# the user's Library, the installed app, preference domains, session variables, processes.
traces() {
  {
    find "$HOME/Library" -maxdepth 4 \( -iname '*zonecloak*' -o -iname '*zcprobe*' \) 2>/dev/null | sed "s|^$HOME|~|"
    # This user's private cache and temporary folders, where the system keeps a folder per app.
    for private in "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)" "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"; do
      [ -d "$private" ] && find "$private" -maxdepth 2 \( -iname '*zonecloak*' -o -iname '*zcprobe*' \) 2>/dev/null | sed "s|^$private|(private folder) |"
    done
    [ -e "$installed" ] && echo "$installed"
    [ -e "$HOME/Applications/ZoneCloak.app" ] && echo "(home)/Applications/ZoneCloak.app"
    defaults domains 2>/dev/null | tr ',' '\n' | sed 's/^ *//' | grep -i -e zonecloak -e zcprobe | sed 's/^/preference domain: /'
    [ -n "$(launchctl getenv TZ)" ] && echo "session variable: TZ"
    [ -n "$(launchctl getenv __XPC_TZ)" ] && echo "session variable: __XPC_TZ"
    pgrep -f "ZoneCloak.app/Contents/" >/dev/null 2>&1 && echo "process: something from ZoneCloak.app is running"
  } | sort
  return 0
}

# nothing_left NAME  Nothing is there now that was not there before the first install.
nothing_left() {
  local added
  traces >"$data/s11-traces-$1-$id.txt"
  added="$(comm -13 "$data/s11-traces-baseline-$id.txt" "$data/s11-traces-$1-$id.txt")"
  if [ -z "$added" ]; then
    echo "nothing is left"
  else
    echo "left behind:"
    echo "$added"
    return 1
  fi
}

# diagnose TITLE [sample]  What runs from the bundle and what the app wrote about itself, added to
# one file: for whoever has to explain a step without seeing the machine. With "sample", every
# such process is also sampled for two seconds.
diagnose() {
  local pid
  {
    echo "=== $1 ($(date -u +%H:%M:%S))"
    echo "--- processes from the bundle"
    # shellcheck disable=SC2009  # the start time and the parent are wanted, which pgrep does not print
    ps -axo pid,ppid,lstart,command | grep "[Z]oneCloak.app/Contents/" || echo "(none)"
    echo "--- state.lock"
    cat "$state/state.lock" 2>/dev/null || echo "(no lock file)"
    echo "--- the app's own log, last lines"
    cat "$state"/logs/*.log 2>/dev/null | tail -n 40
    echo "--- copies of the app"
    ls -lad /Applications/ZoneCloak.app* "$HOME"/Applications/ZoneCloak.app* 2>/dev/null || echo "(none)"
    echo
  } >>"$ZC_RESULTS/logs/s11-diagnose-$id.txt" 2>&1
  if [ "${2:-}" = sample ]; then
    for pid in $(pgrep -f "ZoneCloak.app/Contents/MacOS/zonecloak"); do
      /usr/bin/sample "$pid" 2 -file "$ZC_RESULTS/logs/s11-sample-$pid-$id.txt" >/dev/null 2>&1
    done
  fi
  return 0
}

# run TITLE FUNCTION  One step of the experiment; a failed one is followed by a look at the machine.
run() {
  step "s11: $1 ($id)" "$2" && return 0
  diagnose "after the failed step: $1" sample
  failed=1
  return 1
}

# The login item as the system's own database shows it. Recorded, not judged: what the database
# keeps about an item that was unregistered is the system's business.
# login_items NAME  Keeps the entries of the background-items database that are about ZoneCloak.
# The dump is a list of entries ("#12:" and indented lines, a blank line between two); an entry
# is kept whole or not at all, so that a neighbour's lines are never taken for ZoneCloak's.
# (Measured on 26.7.2: the entry after ZoneCloak's was an agent of the runner image, switched on.)
login_items() {
  # shellcheck disable=SC2024  # the file is meant to be written by the unprivileged shell
  sudo -n sfltool dumpbtm 2>/dev/null | own_entries >"$data/s11-btm-$1-$id.txt" 2>&1 || true
  echo "$(grep -c -i "zonecloak" "$data/s11-btm-$1-$id.txt" 2>/dev/null || echo 0) lines about ZoneCloak in the background-items database ($1)"
}
own_entries() {
  awk '
    function flush() { if (tolower(entry) ~ /zonecloak/) printf "%s\n", entry; entry = "" }
    /^[[:space:]]*#[0-9]+:/ { flush() }
    /^[[:space:]]*$/ { flush(); next }
    { entry = entry $0 "\n" }
    END { flush() }
  '
}

# login_item_is_off NAME  After an uninstall that had the app to take its login item back: the
# record the system keeps may stay, but it must not say that the item is still switched on.
# (Measured: "[enabled, ...]" while registered, "[disabled, ...]" once taken back.) Where the
# database cannot be read there is nothing to judge.
login_item_is_off() {
  login_items "$1"
  if grep -q 'Disposition: \[enabled' "$data/s11-btm-$1-$id.txt"; then
    echo "the login item is still switched on:"
    cat "$data/s11-btm-$1-$id.txt"
    return 1
  fi
}

install() { ZC_INSTALL_ZIP="$zip" "$shell" "$dist/install.sh"; }
# The way the README says to run it: the script comes in through a pipe, as from curl.
# shellcheck disable=SC2002  # the pipe is the point
install_piped() { cat "$dist/install.sh" | ZC_INSTALL_ZIP="$zip" "$shell"; }
uninstall() { "$shell" "$dist/uninstall.sh"; }
# shellcheck disable=SC2002
uninstall_piped() { cat "$dist/uninstall.sh" | "$shell"; }

app_pid() { pgrep -f "$installed/Contents/MacOS/zonecloak\$" | head -n 1; }

# window_open  Whether the installed app shows its window, asked without bringing it up: a
# control that does not exist is refused for one reason while the window is open and for
# another while it is not.
window_open() {
  local deadline=$(( SECONDS + ${1:-8} )) said=""
  while :; do
    said="$("$zc" debug press probe.none 2>&1)"
    case "$said" in *"no control"*) echo "the window is open"; return 0 ;; esac
    [ "$SECONDS" -lt "$deadline" ] || break
    sleep 0.5
  done
  echo "the window is not open: $said"
  return 1
}

# visit_pages  Every page of the window once, so that what showing them leaves behind (the
# system keeps things per app that has had a window) is there when the uninstaller runs.
visit_pages() {
  local page
  for page in overview apps zone check settings; do
    "$zc" show "$page" || { echo "show $page failed"; return 1; }
  done
  window_open 6
}

# quit_app  Asks the installed app to quit and waits until no process of it is left.
quit_app() {
  local waited=0
  "$zc" quit || return 1
  while pgrep -f "ZoneCloak.app/Contents/MacOS/zonecloak" >/dev/null 2>&1 && [ "$waited" -lt 40 ]; do
    sleep 0.5
    waited=$((waited + 1))
  done
  ! pgrep -f "ZoneCloak.app/Contents/MacOS/zonecloak" >/dev/null 2>&1 || { echo "the app is still running 20 s after quit"; return 1; }
}

# What bash a "curl ... | bash" runs here, and how the system's bash reads a variable name that
# is followed by a character outside ASCII (a full-width colon, made from its bytes so that this
# file stays ASCII) in the two locales. Recorded, not judged.
probe_shell() {
  local colon locale answer
  colon="$(printf '\357\274\232')"
  {
    # shellcheck disable=SC2016  # the inner shells expand these
    echo "bash on PATH: $(command -v bash) $(bash -c 'echo "$BASH_VERSION"')"
    # shellcheck disable=SC2016
    echo "/bin/bash:    $(/bin/bash -c 'echo "$BASH_VERSION"')"
    echo "this step runs with LANG=${LANG:-} LC_ALL=${LC_ALL:-} LC_CTYPE=${LC_CTYPE:-}"
    locale 2>&1 | sed 's/^/  /'
    for locale in C en_US.UTF-8; do
      # shellcheck disable=SC2016
      answer="$(LC_ALL="$locale" /bin/bash -uc 'v=ok; echo "$v'"$colon"'x"' 2>&1)"
      echo "LC_ALL=$locale: \$v followed by a full-width colon reads as: $answer"
    done
  } | tee "$data/s11-shell-$id.txt"
  return 0
}

# What earlier steps of this job left on the runner (the same app, run from where it was
# unpacked) is cleared away first, so that the baseline is an untouched account.
scrub() {
  pkill -f "ZoneCloak.app/Contents/" 2>/dev/null
  sleep 1
  # Crash reports of earlier steps are evidence: they go into the results before they go away.
  cp "$HOME"/Library/Logs/DiagnosticReports/zonecloak* "$HOME"/Library/Logs/DiagnosticReports/zcprobe* \
    "$ZC_RESULTS/logs/" 2>/dev/null
  find "$HOME/Library" -maxdepth 4 \( -iname '*zonecloak*' -o -iname '*zcprobe*' \) -prune -exec rm -rf {} + 2>/dev/null
  local domain
  for domain in app.zonecloak.ZoneCloak app.zonecloak.ZCProbe app.zonecloak.ZCProbeSandboxed; do
    defaults delete "$domain" >/dev/null 2>&1
  done
  /bin/launchctl unsetenv TZ 2>/dev/null
  /bin/launchctl unsetenv __XPC_TZ 2>/dev/null
  rm -rf "$installed" "$HOME/Applications/ZoneCloak.app"
  for private in "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)" "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"; do
    [ -d "$private" ] && find "$private" -maxdepth 2 \( -iname '*zonecloak*' -o -iname '*zcprobe*' \) -prune -exec rm -rf {} + 2>/dev/null
  done
  traces >"$data/s11-traces-baseline-$id.txt"
  cat "$data/s11-traces-baseline-$id.txt"
  # A domain the preference daemon still remembers, or a container the system protects, may
  # survive the scrub; such a line is not held against the uninstaller. A process, a session
  # variable or an installed copy in the baseline is another matter: everything measured after
  # it would be excused by it.
  if grep -E '^(process:|session variable:|/Applications/|\(home\)/Applications/)' "$data/s11-traces-baseline-$id.txt"; then
    echo "the account is not clean enough to measure against"
    return 1
  fi
  return 0
}

# A version people have: installed from its public address the way its README said, given a
# zone, a rule and a login item, and then updated with the installer of this build. Which
# version, and what its installer is known to be, is in ci/plan.json ("update_from"): the
# script that is fetched is run, so it has to be the one that was released.
plan_value() {
  python3 -c 'import json, sys; print(json.load(open("ci/plan.json")).get("update_from", {}).get(sys.argv[1], ""))' "$1" 2>/dev/null
}
released="${ZC_UPDATE_FROM:-$(plan_value version)}"
released_sha256="${ZC_UPDATE_FROM_SHA256:-$(plan_value install_sha256)}"
t_update_from_released() {
  local base="https://github.com/${GITHUB_REPOSITORY:?}/releases/download/v$released" code version found
  # In two steps, unlike the README's pipe: a download that fails must fail this step, not hand
  # the shell an empty script.
  # Into a file, so a retry starts over. Any error is retried: GitHub's download host once
  # answered with a status of 618 (macOS 15.8.2, 2026-12-01), which --retry alone does not cover.
  env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 -o "$work/install-$released.sh" "$base/install.sh" \
    || { echo "the installer of $released could not be downloaded (the release is gone, or the download failed)"; return 1; }
  found="$(shasum -a 256 "$work/install-$released.sh" | cut -d' ' -f1)"
  if [ "$found" != "$released_sha256" ]; then
    echo "the installer of $released is not the one that was released: sha256 $found, expected $released_sha256"
    return 1
  fi
  # shellcheck disable=SC2002
  cat "$work/install-$released.sh" | env -u GH_TOKEN -u GITHUB_TOKEN "$shell" >"$data/s11-released-install-$id.txt" 2>&1 \
    || { cat "$data/s11-released-install-$id.txt"; echo "installing $released failed"; return 1; }
  [ "$("$zc" version)" = "$released" ] || { echo "what was installed is not $released"; return 1; }
  "$zc" zone Asia/Tokyo || return 1
  "$zc" rule set com.apple.Safari follow --ask || return 1
  "$zc" autostart on || return 1
  "$zc" doctor 2>&1 | grep -i "login item" | tee "$data/s11-released-login-item-before-$id.txt"
  login_items released-before

  install_piped >"$data/s11-released-update-$id.txt" 2>&1
  code=$?
  cat "$data/s11-released-update-$id.txt"
  [ "$code" -eq 0 ] || { echo "updating from $released: exit $code"; return 1; }
  version="$("$zc" version)" || return 1
  [ "$version" = "$(tr -d '[:space:]' <VERSION)" ] || { echo "after the update the version is $version"; return 1; }
  "$zc" status --json >"$data/s11-released-status-$id.json" || return 1
  python3 - "$data/s11-released-status-$id.json" <<'PY' || return 1
import json, sys
status = json.load(open(sys.argv[1]))
problems = []
if status.get("enabled") is not True:
    problems.append("protection is %s" % status.get("enabled"))
if status.get("activeZone") != "Asia/Tokyo":
    problems.append("the zone is %s" % status.get("activeZone"))
safari = [app for app in status.get("apps", []) if app.get("bundleID") == "com.apple.Safari"]
if not safari:
    problems.append("the rule for Safari is gone")
elif safari[0].get("target") != "Asia/Tokyo":
    problems.append("Safari's rule no longer follows the zone (its target is %s)" % safari[0].get("target"))
if problems:
    print("the settings of the old version did not survive: " + "; ".join(problems))
    sys.exit(1)
PY
  # Nothing of the old version's files was found unreadable and set aside.
  if find "$state" -maxdepth 1 -name '*.unreadable-*' | grep -q .; then
    echo "a file of the old version was set aside as unreadable:"; ls -la "$state"; return 1
  fi
  [ "$(pgrep -f "$installed/Contents/MacOS/zonecloak\$" | wc -l | tr -d ' ')" = 1 ] || { echo "not exactly one instance is running"; return 1; }
  grep -q "window is open" "$data/s11-released-update-$id.txt" || { echo "the installer did not say that the window is open"; return 1; }
  window_open || return 1
  # Recorded, not judged: the login item of a bundle that was replaced by one of another build.
  "$zc" doctor 2>&1 | grep -i "login item" | tee "$data/s11-released-login-item-after-$id.txt"
  login_items released-after
  visit_pages || return 1
  # Whether the rule still only says so is on disk (the status has no word for it).
  python3 - "$state/config.json" <<'PY' || return 1
import json, sys
rule = json.load(open(sys.argv[1])).get("rules", {}).get("com.apple.Safari", {})
if rule.get("enforce") != "ask":
    print("Safari's rule changed in the update: %s" % rule)
    sys.exit(1)
PY
  uninstall_piped || { echo "uninstall: exit $?"; return 1; }
  sleep 2
  # The login item was registered by the old version and taken back by the new one.
  login_item_is_off released || return 1
  nothing_left released
}

t_install() {
  install >"$data/s11-install-$id.txt" 2>&1
  local code=$? version
  cat "$data/s11-install-$id.txt"
  [ "$code" -eq 0 ] || { echo "install: exit $code"; return 1; }
  grep -q "Installed ZoneCloak" "$data/s11-install-$id.txt" || { echo "the installer did not say that it installed"; return 1; }
  [ -x "$zc" ] || { echo "no command line tool at $zc"; return 1; }
  codesign --verify --deep --strict "$installed" || return 1
  version="$("$zc" version)" || return 1
  [ "$version" = "$(tr -d '[:space:]' <VERSION)" ] || { echo "installed version is $version"; return 1; }
  "$zc" status || return 1
  [ -n "$(app_pid)" ] || { echo "the app is not running after the install"; return 1; }
  # One app, also a few seconds later: starting it must not leave a second instance behind.
  sleep 4
  [ "$(pgrep -f "$installed/Contents/MacOS/zonecloak\$" | wc -l | tr -d ' ')" = 1 ] || { echo "not exactly one instance is running"; return 1; }
  # The installation ends with the window on the screen, and says so.
  grep -q "window is open" "$data/s11-install-$id.txt" || { echo "the installer did not say that the window is open"; return 1; }
  window_open
}

t_doctor() {
  ZC_LANG=en "$zc" doctor --session >"$data/s11-doctor-$id.txt" 2>&1
  local code=$?
  cat "$data/s11-doctor-$id.txt"
  [ "$code" -eq 0 ] || { echo "doctor: exit $code"; return 1; }
  doctor_verified "$data/s11-doctor-$id.txt" || return 1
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
  local before after code
  before="$(app_pid)"
  [ -n "$before" ] || { echo "the app is not running before the update"; return 1; }
  "$zc" zone Asia/Tokyo || return 1
  install_piped >"$data/s11-update-$id.txt" 2>&1
  code=$?
  cat "$data/s11-update-$id.txt"
  [ "$code" -eq 0 ] || { echo "install over a running installation: exit $code"; return 1; }
  "$zc" status || return 1
  after="$(app_pid)"
  [ -n "$after" ] && [ "$after" != "$before" ] || { echo "the app was not replaced (process $before, now ${after:-none})"; return 1; }
  [ "$("$zc" status --json | python3 -c 'import json, sys; print(json.load(sys.stdin).get("activeZone"))')" = "Asia/Tokyo" ] \
    || { echo "the settings did not survive the update"; return 1; }
  [ ! -e "$HOME/Applications/ZoneCloak.app" ] || { echo "a second copy was installed"; return 1; }
  find /Applications -maxdepth 1 -name 'ZoneCloak.app*' 2>/dev/null | tee "$data/s11-after-update-$id.txt"
  [ "$(wc -l <"$data/s11-after-update-$id.txt" | tr -d ' ')" = 1 ] || { echo "the old bundle was left next to the new one"; return 1; }
  # For the record, not judged: what the system says about the login item of a bundle that was
  # replaced in place (ad-hoc signed, so a new code hash). A start of the tool registers nothing
  # by itself, so this is what the update left. If it is not "enabled", an update has to say so.
  "$zc" doctor 2>&1 | grep -i "login item" | tee "$data/s11-login-item-after-update-$id.txt"
  login_items after-update
}

# Straight after the update, while the new version is only seconds old, and piped in the way
# the README says to run it.
t_uninstall_running() {
  visit_pages || return 1
  diagnose "before uninstalling the running app"
  uninstall_piped || { echo "uninstall: exit $?"; return 1; }
  sleep 2
  login_item_is_off after-uninstall || return 1
  nothing_left running
}

t_uninstall_stopped() {
  install || { echo "reinstall failed"; return 1; }
  "$zc" autostart on || return 1
  quit_app || return 1
  diagnose "before uninstalling the stopped app"
  # With the app not running, the command line undoes the changes in its own process. The login
  # item was registered by the app: this is where it shows whether that process can take it back.
  login_items stopped-before
  uninstall || { echo "uninstall: exit $?"; return 1; }
  sleep 2
  login_item_is_off stopped || return 1
  nothing_left stopped
}

# The app was dragged to the Trash before anybody thought of the uninstaller. Its login item
# cannot be taken back without it: the uninstaller has to say so, and exit with 3.
t_uninstall_trashed() {
  install || { echo "reinstall failed"; return 1; }
  "$zc" zone Asia/Tokyo || return 1
  "$zc" autostart on || return 1
  quit_app || return 1
  # Gone for good, as after the Trash was emptied: a copy moved elsewhere on this disk would be
  # found by the uninstaller's search for other copies, which is another scenario.
  rm -rf "$installed" || return 1
  diagnose "before uninstalling without the app"
  uninstall >"$data/s11-uninstall-trashed-$id.txt" 2>&1
  local code=$?
  cat "$data/s11-uninstall-trashed-$id.txt"
  # The copy the earlier steps of this job ran from is still on this disk. Where Spotlight knows
  # of it the uninstaller stops, as it should: that copy is not gone, and nothing may be removed
  # behind its back. Recorded; then that copy is taken away and the uninstaller is run again.
  if [ "$code" -eq 1 ] && grep -q "another copy of ZoneCloak" "$data/s11-uninstall-trashed-$id.txt"; then
    echo "found: the uninstaller stopped for a copy elsewhere" >"$data/s11-other-copy-$id.txt"
    [ -e "$state" ] || { echo "the state directory was removed although the uninstaller stopped"; return 1; }
    rm -rf "$ZC_ROOT/dist/apps"
    uninstall >"$data/s11-uninstall-trashed-$id.txt" 2>&1
    code=$?
    cat "$data/s11-uninstall-trashed-$id.txt"
  else
    echo "not found: Spotlight did not report the copy the earlier steps ran from" >"$data/s11-other-copy-$id.txt"
  fi
  [ "$code" -eq 3 ] || { echo "uninstall without the app: exit $code, expected 3 (a login item is left)"; return 1; }
  grep -q "Login Items" "$data/s11-uninstall-trashed-$id.txt" || { echo "the login item was not pointed out"; return 1; }
  [ ! -e "$state" ] || { echo "the state directory is still there"; return 1; }
  sleep 2
  login_items trashed
  nothing_left trashed
}

# shellcheck disable=SC2317,SC2329  # called from the EXIT trap
clean_up() {
  "$zc" quit >/dev/null 2>&1
  pkill -f "ZoneCloak.app/Contents/" 2>/dev/null
  rm -rf "$installed" "$work"
}

if [ -z "$zip" ] || [ ! -f "$dist/install.sh" ] || [ ! -f "$dist/uninstall.sh" ]; then
  # Not a failure of this job: a release without them is refused where the assets are collected.
  skip "s11 ($id)" "the build carries no installer"
  verdict S11 INCONCLUSIVE "the build carries no installer"
  exit 0
fi
# Only from here on is there anything of this script's to take away again.
trap clean_up EXIT
mkdir -p "$work"
step "s11: the shell and its locale ($id)" probe_shell
step "s11: clear what earlier steps left ($id)" scrub || failed=1
if [ -n "$released" ]; then
  # A failure part-way leaves the old version installed, with its zone, rule and login item:
  # the scenarios after this one start from a clean account all the same.
  run "update from the released $released" t_update_from_released || { uninstall_piped >/dev/null 2>&1; scrub; }
else
  skip "s11: update from a released version ($id)" "ci/plan.json names none"
fi
run "install" t_install
run "self-check of the installed app" t_doctor
run "login item" t_autostart
run "update in place, installer piped in" t_update
run "uninstall while running" t_uninstall_running
run "uninstall while not running" t_uninstall_stopped
run "uninstall after the app went to the Trash" t_uninstall_trashed
run "no crash reports" no_crash_reports
if [ "$failed" -eq 0 ]; then
  verdict S11 PASS "update from ${released:-no released version}, install, update in place, login item, and the ways of uninstalling that leave nothing behind" "data/s11-shell-$id.txt"
else
  verdict S11 FAIL "see the s11 steps and logs/s11-diagnose-$id.txt" "data/s11-shell-$id.txt"
fi
[ "$ZC_FAILED" -eq 0 ]
