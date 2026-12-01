# shellcheck shell=bash disable=SC2154,SC2024
# (SC2154: data, probe_app, experiments, budget and started_at come from ci/spike.sh. SC2024: the
# logs that sudo'ed commands write into are meant to be written by the unprivileged shell.)
#
# The system-zone experiments of ZoneCloak 0.3.0 (plan U8.8): E1, E2, E3 and E5.
#
# Sourced by ci/spike.sh after its own helpers, whose names this file uses: probe, launch_browser,
# quit_browser, browser_path, wait_for, verdict, json_line, and the variables data, probe_app,
# experiments, budget and started_at. spike.sh has already stopped on anybody's own machine by then.
#
#   E1  systemsetup: its manual (the lines about the zone), what it lists and refuses (with and without
#       sudo, exit codes), which binaries may ask tzlinkd for a change, and the mechanism itself: who
#       writes the link during a set (fs_usage), tzlinkd's run count, the Preboot copy before and after
#   E2  a root LaunchDaemon (plist in /Library/LaunchDaemons, root-owned binary, `launchctl bootstrap
#       system`) changes the zone while apps run in the runner's GUI session: (a) it runs systemsetup,
#       (b) it runs systemsetup in the console user's bootstrap with `launchctl asuser`, (c) it replaces
#       the link in one rename(2) and posts the notification keys itself. Each is judged observer by
#       observer against changes made from the session with sudo systemsetup just before (E2-0) and after
#       (E3A): FAIL only for one that followed both within 10 s and not the variant; one that does as it
#       did after the session's changes (late, or not at all) is "like the session", named, and left out.
#       E2-layers: observers that follow no writer within 10 s, whoever makes the change (they need a
#       relaunch). E2-freeze: observers stopped with SIGSTOP across each change and continued 5 s after it
#       (the lock of U8.4), shown stopped (state T, nothing of them left running, no reading until SIGCONT),
#       must follow within 10 s of SIGCONT. E2-freeze-webkit: Safari's own processes stopped for 10 s, what
#       a lock scoped to the app's bundle stops; does its page (in WebKit's XPC services) still run?
#   E3  the same observers for changes made from the session as root: (A) systemsetup, (B) an atomic link
#       replacement, (B1) the same plus SignificantTimeChangeNotification, (B2) the same with a name
#       systemsetup refuses, (C) each notification key posted alone with the link unchanged, with a control
#       that posts nothing and a positive control that resets Foundation's cache itself, (D) a link outside
#       the zone directory
#   E5  what a sandboxed app can read of all this, next to a plain app, the admin user's shell and a
#       standard user, each judged against what root sees at the same moment: a row where root sees
#       nothing to read (no city key and no marker, no line in the log, the helper not running) is not
#       testable, never "hidden". The log is read in a window around a known systemsetup call and a line
#       logged with logger, so that there is always something root can read there
#
# E2 and E3 share one set of observers (the "lab"). It starts once, runs whichever of the two the
# plan asks for, and records all their verdicts at the position of the first; spike.sh skips the other.
#
# The observers, all started at the zone the runner has: the zcprobe `stay` probe (AppKit, Foundation
# and libc), the same probe pinned with TZ (it must never move), a frozen copy of it, a Foundation
# process with a run loop that counts notifications (zcspike-tzwatch), a C process without a run loop
# that calls localtime_r (zcspike loop), a new `date` process every second, notifyutil on both keys,
# and a page in Chrome, Firefox and Safari that reports from its main thread and from a long-lived
# worker every second (tickserver.py), plus a frozen instance of Chrome (else Firefox). Not Safari: its
# pages run in WebKit's XPC services, outside Safari's bundle and process tree (E2-freeze-webkit).
#
# Every change is watched until each observer has shown the new zone for 2 s (at least 12 s), or for
# 30 s at most; only an observer still showing the old zone at the end of the 30 s counts as one that
# did not follow. Before every step that costs time, the remaining budget of the job is checked: a
# step that would not fit is recorded as not run, and its verdict is INCONCLUSIVE.
#
# What these experiments change on the machine, and how it is put back (zs_cleanup, called from
# spike.sh's EXIT trap, and the restores at the end of each experiment):
#   the system zone        relinked to the exact text it had when spike.sh started, in one rename(2);
#                          by name, so UTC comes back as UTC, which systemsetup cannot do
#   launchd jobs, plists   org.zcspike.* booted out of the system domain, plists removed
#   the helper binary      /Library/PrivilegedHelperTools/org.zcspike.svc removed (and the directory, if made here)
#   a marker preference    removed from /Library/Preferences/.GlobalPreferences.plist (E5, only if written)
#   a standard user        deleted again (E5; on hosted runners, or with ZC_E5_STANDARD_USER=1)
#   processes, profiles    stopped observers (and Safari, if E2-freeze-webkit stopped it) continued, then
#                          observers, browsers and the tick server stopped; browser profiles deleted
# Left as they are: the Preboot copy of the zone (it keeps the zone of the last systemsetup call; the
# runner is thrown away after the job, and writing that volume by hand is not worth its risk), the
# containers macOS makes for the two E5 apps in ~/Library/Containers, as for the sandboxed zcprobe
# (deleting another app's container can raise a privacy prompt), and the records the background-item
# database keeps of the daemons (data/zs-btm-*.txt shows them; H1 should run before these or in its own job).

zs_dir="$ZC_ROOT/ci/spike"
zs_work="${RUNNER_TEMP:-/tmp}/zcspike"
zs_out="/private/var/tmp/zcspike"                 # root-owned: what the daemons write
zs_label="org.zcspike.svc"                        # neutral; also the binary's name, under the 16 characters ps shows
zs_helper_dir="/Library/PrivilegedHelperTools"
zs_helper="$zs_helper_dir/$zs_label"
zs_tzdir="/var/db/timezone/zoneinfo"
zs_pinned_zone="Asia/Kathmandu"                   # +05:45, the zone of no change made here
zs_trick_zone="Pacific/Auckland"
zs_pristine_link="$(readlink /private/etc/localtime 2>/dev/null || true)"
zs_done=""                 # experiments already recorded here; spike.sh skips them
zs_built=0
zs_build_pid=""
zs_helper_installed=0
zs_made_helper_dir=0
zs_made_out=0
zs_zone_touched=0
zs_labels=""
zs_pids=""
zs_tick_pid=""
zs_watch_pid=""
zs_fs_pid=""
zs_marker_key=""
zs_std_user=""
zs_lab_ran=0
zs_nap_off=0
zs_frozen_browser=""
zs_frozen_profile=""
zs_frozen_count=0
zs_tab="$(printf '\t')"
zs_last_setup_at=""        # when systemsetup last changed the zone here (E5 looks for its line in the log)
zs_log_mode="window"
zs_log_start=""
zs_log_end=""
zs_log_from=0
zs_log_to=0
# Worst cases in seconds, for the budget check before each step. zs_tail is what the lab needs after
# its last step: quitting four browsers, stopping the observers, putting the link back, the analysis.
zs_cost_session=78
zs_cost_daemon=118
zs_cost_key=25
zs_cost_wrong=75
zs_cost_browser=70
zs_cost_webkit=30
zs_tail=160
mkdir -p "$zs_work"

# --- small helpers -------------------------------------------------------------------------------

zs_now() { python3 -c 'import time; print("%.3f" % time.time())'; }
zs_link() { readlink /private/etc/localtime 2>/dev/null || true; }
zs_minutes_since() { echo $(( ( $(date +%s) - $1 ) / 60 + 2 )); }
zs_json_field() { python3 "$zs_dir/zonelab.py" json-field "$1" "$2" 2>/dev/null; }

# The job's budget (ci/spike.sh): seconds left, and whether a step of that many seconds still fits.
zs_left() { echo $(( budget - ( $(date +%s) - started_at ) )); }
zs_afford() { [ "$(zs_left)" -ge "$1" ]; }

# zs_sleep_until T SECONDS  Sleeps until T + SECONDS (T in seconds since 1970, with fractions).
zs_sleep_until() { sleep "$(python3 "$zs_dir/zonelab.py" remaining "$1" "$2")"; }

# zs_alive PID  Whether the process exists, whoever owns it (kill -0 is refused for root's).
zs_alive() { kill -0 "$1" 2>/dev/null || ps -p "$1" >/dev/null 2>&1; }

# zs_signal SIGNAL PID  As this user, or as root for what sudo started.
zs_signal() { kill "-$1" "$2" 2>/dev/null || sudo -n /bin/kill "-$1" "$2" 2>/dev/null; }

# zs_family PID  The process and every process below it.
zs_family() {
  local child
  printf '%s\n' "$1"
  for child in $(pgrep -P "$1" 2>/dev/null); do zs_family "$child"; done
}

# zs_kill_tree PID  Stops a process and everything it started: TERM, and KILL for what is left after 2 s.
zs_kill_tree() {
  local pids pid waited=0 alive
  pids="$(zs_family "$1")"
  for pid in $pids; do zs_signal TERM "$pid"; done
  while [ "$waited" -lt 8 ]; do
    alive=0
    for pid in $pids; do zs_alive "$pid" && alive=1; done
    [ "$alive" = 0 ] && return 0
    sleep 0.25; waited=$(( waited + 1 ))
  done
  for pid in $pids; do zs_signal KILL "$pid"; done
  return 0
}

# zs_reap PID SECONDS  Waits for a background job of this shell, at most SECONDS, then stops it.
# Never waits without a bound: a job that cannot even be killed is left behind and reported.
zs_reap() {
  local pid="$1" limit="$2" waited=0
  [ -n "$pid" ] || return 0
  while zs_alive "$pid" && [ "$waited" -lt $(( limit * 4 )) ]; do sleep 0.25; waited=$(( waited + 1 )); done
  zs_alive "$pid" && zs_kill_tree "$pid"
  if zs_alive "$pid"; then
    echo "process $pid could not be stopped" >&2
    disown "$pid" 2>/dev/null
    return 1
  fi
  wait "$pid" 2>/dev/null
}

# zs_bounded SECONDS OUTPUT COMMAND...  COMMAND with its output in OUTPUT, stopped after SECONDS.
zs_bounded() {
  local limit="$1" output="$2" pid waited=0
  shift 2
  "$@" >"$output" 2>&1 </dev/null &
  pid=$!
  while zs_alive "$pid" && [ "$waited" -lt $(( limit * 4 )) ]; do sleep 0.25; waited=$(( waited + 1 )); done
  if zs_alive "$pid"; then
    printf '\n[stopped after %s s]\n' "$limit" >>"$output"
  fi
  zs_reap "$pid" 0
}

