# shellcheck shell=bash disable=SC2154,SC2024,SC2034
# The released version updating itself to this build, on the hosted Mac of ci/z3.sh, which sources
# this file after ci/z3update.sh (its stand-in for GitHub, its throw-away authority and hosts) and
# runs z3_self_update as a check right after z3_released, before the installer of this build runs.
# (SC2154, SC2034: the variables are z3.sh's and z3update.sh's; SC2024: redirections after sudo are meant
# to be the job's own files.)
#
# The released version (ci/plan.json "update_from", 0.4.0 or later: the first with an updater) is
# what a person has installed. Its own agent checks, downloads and hands over, and its own helper
# verifies and swaps in this build under the release's version (ci/e2e-builds.sh: VERSION without
# "-dev", signed under the throw-away trust that root puts into the released helper's folder as its
# test trust, here and nowhere else). The released agent checks only through a tunnel, so the run's
# VPN (the two mihomo cores of z3_vpn) is up for the step and taken down after it.
#
# What must hold after the swap:
#   - the installed version and the app's and the helper's code hashes are this build's archive's;
#   - update.result says installed, for that version; no marker, job or stage is left;
#   - one agent runs, started by launchd (the update job restarts launchd's job), and the window
#     gives no Login Items advice of any kind (the advice of 0.4.0 came from how the agent was
#     started; 0.4.1 measures the job);
#   - the protected list is the released version's;
#   - ZoneCloak opened by hand (launchd's job booted out first, so that the one opened is the agent,
#     not a second start that hands its window to launchd's) does not say the background job is
#     missing: the updated agent finds the installer's file; it then loads the job itself, and
#     launchd's job runs the agent again before the step ends (put back by hand if not).
# The installer of this build then runs over it (z3_install), as before.

# self_version  The version this build's archive for the released updater carries ("" without one).
self_version() { [ -n "$e2e" ] && [ -f "$e2e/e2e.json" ] && upd_fact self 2>/dev/null; }

# no_agent_advice NAME  The window's Overview (data/z3-overview-NAME.txt) gives no Login Items
# advice: neither the agent's nor the helper's, nor the button to Login Items. Waits up to 60 s
# (the agent's first look at its job comes within seconds of its start).
no_agent_advice() {
  local deadline=$((SECONDS + 60)) file="$data/z3-overview-$1.txt"
  while [ "$SECONDS" -lt "$deadline" ]; do
    "$zc" debug dump --page overview --lang en >"$file" 2>&1
    if grep -q '^# Overview$' "$file" && ! grep -q -E 'Allow ZoneCloak in Login Items|Open Login Items|background job' "$file"; then
      return 0
    fi
    sleep 2
  done
  echo "$1: the Overview still gives Login Items advice (or no Overview) after 60 s:"
  grep -n -E 'Login Items|background job|^# ' "$file" | head -n 20
  return 1
}

# self_down  The run's VPN, the stand-in, the hosts, the authority and the test trust, taken away:
# the steps after this one set up their own.
self_down() {
  update_clean_up keep-authority
  # The authority's files stay with it, for the update scenario; the rest goes.
  if [ -d "$upd" ]; then find "$upd" -mindepth 1 -maxdepth 1 ! -name tls -exec rm -rf {} +; fi
  stop_client
  sudo -n pkill -f "$work/node/config.yaml" 2>/dev/null
  restore_dns
}

# self_hand_opened  ZoneCloak opened by hand after the update, as the agent itself: no "background
# job is missing" after an update. (Not a regression test of the field report: on the runner the
# file is where 0.4.1 looked too; z3_job_file (b) is that test.) launchd's job runs
# the agent again at the end (the agent loads the job itself; put back by hand if it did not, with
# login_item_put_back: this step switches nothing off, so nothing is switched on and launchd keeps
# no override of it).
self_hand_opened() {
  local by_hand bad=0
  launchctl bootout "gui/$uid/$agent" 2>/dev/null
  wait_no_agent 20 || { echo "the agent did not end with its job: $(agent_pids)"; login_item_put_back; return 1; }
  open -g -a "$installed" || { echo "ZoneCloak could not be opened by hand"; login_item_put_back; return 1; }
  by_hand="$(wait_agent none 30)" || { echo "no agent after opening ZoneCloak by hand: $(agent_pids)"; login_item_put_back; return 1; }
  [ "$by_hand" != "$(agent_job_pid)" ] || { echo "the agent opened by hand is launchd's job's process"; bad=1; }
  job_missing_not_said self-hand-opened 20 || bad=1
  z3_fact selfHandOpened "byHand=$by_hand"
  # The agent opened by hand loads the job after its settling time (40 s) and leaves it the agent.
  if ! job_taken_over "$by_hand" 90; then
    bad=1
    login_item_put_back
  fi
  [ "$bad" -eq 0 ]
}