# zs_capture SECONDS FILE COMMAND...  Runs COMMAND with nothing on its input for at most SECONDS. FILE
# gets the command line, its exit status, its standard output and its standard error, kept apart.
zs_capture() {
  local limit="$1" file="$2" pid waited=0 status
  shift 2
  "$@" >"$file.out" 2>"$file.err" </dev/null &
  pid=$!
  while zs_alive "$pid" && [ "$waited" -lt $(( limit * 4 )) ]; do sleep 0.25; waited=$(( waited + 1 )); done
  if zs_alive "$pid"; then
    printf '[stopped after %s s]\n' "$limit" >>"$file.err"
  fi
  zs_reap "$pid" 0
  status=$?
  { printf 'command: %s\nexit: %s\n--- stdout\n' "$*" "$status"; cat "$file.out"; printf -- '--- stderr\n'; cat "$file.err"; } >"$file"
  rm -f "$file.out" "$file.err"
  return "$status"
}

# zs_launchd_print TARGET  `launchctl print` without its environment blocks (nothing of the job's
# environment belongs in published results).
zs_launchd_print() {
  launchctl print "$1" 2>&1 | awk '/environment = \{/ { skip = 1; next } skip && /^[[:space:]]*\}/ { skip = 0; next } !skip' | head -n 120
}

# zs_post KEY [root]  Posts a Darwin notification with notifyutil -p, as root when asked. notifyutil exits
# 0 even when the post failed and only prints "KEY: Failed with code N" (Libnotify notifyutil.c), so
# its output decides.
zs_post() {
  local said
  if [ -n "${2:-}" ]; then
    said="$(sudo -n /usr/bin/notifyutil -p "$1" 2>&1)" || return 1
  else
    said="$(/usr/bin/notifyutil -p "$1" 2>&1)" || return 1
  fi
  case "$said" in *Failed*) return 1 ;; esac
  return 0
}

# zs_wait_process NAME SECONDS  Waits until a process of that name runs.
zs_wait_process() {
  local waited=0
  while ! pgrep -x "$1" >/dev/null 2>&1 && [ "$waited" -lt $(( $2 * 4 )) ]; do sleep 0.25; waited=$(( waited + 1 )); done
  pgrep -x "$1" >/dev/null 2>&1
}

# zs_record_verdicts FILE ID...  Records the verdict lines (ID|VERDICT|SUMMARY) an analysis printed;
# an ID that got none is recorded as INCONCLUSIVE, so that no experiment goes without a verdict.
zs_record_verdicts() {
  local file="$1" id value text files wanted seen=" "
  shift
  if [ -f "$file" ]; then
    while IFS='|' read -r id value text; do
      [ -n "$id" ] || continue
      case "$id" in
        E1*) files="data/e1-summary.json data/e1-names.json data/e1-sets.jsonl" ;;
        E2*) files="data/e2-summary.json data/e23-steps.jsonl" ;;
        E3*) files="data/e3-summary.json data/e23-steps.jsonl" ;;
        E5*) files="data/e5-summary.json" ;;
        *) files="" ;;
      esac
      # shellcheck disable=SC2086  # the data files are separate words on purpose
      verdict "$id" "$value" "$text" $files
      seen="$seen$id "
    done <"$file"
  fi
  for wanted in "$@"; do
    case "$seen" in
      *" $wanted "*) ;;
      *) verdict "$wanted" INCONCLUSIVE "the analysis gave no verdict (see logs/*-analysis.txt)" ;;
    esac
  done
}

# --- the zone link -------------------------------------------------------------------------------

# zs_relink TEXT  Points /etc/localtime at TEXT in one step, as root: a new link next to it, renamed
# over the old one (mv -h, so a link to a directory would be replaced, not entered). TEXT is not
# checked: E3 (D) wants a wrong one.
zs_relink() {
  local text="$1" temp="/private/etc/.zcspike-localtime.$$"
  sudo -n /bin/rm -f "$temp" || return 1
  sudo -n /bin/ln -s "$text" "$temp" || return 1
  if ! sudo -n /bin/mv -fh "$temp" /private/etc/localtime; then
    sudo -n /bin/rm -f "$temp"
    return 1
  fi
  [ "$(zs_link)" = "$text" ]
}

# zs_touch_zone  Before the first change of the zone made here: from now on zs_cleanup puts it back.
zs_touch_zone() { zs_zone_touched=1; }

# zs_restore_link  Puts the link back to the exact text it had when spike.sh started.
zs_restore_link() {
  [ "$zs_zone_touched" = 1 ] || return 0
  if [ -z "$zs_pristine_link" ]; then
    # Not known: GMT, the runners' own zone (UTC) under the one name systemsetup takes for it.
    zs_capture 30 "$zs_work/restore-systemsetup.txt" sudo -n /usr/sbin/systemsetup -settimezone GMT
    printf 'the original text is not known; set GMT, now %s\n' "$(zs_link)" >>"$data/zone-restore-exact.txt"
    return 1
  fi
  if [ "$(zs_link)" != "$zs_pristine_link" ]; then
    if zs_relink "$zs_pristine_link"; then
      # tzlinkd posts this after its own write; notifyd posts com.apple.system.timezone by itself.
      zs_post SignificantTimeChangeNotification root
    else
      # The last resort, as S10 did it: systemsetup by name, else GMT.
      zs_capture 30 "$zs_work/restore-systemsetup.txt" sudo -n /usr/sbin/systemsetup -settimezone "${zs_pristine_link##*/zoneinfo/}" \
        || zs_capture 30 "$zs_work/restore-systemsetup.txt" sudo -n /usr/sbin/systemsetup -settimezone GMT
    fi
  fi
  printf 'wanted %s, now %s\n' "$zs_pristine_link" "$(zs_link)" >>"$data/zone-restore-exact.txt"
  [ "$(zs_link)" = "$zs_pristine_link" ]
}

# --- the Preboot copy (Apple silicon) -------------------------------------------------------------
# tzlinkd copies the link and the zone file to /System/Volumes/Preboot/<uuid>/ after each change
# (libutil tzbootuuid.c). The uuid is a volume identifier: it is never written into the results.
# Only looked at, never written: see the header.

zs_preboot_find() {
  local uuid candidate
  uuid="$(sysctl -n kern.apfsprebootuuid 2>/dev/null || true)"
  [ -n "$uuid" ] || uuid="$(sysctl -n kern.bootuuid 2>/dev/null || true)"
  case "$uuid" in
    ""|*[!0-9A-Fa-f-]*) uuid="" ;;
  esac
  if [ -n "$uuid" ] && sudo -n /bin/test -d "/System/Volumes/Preboot/$uuid"; then
    printf '/System/Volumes/Preboot/%s\n' "$uuid"
    return 0
  fi
  for candidate in $(sudo -n /bin/ls /System/Volumes/Preboot 2>/dev/null); do
    case "$candidate" in ""|*[!0-9A-Fa-f-]*) continue ;; esac
    if sudo -n /bin/test -L "/System/Volumes/Preboot/$candidate/etc/localtime"; then
      printf '/System/Volumes/Preboot/%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

zs_preboot_link() {
  local base text
  base="$(zs_preboot_find)" || { echo "none"; return 0; }
  text="$(sudo -n /usr/bin/readlink "$base/etc/localtime" 2>/dev/null || true)"
  echo "${text:-none}"
}