z3_self_update() {
  local sv name bad=0 want_app want_helper before_agent protected_before result tries=0
  case "$released" in
    "" | 0.1.* | 0.2.* | 0.3.*) not_run "the released version ($released) has no updater: ci/plan.json update_from names 0.4.0 or later"; return 1 ;;
  esac
  [ -n "$e2e" ] && [ -f "$e2e/e2e.json" ] || { not_run "no archives for the update scenario (ZC_E2E: the build's e2e artifact)"; return 1; }
  [ "$(upd_fact status)" = ok ] || { echo "not run: the build made no archives for the update scenario: $(upd_fact status)"; return 1; }
  sv="$(self_version)"
  [ -n "$sv" ] && [ -f "$(upd_zip "$sv")" ] && [ -f "$(upd_zip "$sv").sigstore.json" ] \
    || { echo "not run: no archive of this build as a release ($(upd_name "${sv:-?}")) or its bundle"; return 1; }
  [ -f "$e2e/trust.json" ] || { echo "not run: trust.json is missing"; return 1; }
  name="$(upd_name "$sv")"
  want_app="$(upd_fact "archives/$sv/cdhash/app")"
  want_helper="$(upd_fact "archives/$sv/cdhash/helper")"
  protected_before="$(upd_protected_ids)"
  before_agent="$(agent_pids)"
  z3_fact selfUpdate "from=$released" "to=$sv" "protected=$protected_before"
  # The released agent checks only through the tunnel.
  if ! { start_node && start_client "Z3 Node A" && point_dns_into_tunnel; }; then self_down; return 1; fi
  mkdir -p "$upd" || { self_down; return 1; }
  local candidate certs=""
  for candidate in $(openssl_candidates); do
    if python3 ci/z3040.py certs --dir "$upd/tls" --openssl "$candidate" >"$data/z3-self-certs.txt" 2>&1; then
      certs="$candidate"
      break
    fi
  done
  [ -n "$certs" ] || { echo "no openssl could make the throw-away authority:"; cat "$data/z3-self-certs.txt"; self_down; return 1; }
  if ! { upd_trust_authority && upd_point_hosts && upd_start_server; }; then self_down; return 1; fi
  sudo -n install -o root -g wheel -m 600 "$e2e/trust.json" "$helper_data/test-trust.json" || { self_down; return 1; }
  upd_trust_put=1
  upd_restart_helper || { self_down; return 1; }
  wait_status "s.get('testTrust') is True" 60 self-test-trust || { self_down; return 1; }
  upd_serve "$(upd_zip "$sv")" "$name" "$sv" "$(upd_zip "$sv").sigstore.json" || bad=1
  # 0.4.0 says "Updated to X" once it has read the job's result.
  upd_run self "$name" "^Updated to ${sv//./\\.}" 600 || bad=1
  [ "$("$zc" version 2>&1)" = "$sv" ] || { echo "the installed version reads $("$zc" version 2>&1), not $sv"; bad=1; }
  [ "$(cdhash_as_root "$installed")" = "$want_app" ] || { echo "the installed app is not this build's archive for $sv"; bad=1; }
  [ "$(cdhash_as_root "$helper")" = "$want_helper" ] || { echo "the installed helper is not this build's archive for $sv"; bad=1; }
  result="$(cat "$helper_pub/update.result" 2>/dev/null)"
  printf '%s\n' "$result" >"$data/z3-self-update-result.txt"
  printf '%s\n' "$result" | grep -qx 'outcome=installed' || { echo "update.result does not say installed: $result"; bad=1; }
  printf '%s\n' "$result" | grep -qx "version=$sv" || { echo "update.result is not about $sv"; bad=1; }
  if sudo -n test -e "$helper_data/update.marker"; then echo "the update marker is left"; bad=1; fi
  if sudo -n launchctl print "system/$label.update" >/dev/null 2>&1; then echo "the update job is left in launchd"; bad=1; fi
  while upd_stages_left; do
    [ "$tries" -lt 30 ] || { echo "a stage is left in the helper's update folder"; bad=1; break; }
    sleep 1
    tries=$((tries + 1))
  done
  wait_agent "$before_agent" 60 >/dev/null || { echo "not exactly one new agent runs (before: $before_agent, now: $(agent_pids))"; bad=1; }
  local agent_now
  agent_now="$(agent_pids)"
  case "$agent_now" in
    "" | *" "*) ;;
    *) [ "$(ps -o ppid= -p "$agent_now" | tr -d ' ')" = 1 ] || { echo "the new agent was not started by launchd"; bad=1; }
       launchctl print "gui/$uid/$agent" 2>/dev/null | grep -q "pid = $agent_now\$" \
         || { echo "the new agent is not launchd's job's process"; launchctl print "gui/$uid/$agent" 2>&1 | head -n 12; bad=1; } ;;
  esac
  no_agent_advice self-updated || bad=1
  # Only for an update that went through: otherwise the agent may not be this build's.
  [ "$bad" -ne 0 ] || self_hand_opened || bad=1
  [ "$(upd_protected_ids)" = "$protected_before" ] || { echo "the protected list changed: $protected_before, now $(upd_protected_ids)"; bad=1; }
  if [ "$bad" -ne 0 ]; then
    sudo -n cat "$helper_data/update/update.log" >"$data/z3-self-update-job.log" 2>&1
    tail -n 40 "$data/z3-self-update-job.log"
    cat "$state"/logs/*.log 2>/dev/null | grep -i -E "update|launchd|job" | tail -n 30
  fi
  self_down
  [ "$bad" -eq 0 ]
}