# zs_zone_files_dir  Where the zone files really are (readlink of TZDIR), which is where tzlinkd puts
# the copy of the zone file inside the Preboot volume.
zs_zone_files_dir() {
  local target
  target="$(readlink "$zs_tzdir" 2>/dev/null || true)"
  case "$target" in
    /*) printf '%s\n' "$target" ;;
    "") printf '%s\n' "$zs_tzdir" ;;
    *) printf '%s/%s\n' "$(dirname "$zs_tzdir")" "$target" ;;
  esac
}

# zs_preboot_zone_file ZONE  Whether the Preboot volume holds a copy of that zone's file: yes, no or n/a.
zs_preboot_zone_file() {
  local base
  base="$(zs_preboot_find)" || { echo "n/a"; return 0; }
  if sudo -n /bin/test -f "$base$(zs_zone_files_dir)/$1" || sudo -n /bin/test -f "$base$zs_tzdir/$1"; then echo yes; else echo no; fi
}

# zs_preboot_state  What the Preboot volume holds of the zone. Pipe it through `zonelab.py redact`:
# the paths carry the volume's uuid.
zs_preboot_state() {
  local base files
  if ! base="$(zs_preboot_find)"; then
    echo "no Preboot volume for this system"
    return 0
  fi
  files="$(zs_zone_files_dir)"
  printf 'link (as root): %s\n' "$(sudo -n /usr/bin/readlink "$base/etc/localtime" 2>&1)"
  printf 'link (as %s): %s\n' "$(id -un)" "$(readlink "$base/etc/localtime" 2>&1)"
  printf 'zone files of the system: %s\n' "$files"
  echo "zone files in the Preboot copy:"
  sudo -n /usr/bin/find "$base$files" "$base/var/db/timezone" -maxdepth 3 \( -type f -o -type l \) -not -path '*/icutz/*' 2>&1 | head -n 40
}

# --- building and installing the helpers -----------------------------------------------------------

# zs_bundle APP BUNDLE_ID [ENTITLEMENTS]  Wraps zctraces into an accessory app and signs it ad hoc.
zs_bundle() {
  local app="$1" identifier="$2" entitlements="${3:-}"
  rm -rf "$app" && mkdir -p "$app/Contents/MacOS" || return 1
  cp "$zs_work/zctraces" "$app/Contents/MacOS/zctraces" || return 1
  python3 "$zs_dir/zonelab.py" infoplist "$app/Contents/Info.plist" "$identifier" zctraces || return 1
  if [ -n "$entitlements" ]; then
    codesign --force --sign - --timestamp=none --entitlements "$entitlements" "$app"
  else
    codesign --force --sign - --timestamp=none "$app"
  fi
}

zs_build() {
  local target
  target="$(uname -m)-apple-macos15.0"
  xcrun --show-sdk-version
  echo "== zcspike (C)"
  xcrun clang -O2 -Wall -mmacosx-version-min=15.0 -o "$zs_work/zcspike" "$zs_dir/zcspike.c" \
    && codesign --force --sign - --identifier "$zs_label" "$zs_work/zcspike"
  echo "== zcspike-tzwatch (Swift, Foundation)"
  xcrun swiftc -O -swift-version 5 -target "$target" -o "$zs_work/zcspike-tzwatch" "$zs_dir/tzwatch.swift" \
    && codesign --force --sign - --identifier org.zcspike.tzwatch "$zs_work/zcspike-tzwatch"
  echo "== ZCTraces (Swift, AppKit), plain and sandboxed"
  if xcrun swiftc -O -swift-version 5 -target "$target" -o "$zs_work/zctraces" "$zs_dir/Traces.swift"; then
    zs_bundle "$zs_work/ZCTraces.app" org.zcspike.traces
    zs_bundle "$zs_work/ZCTracesSandboxed.app" org.zcspike.traces.sandboxed "$ZC_ROOT/packaging/ZCProbe-sandbox.entitlements"
  fi
  ls -la "$zs_work"
}

# The build takes a while (Swift); it starts with the first of these experiments and runs alongside.
zs_build_start() {
  if [ -n "$zs_build_pid" ] || [ "$zs_built" = 1 ]; then return 0; fi
  zs_build >"$ZC_RESULTS/logs/zcspike-build.txt" 2>&1 &
  zs_build_pid=$!
}

# zs_build_wait [RESERVE]  Waits for the build, at most 300 s and never into the last RESERVE seconds of
# the budget (default 300): what the experiment needs after the build has to stay.
zs_build_wait() {
  local limit reserve="${1:-300}"
  zs_build_start
  if [ -n "$zs_build_pid" ]; then
    limit=$(( $(zs_left) - reserve ))
    [ "$limit" -gt 300 ] && limit=300
    [ "$limit" -lt 0 ] && limit=0
    zs_reap "$zs_build_pid" "$limit"
    zs_build_pid=""
    zs_built=1
  fi
  [ -x "$zs_work/zcspike" ]
}

# zs_install_helper  The helper as a LaunchDaemon's binary has to be: root-owned, not writable by anyone else.
zs_install_helper() {
  [ "$zs_helper_installed" = 1 ] && return 0
  [ -x "$zs_work/zcspike" ] || return 1
  if ! sudo -n /bin/test -d "$zs_helper_dir"; then
    sudo -n /bin/mkdir -p "$zs_helper_dir" || return 1
    zs_made_helper_dir=1
    sudo -n /usr/sbin/chown root:wheel "$zs_helper_dir" && sudo -n /bin/chmod 755 "$zs_helper_dir"
  fi
  sudo -n /usr/bin/install -o root -g wheel -m 755 "$zs_work/zcspike" "$zs_helper" || return 1
  zs_helper_installed=1
  if ! sudo -n /bin/test -d "$zs_out"; then
    sudo -n /bin/mkdir -p "$zs_out" || return 1
    zs_made_out=1
  fi
  sudo -n /usr/sbin/chown root:wheel "$zs_out" && sudo -n /bin/chmod 755 "$zs_out"
  ls -l "$zs_helper" >"$ZC_RESULTS/logs/zcspike-install.txt" 2>&1
  codesign -dvvv "$zs_helper" >>"$ZC_RESULTS/logs/zcspike-install.txt" 2>&1
  return 0
}

# zs_daemon_start TAG ARGUMENT...  Boots a one-shot job org.zcspike.TAG into the system domain that runs
# the helper with these arguments: root, a child of launchd, the system bootstrap, no login session.
zs_daemon_start() {
  local tag="$1" label plist temp
  shift
  label="org.zcspike.$tag"
  plist="/Library/LaunchDaemons/$label.plist"
  temp="$zs_work/$label.plist"
  python3 "$zs_dir/zonelab.py" plist "$temp" "$label" "$zs_helper" "$zs_out/$tag.launchd.txt" "$@" || return 1
  sudo -n /usr/bin/install -o root -g wheel -m 644 "$temp" "$plist" || return 1
  zs_labels="$zs_labels $label"
  printf '== bootstrap %s\n' "$label" >>"$ZC_RESULTS/logs/zcspike-launchctl.txt"
  sudo -n /bin/launchctl bootstrap system "$plist" >>"$ZC_RESULTS/logs/zcspike-launchctl.txt" 2>&1
}

zs_daemon_stop() {
  local label="org.zcspike.$1"
  zs_launchd_print "system/$label" >"$ZC_RESULTS/logs/zcspike-$1-print.txt"
  printf '== bootout %s\n' "$label" >>"$ZC_RESULTS/logs/zcspike-launchctl.txt"
  sudo -n /bin/launchctl bootout "system/$label" >>"$ZC_RESULTS/logs/zcspike-launchctl.txt" 2>&1
  sudo -n /bin/rm -f "/Library/LaunchDaemons/$label.plist"
  sudo -n /bin/cat "$zs_out/$1.launchd.txt" >"$ZC_RESULTS/logs/zcspike-$1-output.txt" 2>/dev/null
}

# zs_uninstall_helper  Every job booted out, every plist and the helper removed: what an experiment
# installed is gone before the next one starts (zs_cleanup calls it again at the end).
zs_uninstall_helper() {
  local label
  for label in $zs_labels; do
    sudo -n /bin/launchctl bootout "system/$label" >/dev/null 2>&1
    sudo -n /bin/rm -f "/Library/LaunchDaemons/$label.plist"
  done
  zs_labels=""
  if [ "$zs_helper_installed" = 1 ]; then sudo -n /bin/rm -f "$zs_helper"; zs_helper_installed=0; fi
  if [ "$zs_made_helper_dir" = 1 ]; then sudo -n /bin/rmdir "$zs_helper_dir" 2>/dev/null; zs_made_helper_dir=0; fi
  if [ "$zs_made_out" = 1 ]; then sudo -n /bin/rm -rf "$zs_out"; zs_made_out=0; fi
  return 0
}

zs_wait_root_file() { # zs_wait_root_file FILE SECONDS
  local waited=0
  while ! sudo -n /bin/test -s "$1" && [ "$waited" -lt $(( $2 * 4 )) ]; do sleep 0.25; waited=$(( waited + 1 )); done
  sudo -n /bin/test -s "$1"
}

# zs_btm TAG  What the background-item database lists of these daemons (H1 measures that database;
# this shows what the experiments here added to it).
zs_btm() {
  local raw="$zs_work/btm-$1.txt"
  if ! zs_afford $(( 40 + zs_tail )); then
    printf 'not read: the time budget\n' >"$data/zs-btm-$1.txt"
    return 0
  fi
  zs_bounded 30 "$raw" sudo -n /usr/bin/sfltool dumpbtm
  {
    printf 'lines naming org.zcspike: %s; lines in all: %s\n' "$(grep -c 'org\.zcspike' "$raw" 2>/dev/null || true)" \
      "$(wc -l <"$raw" 2>/dev/null | tr -d ' ')"
    grep -B 3 -A 8 'org\.zcspike' "$raw" 2>/dev/null | python3 "$zs_dir/zonelab.py" redact | head -n 120
  } >"$data/zs-btm-$1.txt"
}

# --- freezing (the lock of U8.4: SIGSTOP across the change, SIGCONT after it) ----------------------
# What was stopped is checked, not assumed: right after SIGSTOP each process's state (T) and a second
# search for anything of the same observers still running go into the step (zonelab.py freeze-record),
# and the analysis also requires that the observer reported nothing until SIGCONT. Without that proof
# an observer counts as "not-frozen", and E2-freeze cannot pass on it.

# zs_frozen_targets  The processes of the frozen observers, found afresh, one "PID<tab>GROUP" line each:
# the frozen probe, and the frozen browser instance with everything below it. The browser's roots are
# the pid of its launch record (if that process carries the instance's own profile) and every process
# that does; their trees catch the processes that do not carry it (Firefox's content processes).
zs_frozen_targets() {
  local pid main root group
  pid="$(zs_json_field "$data/e23-probe-frozen.json" pid)"
  if [ -n "$pid" ] && ps -o comm= -p "$pid" 2>/dev/null | grep -q zcprobe; then printf '%s\tprobe-frozen\n' "$pid"; fi
  [ -n "$zs_frozen_browser" ] && [ -n "$zs_frozen_profile" ] || return 0
  group="$zs_frozen_browser-frozen"
  main="$(zs_json_field "$data/launch-e23-$group.json" pid)"
  if [ -n "$main" ] && ! ps -o args= -p "$main" 2>/dev/null | grep -q -F -- "$zs_frozen_profile"; then main=""; fi
  for root in $main $(pgrep -f -- "$zs_frozen_profile" 2>/dev/null); do
    zs_family "$root"
  done | awk -v group="$group" 'NF { print $1 "\t" group }'
  return 0
}

# zs_stop_targets FILE PASS  Stops every process of zs_frozen_targets not in FILE yet, and adds it there.
zs_stop_targets() {
  local file="$1" done_in="$2" pid group
  zs_frozen_targets | awk -v self="$$" 'NF && $1 != self' | sort -u -k1,1 >"$zs_work/frozen-scan.txt"
  while IFS="$zs_tab" read -r pid group; do
    [ -n "$pid" ] || continue
    grep -q "^$pid$zs_tab" "$file" 2>/dev/null && continue
    if kill -STOP "$pid" 2>/dev/null; then
      zs_frozen_count=$(( zs_frozen_count + 1 ))
      printf '%s\t%s\t%s\n' "$pid" "$group" "$done_in" >>"$file"
    fi
  done <"$zs_work/frozen-scan.txt"
}

# zs_freeze ID  SIGSTOP to the frozen observers, in two passes (what started meanwhile is stopped too),
# then the record of what was stopped, as it is right after: $zs_work/frozen-ID.json.
zs_freeze() {
  local id="$1" t_first t_done
  : >"$zs_work/frozen-pids.txt"
  zs_frozen_count=0
  t_first="$(zs_now)"
  zs_stop_targets "$zs_work/frozen-pids.txt" 1
  zs_stop_targets "$zs_work/frozen-pids.txt" 2
  t_done="$(zs_now)"
  # The same search once more: whatever it finds now that is not stopped was missed.
  zs_frozen_targets | awk -v self="$$" 'NF && $1 != self' | sort -u -k1,1 >"$zs_work/frozen-scan.txt"
  python3 "$zs_dir/zonelab.py" freeze-record "$zs_work/frozen-pids.txt" "$zs_work/frozen-scan.txt" "$t_first" "$t_done" \
    >"$zs_work/frozen-$id.json" 2>>"$ZC_RESULTS/logs/e23-freeze.txt"
}

# zs_thaw  SIGCONT to everything stopped here: the frozen observers, and Safari if E2-freeze-webkit
# stopped it (zs_cleanup calls this first, whatever was running when the job ended).
zs_thaw() {
  local file pid
  for file in "$zs_work/frozen-pids.txt" "$zs_work/webkit-pids.txt"; do
    [ -f "$file" ] || continue
    while IFS="$zs_tab" read -r pid _; do
      [ -n "$pid" ] && kill -CONT "$pid" 2>/dev/null
    done <"$file"
  done
  return 0
}

# --- E1: systemsetup -------------------------------------------------------------------------------

# Executables that contain the string com.apple.tzlink.allow, the entitlement tzlinkd checks (libutil
# tzlinkd.c). Containing it is not holding it: the analysis lists these apart from the entitlements read
# from the named candidates. The likely holders are searched first.
zs_entitlement_search() {
  local folder
  for folder in /System/Library/PrivateFrameworks/SystemAdministration.framework /System/Library/ExtensionKit/Extensions \
                /usr/libexec /usr/sbin "/System/Applications/System Settings.app" /System/Library/CoreServices \
                /System/Library/PrivateFrameworks; do
    [ -d "$folder" ] || continue
    echo "# $folder"
    find "$folder" -type f -perm -u+x -size -120000k -print0 2>/dev/null | LC_ALL=C xargs -0 grep -l -a -F com.apple.tzlink.allow 2>/dev/null
  done
}

# zs_entitlements PATH  The entitlements of a signed binary or bundle, as an XML property list.
zs_entitlements() {
  codesign -d --entitlements - --xml "$1" 2>/dev/null && return 0
  codesign -d --entitlements :- "$1" 2>/dev/null
}

# zs_candidates  codesign of every binary that may be the one tzlinkd hears from (eight at most).
zs_candidates() {
  local path name count=0
  for path in /usr/sbin/systemsetup /usr/libexec/tzlinkd /usr/libexec/timed \
              /System/Library/PrivateFrameworks/SystemAdministration.framework/XPCServices/writeconfig.xpc \
              "/System/Applications/System Settings.app" /System/Library/ExtensionKit/Extensions/*[Dd]ate*; do
    [ -e "$path" ] || continue
    [ "$count" -lt 8 ] || break
    count=$(( count + 1 ))
    name="$(basename "$path")"
    name="$(printf '%s' "${name%.*}" | tr -c 'A-Za-z0-9._-' '-')"
    printf '%s\t%s\n' "$name" "$path" >>"$data/e1-candidates.txt"
    zs_bounded 8 "$data/e1-entitlements-$name.plist" zs_entitlements "$path"
    zs_bounded 8 "$data/e1-codesign-$name.txt" codesign -dvvv "$path"
  done
}

zs_man_page() { MANPAGER=cat MANWIDTH=100 man systemsetup 2>&1 | col -b; }

# zs_fsusage_start / zs_fsusage_stop  Every file system call of every process while one set runs,
# as root, kept in the work directory; only the lines about the zone link are published.
zs_fsusage_start() {
  rm -f "$zs_work/fsusage.txt"
  zs_fs_pid=""
  [ -x /usr/bin/fs_usage ] || return 0
  sudo -n /usr/bin/fs_usage -w -f filesys >"$zs_work/fsusage.txt" 2>&1 </dev/null &
  zs_fs_pid=$!
  sleep 1.5
}

zs_fsusage_stop() {
  local lines
  if [ -z "$zs_fs_pid" ]; then
    printf 'fs_usage: not available\n' >"$data/e1-fsusage.txt"
    return 0
  fi
  zs_kill_tree "$zs_fs_pid"
  zs_reap "$zs_fs_pid" 5
  zs_fs_pid=""
  lines="$(wc -l <"$zs_work/fsusage.txt" 2>/dev/null | tr -d ' ')"
  {
    if [ "${lines:-0}" -gt 10 ]; then
      printf 'fs_usage: ran (%s lines in all)\n' "$lines"
    else
      printf 'fs_usage: gave nothing:\n'
    fi
    python3 "$zs_dir/zonelab.py" fsusage <"$zs_work/fsusage.txt"
    [ "${lines:-0}" -gt 10 ] || head -n 3 "$zs_work/fsusage.txt" | python3 "$zs_dir/zonelab.py" redact
  } >"$data/e1-fsusage.txt"
}

# zs_e1_set TAG ZONE root|user [trace]  One systemsetup -settimezone, and what it did to the link.
# With "trace": tzlinkd's run count right before and after, and fs_usage around it.
zs_e1_set() {
  local tag="$1" zone="$2" who="$3" trace="${4:-}" before after stat_before stat_after started status
  if ! zs_afford 130; then
    json_line "$data/e1-skipped.jsonl" "tag=$tag" "why=budget"
    return 0
  fi
  before="$(zs_link)"
  stat_before="$(python3 "$zs_dir/zonelab.py" lstat)"
  if [ -n "$trace" ]; then
    zs_launchd_print system/com.apple.tzlinkd >"$data/e1-tzlinkd-before.txt"
    zs_fsusage_start
  fi
  started=$(date +%s)
  if [ "$who" = root ]; then
    zs_capture 30 "$data/e1-set-$tag.txt" sudo -n /usr/sbin/systemsetup -settimezone "$zone"
    status=$?
    zs_last_setup_at=$(date +%s)
  else
    zs_capture 30 "$data/e1-set-$tag.txt" /usr/sbin/systemsetup -settimezone "$zone"
    status=$?
  fi
  python3 "$zs_dir/zonelab.py" wait-link "$zs_tzdir/$zone" 2 >/dev/null
  if [ -n "$trace" ]; then
    sleep 1
    zs_fsusage_stop
    zs_launchd_print system/com.apple.tzlinkd >"$data/e1-tzlinkd-after-tokyo.txt"
  fi
  after="$(zs_link)"
  stat_after="$(python3 "$zs_dir/zonelab.py" lstat)"
  json_line "$data/e1-sets.jsonl" "tag=$tag" "zone=$zone" "who=$who" "exit:=$status" "linkBefore=$before" "linkAfter=$after" \
    "statBefore:=$stat_before" "statAfter:=$stat_after" "preboot=$(zs_preboot_link)" "prebootZoneFile=$(zs_preboot_zone_file "$zone")" \
    "seconds:=$(( $(date +%s) - started ))"
}

zs_e1() {
  local search_pid started
  started=$(date +%s)
  zs_done="$zs_done E1"
  zs_build_start                      # the lab and E5 need the helpers: they build while E1 runs
  # The search, the manual and the analysis are not checked one by one: they need this much.
  if ! zs_afford 200; then
    verdict E1 INCONCLUSIVE "not run: too little of the job's time budget was left"
    return 0
  fi
  zs_touch_zone
  : >"$data/e1-sets.jsonl"
  : >"$data/e1-skipped.jsonl"
  : >"$data/e1-candidates.txt"
  zs_bounded 60 "$data/e1-tzlink-strings.txt" zs_entitlement_search &
  search_pid=$!
  zs_bounded 20 "$zs_work/systemsetup-man.txt" zs_man_page
  python3 "$zs_dir/zonelab.py" manpage <"$zs_work/systemsetup-man.txt" >"$data/e1-systemsetup-man.txt"
  # The facts first, the sets (each checked on its own) after: none of it starts without room left for it.
  if zs_afford 400; then zs_candidates; else json_line "$data/e1-skipped.jsonl" "tag=entitlements" "why=budget"; fi
  if zs_afford 380; then
    zs_capture 30 "$data/e1-listtimezones-user.txt" /usr/sbin/systemsetup -listtimezones
    zs_capture 30 "$data/e1-listtimezones-root.txt" sudo -n /usr/sbin/systemsetup -listtimezones
    zs_capture 30 "$data/e1-gettimezone-user.txt" /usr/sbin/systemsetup -gettimezone
    zs_capture 30 "$data/e1-gettimezone-root.txt" sudo -n /usr/sbin/systemsetup -gettimezone
  else
    json_line "$data/e1-skipped.jsonl" "tag=list-and-get" "why=budget"
  fi
  zs_preboot_state | python3 "$zs_dir/zonelab.py" redact >"$data/e1-preboot-before.txt"
  python3 "$zs_dir/zonelab.py" citykeys >"$data/e1-citykeys-before.json" 2>&1
  zs_e1_set user-tokyo Asia/Tokyo user           # without sudo: expected to be refused
  zs_e1_set root-tokyo Asia/Tokyo root trace     # a listed name: who writes the link, does tzlinkd run, Preboot
  zs_e1_set root-tokyo-again Asia/Tokyo root     # the same again: does a no-op rewrite the link?
  zs_e1_set root-utc UTC root                    # not listed, though a zone file exists
  zs_e1_set root-kolkata Asia/Kolkata root       # the canonical name of what systemsetup lists as Asia/Calcutta
  zs_e1_set root-calcutta Asia/Calcutta root     # the listed name for India: the link text an app then reads
  zs_e1_set root-nonsense Not/A_Zone root        # no such zone at all
  zs_e1_set root-gmt GMT root                    # listed; what S10 had to restore to
  sleep 2
  zs_launchd_print system/com.apple.tzlinkd >"$data/e1-tzlinkd-after.txt"
  zs_preboot_state | python3 "$zs_dir/zonelab.py" redact >"$data/e1-preboot-after.txt"
  python3 "$zs_dir/zonelab.py" citykeys >"$data/e1-citykeys-after.json" 2>&1
  if zs_afford 75; then
    zs_bounded 45 "$zs_work/e1-log.txt" sudo -n /usr/bin/log show --last "$(zs_minutes_since "$started")m" --info --debug --style compact \
      --predicate 'process == "tzlinkd" OR process == "systemsetup" OR process == "timed"'
    python3 "$zs_dir/zonelab.py" redact <"$zs_work/e1-log.txt" | tail -n 400 >"$data/e1-log.txt"
  else
    printf 'not read: the time budget\n' >"$data/e1-log.txt"
  fi
  zs_reap "$search_pid" 65
  zs_restore_link
  python3 "$zs_dir/zonelab.py" e1 "$data" >"$zs_work/e1-verdicts.txt" 2>"$ZC_RESULTS/logs/e1-analysis.txt"
  zs_record_verdicts "$zs_work/e1-verdicts.txt" E1
}

# --- E2 and E3: the lab ------------------------------------------------------------------------------

zs_date_loop() { # zs_date_loop SECONDS  A new process every second: what a program started now sees.
  local end=$(( $(date +%s) + $1 ))
  while [ "$(date +%s)" -lt "$end" ]; do
    date '+%s %z %Z'
    sleep 1
  done
}

# zs_observer GROUP EXPECTED STARTED WHY  One line of e23-observers.jsonl: which observers the analysis
# may hold the experiment to. Not expected (its tool is not there) leaves it out with a caveat;
# expected but not started keeps it in, so that its missing readings make the verdict INCONCLUSIVE.
zs_observer() {
  json_line "$data/e23-observers.jsonl" "group=$1" "expected:=$2" "started:=$3" "why=$4"
}

# zs_notification_names  Names in the binaries that change the zone that may be notifications: the
# names zcspike-tzwatch watches on the distributed and the Darwin center, one by one.
zs_notification_strings() {
  local path
  for path in /usr/sbin/systemsetup /usr/libexec/tzlinkd /usr/libexec/timed \
              /System/Library/PrivateFrameworks/SystemAdministration.framework/XPCServices/writeconfig.xpc/Contents/MacOS/writeconfig \
              /System/Library/ExtensionKit/Extensions/*[Dd]ate*/Contents/MacOS/*; do
    [ -f "$path" ] || continue
    /usr/bin/strings -a "$path" 2>/dev/null
  done
}

# zs_observers_start SECONDS  Everything that watches the zone from inside the GUI session, started with
# no TZ or TZFILE of the job's: those would pin them.
zs_observers_start() {
  local seconds="$1" started
  rm -f "$zs_work/stop-sampler" "$data/e23-probe-plain.json" "$data/e23-probe-pinned.json" "$data/e23-probe-frozen.json"
  zs_bounded 20 "$zs_work/names-raw.txt" zs_notification_strings
  python3 "$zs_dir/zonelab.py" names <"$zs_work/names-raw.txt" >"$data/e23-watched-names.txt"
  ( unset TZ TZFILE; exec /usr/bin/notifyutil -v -w com.apple.system.timezone -w SignificantTimeChangeNotification ) \
    >"$data/e23-notifyutil.txt" 2>&1 &
  zs_pids="$zs_pids $!"
  if [ -x "$zs_work/zcspike" ]; then
    ( unset TZ TZFILE; exec "$zs_work/zcspike" loop "$seconds" 500 ) >"$data/e23-cloop.txt" 2>&1 &
    zs_pids="$zs_pids $!"
    sleep 1
    started=false; [ -s "$data/e23-cloop.txt" ] && started=true
    zs_observer cloop true "$started" ""
  else
    zs_observer cloop false false "the native helper was not built"
  fi
  ( unset TZ TZFILE; zs_date_loop "$seconds" ) >"$data/e23-date.txt" 2>&1 &
  zs_pids="$zs_pids $!"
  zs_observer date true true ""
  if [ -x "$zs_work/zcspike-tzwatch" ]; then
    ( unset TZ TZFILE; exec "$zs_work/zcspike-tzwatch" --out "$data/e23-watch.jsonl" --seconds "$seconds" --interval 0.5 \
        --names "$data/e23-watched-names.txt" ) >"$ZC_RESULTS/logs/e23-watch.txt" 2>&1 &
    zs_pids="$zs_pids $!"
    started=false
    python3 "$zs_dir/zonelab.py" wait-kind "$data/e23-watch.jsonl" start 15 && started=true
    zs_observer tzwatch true "$started" ""
  else
    zs_observer tzwatch false false "zcspike-tzwatch was not built (logs/zcspike-build.txt)"
  fi
  # App Nap would thin out the once-a-second reports of a probe with no window [unverified key]; it goes again afterwards.
  defaults write app.zonecloak.ZCProbe NSAppSleepDisabled -bool true && zs_nap_off=1
  open -n -g "$probe_app" --args stay --seconds "$seconds" --report-every 1 --out "$data/e23-probe-plain.json"
  open -n -g "$probe_app" --env "TZ=$zs_pinned_zone" --env "__XPC_TZ=$zs_pinned_zone" --args stay --seconds "$seconds" \
    --report-every 1 --out "$data/e23-probe-pinned.json"
  open -n -g "$probe_app" --args stay --seconds "$seconds" --report-every 1 --out "$data/e23-probe-frozen.json"
  started=false; wait_for "$data/e23-probe-plain.json" 20 && started=true
  zs_observer probe-plain true "$started" ""
  started=false; wait_for "$data/e23-probe-pinned.json" 20 && started=true
  zs_observer probe-pinned true "$started" ""
  started=false; wait_for "$data/e23-probe-frozen.json" 20 && started=true
  zs_observer probe-frozen true "$started" ""
  python3 "$zs_dir/zonelab.py" sample "$data/e23-probes.jsonl" "$zs_work/stop-sampler" "$seconds" \
    "plain=$data/e23-probe-plain.json" "pinned=$data/e23-probe-pinned.json" "frozen=$data/e23-probe-frozen.json" \
    >"$ZC_RESULTS/logs/e23-sampler.txt" 2>&1 &
  zs_pids="$zs_pids $!"
}

zs_observers_stop() {
  local pid name
  zs_thaw
  touch "$zs_work/stop-sampler" 2>/dev/null
  # By their argument, so that a probe whose report never appeared is stopped too.
  for name in plain pinned frozen; do
    for pid in $(pgrep -f -- "--out $data/e23-probe-$name.json" 2>/dev/null); do kill "$pid" 2>/dev/null; done
  done
  for pid in $zs_pids; do zs_kill_tree "$pid"; done
  zs_pids=""
  if [ "$zs_nap_off" = 1 ]; then defaults delete app.zonecloak.ZCProbe NSAppSleepDisabled 2>/dev/null; zs_nap_off=0; fi
  return 0
}

# zs_tick_server  The loopback page server, given a second chance as the beacon server is (pagelib.sh).
zs_tick_server() {
  local attempt
  for attempt in 1 2; do
    rm -f "$zs_work/tick-state.json"
    python3 "$zs_dir/tickserver.py" serve --state "$zs_work/tick-state.json" --log "$data/e23-ticks.jsonl" --seconds "$1" \
      >>"$ZC_RESULTS/logs/e23-tickserver.txt" 2>&1 &
    zs_tick_pid=$!
    wait_for "$zs_work/tick-state.json" 15 && return 0
    echo "the tick server did not start (attempt $attempt)" >>"$ZC_RESULTS/logs/e23-tickserver.txt"
    zs_kill_tree "$zs_tick_pid"
    zs_tick_pid=""
  done
  return 1
}

# zs_browser_start BROWSER LABEL  One instance with its own profile, its page reporting every second.
# Chrome is told not to slow down the timers of pages it cannot show (the windows cover each other).
zs_browser_start() {
  local browser="$1" label="$2" url started=false
  if ! zs_afford $(( zs_cost_browser + zs_tail + 300 )); then
    zs_observer "${label#e23-}" true false "not started: the time budget"
    return 0
  fi
  url="$(python3 "$zs_dir/tickserver.py" url "$zs_work/tick-state.json" "$label")"
  if [ "$browser" = chrome ]; then
    launch_browser chrome "$label" "" "$url" --arg --disable-background-timer-throttling --arg --disable-renderer-backgrounding \
      --arg --disable-backgrounding-occluded-windows || echo "the launch of $label reported a failure" >&2
  else
    launch_browser "$browser" "$label" "" "$url" || echo "the launch of $label reported a failure" >&2
  fi
  # A launch reported as failed can still have happened (DESIGN.md §5, Edge): the ticks decide.
  python3 "$zs_dir/zonelab.py" wait-tick "$data/e23-ticks.jsonl" "$label" 25 && started=true
  zs_observer "${label#e23-}" true "$started" ""
}

zs_browsers_start() {
  local browser seconds="$1"
  : >"$data/e23-browsers-installed.txt"
  for browser in chrome firefox safari; do
    if [ -d "$(browser_path "$browser")" ]; then
      printf '%s\n' "$browser" >>"$data/e23-browsers-installed.txt"
    else
      zs_observer "$browser" false false "not installed"
    fi
  done
  # The frozen instance: Chrome, else Firefox. Safari's pages run in XPC services that launchd starts,
  # not Safari, so they could not be stopped together with it.
  if grep -q -x chrome "$data/e23-browsers-installed.txt"; then
    zs_frozen_browser=chrome
  elif grep -q -x firefox "$data/e23-browsers-installed.txt"; then
    zs_frozen_browser=firefox
  else
    zs_observer chrome-frozen false false "neither Chrome nor Firefox is installed"
  fi
  if ! zs_tick_server "$seconds"; then
    while IFS= read -r browser; do
      zs_observer "$browser" true false "the tick server did not start"
    done <"$data/e23-browsers-installed.txt"
    [ -n "$zs_frozen_browser" ] && zs_observer "$zs_frozen_browser-frozen" true false "the tick server did not start"
    return 1
  fi
  # The frozen one first, Safari last: the window in front is the one whose page no browser slows down.
  if [ -n "$zs_frozen_browser" ]; then
    zs_frozen_profile="$ZC_RESULTS/profiles/e23-$zs_frozen_browser-frozen"
    zs_browser_start "$zs_frozen_browser" "e23-$zs_frozen_browser-frozen"
  fi
  while IFS= read -r browser; do
    zs_browser_start "$browser" "e23-$browser" </dev/null
  done <"$data/e23-browsers-installed.txt"
  screencapture -x "$ZC_RESULTS/shots/e23-browsers.png" 2>/dev/null || true
}

zs_browsers_stop() {
  local browser
  zs_thaw
  # Every browser that is installed, whether or not its launch said it worked; quit_browser is idempotent.
  if [ -f "$data/e23-browsers-installed.txt" ]; then
    while IFS= read -r browser; do quit_browser "$browser" "e23-$browser" </dev/null; done <"$data/e23-browsers-installed.txt"
  fi
  rm -rf "$ZC_RESULTS/profiles"
  if [ -n "$zs_tick_pid" ]; then zs_kill_tree "$zs_tick_pid"; zs_tick_pid=""; fi
  return 0
}

# zs_step ID EXPERIMENT KIND METHOD TARGET T0 TLINK [key=value...]  One line of e23-steps.jsonl,
# written when the step's observation is over (tEnd).
zs_step() {
  local id="$1" experiment="$2" kind="$3" method="$4" target="$5" t0="$6" t_link="$7" stat
  shift 7
  stat="$(python3 "$zs_dir/zonelab.py" lstat)"
  json_line "$data/e23-steps.jsonl" "id=$id" "experiment=$experiment" "kind=$kind" "method=$method" "target=$target" \
    "t0:=$t0" "tLink:=${t_link:-null}" "tEnd:=$(zs_now)" "linkAfter=$(zs_link)" "statAfter:=$stat" \
    "preboot=$(zs_preboot_link)" "pinned=$zs_pinned_zone" "$@"
}

# zs_skipped ID EXPERIMENT METHOD TARGET WHY  A step that was not run.
zs_skipped() {
  json_line "$data/e23-steps.jsonl" "id=$1" "experiment=$2" "kind=skipped" "method=$3" "target=$4" "why=$5"
}

# zs_link_watch ID TEXT SECONDS  In the background: waits until the link reads TEXT and writes when
# (link-ID.txt, "none" if it never does), then 5 s later continues the frozen observers (thaw-ID.txt).
# The moment of the thaw is taken right before SIGCONT: no reading of a stopped observer can be later.
zs_link_watch() {
  local id="$1" text="$2" limit="$3"
  rm -f "$zs_work/link-$id.txt" "$zs_work/thaw-$id.txt"
  (
    seen="$(python3 "$zs_dir/zonelab.py" wait-link "$text" "$limit" 2>/dev/null)"
    printf '%s\n' "${seen:-none}" >"$zs_work/link-$id.txt"
    [ -n "$seen" ] && zs_sleep_until "$seen" 5
    thawed_at="$(zs_now)"
    zs_thaw
    printf '%s\n' "$thawed_at" >"$zs_work/thaw-$id.txt"
  ) &
  zs_watch_pid=$!
  sleep 0.3
}

# zs_link_seen ID SECONDS  When the link changed (empty when it did not).
zs_link_seen() {
  local waited=0 seen
  while [ ! -s "$zs_work/link-$1.txt" ] && [ "$waited" -lt $(( $2 * 4 )) ]; do sleep 0.25; waited=$(( waited + 1 )); done
  seen="$(head -n 1 "$zs_work/link-$1.txt" 2>/dev/null)"
  [ "$seen" = none ] && seen=""
  printf '%s' "$seen"
}

# zs_settle ZONE T0 TLINK ID  Watches until every observer shows ZONE (zonelab.py settle), 30 s at most.
zs_settle() {
  local max_end
  if [ -z "$3" ]; then
    echo "no change"
    return 0
  fi
  max_end="$(python3 -c 'import sys; print("%.3f" % (float(sys.argv[1]) + 30))' "$3")"
  python3 "$zs_dir/zonelab.py" settle "$data" "$1" "$2" "$3" "$zs_work/thaw-$4.txt" "$max_end" 2>>"$ZC_RESULTS/logs/e23-settle.txt"
}

# zs_change ID EXPERIMENT METHOD ZONE [KEY...]  One change of the zone, watched by every observer, with
# the frozen ones stopped from 1 s before it until 5 s after it. METHOD: systemsetup, link or
# link+significant (from this shell, as root), or daemon:systemsetup, daemon:asuser:UID or daemon:link
# (a one-shot LaunchDaemon; KEYs are what it posts after the link).
zs_change() {
  local id="$1" experiment="$2" method="$3" zone="$4" cost="$zs_cost_session" wanted t0 t_link t_thaw note="" daemon="" out settle
  shift 4
  case "$method" in daemon:*) cost="$zs_cost_daemon" ;; esac
  wanted="$zs_tzdir/$zone"
  if ! zs_afford $(( cost + zs_tail )); then
    zs_skipped "$id" "$experiment" "$method" "$zone" budget
    return 0
  fi
  zs_freeze "$id"
  sleep 1
  zs_link_watch "$id" "$wanted" 65
  t0="$(zs_now)"
  case "$method" in
    systemsetup)
      zs_capture 30 "$data/e23-$id-systemsetup.txt" sudo -n /usr/sbin/systemsetup -settimezone "$zone" || note="systemsetup failed"
      zs_last_setup_at=$(date +%s) ;;
    link)
      zs_relink "$wanted" || note="the link could not be replaced" ;;
    link+significant)
      if zs_relink "$wanted"; then
        zs_post SignificantTimeChangeNotification root || note="the post failed"
      else
        note="the link could not be replaced"
      fi ;;
    daemon:*)
      out="$zs_out/$id.json"
      sudo -n /bin/rm -f "$out"
      if zs_daemon_start "$id" change "${method#daemon:}" "$zone" "$out" "$@"; then
        if zs_wait_root_file "$out" 60; then
          daemon="$(sudo -n /bin/cat "$out")"
          printf '%s\n' "$daemon" >"$data/e2-$id-daemon.json"
        else
          note="the daemon wrote nothing within 60 s"
        fi
      else
        note="bootstrap failed (logs/zcspike-launchctl.txt)"
      fi
      [ -n "$daemon" ] || daemon="{}"          # recorded either way: no record is "the daemon wrote nothing"
      case "$method" in daemon:link) ;; *) zs_last_setup_at=$(date +%s) ;; esac ;;
  esac
  # The command is over: the link has changed by now, or within 10 s (systemsetup through tzlinkd), or not at all.
  t_link="$(zs_link_seen "$id" 10)"
  if [ -z "$t_link" ]; then
    zs_kill_tree "$zs_watch_pid"
    t_link="$(zs_link_seen "$id" 0)"
  fi
  case "$method" in daemon:*) zs_daemon_stop "$id" ;; esac
  settle="$(zs_settle "$zone" "$t0" "$t_link" "$id")"
  zs_reap "$zs_watch_pid" 15
  zs_thaw
  t_thaw="$(head -n 1 "$zs_work/thaw-$id.txt" 2>/dev/null)"
  zs_step "$id" "$experiment" change "$method" "$zone" "$t0" "$t_link" "linkWanted=$wanted" "tThaw:=${t_thaw:-null}" \
    "note=$note" "settle=$settle" "frozenPids:=$zs_frozen_count" "frozen:=$(cat "$zs_work/frozen-$id.json" 2>/dev/null)" \
    ${daemon:+"daemon:=$daemon"}
}

# zs_key ID KEY [positive]  A fresh watcher that puts TZ into itself after start (see tzwatch.swift), then
# KEY alone, with the link unchanged. An empty KEY is the control: nothing is posted. "positive": the
# watcher resets Foundation's cache itself (NSTimeZone.resetSystemTimeZone) 4 s after its start.
zs_key() {
  local id="$1" key="$2" positive="${3:-}" watch="e3-$1-watch.jsonl" pid t0 note="" control=false reset="" posted=true
  if ! zs_afford $(( zs_cost_key + zs_tail )); then
    zs_skipped "$id" E3 post "" budget
    return 0
  fi
  if [ ! -x "$zs_work/zcspike-tzwatch" ]; then
    zs_step "$id" E3 key post "" "$(zs_now)" "" "post=$key" "note=no watcher: zcspike-tzwatch was not built"
    return 0
  fi
  [ -n "$positive" ] && { control=true; reset=4; }
  rm -f "$data/$watch"
  if [ -n "$reset" ]; then
    ( unset TZ TZFILE; exec "$zs_work/zcspike-tzwatch" --out "$data/$watch" --seconds 16 --interval 0.25 \
        --tz-after-start "$zs_trick_zone" --reset-after "$reset" ) >"$ZC_RESULTS/logs/e3-$id-watch.txt" 2>&1 &
  else
    ( unset TZ TZFILE; exec "$zs_work/zcspike-tzwatch" --out "$data/$watch" --seconds 16 --interval 0.25 \
        --tz-after-start "$zs_trick_zone" ) >"$ZC_RESULTS/logs/e3-$id-watch.txt" 2>&1 &
  fi
  pid=$!
  zs_pids="$zs_pids $pid"
  # TZ has to be in place well before the post, or the reading means nothing.
  python3 "$zs_dir/zonelab.py" wait-kind "$data/$watch" tz-set 15 >/dev/null || note="the watcher did not set TZ within 15 s"
  sleep 1.5
  t0="$(zs_now)"
  # A post that did not happen must not read as "Foundation kept its zone": "posted" says whether it did.
  case "$key" in
    "") posted=false ;;
    com.apple.system.*) zs_post "$key" root || { note="the post failed"; posted=false; } ;;   # reserved for root (notify.conf)
    *) zs_post "$key" || { note="the post failed"; posted=false; } ;;
  esac
  sleep 5
  zs_kill_tree "$pid"
  zs_step "$id" E3 key post "" "$t0" "" "post=$key" "posted:=$posted" "watch=$watch" "trickZone=$zs_trick_zone" \
    "positiveControl:=$control" "note=$note"
}

# zs_wrong ID ZONE  The link names the zone through /usr/share/zoneinfo instead of the zone directory:
# Foundation and CF only take names after "/var/db/timezone/zoneinfo/" (research 1a).
zs_wrong() {
  local id="$1" zone="$2" wrong="/usr/share/zoneinfo/$2" t0 t_link note=""
  if ! zs_afford $(( zs_cost_wrong + zs_tail )); then
    zs_skipped "$id" E3 link "$zone" budget
    return 0
  fi
  if [ ! -f "$wrong" ]; then
    zs_step "$id" E3 wrong-prefix link "$zone" "$(zs_now)" "" "linkWanted=$wrong" "note=$wrong is not there"
    return 0
  fi
  zs_link_watch "$id" "$wrong" 20
  t0="$(zs_now)"
  zs_relink "$wrong" || note="the link could not be replaced"
  t_link="$(zs_link_seen "$id" 25)"
  sleep 3
  probe "e3-$id-fresh" -- report || note="the fresh probe did not report"      # a process started now: Foundation, libc, WKWebView
  zs_reap "$zs_watch_pid" 15
  zs_step "$id" E3 wrong-prefix link "$zone" "$t0" "$t_link" "linkWanted=$wrong" "fresh=e3-$id-fresh.json" "note=$note"
}

# zs_webkit_freeze ID  What the lock of U8.4, scoped to an app's bundle and process tree, does to a WebKit
# page: Safari's own processes are stopped (SIGSTOP) for 10 s while its page and the page's worker go on
# being counted, by the page's own clock (a reading taken during the stop counts even if its report only
# arrives later), then SIGCONT and 4 s more to see the page alive. Safari's pages run in WebKit's XPC
# services (WebContent, Networking), which launchd starts: which of them run, their parents, and whom
# launchd holds responsible for them are recorded while Safari is stopped. No sudo for the signals: Safari
# runs as this user.
zs_webkit_freeze() {
  local id="$1" main pid name t_stop t_cont
  if ! zs_afford $(( zs_cost_webkit + zs_tail )); then
    zs_skipped "$id" E2 webkit-freeze safari budget
    return 0
  fi
  if ! grep -q -x safari "$data/e23-browsers-installed.txt" 2>/dev/null; then
    zs_skipped "$id" E2 webkit-freeze safari "Safari is not installed"
    return 0
  fi
  main="$(zs_json_field "$data/launch-e23-safari.json" pid)"
  if [ -z "$main" ] || ! ps -o comm= -p "$main" 2>/dev/null | grep -q 'Safari$'; then
    # No usable launch record (a launch can report a failure and still happen, DESIGN.md §5): the one Safari running.
    main="$(pgrep -x Safari 2>/dev/null | head -n 1)"
  fi
  if [ -z "$main" ]; then
    zs_skipped "$id" E2 webkit-freeze safari "Safari is not running"
    return 0
  fi
  zs_family "$main" | awk -v self="$$" 'NF && $1 != self { print $1 "\tsafari" }' | sort -u -k1,1 >"$zs_work/webkit-scan.txt"
  : >"$zs_work/webkit-pids.txt"
  t_stop="$(zs_now)"
  while IFS="$zs_tab" read -r pid name; do
    kill -STOP "$pid" 2>/dev/null && printf '%s\t%s\t1\n' "$pid" "$name" >>"$zs_work/webkit-pids.txt"
  done <"$zs_work/webkit-scan.txt"
  python3 "$zs_dir/zonelab.py" freeze-record "$zs_work/webkit-pids.txt" "$zs_work/webkit-scan.txt" "$t_stop" "$(zs_now)" \
    >"$zs_work/webkit-$id.json" 2>>"$ZC_RESULTS/logs/e23-freeze.txt"
  python3 "$zs_dir/zonelab.py" webkit-services "$main" >"$zs_work/webkit-services-$id.json" 2>>"$ZC_RESULTS/logs/e23-freeze.txt"
  zs_sleep_until "$t_stop" 10
  t_cont="$(zs_now)"
  while IFS="$zs_tab" read -r pid _; do kill -CONT "$pid" 2>/dev/null; done <"$zs_work/webkit-pids.txt"
  rm -f "$zs_work/webkit-pids.txt"
  sleep 4
  zs_step "$id" E2 webkit-freeze safari:sigstop safari "$t_stop" "" "tCont:=$t_cont" "safariPid:=$main" \
    "stopped:=$(cat "$zs_work/webkit-$id.json" 2>/dev/null)" "webkitServices:=$(cat "$zs_work/webkit-services-$id.json" 2>/dev/null)"
}

# What the privacy subsystem and the zone's own processes logged while the lab ran.
zs_lab_logs() {
  local minutes="$1"
  if ! zs_afford 110; then
    printf 'not read: the time budget\n' >"$ZC_RESULTS/logs/e23-tcc.txt"
    return 0
  fi
  zs_bounded 45 "$zs_work/lab-tcc.txt" sudo -n /usr/bin/log show --last "${minutes}m" --style compact --predicate 'subsystem == "com.apple.TCC"'
  grep -i -E 'zcspike|systemsetup|tzlink' "$zs_work/lab-tcc.txt" | tail -n 200 | python3 "$zs_dir/zonelab.py" redact >"$ZC_RESULTS/logs/e23-tcc.txt"
  zs_bounded 45 "$zs_work/lab-zone-log.txt" sudo -n /usr/bin/log show --last "${minutes}m" --info --style compact \
    --predicate 'process == "tzlinkd" OR process == "systemsetup" OR process == "timed" OR process == "org.zcspike.svc" OR (process == "launchd" AND eventMessage CONTAINS "org.zcspike")'
  python3 "$zs_dir/zonelab.py" redact <"$zs_work/lab-zone-log.txt" | tail -n 400 >"$ZC_RESULTS/logs/e23-zone-log.txt"
}

zs_lab() {
  local want_e2=0 want_e3=0 wanted="" experiment console seconds started
  [ "$zs_lab_ran" = 1 ] && return 0
  zs_lab_ran=1
  started=$(date +%s)
  for experiment in $experiments; do
    case "$experiment" in
      E2) want_e2=1; wanted="$wanted E2" ;;
      E3) want_e3=1; wanted="$wanted E3" ;;
    esac
  done
  zs_done="$zs_done E2 E3"
  # The observers, the two controls, variant (a) and the analysis: less than this left, and nothing can be learned.
  if ! zs_afford $(( 400 + zs_tail )); then
    for experiment in $wanted; do verdict "$experiment" INCONCLUSIVE "not run: too little of the job's time budget was left for the lab"; done
    return 0
  fi
  if ! zs_build_wait $(( 400 + zs_tail )); then
    for experiment in $wanted; do verdict "$experiment" INCONCLUSIVE "the native helper could not be built (logs/zcspike-build.txt)"; done
    return 0
  fi
  if [ "$want_e2" = 1 ] && ! zs_install_helper; then
    verdict E2 INCONCLUSIVE "the helper could not be installed as a root-owned binary"
    want_e2=0
    wanted="${wanted/ E2/}"
  fi
  : >"$data/e23-steps.jsonl"
  : >"$data/e23-ticks.jsonl"
  : >"$data/e23-probes.jsonl"
  : >"$data/e23-observers.jsonl"
  zs_touch_zone
  zs_btm lab-before
  seconds=$(( $(zs_left) + 120 ))
  [ "$seconds" -lt 300 ] && seconds=300
  zs_observers_start "$seconds"
  zs_browsers_start "$seconds"
  sleep 3                                   # every observer reports the starting zone at least once
  zs_change E2-0 E2 systemsetup America/New_York        # the control: from the session, as S10 did it
  if [ "$want_e2" = 1 ]; then
    console="$(stat -f %u /dev/console 2>/dev/null || true)"
    zs_change E2a E2 daemon:systemsetup Asia/Tokyo
    case "$console" in
      ""|0|*[!0-9]*) zs_skipped E2b E2 daemon:asuser Europe/Berlin "no user owns the console" ;;
      *) zs_change E2b E2 "daemon:asuser:$console" Europe/Berlin ;;
    esac
    zs_change E2c E2 daemon:link America/Sao_Paulo com.apple.system.timezone SignificantTimeChangeNotification
  fi
  zs_change E3A E3 systemsetup Australia/Sydney         # the second control of E2, and E3's baseline
  if [ "$want_e3" = 1 ]; then
    zs_change E3B E3 link Asia/Dubai
    zs_change E3B1 E3 link+significant Asia/Bangkok
    zs_change E3B2 E3 link Asia/Kolkata
    zs_key E3C0 ""
    zs_key E3CP "" positive
    zs_key E3C1 com.apple.system.timezone
    zs_key E3C2 SignificantTimeChangeNotification
    zs_wrong E3D Pacific/Honolulu
    wanted="$wanted E3-B1 E3-B2 E3-C E3-D"
  fi
  # Last, as it changes no zone: what a lock scoped to the app's bundle does to a WebKit page.
  if [ "$want_e2" = 1 ]; then zs_webkit_freeze E2W; fi
  zs_browsers_stop
  zs_observers_stop
  zs_uninstall_helper
  zs_restore_link
  zs_btm lab-after
  zs_lab_logs "$(zs_minutes_since "$started")"
  python3 "$zs_dir/zonelab.py" lab "$data" >"$zs_work/lab-verdicts.txt" 2>"$ZC_RESULTS/logs/e23-analysis.txt"
  if [ "$want_e2" = 1 ]; then wanted="$wanted E2a E2b E2c E2-layers E2-freeze E2-freeze-webkit"; fi
  # shellcheck disable=SC2086  # the experiment ids are separate words on purpose
  zs_record_verdicts "$zs_work/lab-verdicts.txt" $wanted
}

# --- E5: what a sandboxed app can read ----------------------------------------------------------------

# zs_e5_root KEY=VALUE...  One line of what root sees (e5-root.jsonl; the analysis merges the lines).
zs_e5_root() { json_line "$data/e5-root.jsonl" "$@"; }

# zs_root_has COMMAND...  "true" or "false": whether root's command succeeds.
zs_root_has() { if sudo -n "$@" >/dev/null 2>&1; then echo true; else echo false; fi; }

# zs_log_count WHO OUT  `log show` in the window for systemsetup and for the marker line E5 logged itself
# (with logger: a line root is sure to see, whatever systemsetup logs), as root, as this (admin) user or
# as the standard user. Sets zs_count_setup and zs_count_marker; both empty when the call failed.
zs_log_predicate='process == "systemsetup" OR process == "logger"'
zs_log_marker="zcspike e5 log marker"
zs_count_setup=""
zs_count_marker=""
zs_log_count() {
  local who="$1" out="$2"
  zs_count_setup=""
  zs_count_marker=""
  case "$who:$zs_log_mode" in
    root:window) zs_capture 45 "$out" sudo -n /usr/bin/log show --start "$zs_log_start" --end "$zs_log_end" --style compact --predicate "$zs_log_predicate" ;;
    root:*) zs_capture 45 "$out" sudo -n /usr/bin/log show --last "$(zs_minutes_since "$zs_log_from")m" --style compact --predicate "$zs_log_predicate" ;;
    admin:window) zs_capture 45 "$out" /usr/bin/log show --start "$zs_log_start" --end "$zs_log_end" --style compact --predicate "$zs_log_predicate" ;;
    admin:*) zs_capture 45 "$out" /usr/bin/log show --last "$(zs_minutes_since "$zs_log_from")m" --style compact --predicate "$zs_log_predicate" ;;
    std:window) zs_capture 45 "$out" sudo -n -u "$zs_std_user" /usr/bin/log show --start "$zs_log_start" --end "$zs_log_end" --style compact --predicate "$zs_log_predicate" ;;
    std:*) zs_capture 45 "$out" sudo -n -u "$zs_std_user" /usr/bin/log show --last "$(zs_minutes_since "$zs_log_from")m" --style compact --predicate "$zs_log_predicate" ;;
  esac || return 1
  zs_count_setup="$(grep -c 'systemsetup\[' "$out" 2>/dev/null || true)"
  zs_count_marker="$(grep -c -F "$zs_log_marker" "$out" 2>/dev/null || true)"
}

# zs_ps_shows_helper USER-COMMAND...  How many lines of `ps -axo comm` name the helper. Without root, ps
# cannot read the arguments of root's process and prints its short name in parentheses (adv_cmds ps).
zs_ps_count() { "$@" /bin/ps -axo comm 2>/dev/null | grep -c -E "(^|/|\()org\.zcspike\.svc\)?[[:space:]]*$" || true; }

# zs_traces plain|sandboxed  Starts one copy of ZCTraces through LaunchServices and waits for its report,
# with the helper running right before it (checked, and started again if it stopped).
zs_traces() {
  local which="$1" app identifier out name waited=0 container running=false preboot_path="" key
  case "$which" in
    plain) app="$zs_work/ZCTraces.app"; identifier=org.zcspike.traces; key=helperRunningBeforePlain ;;
    *) app="$zs_work/ZCTracesSandboxed.app"; identifier=org.zcspike.traces.sandboxed; key=helperRunningBeforeSandboxed ;;
  esac
  out="$data/e5-traces-$which.json"
  if ! zs_afford 170; then
    zs_e5_root "skipped-traces-$which=the time budget"
    return 1
  fi
  [ -d "$app" ] || return 1
  if ! pgrep -x "$zs_label" >/dev/null 2>&1; then
    sudo -n /bin/launchctl kickstart "system/$zs_label" >/dev/null 2>&1
    zs_wait_process "$zs_label" 10
  fi
  pgrep -x "$zs_label" >/dev/null 2>&1 && running=true
  zs_e5_root "$key:=$running"
  preboot_path="$(zs_preboot_find 2>/dev/null || true)"
  [ -n "$preboot_path" ] && preboot_path="$preboot_path/etc/localtime"
  name="$(basename "$out")"
  container="$HOME/Library/Containers/$identifier/Data/tmp"
  rm -f "$out" "$container/$name"
  if [ "$zs_log_mode" = window ]; then
    open -n -g "$app" --args --out "$out" --label "$zs_label" --process "$zs_label" --marker "$zs_marker_key" \
      --preboot-link "$preboot_path" --log-start "$zs_log_start" --log-end "$zs_log_end" \
      --log-from "$zs_log_from" --log-to "$zs_log_to" --log-marker "$zs_log_marker" || return 1
  else
    open -n -g "$app" --args --out "$out" --label "$zs_label" --process "$zs_label" --marker "$zs_marker_key" \
      --preboot-link "$preboot_path" --log-last "$(zs_minutes_since "$zs_log_from")" \
      --log-from "$zs_log_from" --log-to "$zs_log_to" --log-marker "$zs_log_marker" || return 1
  fi
  while [ "$waited" -lt 240 ]; do
    [ -s "$out" ] && return 0
    if [ -s "$container/$name" ]; then cp "$container/$name" "$out"; return 0; fi
    sleep 0.5; waited=$(( waited + 1 ))
  done
  pkill -f "$app/Contents/MacOS/zctraces" 2>/dev/null
  return 1
}

# zs_e5_standard  What a standard (not admin) user reads: an account made for this and deleted again.
zs_e5_standard() {
  local password preboot
  if ! zs_afford 160; then
    zs_e5_root "skipped-standard-user=the time budget"
    return 0
  fi
  password="$(python3 -c 'import secrets; print(secrets.token_hex(12))')"
  # Not through zs_capture: its record would carry the password (random, and the account goes again).
  if ! sudo -n /usr/sbin/sysadminctl -addUser zcspikestd -fullName "zcspike standard user" -password "$password" \
       >"$ZC_RESULTS/logs/e5-adduser.txt" 2>&1 </dev/null; then
    zs_e5_root "skipped-standard-user=the account could not be made (logs/e5-adduser.txt)"
    return 0
  fi
  zs_std_user=zcspikestd
  zs_log_count std "$zs_work/e5-log-standard.txt"
  preboot="$(zs_preboot_find 2>/dev/null || true)"
  json_line "$data/e5-standard.json" "user=$zs_std_user" "adminGroup:=$(id -Gn "$zs_std_user" 2>/dev/null | tr ' ' '\n' | grep -c -x admin)" \
    "logSystemsetupLines:=${zs_count_setup:-null}" "logMarkerLines:=${zs_count_marker:-null}" \
    "logExit:=$(sed -n 's/^exit: //p' "$zs_work/e5-log-standard.txt" | head -n 1)" \
    "psShowsHelper:=$(zs_ps_count sudo -n -u "$zs_std_user")" \
    "launchDaemonsListed:=$(sudo -n -u "$zs_std_user" /bin/ls /Library/LaunchDaemons 2>/dev/null | grep -c -x -F "$zs_label.plist")" \
    "prebootLinkReadable:=$(if [ -n "$preboot" ] && sudo -n -u "$zs_std_user" /usr/bin/readlink "$preboot/etc/localtime" >/dev/null 2>&1; then echo true; else echo false; fi)"
  zs_capture 60 "$zs_work/e5-deluser.txt" sudo -n /usr/sbin/sysadminctl -deleteUser "$zs_std_user" && zs_std_user=""
}

# Zone names this job moved to, in the stores of preferences: a file that keeps them is a trace.
zs_residue() {
  local file
  sudo -n /usr/bin/grep -r -l -a -F -e America/Sao_Paulo -e Asia/Kolkata -e Pacific/Honolulu -e Australia/Sydney -e Asia/Dubai \
    -e Europe/Berlin -e Asia/Bangkok /Library/Preferences /private/var/db/timed /private/var/root/Library/Preferences "$HOME/Library/Preferences" 2>/dev/null \
    | while IFS= read -r file; do
        printf '%s\t%s\n' "$file" "$(sudo -n /usr/bin/grep -a -o -F -e America/Sao_Paulo -e Asia/Kolkata -e Pacific/Honolulu \
          -e Australia/Sydney -e Asia/Dubai -e Europe/Berlin -e Asia/Bangkok "$file" 2>/dev/null | sort -u | tr '\n' ' ')"
      done
}

zs_e5() {
  local base marker_present=false city_a city_b preboot_copy=false
  zs_done="$zs_done E5"
  rm -f "$data/e5-traces-plain.json" "$data/e5-traces-sandboxed.json" "$data/e5-root.jsonl" "$data/e5-shell.json" "$data/e5-standard.json"
  if ! zs_afford 260; then
    verdict E5 INCONCLUSIVE "not run: too little of the job's time budget was left"
    return 0
  fi
  if ! zs_build_wait 260 || [ ! -d "$zs_work/ZCTracesSandboxed.app" ]; then
    verdict E5 INCONCLUSIVE "the traces app could not be built (logs/zcspike-build.txt)"
    return 0
  fi
  zs_btm e5-before
  # A daemon with a neutral name, running for as long as the apps look for it.
  if zs_install_helper && zs_daemon_start svc sleep 900; then zs_wait_process "$zs_label" 15; fi
  # A marker in the any-user global preferences, where the city keys live, when neither key is there.
  if ! python3 "$zs_dir/zonelab.py" citykeys | grep -q '"present": true'; then
    if sudo -n /usr/bin/defaults write /Library/Preferences/.GlobalPreferences zcspike.e5.marker -string e5; then
      zs_marker_key="zcspike.e5.marker"
    fi
  fi
  # A systemsetup call in a known window, so that there is a line in the log for everybody to look
  # for: the last one of this job, or a set to GMT (no change on a runner left at GMT) and the exact
  # text put back.
  if [ -z "$zs_last_setup_at" ]; then
    zs_touch_zone
    zs_capture 30 "$data/e5-systemsetup.txt" sudo -n /usr/sbin/systemsetup -settimezone GMT
    zs_last_setup_at=$(date +%s)
    zs_restore_link
  fi
  # And a line of our own in the log (syslog through logger), so that whether the log can be read at all
  # is tested on a line root is sure to see.
  logger -t zcspike "$zs_log_marker" 2>/dev/null
  zs_log_from=$(( zs_last_setup_at - 15 ))
  zs_log_to=$(( $(date +%s) + 15 ))
  zs_log_start="$(python3 "$zs_dir/zonelab.py" logtime "$zs_log_from")"
  zs_log_end="$(python3 "$zs_dir/zonelab.py" logtime "$zs_log_to")"
  zs_log_mode=window
  sleep 2
  # What root sees, first: what there is to read at all.
  zs_log_count root "$zs_work/e5-log-root.txt"
  if [ -z "$zs_count_setup" ]; then
    zs_log_mode=last            # the window form was not taken [unverified]: everybody reads the last minutes instead
    zs_log_count root "$zs_work/e5-log-root.txt"
  fi
  city_a="$(zs_root_has /usr/bin/defaults read /Library/Preferences/.GlobalPreferences com.apple.preferences.timezone.selected_city)"
  city_b="$(zs_root_has /usr/bin/defaults read /Library/Preferences/.GlobalPreferences com.apple.TimeZonePref.Last_Selected_City)"
  if [ -n "$zs_marker_key" ]; then
    marker_present="$(zs_root_has /usr/bin/defaults read /Library/Preferences/.GlobalPreferences "$zs_marker_key")"
  fi
  base="$(zs_preboot_find 2>/dev/null || true)"
  if [ -n "$base" ] && sudo -n /bin/test -L "$base/etc/localtime"; then preboot_copy=true; fi
  zs_e5_root "logMode=$zs_log_mode" "logSystemsetupLines:=${zs_count_setup:-null}" "logMarkerLines:=${zs_count_marker:-null}" \
    "cityKeys:={\"com.apple.preferences.timezone.selected_city\": $city_a, \"com.apple.TimeZonePref.Last_Selected_City\": $city_b}" \
    "marker=$zs_marker_key" "markerPresent:=$marker_present" \
    "globalPreferencesFile:=$(zs_root_has /bin/test -f /Library/Preferences/.GlobalPreferences.plist)" \
    "timezoneAutoKey:=$(zs_root_has /usr/bin/defaults read /Library/Preferences/com.apple.timezone.auto Active)" \
    "timedPreferences:=$(zs_root_has /bin/test -f /private/var/db/timed/Library/Preferences/com.apple.timed.plist)" \
    "prebootVolume:=$(zs_root_has /bin/test -d /System/Volumes/Preboot)" "prebootCopy:=$preboot_copy" \
    "launchDaemonPlist:=$(zs_root_has /bin/test -f "/Library/LaunchDaemons/$zs_label.plist")" \
    "linkCtimeNs:=$(python3 -c 'import os; print(os.lstat("/private/etc/localtime").st_ctime_ns)' 2>/dev/null || echo null)"
  zs_traces plain || echo "the plain traces app did not report" >&2
  zs_traces sandboxed || echo "the sandboxed traces app did not report" >&2

  # The same questions from the admin user's shell (not root).
  if zs_afford 110; then
    zs_log_count admin "$zs_work/e5-log-admin.txt"
    json_line "$data/e5-shell.json" "user=$(id -un)" "adminGroup:=$(id -Gn | tr ' ' '\n' | grep -c -x admin)" \
      "logSystemsetupLines:=${zs_count_setup:-null}" "logMarkerLines:=${zs_count_marker:-null}" \
      "logExit:=$(sed -n 's/^exit: //p' "$zs_work/e5-log-admin.txt" | head -n 1)" \
      "helperRunning:=$(if pgrep -x "$zs_label" >/dev/null 2>&1; then echo true; else echo false; fi)" \
      "psShowsHelper:=$(zs_ps_count)" \
      "launchDaemonsListed:=$(python3 -c 'import os,sys; print(int(sys.argv[1] in os.listdir("/Library/LaunchDaemons")))' "$zs_label.plist" 2>/dev/null || echo null)" \
      "launchctlPrintStatus:=$(launchctl print "system/$zs_label" >/dev/null 2>&1; echo $?)" \
      "prebootLinkReadable:=$(if [ -n "$base" ] && readlink "$base/etc/localtime" >/dev/null 2>&1; then echo true; else echo false; fi)"
  else
    zs_e5_root "skipped-admin-shell=the time budget"
  fi

  # A standard (not admin) user: on the hosted runners, which are thrown away, or when asked for.
  if [ "${ZC_E5_STANDARD_USER:-}" = 1 ] || { [ "${GITHUB_ACTIONS:-}" = true ] && [ "${ZC_E5_STANDARD_USER:-}" != 0 ]; }; then
    zs_e5_standard
  fi
  if zs_afford 70; then
    zs_bounded 45 "$data/e5-residue.txt" zs_residue
  else
    zs_e5_root "skipped-residue=the time budget"
  fi

  zs_daemon_stop svc
  zs_uninstall_helper
  if [ -n "$zs_marker_key" ]; then
    sudo -n /usr/bin/defaults delete /Library/Preferences/.GlobalPreferences "$zs_marker_key" >/dev/null 2>&1 && zs_marker_key=""
  fi
  zs_btm e5-after
  python3 "$zs_dir/zonelab.py" e5 "$data" >"$zs_work/e5-verdicts.txt" 2>"$ZC_RESULTS/logs/e5-analysis.txt"
  zs_record_verdicts "$zs_work/e5-verdicts.txt" E5
}

# --- cleaning up ---------------------------------------------------------------------------------

zs_cleanup() {
  local pid
  zs_thaw
  [ -n "$zs_build_pid" ] && zs_kill_tree "$zs_build_pid"
  [ -n "$zs_fs_pid" ] && zs_kill_tree "$zs_fs_pid"
  [ -n "$zs_watch_pid" ] && zs_kill_tree "$zs_watch_pid"
  if [ "$zs_lab_ran" = 1 ]; then zs_browsers_stop; fi
  zs_observers_stop
  zs_uninstall_helper
  if [ -n "$zs_marker_key" ]; then
    sudo -n /usr/bin/defaults delete /Library/Preferences/.GlobalPreferences "$zs_marker_key" >/dev/null 2>&1
    zs_marker_key=""
  fi
  if [ -n "$zs_std_user" ]; then
    sudo -n /usr/sbin/sysadminctl -deleteUser "$zs_std_user" >/dev/null 2>&1 </dev/null
    zs_std_user=""
  fi
  zs_restore_link
  for pid in $(pgrep -x zcspike-tzwatch 2>/dev/null); do kill "$pid" 2>/dev/null; done
  return 0
}
