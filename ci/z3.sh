#!/usr/bin/env bash
# shellcheck disable=SC2024  # every redirect after a sudo here is meant to be written by the job's own user, into its results
# Experiment Z3: ZoneCloak 0.3 end to end on a hosted Mac (spec-v2 section 6), with the release's own
# installer and uninstaller run for real, and a real VPN made of two root mihomo cores:
#
#   node    mixed port on 127.0.0.1, everything DIRECT, bound to the physical interface (so that its
#           own connections do not loop back into the tunnel), its own DNS to a real resolver
#   client  TUN on (auto-route, DNS hijacked), fake-IP DNS, global mode through a proxy entry that
#           points at the node, and its control socket where ClashX Meta keeps one
#           (/tmp/clashx_meta_*.sock), so that the agent finds it the way it finds a real client
#
# so that the agent's check of the exit goes through the client's chain and shows a node, not
# DIRECT. The protected apps are the test fixture (ci/fixturelib.sh) and Safari.
#
#   install      the installer, piped as the README says (sudo needs no password on a runner); with
#                "update_from" in ci/plan.json, as an update of that released 0.2 version, which first
#                gets rules for Safari and the fixture and its login item (they must reach the helper
#                as the protected list, and the old login item must be off)
#   parts        every file, owner, mode, pin, the right, both launchd jobs
#   self update  the released version (update_from, 0.4.0 or later) updates itself to this build with
#                its own updater, under the throw-away trust (ci/z3self.sh)
#   agent        H2-gui: one instance, under launchd; back after kill -9; after "quit" protection is
#                off and the job is unloaded for this login; loading its kept file starts it again
#   login item   the agent's job switched off and booted out, ZoneCloak opened by hand: the window
#                asks for Login Items; the job switched on again only (not loaded): within 120 s
#                launchd's job runs the agent and the advice is gone
#   job file     the job's file moved away while launchd runs the job, ZoneCloak opened by hand: no
#                "background job is missing"; the job loaded from the moved file: the advice goes and
#                launchd's job takes over; the job booted out and its file gone: the advice and its
#                button, pressed (debug press): the installer's file again, byte for byte, launchd's
#                job runs the agent within 90 s and the advice is gone
#   no probe     the system DNS set to a server outside any tunnel: none of the agent's DNS probes
#                (their name's shape) goes there (tcpdump on the physical interface; a query of
#                our own is the positive control)
#   languages    the preferred languages' regions follow the exit (WebKit's navigator.languages in
#                ZoneCloak's probe too), and the uninstaller puts them back
#   region       0.4.5: the Mac's region-info follows the exit through the app's kext (opt-in): the
#                kext is in the app or the package step said why not; its load is recorded (a
#                refusal fails nothing); loaded, the region changes and is back when the fix is off
#   selftest     the helper's read-only self-test, asked for with doctor: its verdicts on the
#                Privacy Check page, one line per check
#   follow       the agent confirms the exit through the client, the helper accepts it and moves the
#                zone (the link, and the fixture sees it)
#   freeze       the client's core stops: the fixture, Safari and Safari's WebKit processes are in
#                state T within ZC_Z3_FREEZE_LIMIT seconds (default 1)
#   reopen       the stopped fixture is killed and started again while the lock holds: the watcher
#                stops it (how long it ran is recorded)
#   thaw         the core comes back: everything runs again once the exit is confirmed
#   node         the client switches its node: frozen, then running again once confirmed
#   session      the agent says the session is ending: the apps run; then resumed: frozen again
#                (debug session-ending/-resumed, which the agent takes only while root has put the
#                test-hooks marker in the helper's public folder)
#   lan          the local-network fixes of 0.4.5 (ci/z3lan.sh), right after the fixes and before
#                the VPN (after an update from 0.4.4: none of the new fixes wanted, the Overview
#                offers them, then they are turned on): HideWiFiInfo with ipconfigVerboseOff, the
#                neutral time server, the router
#                block (tcpdump: no NAT-PMP, PCP or SSDP to the router with it on, all with it off,
#                the anchor empty and pf's reference released with it off), the kept lease (DHCP's
#                options gone while online, a forced renewal kept again, a stopping helper gives it
#                back, DHCP back with the DNS as it was)
#   priv         the privacy fixes of 0.4.6 (ci/z3priv.sh): the SMB server's NetBIOSName and
#                ServerDescription read before install (kept in the work folder only); 0.4.6's own
#                SMB handling, also after an update from 0.4.4: with the generic name off, personal
#                values written as root (put back on every exit), and with it on again recorded as
#                the originals, the keys the generic name's; the browsers' WebRTC policies (opt-in) set as the user,
#                back as before with the fix off, on again; the Chrome country reset (a Local State
#                with the three keys loses them, keeps the rest); the take-back at a bootout (what
#                an older installer does): the policies back; the SMB names left the generic name's (every
#                reading as before the bootout, never deleted) and Chrome's keys as the reset left
#                them, both still on record for the uninstaller; a rule
#                loaded into the tunnel anchor flushed by the stop, and everything applied again
#                once bootstrapped (a helper that never comes back, or does not answer, leaves every
#                later check not run); Wi-Fi off on a Mac without Wi-Fi waits (noWiFi) and changes nothing; after
#                the follow check, the tunnel guard (opt-in) with a static host route of a TEST-NET
#                node: the anchor's block and pass rules count a ping each, a pause and a dropped
#                tunnel empty it (the drop counted and held; off and on again forgets the hold), an
#                apply nobody can confirm is revoked within 90 + 45 s and held, off leaves pf as
#                before
#   dns follow   the system DNS follows the VPN (0.4.4, opt-in): off changes nothing; on, every physical
#                service's DNS points at the client's resolver while the tunnel carries the traffic;
#                put back exactly at the drop (none set by hand as none, a list as the same list), a
#                setting the user changed left alone; put back by a stopping helper, kept on record
#                by a killed one; no address or service in the helper's log (ci/z3lib.py dns-wait)
#   auth         H1-auth: the right as installed, measured with ci/z3auth.c for a throw-away admin
#                (denied without approval, granted with the password in the environment, not kept)
#   admin        the agent's own admin path with the helper's ci-auth file
#   update       0.4.0's update end to end against a stand-in for GitHub, under a throw-away trust:
#                refusals (tampered, another artifact's bundle, lying names, one broken signature,
#                submissions changed while staging)
#                with no Terminal command, the swap while frozen, not-newer and not-release, the rollback of a helper
#                that cannot start, a download redirected off the updater's hosts (ci/z3update.sh; the
#                archives come from ZC_E2E)
#   mullvad      Mullvad VPN from its own installer: recognised, its daemon root's, disconnected and
#                in its error state, and its DNS never counted as through the VPN while it is not
#                connected (ci/z3mullvad.sh)
#   uninstall    the uninstaller, piped: the original zone link is back, nothing of ZoneCloak is left
#                (no file, right, job, process or launchd override); run with the system DNS fix in
#                effect, every service's DNS is back as it was before the fix; of 0.4.6: the tunnel
#                anchor empty, no undo list, the policy keys and Chrome's keys as before, the SMB
#                names as on record (the written values)
#
# Every check is a step with its data in data/z3-*.json or data/z3-facts.jsonl; a check that cannot
# run is a failed step that says why, never a silent pass. Whatever this script changed is taken
# away again on every exit (the cores stopped, the zone link put back, the helper and the throw-away
# user removed).
#
# Needs ZC_APP (the ZoneCloak.app under test; the fixture is made from its probe) and ZC_DIST (the
# directory holding the zip, install.sh and uninstall.sh of the same build). ZC_BUILD_ID names the
# outputs. ZC_E2E is the folder of the build's e2e artifact (ci/e2e-builds.sh): without it the
# update checks are recorded as not run. ZC_Z3_BUDGET (seconds, default 3600) bounds the whole run:
# a step that does not fit is recorded as not run.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
cd "$ZC_ROOT" || exit 1
only_on_a_throwaway_machine

app="${ZC_APP:?ZC_APP is not set}"
dist="${ZC_DIST:?ZC_DIST is not set}"
id="${ZC_BUILD_ID:-local}"
data="$ZC_RESULTS/data"
work="${RUNNER_TEMP:-/tmp}/zc-z3-$id"
installed=/Applications/ZoneCloak.app
zc="$installed/Contents/MacOS/zonecloak"
label=dev.lumen.helper
agent=dev.lumen.agent
right=dev.lumen.helper.manage
helper="/Library/PrivilegedHelperTools/$label"
daemon_plist="/Library/LaunchDaemons/$label.plist"
helper_data="/Library/Application Support/$label"
helper_pub="/Library/Application Support/$label.pub"
hooks_marker="$helper_pub/test-hooks"       # TestHooks.marker: only root may make it
agent_plist="$HOME/Library/LaunchAgents/$agent.plist"
state="${ZC_HOME:-$HOME/Library/Application Support/ZoneCloak}"
uid="$(id -u)"
shell=/bin/bash
zip=""
for candidate in "$dist"/ZoneCloak-*.zip; do
  [ -f "$candidate" ] && zip="$candidate"
done
# mihomo as K1 fetches it: this version, this file (ci/spike/k1.sh).
mihomo_version="v1.19.34"
mihomo_asset="mihomo-darwin-arm64-${mihomo_version}.gz"
mihomo_sha256="1a7a20eca63fbbaec90137717465bfde488d0db2a3a79b8fadebf9b2545b6e4c"
node_port=17891
client_sock="/tmp/clashx_meta_z3$((RANDOM % 90000 + 10000)).sock"
admin_user=zcz3admin
freeze_limit="${ZC_Z3_FREEZE_LIMIT:-1}"
# How long the apps may run after the system DNS became a server on this Mac that answers for real.
# The agent asks such a server at once and the helper holds within a fraction of a second; a limit
# near the probe period (60 s) would let a hold that came by the periodic probe pass now and then.
real_dns_limit="${ZC_Z3_REAL_DNS_LIMIT:-5}"
# How long after the tunnel drops the system DNS fix may take to put every service's DNS back: the
# helper reads the routes within a second or so and restores at once, without debounce.
dns_follow_limit="${ZC_Z3_DNS_FOLLOW_LIMIT:-10}"
# How long after the client starts the fix may take to apply again: the helper waits for the
# conditions to settle and applies at most twice a minute (DNSFollow.maxAppliesPerMinute), so after
# an apply and a drop the next apply can be up to a minute and the settle away.
dns_follow_on_limit="${ZC_Z3_DNS_FOLLOW_ON_LIMIT:-100}"
budget="${ZC_Z3_BUDGET:-3600}"
started_at=$(date +%s)
pristine_link="$(readlink /etc/localtime)"
failed=0
# What the cleanup has to take away; set as things are made. The zone link and the helper are
# looked at whatever the run got to: the helper may move the zone from the moment it is installed.
cores_started=""
user_made=""
safari_started=""
# The agent as installed (started by launchd, not by LaunchServices) has its item in the menu bar:
# the system may not show an item of a process it cannot place (macOS 26 betas did not), and the
# menu is the way to the window when the window is closed.
z3_menubar() {
  local facts="$data/z3-window-facts.json"
  "$zc" debug window --page overview --lang en >"$facts" 2>&1 || { cat "$facts"; return 1; }
  screencapture -x "$ZC_RESULTS/shots/z3-menubar-$id.png" 2>/dev/null || true
  "$zc" debug window --close >/dev/null 2>&1
  python3 - "$facts" <<'PY'
import json, sys
facts = json.load(open(sys.argv[1]))
item = facts.get("statusItem") or {}
print("the menu bar item:", json.dumps(item, sort_keys=True))
sys.exit(0 if item.get("visible") and item.get("windowVisible") and item.get("onScreen") else 1)
PY
}

# The Mac's own settings as the runner had them (z3_field), put back on every exit.
field_set=""
# The field's preferred languages: two regions an exit on a runner will not have.
field_languages="en-NZ,de-AT"
pristine_languages=""
agent_override_made=""
pristine_ls="" pristine_computer="" pristine_local="" pristine_host=""
# As the field report had them: a computer name that names a person (made up), no HostName.
field_computer="Jane Appleseed's MacBook Pro"
field_local="Jane-Appleseeds-MacBook-Pro"
field_host=""

# The fixture (ci/fixturelib.sh): where the helper protects apps, under a name of its own.
fixture="$HOME/Applications/ZCZ3Fixture.app"
fixture_id="test.zcz3.Fixture"
fixture_exe="zcz3fixture"
fixture_name="ZCZ3Fixture"
report="$work/fixture-report.json"
# shellcheck source=ci/fixturelib.sh
. "$ZC_ROOT/ci/fixturelib.sh"

# --- small things ------------------------------------------------------------------------------------

z3_fact() { json_line "$data/z3-facts.jsonl" "key=$1" "${@:2}"; }
seconds_left() { echo $(( budget - ( $(date +%s) - started_at ) )); }

# check NAME FUNCTION  One check, as a step of the job; one that does not fit into the budget is
# recorded as not run, which fails it.
check() {
  local name="$1" function="$2"
  if [ "$(seconds_left)" -lt 60 ]; then
    step "z3: $name ($id)" not_run "out of time: $(seconds_left) s of the budget left"
    failed=1
    return 1
  fi
  # The take-back check booted the helper out and it never came back (ci/z3priv.sh): whatever
  # follows would fail for that alone.
  if [ -n "${priv_helper_lost:-}" ]; then
    step "z3: $name ($id)" not_run "the helper was booted out by the take-back check and did not come back (not bootstrapped again, or silent)"
    failed=1
    return 1
  fi
  step "z3: $name ($id)" "$function" && return 0
  failed=1
  return 1
}

# bounded SECONDS COMMAND...  COMMAND, given up on after SECONDS (exit 124).
bounded() {
  local limit="$1" pid waited=0
  shift
  "$@" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$((limit * 5))" ]; then
      # A command run through sudo is root's: only root can stop it.
      kill "$pid" 2>/dev/null || sudo -n kill "$pid" 2>/dev/null
      return 124
    fi
    sleep 0.2
    waited=$((waited + 1))
  done
  wait "$pid"
}

# helper_status FILE  What the helper says about itself (admin status --json, as root).
helper_status() { sudo -n "$helper" admin status --json >"$1" 2>"$1.err"; }

# status_says FILE EXPRESSION  Whether the helper's status in FILE satisfies EXPRESSION (Python,
# with the status as s).
status_says() {
  python3 -c 'import json, sys
try:
    s = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(1)
# "admin status --json" answers {"running": ..., "status": {...}}: the expressions read the status.
if isinstance(s, dict) and isinstance(s.get("status"), dict):
    s = s["status"]
sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2"
}

# status_value FILE KEY  One top-level value of the helper's status in FILE, unwrapped as status_says
# reads it; empty when there is none.
status_value() {
  python3 -c 'import json, sys
s = json.load(open(sys.argv[1]))
if isinstance(s, dict) and isinstance(s.get("status"), dict):
    s = s["status"]
value = s.get(sys.argv[2]) if isinstance(s, dict) else None
print("" if value is None else value)' "$1" "$2" 2>/dev/null
}

# wait_status EXPRESSION SECONDS NAME  Asks the helper once a second until its status satisfies
# EXPRESSION; keeps the last answer as data/z3-status-NAME.json and the time it took in the facts.
wait_status() {
  local deadline=$((SECONDS + $2)) began=$SECONDS
  while [ "$SECONDS" -lt "$deadline" ]; do
    if helper_status "$data/z3-status-$3.json" && status_says "$data/z3-status-$3.json" "$1"; then
      z3_fact status "name=$3" "seconds:=$((SECONDS - began))" "met:=true"
      return 0
    fi
    sleep 1
  done
  z3_fact status "name=$3" "seconds:=$2" "met:=false"
  echo "the helper's status did not come to say: $1 (within $2 s; last answer in data/z3-status-$3.json)"
  return 1
}

link_zone() { python3 ci/z3lib.py zone "$(readlink /etc/localtime)"; }

# same_zone A B  Two zone names stand for the same zone when their files hold the same rules.
same_zone() {
  [ -n "$1" ] && [ -n "$2" ] || return 1
  [ "$1" = "$2" ] && return 0
  cmp -s "/var/db/timezone/zoneinfo/$1" "/var/db/timezone/zoneinfo/$2"
}

# safari_pids  Safari's main process and every process in its resource coalition (its WebKit
# processes), as root sees them through the app's own probe. Empty when Safari does not run.
safari_pids() {
  local main
  main="$(pgrep -x -u "$uid" Safari | head -n 1)"
  [ -n "$main" ] || return 0
  sudo -n "$zc" probe-coalitions >"$work/coalitions.jsonl" 2>/dev/null || { echo "$main"; return 0; }
  python3 - "$work/coalitions.jsonl" "$main" "$uid" <<'PY'
import json, sys
rows = []
for line in open(sys.argv[1]):
    try:
        rows.append(json.loads(line))
    except ValueError:
        pass
main, me = int(sys.argv[2]), int(sys.argv[3])
coalition = next((row.get("resource") for row in rows if row.get("pid") == main), None)
pids = {main}
if coalition is not None:
    # The helper stops only the owner's processes: a member of another user is not looked at.
    pids |= {row["pid"] for row in rows if row.get("resource") == coalition and row.get("pid") and row.get("uid") == me}
print(" ".join(str(pid) for pid in sorted(pids)))
PY
}

protected_pids() { printf '%s %s\n' "$(fixture_pids)" "$(safari_pids)" | tr -s ' ' '\n' | grep -E '^[0-9]+$' | sort -u | tr '\n' ',' | sed 's/,$//'; }

# main_pids  The protected apps' main processes (the fixture's, Safari's): they must stay through
# every wait. The others are the apps' helpers (Safari's XPC services quit when idle), and one that
# is gone is no longer running and no longer has to be stopped (ci/z3lib.py wait --must).
main_pids() { printf '%s %s\n' "$(fixture_pids)" "$(pgrep -x -u "$uid" Safari | head -n 1)" | tr -s ' ' '\n' | grep -E '^[0-9]+$' | sort -u | tr '\n' ',' | sed 's/,$//'; }

# wait_protected WANT SECONDS NAME  Times how long until every protected process is WANT (stopped
# or running): data/z3-NAME.json.
wait_protected() {
  local pids
  pids="$(protected_pids)"
  [ -n "$pids" ] || { echo "no protected process runs to look at"; return 1; }
  python3 ci/z3lib.py wait --want "$1" --pids "$pids" --must "$(main_pids)" --timeout "$2" --label "$3" --out "$data/z3-$3.json"
}

# timed_stop NAME LIMIT COMMAND...  Starts timing every protected process, then runs COMMAND (what
# should make the helper freeze them): the time counts from before COMMAND. Fails when they were not
# all stopped within LIMIT seconds; data/z3-NAME.json says how long each took.
timed_stop() {
  local name="$1" limit="$2" pids sampler
  shift 2
  pids="$(protected_pids)"
  [ -n "$pids" ] || { echo "no protected process runs to look at"; return 1; }
  python3 ci/z3lib.py wait --want stopped --pids "$pids" --must "$(main_pids)" --timeout 15 --label "$name" --out "$data/z3-$name.json" >/dev/null &
  sampler=$!
  sleep 0.2
  "$@"
  wait "$sampler"
  python3 - "$data/z3-$name.json" "$limit" <<'PY'
import json, sys
outcome = json.load(open(sys.argv[1]))
print(json.dumps(outcome, sort_keys=True))
if outcome["all"] is None or outcome["all"] > float(sys.argv[2]) + 0.2:
    print("not every protected process was stopped within %s s of the change (0.2 s of it before the change): %s"
          % (sys.argv[2], outcome["seconds"]))
    sys.exit(1)
PY
}

# --- the VPN -----------------------------------------------------------------------------------------

physical_interface() { route -n get default 2>/dev/null | awk '$1 == "interface:" { print $2; exit }'; }

# primary_service  The network service of the interface the default route leaves by ("Ethernet").
primary_service() {
  local interface
  interface="$(physical_interface)"
  networksetup -listnetworkserviceorder 2>/dev/null | awk -v dev="$interface" '
    /^\([0-9*]+\) / { name = $0; sub(/^\([0-9*]+\) /, "", name); next }
    /Device: / { if (index($0, "Device: " dev ")") > 0) { print name; exit } }'
}

# DNS through the tunnel, the way the clients do it (Clash Verge's set_dns.sh sets the service's DNS
# to an address the tunnel's routes cover; mihomo's dns-hijack answers it): a server set by hand is not
# bound to the interface, so its queries follow the routes into utun. Put back in clean_up.
dns_service="" dns_before=""
point_dns_into_tunnel() {
  dns_service="$(primary_service)"
  [ -n "$dns_service" ] || { echo "no network service for $(physical_interface)"; return 1; }
  dns_before="$(networksetup -getdnsservers "$dns_service" 2>/dev/null | tr '\n' ' ')"
  sudo -n networksetup -setdnsservers "$dns_service" 198.18.0.2 || return 1
  z3_fact dns "service=$dns_service" "before=$dns_before"
}
restore_dns() {
  [ -n "$dns_service" ] || return 0
  case "$dns_before" in
    *"aren't any"* | "") sudo -n networksetup -setdnsservers "$dns_service" Empty ;;
    *) # shellcheck disable=SC2086
       sudo -n networksetup -setdnsservers "$dns_service" $dns_before ;;
  esac
  dns_service=""
}
dns_server() {
  local server
  server="$(scutil --dns 2>/dev/null | awk '$1 == "nameserver[0]" { print $3; exit }')"
  case "$server" in
    "" | 127.* | ::1 | 198.18.*) echo 1.1.1.1 ;;
    *) echo "$server" ;;
  esac
}

core_api() { # core_api METHOD PATH [BODY]  The client core's control socket, as root; fails on an HTTP error.
  local body=()
  [ -z "${3:-}" ] || body=(-H 'Content-Type: application/json' -d "$3")
  sudo -n curl -fsS --max-time 5 --unix-socket "$client_sock" -X "$1" ${body[@]+"${body[@]}"} "http://localhost$2"
}

select_node() { core_api PUT /proxies/GLOBAL "{\"name\":\"$1\"}" >/dev/null && z3_fact node "name=$1"; }

# tunnel_interface  The interface a packet to the internet leaves by. mihomo's auto-route adds two
# routes that cover everything (0/1 and 128/1) and leaves the default route as it was, so the
# default route is not what to ask.
tunnel_interface() { route -n get 1.1.1.1 2>/dev/null | awk '$1 == "interface:" { print $2; exit }'; }

write_configs() {
  local interface dns
  interface="$(physical_interface)"
  dns="$(dns_server)"
  z3_fact network "physical=$interface" "dns=$dns"
  mkdir -p "$work/node" "$work/client"
  printf '%s\n' "mixed-port: $node_port" "bind-address: 127.0.0.1" "allow-lan: false" "mode: direct" "log-level: info" \
    "ipv6: false" "interface-name: $interface" "find-process-mode: off" \
    "dns:" "  enable: true" "  ipv6: false" "  enhanced-mode: redir-host" "  nameserver:" "    - $dns" \
    "profile:" "  store-selected: false" "  store-fake-ip: false" >"$work/node/config.yaml"
  printf '%s\n' "mode: global" "log-level: info" "ipv6: false" "allow-lan: false" "find-process-mode: off" \
    "external-controller-unix: $client_sock" \
    "dns:" "  enable: true" "  listen: 127.0.0.1:53" "  ipv6: false" "  enhanced-mode: fake-ip" "  fake-ip-range: 198.18.0.1/16" \
    "  nameserver:" "    - $dns" \
    "tun:" "  enable: true" "  stack: system" "  auto-route: true" "  auto-detect-interface: true" "  dns-hijack:" "    - any:53" \
    "proxies:" "  - {name: \"Z3 Node A\", type: socks5, server: 127.0.0.1, port: $node_port}" \
    "  - {name: \"Z3 Node B\", type: http, server: 127.0.0.1, port: $node_port}" \
    "profile:" "  store-selected: false" "  store-fake-ip: false" >"$work/client/config.yaml"
}

start_node() {
  sudo -n "$work/bin/mihomo" -d "$work/node" -f "$work/node/config.yaml" >>"$data/z3-node.log" 2>&1 &
  cores_started=1
  local tries=0
  while ! nc -z 127.0.0.1 "$node_port" 2>/dev/null; do
    [ "$tries" -lt 100 ] || { echo "the node did not listen within 20 s"; return 1; }
    sleep 0.2
    tries=$((tries + 1))
  done
}

# start_client  The client core, its node chosen, and the default route through its tunnel.
start_client() {
  sudo -n "$work/bin/mihomo" -d "$work/client" -f "$work/client/config.yaml" >>"$data/z3-client.log" 2>&1 &
  cores_started=1
  local tries=0
  while ! core_api GET /version >/dev/null 2>&1; do
    [ "$tries" -lt 100 ] || { echo "the client core did not answer within 20 s"; return 1; }
    sleep 0.2
    tries=$((tries + 1))
  done
  select_node "${1:-Z3 Node A}" || { echo "could not choose the node"; return 1; }
  tries=0
  while case "$(tunnel_interface)" in utun*) false ;; *) true ;; esac; do
    [ "$tries" -lt 100 ] || { echo "traffic did not go through the tunnel within 20 s"; return 1; }
    sleep 0.2
    tries=$((tries + 1))
  done
  z3_fact tunnel "interface=$(tunnel_interface)"
}

stop_client() {
  sudo -n pkill -f "$work/client/config.yaml" 2>/dev/null
  local tries=0
  while pgrep -f "$work/client/config.yaml" >/dev/null 2>&1; do
    [ "$tries" -lt 50 ] || { sudo -n pkill -9 -f "$work/client/config.yaml" 2>/dev/null; break; }
    sleep 0.1
    tries=$((tries + 1))
  done
}

# --- the Mac's own settings, as the field report had them ------------------------------------------

# ls_value  Location Services as locationd keeps them (its ByHost preferences, read as _locationd
# as mSCP reads them): 1, 0, or "absent".
ls_value() {
  local value
  value="$(sudo -n -u _locationd /usr/bin/defaults -currentHost read com.apple.locationd LocationServicesEnabled 2>/dev/null)" \
    || value=absent
  echo "$value"
}

# ls_set 1|0|absent  Writes them and has locationd read them again, as the helper does it: locationd
# killed, launchd starts it again (`launchctl kickstart -k` of it is refused since macOS 14.4).
ls_set() {
  case "$1" in
    absent) sudo -n -u _locationd /usr/bin/defaults -currentHost delete com.apple.locationd LocationServicesEnabled >/dev/null 2>&1 ;;
    1) sudo -n -u _locationd /usr/bin/defaults -currentHost write com.apple.locationd LocationServicesEnabled -bool true || return 1 ;;
    *) sudo -n -u _locationd /usr/bin/defaults -currentHost write com.apple.locationd LocationServicesEnabled -bool false || return 1 ;;
  esac
  sudo -n /usr/bin/killall -9 locationd >/dev/null 2>&1 || true
  sleep 1
}

# ls_effect  Location Services as a process of this user sees them (ci/z3ls.m): 1 or 0. The file
# ls_value reads says what was written; this says what locationd took up.
# A fresh process each time, and bounded: the call waits for locationd.
ls_effect() { bounded 10 "$work/z3ls" 2>/dev/null || echo unknown; }

# wait_ls_effect WANT SECONDS  Until ls_effect says WANT.
wait_ls_effect() {
  local deadline=$((SECONDS + $2))
  until [ "$(ls_effect)" = "$1" ]; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 1
  done
}

# name_value NAME  ComputerName, LocalHostName or HostName; empty when it is not set (scutil says so
# on stderr and exits 1).
name_value() { scutil --get "$1" 2>/dev/null; }

# name_set NAME VALUE  An empty VALUE takes the name away (scutil --set with an empty name).
name_set() { sudo -n scutil --set "$1" "$2"; }

# languages_value  The user's preferred languages (AppleLanguages in the global domain), joined by
# commas; "absent" when there is none.
languages_value() {
  defaults export -g - 2>/dev/null | python3 -c 'import plistlib, sys
try:
    value = plistlib.loads(sys.stdin.buffer.read()).get("AppleLanguages")
except Exception:
    value = None
print(",".join(value) if isinstance(value, list) and value else "absent")'
}
# languages_set LIST  Sets them (LIST as languages_value prints it; "absent" deletes the key).
languages_set() {
  local list="$1" tags IFS=,
  if [ "$list" = absent ]; then defaults delete -g AppleLanguages 2>/dev/null; return 0; fi
  # shellcheck disable=SC2206  # split on the commas, as written (IFS is this function's own)
  tags=($list)
  defaults write -g AppleLanguages -array "${tags[@]}"
}
# language_regions LIST  The region subtags of LIST's tags (two letters or three digits), one per
# tag that has one, joined by commas.
language_regions() {
  python3 -c 'import re, sys
out = []
for tag in sys.argv[1].split(","):
    for part in tag.split("-")[1:]:
        if re.fullmatch(r"[A-Za-z]{2}|[0-9]{3}", part):
            out.append(part.upper())
            break
print(",".join(out))' "$1"
}
# web_languages NAME  navigator.languages as WebKit gives them to a page in a fresh copy of ZoneCloak's
# probe (a WKWebView, its WebContent process an XPC service), joined by commas; kept in the facts.
web_languages() {
  local out="$work/web-languages-$1.json" got
  rm -f "$out"
  open -n -g -W "$installed/Contents/Helpers/ZCProbe.app" --args report --out "$out" >/dev/null 2>&1 \
    || open -n -g -W "$app/Contents/Helpers/ZCProbe.app" --args report --out "$out" >/dev/null 2>&1
  got="$(python3 -c 'import json, sys
try:
    r = json.load(open(sys.argv[1]))
except Exception:
    print("unreadable"); sys.exit()
w = r.get("webkit") or {}
print(",".join(w.get("languages") or []) or ("error: " + str(w.get("error")) if w.get("error") else "none"))' "$out")"
  z3_fact webLanguages "name=$1" "languages=$got" "system=$(languages_value)"
  echo "$got"
}

# --- the checks --------------------------------------------------------------------------------------

z3_prepare() {
  rm -rf "$work" && mkdir -p "$work/bin" || return 1
  z3_fact host "sip=$(csrutil status 2>&1 | head -n 1)" "link=$pristine_link" "macos=$(sw_vers -productVersion)"
  sudo -n true || { echo "sudo needs a password on this runner"; return 1; }
  local url="https://github.com/MetaCubeX/mihomo/releases/download/$mihomo_version/$mihomo_asset" got
  curl -fsSL --retry 3 --retry-all-errors -o "$work/$mihomo_asset" "$url" || { echo "mihomo could not be downloaded"; return 1; }
  got="$(shasum -a 256 "$work/$mihomo_asset" | cut -d' ' -f1)"
  [ "$got" = "$mihomo_sha256" ] || { echo "the downloaded mihomo is not the file recorded: $got"; return 1; }
  gunzip -c "$work/$mihomo_asset" >"$work/bin/mihomo" && chmod 755 "$work/bin/mihomo" || return 1
  xcrun clang -O1 -Wall -mmacosx-version-min=15.0 -framework Security -o "$work/z3auth" ci/z3auth.c || { echo "z3auth did not build"; return 1; }
  xcrun clang -O1 -Wall -fobjc-arc -mmacosx-version-min=15.0 -framework Foundation -framework CoreLocation -o "$work/z3ls" ci/z3ls.m \
    || { echo "z3ls did not build"; return 1; }
  printf '<!doctype html><title>z3</title><p>z3</p><script>new Worker(URL.createObjectURL(new Blob(["setInterval(()=>{},1000)"])));</script>\n' \
    >"$work/page.html"
  mkdir -p "$HOME/Applications"
  rm -rf "$fixture"
  build_fixture || { echo "the fixture could not be made"; return 1; }
  write_configs
}

# The field report's Mac, before ZoneCloak is installed: Location Services on, a computer name that
# names a person, no HostName set. The helper has to turn them off and give the names of the model
# (the lock holds the apps while Location Services are on or cannot be read), and the uninstaller
# has to put them back as they were.
z3_field() {
  pristine_ls="$(ls_value)"
  pristine_computer="$(name_value ComputerName)"
  pristine_local="$(name_value LocalHostName)"
  pristine_host="$(name_value HostName)"
  field_set=1
  z3_fact pristine "locationServices=$pristine_ls" "computerName=$pristine_computer" "localHostName=$pristine_local" \
    "hostName=$pristine_host" "automaticZone=$(sudo -n defaults read /Library/Preferences/com.apple.timezone.auto Active 2>&1 | head -n 1)"
  ls_set 1 || { echo "Location Services could not be switched on"; return 1; }
  pristine_languages="$(languages_value)"
  languages_set "$field_languages" || { echo "the preferred languages could not be set"; return 1; }
  [ "$(languages_value)" = "$field_languages" ] || { echo "the preferred languages read $(languages_value)"; return 1; }
  web_languages field >/dev/null
  if ! { name_set ComputerName "$field_computer" && name_set LocalHostName "$field_local"; }; then
    echo "the names could not be set"
    return 1
  fi
  # Unset, as on the field report's Mac; where it cannot be taken away, the step goes on with it set.
  name_set HostName "" || true
  field_host="$(name_value HostName)"
  local tries=0
  until [ "$(ls_value)" = 1 ]; do
    [ "$tries" -lt 20 ] || { echo "Location Services do not read as on: $(ls_value)"; return 1; }
    sleep 0.5
    tries=$((tries + 1))
  done
  [ "$(name_value ComputerName)" = "$field_computer" ] || { echo "the computer name reads '$(name_value ComputerName)'"; return 1; }
  wait_ls_effect 1 20 || { echo "Location Services are on in the file and not in effect: $(ls_effect)"; return 1; }
  z3_fact field "locationServicesInEffect=$(ls_effect)" "locationServices=$(ls_value)" "computerName=$(name_value ComputerName)" "localHostName=$(name_value LocalHostName)" \
    "hostName=$field_host"
}

# The fixes the field report's Mac needed, made by the helper on its own: Location Services off and
# the names those of the model; nothing about them left on the lock.
z3_fixes() {
  local bad=0 computer local_name
  wait_status "s.get('fixes', {}).get('locationServicesOff') == 'applied' and s.get('fixes', {}).get('genericComputerName') == 'applied'" \
    120 fixes || bad=1
  status_says "$data/z3-status-fixes.json" \
    "not ({'locationServicesOn', 'locationServicesUnreadable', 'automaticZoneOn', 'automaticZoneUnreadable'} & set(s.get('lock', {}).get('reasons', [])))" \
    || { echo "the lock still names Location Services or the automatic zone: see data/z3-status-fixes.json"; bad=1; }
  [ "$(ls_value)" = 0 ] || { echo "Location Services read $(ls_value), not off"; bad=1; }
  # Off in effect, not only in the file: locationd took the helper's write up.
  wait_ls_effect 0 20 || { echo "Location Services are off in the file and still on in effect: $(ls_effect)"; bad=1; }
  computer="$(name_value ComputerName)"
  local_name="$(name_value LocalHostName)"
  case "$computer $local_name" in
    *Jane* | *Appleseed*) echo "a name still names the person: '$computer', '$local_name'"; bad=1 ;;
  esac
  # 0.4.1: a HostName that was not set is set to the model's name too (else the kernel's host name
  # comes from DHCP or the provider's reverse lookup of the address).
  case "$(name_value HostName)" in
    "") echo "HostName is still not set"; bad=1 ;;
    *Jane* | *Appleseed*) echo "HostName names the person: '$(name_value HostName)'"; bad=1 ;;
  esac
  z3_fact fixes "locationServicesInEffect=$(ls_effect)" "locationServices=$(ls_value)" "computerName=$computer" "localHostName=$local_name" "hostName=$(name_value HostName)"
  # The installed copy is no copy "not installed".
  "$zc" debug dump --page overview --lang en >"$data/z3-agent-overview-fixes.txt" 2>&1
  grep -q '^# Overview$' "$data/z3-agent-overview-fixes.txt" || { echo "the agent gave no Overview page:"; cat "$data/z3-agent-overview-fixes.txt"; bad=1; }
  if grep -q "ZoneCloak Is Not Installed" "$data/z3-agent-overview-fixes.txt"; then echo "the installed window says it is not installed"; bad=1; fi
  [ "$bad" -eq 0 ]
}

# A DNS server on this Mac that answers for real (not fake-IP): every A question gets 203.0.113.9.
# It listens on 127.0.0.2, a loopback address of its own, as the client core has 127.0.0.1.
real_dns_started=""
start_real_dns() {
  sudo -n ifconfig lo0 alias 127.0.0.2 up || return 1
  rm -f "$work/dns.stop"
  real_dns_started=1
  sudo -n "$(command -v python3)" "$ZC_ROOT/ci/z3lib.py" dns-answer --address 127.0.0.2 --answer 203.0.113.9 \
    --stop "$work/dns.stop" --timeout 900 --out "$data/z3-real-dns.json" >/dev/null 2>"$data/z3-real-dns.err" &
  local tries=0
  until [ "$(python3 "$ZC_ROOT/ci/z3lib.py" dns-ask --address 127.0.0.2 --name z3probe.invalid --timeout 1 2>/dev/null)" = 203.0.113.9 ]; do
    [ "$tries" -lt 30 ] || { echo "the DNS server on 127.0.0.2 does not answer"; cat "$data/z3-real-dns.err" 2>/dev/null; return 1; }
    sleep 0.5
    tries=$((tries + 1))
  done
}
stop_real_dns() {
  [ -n "$real_dns_started" ] || return 0
  touch "$work/dns.stop" 2>/dev/null
  sleep 0.5
  sudo -n pkill -f "z3lib.py dns-answer" 2>/dev/null
  sudo -n ifconfig lo0 -alias 127.0.0.2 2>/dev/null
  real_dns_started=""
}

# The field report's DNS: the system's DNS server on this Mac, answered by a program there.
# 1. One that answers for real (127.0.0.2): names may be looked up outside the VPN, so the lock
#    holds the apps, and the window asks for fake-IP DNS. What the agent probed of the DNS before
#    the change must not count (it said fake-IP: the tunnel's DNS).
# 2. The client core answering on 127.0.0.1 in fake-IP mode, from where anyone could have put it,
#    so that its socket alone would not do: the helper takes it for the client's on the agent's
#    probe (a random name answered with a fake address), and the apps run again with the exit
#    confirmed. Before 0.3.1 the lock held them for good.
# Each half starts from the other's end state, so neither can pass on what held before the switch.
z3_loopback_dns() {
  local outcome=0 advice='' tries=0
  [ -n "$dns_service" ] || { echo "the DNS was not set by the VPN step"; return 1; }
  start_real_dns || { stop_real_dns; return 1; }
  sudo -n lsof -nP -iUDP:53 >"$data/z3-dns-listeners.txt" 2>&1
  sudo -n networksetup -setdnsservers "$dns_service" 127.0.0.2 || { stop_real_dns; return 1; }
  z3_fact dns "service=$dns_service" "now=127.0.0.2 (real answers)"
  # Longer than the agent's probe period (60 s), and judged by the time it took: held only at the
  # next periodic probe means that the probe after the change spoke of the DNS of before (the
  # system resolver takes a moment to take a change up), and the apps ran on this server meanwhile.
  local began=$SECONDS took
  wait_status "'dnsUnknown' in s.get('lock', {}).get('reasons', []) and s.get('lock', {}).get('frozen')" 90 real-dns \
    || { echo "a DNS server on this Mac that answers for real did not hold the apps"; outcome=1; }
  took=$((SECONDS - began))
  z3_fact realDNS "heldAfter:=$took"
  if [ "$outcome" -eq 0 ] && [ "$took" -gt "$real_dns_limit" ]; then
    echo "the apps were held only after $took s (the limit is $real_dns_limit s): until then they ran with a DNS server that answers for real"
    outcome=1
  fi
  [ "$outcome" -ne 0 ] || wait_protected stopped 30 real-dns || outcome=1
  # The probe's answer comes a moment after the change: until then the window gives the general step.
  while [ "$tries" -lt 30 ]; do
    "$zc" debug dump --page overview --lang en >"$data/z3-agent-overview-real-dns.txt" 2>&1
    if grep -q '^! Set DNS Mode to Fake-IP$' "$data/z3-agent-overview-real-dns.txt"; then advice=yes; break; fi
    sleep 0.5
    tries=$((tries + 1))
  done
  [ -n "$advice" ] || { echo "the window does not ask for fake-IP DNS:"; cat "$data/z3-agent-overview-real-dns.txt"; outcome=1; }
  # Still held once the advice is there: no later word of the agent let them go.
  if ! { helper_status "$data/z3-status-real-dns-held.json" \
         && status_says "$data/z3-status-real-dns-held.json" "'dnsUnknown' in s.get('lock', {}).get('reasons', []) and s.get('lock', {}).get('frozen')"; }; then
    echo "the apps did not stay held on the DNS server that answers for real"
    outcome=1
  fi
  sudo -n networksetup -setdnsservers "$dns_service" 127.0.0.1 || outcome=1
  z3_fact dns "service=$dns_service" "now=127.0.0.1 (the client core, fake-IP)"
  wait_status "'dnsUnknown' not in s.get('lock', {}).get('reasons', []) and not s.get('lock', {}).get('frozen') \
and s.get('exit', {}).get('state') == 'confirmed'" 180 loopback-dns || outcome=1
  wait_protected running 60 loopback-dns || outcome=1
  "$zc" debug dump --page overview --lang en >"$data/z3-agent-overview-loopback-dns.txt" 2>&1
  grep -q '^  DNS mode: Fake-IP$' "$data/z3-agent-overview-loopback-dns.txt" || { echo "the window does not say fake-IP DNS"; outcome=1; }
  if [ "$outcome" -ne 0 ]; then
    cat "$data/z3-agent-overview-loopback-dns.txt" "$data/z3-dns-listeners.txt"
    scutil --dns 2>&1 | head -n 20
  fi
  # Back into the tunnel, as the checks after this one were written for.
  sudo -n networksetup -setdnsservers "$dns_service" 198.18.0.2
  stop_real_dns
  return "$outcome"
}

# --- the system DNS following the VPN (0.4.4) ---------------------------------------------------------

# dns_snapshot FILE  Every physical service's DNS as networksetup reads it (ci/z3lib.py: the enabled
# services of en and bridge devices, as the helper picks them). In the run's work folder only: it
# names the services.
dns_snapshot() { python3 ci/z3lib.py dns-snapshot --out "$1" >/dev/null; }

# wait_dns SECONDS NAME ARGS...  Until every physical service reads what ARGS say (--all VALUE, or
# --same FILE, with --service NAME --value VALUE for one of them); data/z3-dns-NAME.json says how
# long it took and how many did not, never which or what.
wait_dns() {
  local limit="$1" what="$2"
  shift 2
  python3 ci/z3lib.py dns-wait --timeout "$limit" --label "$what" --out "$data/z3-dns-$what.json" "$@" >/dev/null
}

# dns_of SERVICE  One service's DNS as networksetup prints it, on one line.
dns_of() { networksetup -getdnsservers "$1" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//'; }

# set_fixes FIX...  The fixes the helper is to have, as the window's request asks for them, as root.
set_fixes() { sudo -n "$helper" admin set-fixes "$@" >/dev/null; }

# wanted_fixes FILE  The fixes the helper's status in FILE has wanted (each it reports as anything
# but notWanted), as admin set-fixes takes them.
wanted_fixes() {
  python3 - "$1" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
if isinstance(s, dict) and isinstance(s.get("status"), dict):
    s = s["status"]
print(" ".join(k for k, v in sorted((s.get("fixes") or {}).items()) if v != "notWanted"))
PY
}

# helper_log  The helper's log (root's), as text.
helper_log() { sudo -n sh -c "cat '$helper_data'/log/*.log" 2>/dev/null; }
# helper_log_count PATTERN  How many lines of the helper's log match PATTERN.
helper_log_count() { helper_log | grep -c -e "$1"; }

# wait_log_count PATTERN MORE_THAN SECONDS  Until more than MORE_THAN lines of the helper's log match.
wait_log_count() {
  local deadline=$((SECONDS + $3))
  while [ "$SECONDS" -lt "$deadline" ]; do
    [ "$(helper_log_count "$1")" -le "$2" ] || return 0
    sleep 0.5
  done
  return 1
}

# dump_says NAME PATTERN SECONDS  The agent's Overview (debug dump) until a line matches PATTERN:
# data/z3-agent-overview-NAME.txt. The agent takes the helper's status in at its next heartbeat.
dump_says() {
  local deadline=$((SECONDS + $3))
  while [ "$SECONDS" -lt "$deadline" ]; do
    "$zc" debug dump --page overview --lang en >"$data/z3-agent-overview-$1.txt" 2>&1
    grep -q -e "$2" "$data/z3-agent-overview-$1.txt" && return 0
    sleep 1
  done
  return 1
}

# helper_pid  The pid launchd gives for the helper's job; empty when it runs none.
helper_pid() { sudo -n launchctl print "system/$label" 2>/dev/null | awk '$1 == "pid" && $2 == "=" { print $3; exit }'; }

# wait_new_helper OLD SECONDS  Until launchd runs the helper again, under another pid than OLD.
wait_new_helper() {
  local deadline=$((SECONDS + $2)) now
  while [ "$SECONDS" -lt "$deadline" ]; do
    now="$(helper_pid)"
    [ -z "$now" ] || [ "$now" = "$1" ] || return 0
    sleep 0.5
  done
  return 1
}

# The system DNS follows the VPN (0.4.4): the helper's one opt-in fix, run while the client's TUN
# carries the traffic and its fake-IP DNS answers on 127.0.0.1 (the state z3_loopback_dns leaves).
#  1. Off (the default): it is not in the status, and nothing changes.
#  2. On (admin set-fixes, the window's request as root), from none set by hand: every physical
#     service on the client's resolver, the status and the window say in effect, the lock clears.
#  3. The tunnel drops: each setting is back exactly as it was within ZC_Z3_DNS_FOLLOW_LIMIT seconds,
#     none set by hand as none; the window says the settings were put back.
#  4. A list set by hand (with 127.0.0.1 in it, so that its servers do not all go into the tunnel and
#     the target is the client's resolver again) comes back as the same list.
#  5. A setting the user changes while the fix stands is left as it is, then and at the restore, and
#     the helper counts it; once it holds the fix's value again, it is the fix's again, and the
#     drop puts the original back.
#  6. Servers set by hand that go into the tunnel: in effect, by them as they are (DNSFollow's source
#     A) or by the client's resolver, recorded as a fact; the user's setting comes back either way.
#  7. The helper stopped by launchd (SIGTERM) puts the settings back as it stops, and applies them
#     again when it runs again; killed (no stop), its record outlives it and the next helper puts
#     the settings back at the drop.
#  8. The helper's log names no address and no service; the window's text no address.
# Leaves the fix off, the client running and the primary service's DNS in the tunnel, as the checks
# after it expect.
z3_dns_follow() {
  local bad=0 fixes_before began took stops old_pid source
  [ -n "$dns_service" ] || { echo "the DNS was not set by the VPN step"; return 1; }
  helper_status "$data/z3-status-dns-follow-0.json" || { echo "the helper did not answer admin status"; return 1; }
  if status_says "$data/z3-status-dns-follow-0.json" "'systemDNSFollowsVPN' in s.get('fixes', {})"; then
    echo "the status reports the system DNS fix before anybody turned it on (it is opt-in)"
    bad=1
  fi
  fixes_before="$(wanted_fixes "$data/z3-status-dns-follow-0.json")"
  # None would be every fix off: set-fixes with no fix is "none".
  [ -n "$fixes_before" ] || { echo "the helper's status names no fix it wants"; return 1; }
  z3_fact dnsFollow "wantedBefore=$fixes_before"

  # 1. Off: nothing changes.
  sudo -n networksetup -setdnsservers "$dns_service" Empty || { dns_follow_put_back "$fixes_before"; return 1; }
  dns_snapshot "$work/dns-orig.json" || { echo "the services' DNS could not be read"; dns_follow_put_back "$fixes_before"; return 1; }
  sleep 15
  wait_dns 1 off --same "$work/dns-orig.json" || { echo "a service's DNS changed while the fix was off"; bad=1; }

  # 2. On.
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $fixes_before systemDNSFollowsVPN || { echo "admin set-fixes did not take the system DNS fix"; bad=1; }
  wait_dns "$dns_follow_on_limit" on --all 127.0.0.1 || { echo "the services' DNS did not follow the VPN to the client's resolver"; bad=1; }
  wait_status "s.get('fixes', {}).get('systemDNSFollowsVPN') == 'applied'" 60 dns-follow-on || bad=1
  wait_status "not s.get('lock', {}).get('frozen')" 180 dns-follow-thawed || { echo "the lock did not clear on the client's resolver"; bad=1; }
  dump_says dns-follow-on '^  \[In Effect\] System DNS follows the VPN' 20 || { echo "the window does not say the fix is in effect"; bad=1; }
  z3_fact dnsFollow "on=127.0.0.1"

  # 3. The tunnel drops.
  began=$SECONDS
  stop_client
  wait_dns "$dns_follow_limit" dropped --same "$work/dns-orig.json" \
    || { echo "the settings were not back as they were within $dns_follow_limit s of the drop"; bad=1; }
  took=$((SECONDS - began))
  z3_fact dnsFollow "restoredAfter:=$took"
  wait_status "s.get('fixes', {}).get('systemDNSFollowsVPN') == 'pending'" 30 dns-follow-dropped || bad=1
  dump_says dns-follow-dropped '^  \[Restored\] System DNS follows the VPN' 20 || { echo "the window does not say the settings were put back"; bad=1; }

  # 4. A list set by hand.
  sudo -n networksetup -setdnsservers "$dns_service" 192.0.2.53 127.0.0.1 || bad=1
  dns_snapshot "$work/dns-orig2.json" || bad=1
  start_client "Z3 Node A" || { dns_follow_put_back "$fixes_before"; return 1; }
  wait_dns "$dns_follow_on_limit" manual-on --all 127.0.0.1 || { echo "a list set by hand was not pointed at the client's resolver"; bad=1; }
  stop_client
  wait_dns "$dns_follow_limit" manual-back --same "$work/dns-orig2.json" || { echo "a list set by hand did not come back as the same list"; bad=1; }

  # 5. The user's own change while the fix stands: the user's for as long as the fix is wanted,
  #    through the drop and the client coming back; forgotten only when the fix is turned off.
  start_client "Z3 Node A" || { dns_follow_put_back "$fixes_before"; return 1; }
  wait_dns "$dns_follow_on_limit" user-on --all 127.0.0.1 || { echo "the fix was not applied again when the client came back"; bad=1; }
  wait_status "s.get('fixes', {}).get('systemDNSFollowsVPN') == 'applied'" 60 dns-follow-user-on || bad=1
  sudo -n networksetup -setdnsservers "$dns_service" 192.0.2.77 || bad=1
  sleep 15
  [ "$(dns_of "$dns_service")" = 192.0.2.77 ] || { echo "the user's own setting was written over while the fix stood"; bad=1; }
  [ "$(helper_log_count 'dns-follow: [1-9][0-9]* setting.s. changed by someone else')" -gt 0 ] \
    || { echo "the helper did not note the setting it leaves to the user"; bad=1; }
  #    The fix's own value put back on it (a client that restores what it found, or the user
  #    undoing a change): the fix's again, and the drop puts the original back, never leaving the
  #    service on the client's resolver.
  sudo -n networksetup -setdnsservers "$dns_service" 127.0.0.1 || bad=1
  wait_log_count 'dns-follow: [1-9][0-9]* setting.s. left alone hold the fix.s value again' 0 30 \
    || { echo "the helper did not take back a setting that holds the fix's value again"; bad=1; }
  stop_client
  wait_dns "$dns_follow_limit" own-again-back --same "$work/dns-orig2.json" \
    || { echo "a setting that held the fix's value again was not put back at the drop"; bad=1; }
  start_client "Z3 Node A" || { dns_follow_put_back "$fixes_before"; return 1; }
  wait_dns "$dns_follow_on_limit" user-on-again --all 127.0.0.1 || { echo "the fix was not applied again when the client came back"; bad=1; }
  wait_status "s.get('fixes', {}).get('systemDNSFollowsVPN') == 'applied'" 60 dns-follow-user-on-again || bad=1
  sudo -n networksetup -setdnsservers "$dns_service" 192.0.2.77 || bad=1
  sleep 15
  [ "$(dns_of "$dns_service")" = 192.0.2.77 ] || { echo "the user's own setting was written over while the fix stood"; bad=1; }
  stop_client
  wait_dns "$dns_follow_limit" user-back --same "$work/dns-orig2.json" --service "$dns_service" --value 192.0.2.77 \
    || { echo "the user's own setting was not left as it was at the restore, or another service did not come back"; bad=1; }
  start_client "Z3 Node A" || { dns_follow_put_back "$fixes_before"; return 1; }
  sleep 30
  [ "$(dns_of "$dns_service")" = 192.0.2.77 ] || { echo "the user's own setting was written over once the client was back"; bad=1; }
  stop_client
  wait_dns "$dns_follow_limit" user-back-again --same "$work/dns-orig2.json" --service "$dns_service" --value 192.0.2.77 \
    || { echo "after the second drop a service did not come back, or the user's own setting changed"; bad=1; }
  # Turned off and on again: the fix starts afresh, and the user's setting is still as the user left it.
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $fixes_before || bad=1
  wait_status "'systemDNSFollowsVPN' not in s.get('fixes', {})" 30 dns-follow-user-off || bad=1
  [ "$(dns_of "$dns_service")" = 192.0.2.77 ] || { echo "turning the fix off changed the user's own setting"; bad=1; }
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $fixes_before systemDNSFollowsVPN || bad=1

  # 6. Servers set by hand that go into the tunnel.
  start_client "Z3 Node A" || { dns_follow_put_back "$fixes_before"; return 1; }
  wait_status "s.get('fixes', {}).get('systemDNSFollowsVPN') == 'applied'" 60 dns-follow-tunnel-servers || bad=1
  case "$(dns_of "$dns_service")" in
    192.0.2.77) source=tunnelServers ;;
    127.0.0.1) source=clientResolver ;;
    *) source=other; echo "in effect with servers set by hand, the primary service reads neither its own nor the client's"; bad=1 ;;
  esac
  z3_fact dnsFollow "withServersIntoTheTunnel=$source"
  stop_client
  wait_dns "$dns_follow_limit" tunnel-servers-back --same "$work/dns-orig2.json" --service "$dns_service" --value 192.0.2.77 \
    || { echo "servers set by hand did not come back after the drop"; bad=1; }

  # 7. The helper stops, then dies, while the fix stands.
  sudo -n networksetup -setdnsservers "$dns_service" Empty || bad=1
  start_client "Z3 Node A" || { dns_follow_put_back "$fixes_before"; return 1; }
  wait_dns "$dns_follow_on_limit" restart-on --all 127.0.0.1 || bad=1
  wait_status "s.get('fixes', {}).get('systemDNSFollowsVPN') == 'applied'" 60 dns-follow-before-stop || bad=1
  stops="$(helper_log_count 'dns-follow: restored reason=helperStopping')"
  old_pid="$(helper_pid)"
  sudo -n launchctl kill SIGTERM "system/$label" || bad=1
  wait_log_count 'dns-follow: restored reason=helperStopping' "$stops" 30 || { echo "the helper did not put the settings back as it stopped"; bad=1; }
  wait_new_helper "$old_pid" 60 || { echo "launchd did not run the helper again"; bad=1; }
  wait_dns 60 restart-again --all 127.0.0.1 || { echo "the helper that ran again did not apply the fix again"; bad=1; }
  wait_status "s.get('fixes', {}).get('systemDNSFollowsVPN') == 'applied'" 60 dns-follow-after-stop || bad=1
  stops="$(helper_log_count 'dns-follow: restored reason=helperStopping')"
  old_pid="$(helper_pid)"
  if [ -z "$old_pid" ] || ! sudo -n kill -9 "$old_pid"; then echo "the helper could not be killed"; bad=1; fi
  wait_new_helper "$old_pid" 60 || { echo "launchd did not run the helper again after kill -9"; bad=1; }
  [ "$(dns_of "$dns_service")" = 127.0.0.1 ] || { echo "the primary service's DNS changed though the helper was killed"; bad=1; }
  wait_status "s.get('fixes', {}).get('systemDNSFollowsVPN') == 'applied'" 60 dns-follow-after-kill || bad=1
  [ "$(helper_log_count 'dns-follow: restored reason=helperStopping')" = "$stops" ] || { echo "a helper killed with -9 cannot have stopped"; bad=1; }
  stop_client
  wait_dns "$dns_follow_limit" kill-back --same "$work/dns-orig.json" || { echo "the record did not outlive the helper: the settings did not come back"; bad=1; }

  # 8. Privacy: labels and counts only.
  helper_log | grep 'dns-follow' >"$work/dns-follow-log.txt"
  if grep -q -E '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+|::' "$work/dns-follow-log.txt" || grep -q -F "$dns_service" "$work/dns-follow-log.txt"; then
    echo "the helper's dns-follow lines name an address or a service"
    bad=1
  else
    cp "$work/dns-follow-log.txt" "$data/z3-dns-follow-log.txt"
  fi
  [ "$(helper_log_count '192\.0\.2\.')" = 0 ] || { echo "the helper's log names a server set by hand"; bad=1; }
  if grep -l -e '192\.0\.2\.' "$data"/z3-agent-overview-dns-follow-*.txt; then echo "the window's text names a server"; bad=1; fi

  dns_follow_put_back "$fixes_before" || bad=1
  if [ "$bad" -ne 0 ]; then
    helper_status "$data/z3-status-dns-follow-end.json"
    scutil --dns 2>&1 | head -n 20
  fi
  [ "$bad" -eq 0 ]
}

# dns_follow_put_back FIXES  What z3_dns_follow found: the fix off (no longer in the status), the
# client running and the primary service's DNS in the tunnel, the apps running with the exit
# confirmed.
dns_follow_put_back() {
  local back=0
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $1 || back=1
  wait_status "'systemDNSFollowsVPN' not in s.get('fixes', {})" 30 dns-follow-off || back=1
  pgrep -f "$work/client/config.yaml" >/dev/null 2>&1 || start_client "Z3 Node A" || back=1
  sudo -n networksetup -setdnsservers "$dns_service" 198.18.0.2 || back=1
  wait_status "not s.get('lock', {}).get('frozen') and s.get('exit', {}).get('state') == 'confirmed'" 240 dns-follow-done || back=1
  return "$back"
}

# region_info  The platform device's region-info as any app reads it (ioreg), as text; empty when
# there is none. Compared only: never written to the results.
region_info() {
  ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | python3 -c 'import re, sys
m = re.search(r"\"region-info\" = [<]([0-9a-fA-F]*)[>]", sys.stdin.read())
print(bytes.fromhex(m.group(1)).split(b"\0")[0].decode("utf-8", "replace").strip() if m else "")'
}

# region_kext_listed  Whether kmutil lists the region kext as loaded.
region_kext_listed() { kmutil showloaded --bundle-identifier dev.lumen.region 2>/dev/null | grep -q -w -F dev.lumen.region; }

# The Mac's region follows the exit (0.4.5): an opt-in fix with the app's own kext. The runners run
# with SIP off, so the load may be allowed; one the system refuses (approval, a restart, the
# security policy) is recorded as a fact and fails nothing.
#  1. The kext is in the app, or the package step recorded why not (data/kext-build.txt).
#  2. Off (the default): not in the status, no regionKext, no kext in /Library/Extensions.
#  3. On: the helper installs and loads it, and says how the load went (regionKext).
#  4. Loaded: the status says applied, and region-info names another region than before unless
#     the exit's region is the runner's own (then the same, recorded).
#  5. Off again: region-info is back as before, the kext is out of /Library/Extensions and
#     unloaded, and the status no longer names the fix or the kext.
#  6. The helper's log names no region.
# The results hold labels and booleans only, never a region.
z3_region_fix() {
  local bad=0 fixes_before kext_dir before after state applied=false changed=false back=false
  kext_dir="$app/Contents/Library/Extensions/ZoneCloakRegion.kext"
  if [ ! -d "$kext_dir" ]; then
    if [ -f "$data/kext-build.txt" ]; then
      z3_fact regionFix "bundled:=false" "reason=$(sed -n 's/^note=//p' "$data/kext-build.txt" | head -n 1)"
      return 0
    fi
    echo "the app has no region kext and the package step recorded no reason"
    return 1
  fi
  helper_status "$data/z3-status-region-0.json" || { echo "the helper did not answer admin status"; return 1; }
  if status_says "$data/z3-status-region-0.json" "'deviceRegionFollowsExit' in s.get('fixes', {}) or 'regionKext' in s"; then
    echo "the status reports the region fix before anybody turned it on (it is opt-in)"
    bad=1
  fi
  [ ! -e /Library/Extensions/ZoneCloakRegion.kext ] || { echo "the region kext is installed before the fix was turned on"; bad=1; }
  fixes_before="$(wanted_fixes "$data/z3-status-region-0.json")"
  [ -n "$fixes_before" ] || { echo "the helper's status names no fix it wants"; return 1; }
  before="$(region_info)"

  # shellcheck disable=SC2086  # one fix per word
  set_fixes $fixes_before deviceRegionFollowsExit || { echo "admin set-fixes did not take the region fix"; bad=1; }
  wait_status "s.get('regionKext') in ('loaded', 'needsApproval', 'needsRestart', 'policyForbids', 'failed')" 240 region-on \
    || { echo "the helper did not say how the kext's load went"; bad=1; }
  state="$(status_value "$data/z3-status-region-on.json" regionKext)"
  if [ "$state" = loaded ]; then
    if wait_status "s.get('fixes', {}).get('deviceRegionFollowsExit') == 'applied'" 90 region-applied; then
      applied=true
    else
      echo "the kext loaded but the fix did not come to applied"
      bad=1
    fi
    after="$(region_info)"
    [ "$after" = "$before" ] || changed=true
    region_kext_listed || { echo "the status says loaded but kmutil does not list the kext"; bad=1; }
  fi

  # shellcheck disable=SC2086  # one fix per word
  set_fixes $fixes_before || { echo "admin set-fixes did not take the fix back"; bad=1; }
  wait_status "'deviceRegionFollowsExit' not in s.get('fixes', {}) and 'regionKext' not in s" 240 region-off \
    || { echo "the status still names the region fix or its kext after it was turned off"; bad=1; }
  [ "$(region_info)" = "$before" ] && back=true
  [ "$back" = true ] || { echo "region-info is not back as it was before the fix"; bad=1; }
  [ ! -e /Library/Extensions/ZoneCloakRegion.kext ] || { echo "the region kext is still in /Library/Extensions"; bad=1; }
  if region_kext_listed; then echo "the region kext is still loaded"; bad=1; fi
  if [ -n "$before" ] && helper_log | grep -q -F -e "$before"; then echo "the helper's log names the region"; bad=1; fi
  z3_fact regionFix "bundled:=true" "kext=${state:-none}" "applied:=$applied" "changed:=$changed" "back:=$back"
  [ "$bad" -eq 0 ]
}

# Uninstalling put the field report's settings back as they were before ZoneCloak.
z3_field_back() {
  local bad=0
  [ "$(ls_value)" = 1 ] || { echo "Location Services read $(ls_value) after uninstalling, not on as before"; bad=1; }
  wait_ls_effect 1 20 || { echo "Location Services are back in the file and not in effect: $(ls_effect)"; bad=1; }
  [ "$(name_value ComputerName)" = "$field_computer" ] || { echo "the computer name reads '$(name_value ComputerName)', not as before"; bad=1; }
  [ "$(name_value LocalHostName)" = "$field_local" ] || { echo "the local host name reads '$(name_value LocalHostName)', not as before"; bad=1; }
  [ "$(name_value HostName)" = "$field_host" ] || { echo "HostName reads '$(name_value HostName)', was '$field_host'"; bad=1; }
  [ "$(languages_value)" = "$field_languages" ] || { echo "the preferred languages read $(languages_value), not $field_languages as before"; bad=1; }
  z3_fact fieldBack "languages=$(languages_value)"  "locationServicesInEffect=$(ls_effect)" "locationServices=$(ls_value)" "computerName=$(name_value ComputerName)" "hostName=$(name_value HostName)"
  [ "$bad" -eq 0 ]
}

installer_output="$data/z3-install.txt"
# The agent's job file as the installer wrote it (z3_install), and where z3_job_file moves it.
job_copy="$work/agent-job-installed.plist"
job_moved="$work/job-moved/$agent.plist"

# The released version a person has, with apps protected, then updated by this build: 0.2's rules
# and login item, or 0.3's protected list in the helper's record.
plan_value() {
  python3 -c 'import json, sys; print(json.load(open("ci/plan.json")).get("update_from", {}).get(sys.argv[1], ""))' "$1" 2>/dev/null
}
released="${ZC_UPDATE_FROM:-$(plan_value version)}"
released_sha256="${ZC_UPDATE_FROM_SHA256:-$(plan_value install_sha256)}"

z3_released() {
  local base="https://github.com/${GITHUB_REPOSITORY:?}/releases/download/v$released" found
  env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 -o "$work/install-$released.sh" "$base/install.sh" \
    || { echo "the installer of $released could not be downloaded"; return 1; }
  found="$(shasum -a 256 "$work/install-$released.sh" | cut -d' ' -f1)"
  [ "$found" = "$released_sha256" ] || { echo "the installer of $released is not the one released: $found"; return 1; }
  env -u GH_TOKEN -u GITHUB_TOKEN "$shell" "$work/install-$released.sh" </dev/null >"$data/z3-released-install.txt" 2>&1 \
    || { cat "$data/z3-released-install.txt"; return 1; }
  [ "$("$zc" version)" = "$released" ] || { echo "what was installed is not $released"; return 1; }
  case "$released" in
    0.2.*) "$zc" zone Asia/Tokyo && "$zc" rule set com.apple.Safari follow --ask && "$zc" rule set "$fixture_id" follow --ask \
             && "$zc" autostart on || return 1 ;;
    # 0.3: the list is the helper's, changed by an administrator.
    *) sudo -n "$helper" admin set-protected /Applications/Safari.app "$fixture" || { echo "the released helper did not take the list"; return 1; } ;;
  esac
  # What the released version left of the field's settings (its fixes run right after its helper
  # starts): z3_fixes is a check of this build's helper only while they are as z3_field made them.
  sleep 5
  z3_fact released "locationServices=$(ls_value)" "locationServicesInEffect=$(ls_effect)" "computerName=$(name_value ComputerName)" \
    "localHostName=$(name_value LocalHostName)" "hostName=$(name_value HostName)"
  if [ -n "$field_set" ] && { [ "$(ls_value)" != 1 ] || [ "$(name_value ComputerName)" != "$field_computer" ]; }; then
    echo "note: $released changed the field's settings itself (Location Services read $(ls_value), the computer name '$(name_value ComputerName)'): the fixes check below then starts from its work"
  fi
}

z3_install() {
  # shellcheck disable=SC2002  # the pipe is the point: the README's way
  cat "$dist/install.sh" | ZC_INSTALL_ZIP="$zip" "$shell" >"$installer_output" 2>&1
  local code=$?
  cat "$installer_output"
  z3_fact install "code:=$code" "update=${released:-}"
  [ "$code" -eq 0 ] || { echo "the installer exited $code"; return 1; }
  [ "$("$zc" version)" = "$(tr -d '[:space:]' <VERSION)" ] || { echo "the installed version is not this build's"; return 1; }
  grep -q "window is open" "$installer_output" || { echo "the installer did not end with the window"; return 1; }
  # The agent's job file as the installer wrote it: the one "Restore" (the background item) must write.
  cp "$agent_plist" "$job_copy" || { echo "the installer wrote no job file for the agent"; return 1; }
}

z3_migrated() {
  [ -n "$released" ] || { echo "no released version to update from (ci/plan.json update_from)"; return 1; }
  helper_status "$data/z3-status-migrated.json" || return 1
  status_says "$data/z3-status-migrated.json" \
    "{'com.apple.Safari', '$fixture_id'} <= {app.get('bundleID') for app in s.get('protectedApps', [])}" \
    || { echo "the protected apps of $released are not the helper's after the update"; return 1; }
  # From 0.3 the helper's record stays as it was: nothing of 0.2 to hand over or switch off.
  case "$released" in 0.2.*) ;; *) return 0 ;; esac
  [ ! -e "$state/migrated-protected.json" ] || { echo "the list was left to be handed over again"; return 1; }
  # The old version's login item: taken back before its bundle was replaced.
  sudo -n sfltool dumpbtm 2>/dev/null | awk '
    function flush() { if (tolower(entry) ~ /app\.zonecloak/) printf "%s\n", entry; entry = "" }
    /^[[:space:]]*#[0-9]+:/ { flush() }
    /^[[:space:]]*$/ { flush(); next }
    { entry = entry $0 "\n" }
    END { flush() }' >"$data/z3-btm-after-update.txt"
  if grep -q 'Disposition: \[enabled' "$data/z3-btm-after-update.txt"; then
    echo "the old version's login item is still switched on"
    return 1
  fi
}

# root_says PATH OWNER MODE  The file's owner and permissions, as root reads them.
root_says() {
  local found
  found="$(sudo -n stat -f '%Su %Lp' "$1" 2>/dev/null)"
  z3_fact file "path=$1" "found=$found"
  [ "$found" = "$2 $3" ] || { echo "$1: $found, expected $2 $3"; return 1; }
}

cdhash_as_root() { sudo -n codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p' | head -n 1; }

z3_parts() {
  local bad=0 pin helper_pin owner
  root_says "$helper" root 755 || bad=1
  root_says "$daemon_plist" root 644 || bad=1
  root_says "$helper_data" root 700 || bad=1
  root_says "$helper_data/pin" root 600 || bad=1
  root_says "$helper_data/owner" root 600 || bad=1
  root_says "$helper_pub" root 755 || bad=1
  root_says "$helper_pub/helper.pin" root 644 || bad=1
  root_says "$installed" root 755 || bad=1
  pin="$(sudo -n cat "$helper_data/pin")"
  owner="$(sudo -n cat "$helper_data/owner")"
  helper_pin="$(cat "$helper_pub/helper.pin")"
  [ "$pin" = "$(cdhash_as_root "$installed")" ] || { echo "the pin is not the installed app's code hash"; bad=1; }
  [ "$helper_pin" = "$(cdhash_as_root "$helper")" ] || { echo "helper.pin is not the helper's code hash"; bad=1; }
  [ "$owner" = "$uid" ] || { echo "the owner is $owner, not $uid"; bad=1; }
  # Read whole first: with pipefail, grep -q leaving at its match can end codesign with SIGPIPE.
  local signature
  signature="$(sudo -n codesign -dvvv "$installed" 2>&1)"
  grep -q 'flags=0x[0-9a-f]*([^)]*runtime' <<<"$signature" || { echo "the app is not hardened"; bad=1; }
  security authorizationdb read "$right" >"$data/z3-right.plist" 2>/dev/null || { echo "the right is missing"; bad=1; }
  python3 - "$data/z3-right.plist" <<'PY' || bad=1
import plistlib, sys
right = plistlib.load(open(sys.argv[1], "rb"))
wanted = {"class": "user", "group": "admin", "timeout": 0, "shared": False}
wrong = {key: right.get(key) for key, value in wanted.items() if right.get(key) != value}
if wrong:
    print("the right is not as installed: %s" % wrong)
    sys.exit(1)
PY
  sudo -n launchctl print "system/$label" >"$data/z3-helper-job.txt" 2>&1 || { echo "launchd has no helper job"; bad=1; }
  grep -q 'pid = ' "$data/z3-helper-job.txt" || { echo "the helper does not run"; bad=1; }
  launchctl print "gui/$uid/$agent" >"$data/z3-agent-job.txt" 2>&1 || { echo "launchd has no agent job"; bad=1; }
  helper_status "$data/z3-status-installed.json" || { echo "the helper did not answer admin status"; bad=1; }
  [ "$bad" -eq 0 ]
}

agent_pids() { pgrep -f "^$installed/Contents/MacOS/zonecloak\$" | tr '\n' ' ' | sed 's/ *$//'; }

# wait_agent NOT_PID SECONDS  Waits for exactly one agent other than NOT_PID; prints its pid.
wait_agent() {
  local deadline=$((SECONDS + $2)) pids
  while [ "$SECONDS" -lt "$deadline" ]; do
    pids="$(agent_pids)"
    case "$pids" in
      "" | *" "*) ;;
      "$1") ;;
      *) echo "$pids"; return 0 ;;
    esac
    sleep 0.5
  done
  return 1
}

z3_agent() {
  local first next began bad=0 said deadline password quit_status
  first="$(wait_agent none 20)" || { echo "not exactly one agent runs: $(agent_pids)"; return 1; }
  [ "$(ps -o ppid= -p "$first" | tr -d ' ')" = 1 ] || { echo "the agent was not started by launchd"; bad=1; }
  began=$SECONDS
  kill -9 "$first"
  next="$(wait_agent "$first" 30)" || { echo "launchd did not start the agent again within 30 s"; return 1; }
  z3_fact agentAfterKill "seconds:=$((SECONDS - began))"
  open -a "$installed"
  sleep 5
  [ "$(agent_pids)" = "$next" ] || { echo "a second start left: $(agent_pids)"; bad=1; }
  said="$("$zc" debug press probe.none 2>&1)"
  case "$said" in *"no control"*) ;; *) echo "the window is not open after a second start: $said"; bad=1 ;; esac
  began=$SECONDS
  # A normal quit asks the helper to turn protection off, which requires administrator approval.
  # Supply the runner's root-only CI credentials for this one request, then remove them before any
  # other scenario. H1-auth below creates its own account and measures the authorization right.
  password="z3-$(openssl rand -hex 12)"
  sudo -n sysadminctl -addUser "$admin_user" -password "$password" -admin >"$data/z3-quit-admin.txt" 2>&1 \
    || { cat "$data/z3-quit-admin.txt"; echo "no throw-away admin for quit"; return 1; }
  user_made=1
  printf '%s\n%s\n' "$admin_user" "$password" | sudo -n tee "$helper_data/ci-auth" >/dev/null \
    && sudo -n chmod 600 "$helper_data/ci-auth" \
    || { echo "could not prepare CI credentials for quit"; return 1; }
  began=$SECONDS
  if "$zc" quit >"$data/z3-quit.txt" 2>&1; then
    quit_status=0
  else
    quit_status=$?
  fi
  sudo -n rm -f "$helper_data/ci-auth" || { echo "could not remove CI credentials after quit"; return 1; }
  sudo -n sysadminctl -deleteUser "$admin_user" >"$data/z3-quit-delete-admin.txt" 2>&1 || {
    cat "$data/z3-quit-delete-admin.txt"
    echo "could not remove the throw-away quit admin"
    return 1
  }
  user_made=""
  [ "$quit_status" -eq 0 ] || { cat "$data/z3-quit.txt"; echo "the quit command was refused"; return 1; }
  deadline=$((SECONDS + 30))
  while [ -n "$(agent_pids)" ] && [ "$SECONDS" -lt "$deadline" ]; do sleep 0.5; done
  [ -z "$(agent_pids)" ] || { echo "the agent did not stop after quit: $(agent_pids)"; bad=1; }
  z3_fact agentStoppedOnQuit "seconds:=$((SECONDS - began))"
  [ -f "$agent_plist" ] || { echo "quit removed the LaunchAgent file"; bad=1; }
  if launchctl print "gui/$uid/$agent" >"$data/z3-agent-job-after-quit.txt" 2>&1; then
    echo "quit left the LaunchAgent loaded for this login"
    bad=1
  fi
  helper_status "$data/z3-status-after-quit.json" || { echo "the helper did not answer after quit"; bad=1; }
  status_says "$data/z3-status-after-quit.json" "s.get('enabled') is False" \
    || { echo "quit did not turn protection off"; bad=1; }

  # A fresh login loads the kept job file. Protection stays off until the user turns it on again.
  began=$SECONDS
  launchctl bootstrap "gui/$uid" "$agent_plist" || { echo "the LaunchAgent file could not be loaded again"; return 1; }
  next="$(wait_agent none 30)" || { echo "launchd did not start the agent from its kept file"; return 1; }
  z3_fact agentNextLogin "seconds:=$((SECONDS - began))"
  [ "$(ps -o ppid= -p "$next" | tr -d ' ')" = 1 ] || { echo "the restarted agent was not started by launchd"; bad=1; }
  helper_status "$data/z3-status-next-login.json" || { echo "the helper did not answer after the next-login start"; bad=1; }
  status_says "$data/z3-status-next-login.json" "s.get('enabled') is False" \
    || { echo "protection was not left off after the next-login start"; bad=1; }
  no_agent_advice installed || bad=1
  # The remaining Z3 scenarios assume the installed fixture is protected. The quit behavior has
  # now been asserted in both states; restore the test baseline explicitly before continuing.
  sudo -n "$helper" admin set-enabled on || { echo "could not restore protection for later Z3 checks"; bad=1; }
  helper_status "$data/z3-status-restored-for-tests.json" || { echo "the helper did not answer after restoring protection"; bad=1; }
  status_says "$data/z3-status-restored-for-tests.json" "s.get('enabled') is True" \
    || { echo "protection was not restored for later Z3 checks"; bad=1; }
  [ "$bad" -eq 0 ]
}

# agent_job_pid  The pid launchd's job runs, or nothing.
agent_job_pid() { launchctl print "gui/$uid/$agent" 2>/dev/null | awk '$1 == "pid" && $2 == "=" { print $3; exit }'; }

# The Login Items switch, as far as a script can play it: the job switched off and booted out,
# ZoneCloak opened by hand (it runs as the agent itself and asks for Login Items); then the job
# switched on again, and nothing else: no bootstrap, no login. The agent must find the job and
# hand over to it within 120 s (it looks at a job that stays the same once a minute), and the
# advice must go.
#
# login_item_put_back switches the job on again only when this run switched it off
# (agent_override_made): `launchctl enable` writes an override launchd keeps for good, which the
# uninstall step allows only then.
login_item_put_back() {
  [ -z "$agent_override_made" ] || launchctl enable "gui/$uid/$agent" 2>/dev/null
  [ -n "$(agent_job_pid)" ] && return 0
  launchctl bootstrap "gui/$uid" "$agent_plist" 2>/dev/null
  wait_agent none 30 >/dev/null
}
z3_login_item_again() {
  local bad=0 by_hand job began said
  launchctl disable "gui/$uid/$agent" || { echo "the job could not be switched off"; return 1; }
  # launchd keeps the override this writes for good; the uninstall step allows only "enabled".
  agent_override_made=1
  launchctl bootout "gui/$uid/$agent" 2>/dev/null
  local tries=0
  while [ -n "$(agent_pids)" ]; do
    [ "$tries" -lt 40 ] || { echo "the agent did not end with its job: $(agent_pids)"; login_item_put_back; return 1; }
    sleep 0.5
    tries=$((tries + 1))
  done
  open -g -a "$installed" || { echo "ZoneCloak could not be opened by hand"; login_item_put_back; return 1; }
  by_hand="$(wait_agent none 30)" || { echo "no agent after opening ZoneCloak by hand: $(agent_pids)"; login_item_put_back; return 1; }
  # It says so: the job is switched off.
  local deadline=$((SECONDS + 60))
  until "$zc" debug dump --page overview --lang en >"$data/z3-overview-job-off.txt" 2>&1 \
        && grep -q 'Allow ZoneCloak in Login Items' "$data/z3-overview-job-off.txt"; do
    [ "$SECONDS" -lt "$deadline" ] || { echo "with the job switched off, the window does not ask for Login Items:"; grep -n -E '^# |^\[' "$data/z3-overview-job-off.txt" | head -n 20; bad=1; break; }
    sleep 2
  done
  # Switched on again, as the switch in System Settings does it (enabled; not loaded until the
  # next login).
  began=$SECONDS
  launchctl enable "gui/$uid/$agent" || { echo "the job could not be switched on"; login_item_put_back; return 1; }
  deadline=$((SECONDS + 120))
  job=""
  while [ "$SECONDS" -lt "$deadline" ]; do
    job="$(agent_job_pid)"
    if [ -n "$job" ] && [ "$(agent_pids)" = "$job" ]; then break; fi
    job=""
    sleep 1
  done
  if [ -z "$job" ]; then
    echo "within 120 s of the job being switched on again, launchd's job does not run the agent (job: '$(agent_job_pid)', agents: $(agent_pids), by hand: $by_hand)"
    cat "$state"/logs/*.log 2>/dev/null | grep -i -E "launchd|job|standing" | tail -n 20
    bad=1
    login_item_put_back
  fi
  z3_fact loginItemAgain "seconds:=$((SECONDS - began))" "jobPid=$(agent_job_pid)" "byHand=$by_hand"
  no_agent_advice job-on-again || bad=1
  said="$("$zc" status 2>&1)" || { echo "the agent does not answer after the hand-over: $said"; bad=1; }
  [ "$bad" -eq 0 ]
}

# The job file launchd's job was loaded from, as launchctl print names it, or nothing: the whole
# rest of the line, spaces and all (a home folder may have them).
agent_job_path() { launchctl print "gui/$uid/$agent" 2>/dev/null | awk '$1 == "path" && $2 == "=" { sub(/^[ \t]*path = /, ""); print; exit }'; }

# wait_no_agent SECONDS  Waits until no agent runs.
wait_no_agent() {
  local deadline=$((SECONDS + $1))
  while [ -n "$(agent_pids)" ]; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 0.5
  done
}

# job_missing_said NAME SECONDS  Waits up to SECONDS for the Overview (data/z3-overview-NAME.txt)
# to say the background job is missing, with its button to restore it.
job_missing_said() {
  local deadline=$((SECONDS + $2)) page="$data/z3-overview-$1.txt"
  while [ "$SECONDS" -lt "$deadline" ]; do
    if "$zc" debug dump --page overview --lang en >"$page" 2>&1 \
       && grep -q '^! Background Item Missing$' "$page" \
       && grep -q -F '[Restore]' "$page"; then
      return 0
    fi
    sleep 2
  done
  echo "$1: within $2 s, the Overview does not say the background job is missing, with its button:"
  grep -n -E 'Background Item|Login Items|^# |^~ |^\[' "$page" | head -n 20
  return 1
}

# job_missing_not_said NAME SECONDS  The Overview never says the background job is missing for
# SECONDS (data/z3-overview-NAME.txt keeps the last look); at least one look must show the Overview.
job_missing_not_said() {
  local deadline=$((SECONDS + $2)) page="$data/z3-overview-$1.txt" seen=0
  while [ "$SECONDS" -lt "$deadline" ]; do
    if "$zc" debug dump --page overview --lang en >"$page" 2>&1 && grep -q '^# Overview$' "$page"; then
      seen=1
      if grep -q 'Background Item Missing' "$page"; then
        echo "$1: the Overview says the background job is missing:"
        grep -n -E 'Background Item|^# |^~ |^\[' "$page" | head -n 20
        return 1
      fi
    fi
    sleep 2
  done
  [ "$seen" -eq 1 ] || { echo "$1: the window never showed its Overview"; head -n 20 "$page"; return 1; }
}

# job_taken_over NOT_PID SECONDS  Waits until launchd's job runs the one agent, not NOT_PID (an
# agent opened by hand also has launchd for its parent: it is the pid launchctl prints that counts).
job_taken_over() {
  local deadline=$((SECONDS + $2)) job
  while [ "$SECONDS" -lt "$deadline" ]; do
    job="$(agent_job_pid)"
    if [ -n "$job" ] && [ "$job" != "$1" ] && [ "$(agent_pids)" = "$job" ] \
       && [ "$(ps -o ppid= -p "$job" | tr -d ' ')" = 1 ]; then
      return 0
    fi
    sleep 1
  done
  echo "within $2 s, launchd's job does not run the one agent (job: '$(agent_job_pid)', agents: $(agent_pids), by hand: $1)"
  cat "$state"/logs/*.log 2>/dev/null | grep -i -E "launchd|job|standing" | tail -n 20
  return 1
}

# job_file_put_back  The installer's job file where it belongs, loaded from there: whatever
# z3_job_file got to. A file there that is not the installer's (the restore wrote another) is
# replaced, and a job launchd loaded from it is loaded again from the installer's.
job_file_put_back() {
  local path replaced=""
  if [ -f "$job_copy" ] && ! cmp -s "$job_copy" "$agent_plist"; then
    [ ! -e "$agent_plist" ] || replaced=1
    mkdir -p "$(dirname "$agent_plist")" && rm -f "$agent_plist" && cp "$job_copy" "$agent_plist" && chmod 644 "$agent_plist"
  fi
  path="$(agent_job_path)"
  if [ -n "$path" ] && { [ "$path" != "$agent_plist" ] || [ -n "$replaced" ]; }; then
    launchctl bootout "gui/$uid/$agent" 2>/dev/null
    wait_no_agent 20
  fi
  rm -rf "$(dirname "$job_moved")"
  login_item_put_back
}

# The job's file, which 0.4.1 looked for in one place only and asked to put back while launchd had
# the job (field report). First the negative controls: (a) a smoke check, not a regression test (the
# window then belongs to launchd's agent, which never says the job is missing, in 0.4.1 either): the
# file moved away while launchd's job runs, ZoneCloak opened by hand: nothing is said of a missing job
# and only launchd's agent runs; (b) the regression test of the field report: the job booted out, ZoneCloak
# opened by hand (it is the agent, and says the job is missing), then the job loaded from the moved
# file: launchd has the job and names its file, the advice goes and launchd's job takes over (0.4.1
# kept asking for the job, as the agent, for good). Then the restore: the job booted out and its
# file gone, ZoneCloak opened by hand says so with its button; the button pressed (debug press, as
# a click does it) writes the installer's file again, byte for byte, and launchd's job takes over
# within 90 s with the advice gone. The installer's file and job are put back whatever happens.
z3_job_file() {
  local bad=0 by_hand said began
  [ -f "$job_copy" ] || { echo "no copy of the installer's job file (the install step did not keep one)"; return 1; }
  [ -n "$(agent_job_pid)" ] || { echo "launchd's job does not run the agent to begin with"; job_file_put_back; return 1; }
  mkdir -p "$(dirname "$job_moved")" || return 1
  # (a) Smoke check: the file moved away, the job left running.
  mv "$agent_plist" "$job_moved" || { echo "the job file could not be moved"; job_file_put_back; return 1; }
  open -g -a "$installed" || { echo "ZoneCloak could not be opened by hand"; job_file_put_back; return 1; }
  sleep 5
  job_missing_not_said job-file-moved 20 || bad=1
  [ "$(agent_pids)" = "$(agent_job_pid)" ] || { echo "with launchd's job running, more than its agent runs: $(agent_pids) (job: $(agent_job_pid))"; bad=1; }
  # (b) The job booted out, ZoneCloak opened by hand, then the job loaded from where its file is now.
  launchctl bootout "gui/$uid/$agent" 2>/dev/null
  wait_no_agent 20 || { echo "the agent did not end with its job: $(agent_pids)"; job_file_put_back; return 1; }
  open -g -a "$installed" || { echo "ZoneCloak could not be opened by hand"; job_file_put_back; return 1; }
  by_hand="$(wait_agent none 30)" || { echo "no agent after opening ZoneCloak by hand: $(agent_pids)"; job_file_put_back; return 1; }
  job_missing_said job-gone-moved 60 || bad=1
  # [unverified: launchctl bootstrap loads a job from a file outside ~/Library/LaunchAgents]
  launchctl bootstrap "gui/$uid" "$job_moved" || { echo "the job could not be loaded from its moved file"; job_file_put_back; return 1; }
  [ "$(agent_job_path)" = "$job_moved" ] || { echo "launchctl print names '$(agent_job_path)', not the moved file"; bad=1; }
  began=$SECONDS
  job_taken_over "$by_hand" 120 || bad=1
  z3_fact jobFileMoved "seconds:=$((SECONDS - began))" "jobPid=$(agent_job_pid)" "byHand=$by_hand"
  job_missing_not_said job-loaded-moved 10 || bad=1
  # The restore: the job booted out, its file gone, ZoneCloak opened by hand.
  launchctl bootout "gui/$uid/$agent" 2>/dev/null
  wait_no_agent 20 || { echo "the agent did not end with its job: $(agent_pids)"; job_file_put_back; return 1; }
  rm -f "$job_moved" "$agent_plist"
  open -g -a "$installed" || { echo "ZoneCloak could not be opened by hand"; job_file_put_back; return 1; }
  by_hand="$(wait_agent none 30)" || { echo "no agent after opening ZoneCloak by hand: $(agent_pids)"; job_file_put_back; return 1; }
  if ! job_missing_said job-missing 60; then job_file_put_back; return 1; fi
  began=$SECONDS
  said="$("$zc" debug press overview.todo.agentjobmissing.restore 2>&1)" || { echo "pressing Restore (the background item) failed: $said"; bad=1; }
  if [ -f "$agent_plist" ]; then
    cmp -s "$job_copy" "$agent_plist" || { echo "the restored job file is not the installer's:"; diff "$job_copy" "$agent_plist" | head -n 20; bad=1; }
    [ "$(stat -f '%Lp' "$agent_plist")" = 644 ] || { echo "the restored job file's mode is $(stat -f '%Lp' "$agent_plist"), not 644"; bad=1; }
  else
    echo "no job file after Restore (the background item)"
    bad=1
  fi
  job_taken_over "$by_hand" 90 || bad=1
  z3_fact jobFileRestored "seconds:=$((SECONDS - began))" "jobPid=$(agent_job_pid)" "byHand=$by_hand" "path=$(agent_job_path)"
  [ "$(agent_job_path)" = "$agent_plist" ] || { echo "launchd's job is loaded from '$(agent_job_path)', not the restored file"; bad=1; }
  no_agent_advice job-restored || bad=1
  cat "$state"/logs/*.log 2>/dev/null | grep -E "launchd's job for the agent|restoring launchd's job" | tail -n 12 >"$data/z3-job-file-log.txt"
  job_file_put_back
  [ "$bad" -eq 0 ]
}

# None of the agent's DNS probes leaves outside a tunnel. The system's DNS is set to a server that
# only the physical interface reaches (a documentation address: nothing answers there, and nothing
# needs to), the network change makes the agent probe at once, and the periodic probe (every 60 s)
# comes within the 75 s watched. Only the names' shape is looked at, and nothing of the capture is
# kept: it holds this runner's address.
z3_no_probe_outside() {
  local bad=0 service interface before capture="$work/dns-capture.txt" probes control pid
  service="$(primary_service)"
  interface="$(physical_interface)"
  [ -n "$service" ] && [ -n "$interface" ] || { echo "no network service or interface (${service:-?}, ${interface:-?})"; return 1; }
  before="$(networksetup -getdnsservers "$service" 2>/dev/null | tr '\n' ' ')"
  : >"$capture"
  sudo -n tcpdump -i "$interface" -n -l -s 512 udp port 53 and host 198.51.100.53 >"$capture" 2>/dev/null &
  pid=$!
  sleep 2
  sudo -n networksetup -setdnsservers "$service" 198.51.100.53 || { sudo -n kill "$pid" 2>/dev/null; echo "the DNS could not be set"; return 1; }
  sleep 75
  # The positive control: a query of our own to that server is seen.
  bounded 5 dig +tries=1 +time=2 @198.51.100.53 zc-z3-control.example. A >/dev/null 2>&1
  sleep 2
  sudo -n kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  case "$before" in
    *"aren't any"* | "") sudo -n networksetup -setdnsservers "$service" Empty ;;
    *) # shellcheck disable=SC2086
       sudo -n networksetup -setdnsservers "$service" $before ;;
  esac
  probes="$(LC_ALL=C grep -c -E '[0-9abcdef]{16}\.[0-9abcdef]{8}\.[abcdefghijklmnopqrstuvwxyz]{10}\.' "$capture" || true)"
  control="$(LC_ALL=C grep -c -F 'zc-z3-control.example' "$capture" || true)"
  rm -f "$capture"
  z3_fact noProbeOutside "probes:=${probes:-0}" "control:=${control:-0}"
  [ "${control:-0}" -gt 0 ] || { echo "not checkable: the capture did not see our own query (tcpdump on $interface)"; bad=1; }
  [ "${probes:-0}" -eq 0 ] || { echo "${probes} of the agent's DNS probes went to a server outside any tunnel"; bad=1; }
  [ "$bad" -eq 0 ]
}

# The preferred languages' regions follow the exit, as the region format does (the agent's fix),
# and WebKit gives a page the new ones.
z3_languages() {
  local bad=0 locale="" region="" regions="" web met="" deadline=$((SECONDS + 120))
  while [ "$SECONDS" -lt "$deadline" ]; do
    locale="$(defaults read -g AppleLocale 2>/dev/null)"
    region="${locale##*_}"
    region="${region%%@*}"
    regions="$(language_regions "$(languages_value)")"
    if [ -n "$region" ] && [ "$regions" = "$region,$region" ]; then met=1; break; fi
    sleep 2
  done
  [ -n "$met" ] || { echo "the preferred languages' regions ($regions, from $(languages_value)) do not follow the region format's ($region, $locale)"; bad=1; }
  web="$(web_languages followed)"
  case "$web" in
    *-"$region"*) ;;
    *) echo "WebKit gives a page $web, not languages of the region $region"; bad=1 ;;
  esac
  z3_fact languages "locale=$locale" "languages=$(languages_value)" "web=$web"
  [ "$bad" -eq 0 ]
}

# The helper's read-only self-test, asked for as a person does (doctor, or Run Diagnostics on the
# Privacy Check page), and its result on that page: one line per check (what passed folded and
# indented under one row), never "no result".
z3_selftest() {
  local said deadline=$((SECONDS + 30))
  said="$("$zc" doctor 2>&1)" || { echo "doctor: $said"; return 1; }
  echo "$said"
  until ZC_LANG=en "$zc" debug dump --page check --lang en >"$data/z3-selftest-page.txt" 2>&1 \
        && grep -q -E '^ *\[(Passed|Warning)\] System Integrity Protection$' "$data/z3-selftest-page.txt"; do
    [ "$SECONDS" -lt "$deadline" ] || { echo "the Privacy Check page shows no result of the helper's self-test:"; cat "$data/z3-selftest-page.txt"; return 1; }
    sleep 1
  done
  grep -E '^ *\[(Passed|Warning|Issue|Unknown)\] ' "$data/z3-selftest-page.txt"
  if grep -q "Diagnostics gave no result" "$data/z3-selftest-page.txt"; then echo "the page says the self-test gave no result"; return 1; fi
}

z3_vpn() {
  start_node && start_client "Z3 Node A" && point_dns_into_tunnel
}

z3_follow() {
  local zone
  if ! wait_status "s.get('exit', {}).get('state') == 'confirmed' and s.get('acceptedZone')" 300 follow; then
    # The agent's own word on why: "failed (noAgreement)" means the location services did not
    # agree on this runner's address, and the window advises another node.
    "$zc" debug dump --page overview --lang en >"$data/z3-agent-overview-follow.txt" 2>&1
    cat "$state"/logs/*.log 2>/dev/null | grep "the exit check:" | tail -n 5
    return 1
  fi
  zone="$(status_value "$data/z3-status-follow.json" acceptedZone)"
  [ -n "$zone" ] || { echo "the helper's status names no accepted zone"; return 1; }
  local deadline=$((SECONDS + 30))
  until same_zone "$(link_zone)" "$zone"; do
    [ "$SECONDS" -lt "$deadline" ] || { echo "the zone link did not move to the accepted zone"; return 1; }
    sleep 1
  done
  z3_fact follow "accepted=$zone" "link=$(link_zone)" "original=$(python3 ci/z3lib.py zone "$pristine_link")"
}

# start_protected  The fixture (reporting what it sees every second) and Safari with a page.
start_protected() {
  [ -n "$(fixture_pids)" ] || open -g "$fixture" --args stay --seconds 3000 --report-every 1 --out "$report" || return 1
  if [ -z "$(pgrep -x -u "$uid" Safari)" ]; then
    safari_started=1
    bounded 30 open -g -a Safari "file://$work/page.html" || return 1
  fi
  local tries=0
  until [ -n "$(fixture_pids)" ] && [ -n "$(pgrep -x -u "$uid" Safari)" ]; do
    [ "$tries" -lt 100 ] || { echo "the fixture or Safari did not start"; return 1; }
    sleep 0.2
    tries=$((tries + 1))
  done
  sleep 5   # Safari starts its WebKit processes
}

z3_running() {
  # The helper protects both from here on. After an update that is what the old rules handed over
  # (z3_migrated judged that); otherwise, or should that have failed, they are protected here, so
  # that the checks of the lock measure the lock and not the handover again.
  helper_status "$data/z3-status-protected.json" || { echo "the helper did not answer admin status"; return 1; }
  if ! status_says "$data/z3-status-protected.json" \
      "{'com.apple.Safari', '$fixture_id'} <= {app.get('bundleID') for app in s.get('protectedApps', [])}"; then
    sudo -n "$helper" admin set-protected /Applications/Safari.app "$fixture" || { echo "the helper did not take the protected list"; return 1; }
    z3_fact protected "how=admin set-protected"
  fi
  start_protected || return 1
  wait_protected running 60 running || { echo "the protected apps did not run while the lock was clear"; return 1; }
  # The fixture sees the zone the helper set.
  local zone
  zone="$(link_zone)"
  python3 - "$report" "$zone" <<'PY'
import json, subprocess, sys, time
deadline = time.time() + 15
seen = None
while time.time() < deadline:
    try:
        seen = (json.load(open(sys.argv[1])).get("foundation") or {}).get("zone")
    except (OSError, ValueError):
        seen = None
    if seen and subprocess.run(["cmp", "-s", "/var/db/timezone/zoneinfo/" + seen, "/var/db/timezone/zoneinfo/" + sys.argv[2]]).returncode == 0:
        sys.exit(0)
    time.sleep(0.5)
print("the fixture sees %s, not the system's zone" % seen)
sys.exit(1)
PY
}

z3_freeze() {
  local outcome=0
  timed_stop freeze "$freeze_limit" sudo -n pkill -f "$work/client/config.yaml" || outcome=1
  stop_client
  # Which processes were meant, and how they stand (state T is stopped), when the check fails.
  if [ "$outcome" -ne 0 ]; then
    ps -o pid=,ppid=,stat=,comm= -p "$(protected_pids)" >"$data/z3-freeze-processes.txt" 2>&1
    cat "$data/z3-freeze-processes.txt"
  fi
  return "$outcome"
}

z3_reopen() {
  local before
  before="$(pgrep -x "$fixture_exe" | tr '\n' ' ')"
  # shellcheck disable=SC2086  # one pid per word
  kill -9 $before 2>/dev/null
  sleep 1
  open -g "$fixture" --args stay --seconds 3000 --report-every 1 --out "$report" &
  python3 ci/z3lib.py launch-stop --name "$fixture_exe" --before "$before" --timeout 20 --out "$data/z3-reopen.json"
}

z3_thaw() {
  start_client "Z3 Node A" || return 1
  wait_protected running 240 thaw || return 1
  helper_status "$data/z3-status-thaw.json" && status_says "$data/z3-status-thaw.json" "s.get('exit', {}).get('state') == 'confirmed'"
}

z3_node() {
  # Not held to the drop's limit: the agent sees a new node at its next read of the client (every
  # 2 s) and tells the helper at once. Recorded in data/z3-node-freeze.json.
  if ! timed_stop node-freeze 5 select_node "Z3 Node B"; then
    echo "a new node did not freeze the protected apps"
    # What the agent was doing: a slow read of the client is in its log.
    tail -n 15 "$state"/logs/*.log 2>/dev/null
    return 1
  fi
  wait_protected running 240 node-thaw || { echo "the apps did not run again once the new node was confirmed"; return 1; }
}

z3_session() {
  local said code
  stop_client
  wait_protected stopped 10 session-frozen || return 1
  # The hooks let the protected apps run: without root's marker the agent refuses them.
  said="$("$zc" debug session-ending 2>&1)"
  code=$?
  z3_fact hooks "withoutMarker:=$code"
  [ "$code" -ne 0 ] || { echo "the agent took the session hook without root's marker: $said"; start_client "Z3 Node A"; return 1; }
  wait_protected stopped 3 session-refused || { echo "a refused hook let the apps run"; start_client "Z3 Node A"; return 1; }
  sudo -n touch "$hooks_marker" || { start_client "Z3 Node A"; return 1; }
  said="$("$zc" debug session-ending 2>&1)" || { echo "debug session-ending: $said"; sudo -n rm -f "$hooks_marker"; start_client "Z3 Node A"; return 1; }
  wait_protected running 10 session-ending || { sudo -n rm -f "$hooks_marker"; start_client "Z3 Node A"; return 1; }
  "$zc" debug session-resumed >/dev/null 2>&1
  sudo -n rm -f "$hooks_marker"
  wait_protected stopped 10 session-resumed || { start_client "Z3 Node A"; return 1; }
  start_client "Z3 Node A" && wait_protected running 240 session-thaw
}

# auth_check NAME FLAGS AUTH_FILE EXPECTED...  One AuthorizationCopyRights as root on the agent-like
# reference, compared with the statuses expected.
auth_check() {
  local name="$1" flags="$2" file="$3" got
  shift 3
  if [ -n "$file" ]; then
    sudo -n "$work/z3auth" check "$work/extform" "$right" "$flags" "$file" >"$data/z3-auth-$name.json" 2>&1
  else
    sudo -n "$work/z3auth" check "$work/extform" "$right" "$flags" >"$data/z3-auth-$name.json" 2>&1
  fi
  got="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("copyRights"))' "$data/z3-auth-$name.json" 2>/dev/null)"
  z3_fact auth "name=$name" "flags=$flags" "status=$got"
  for expected in "$@"; do [ "$got" = "$expected" ] && return 0; done
  echo "$name: AuthorizationCopyRights said $got, expected one of: $*"
  return 1
}

# H1-auth on the platform's side: the right as installed, for a throw-away administrator. Also
# writes the helper's ci-auth file, which z3_admin needs.
z3_auth() {
  local password bad=0 maker
  password="z3-$(openssl rand -hex 12)"
  sudo -n sysadminctl -addUser "$admin_user" -password "$password" -admin >"$data/z3-admin-user.txt" 2>&1 || { echo "no throw-away admin"; return 1; }
  user_made=1
  printf '%s\n%s\n' "$admin_user" "$password" | sudo -n tee "$helper_data/ci-auth" >/dev/null && sudo -n chmod 600 "$helper_data/ci-auth" || return 1
  printf '%s\n%s\n' "$admin_user" "wrong-$password" | sudo -n tee "$work/wrong-auth" >/dev/null && sudo -n chmod 600 "$work/wrong-auth" || return 1
  # The agent's side: an empty reference, kept alive while root checks it.
  rm -f "$work/extform"
  mkfifo "$work/hold" || return 1
  "$work/z3auth" make "$work/extform" <"$work/hold" >"$data/z3-auth-make.json" 2>&1 &
  maker=$!
  exec 7>"$work/hold"
  local tries=0
  until [ -s "$work/extform" ]; do
    [ "$tries" -lt 50 ] || { echo "no external form"; exec 7>&-; return 1; }
    sleep 0.1
    tries=$((tries + 1))
  done
  # errAuthorizationDenied is -60005, errAuthorizationInteractionNotAllowed -60007.
  auth_check without-approval none "" -60005 || bad=1
  auth_check with-password extend,interact,destroy "$helper_data/ci-auth" 0 || bad=1
  auth_check not-kept none "" -60005 || bad=1
  auth_check wrong-password extend,destroy "$work/wrong-auth" -60005 -60007 || bad=1
  exec 7>&-
  wait "$maker"
  [ "$bad" -eq 0 ]
}

# The agent's own admin path, with the helper reading ci-auth: a control of the window that needs
# an administrator, pressed the way CI presses controls. ci/plan.json names it.
z3_admin() {
  local control said bad=0
  sudo -n test -f "$helper_data/ci-auth" || { echo "not run: no ci-auth file (see the H1-auth step)"; return 1; }
  control="$(python3 -c 'import json; print(json.load(open("ci/plan.json")).get("z3_admin_control", ""))')"
  if [ -z "$control" ]; then
    echo "not run: ci/plan.json names no admin control (z3_admin_control) for the agent's own admin path"
    return 1
  fi
  helper_status "$data/z3-status-admin-before.json"
  said="$("$zc" debug press "$control" 2>&1)"
  z3_fact adminPress "control=$control" "said=$said"
  wait_status "s.get('enabled') is False" 30 admin-off || { echo "pressing $control did not switch protection off: $said"; bad=1; }
  sudo -n "$helper" admin set-enabled on || bad=1
  [ "$bad" -eq 0 ]
}

# collect_logs  The helper's log (root-only, written without zones, addresses or names) and the
# agent's, before the uninstaller removes them.
collect_logs() {
  sudo -n sh -c "cat '$helper_data'/log/*.log" >"$data/z3-helper.log" 2>&1 || true
  cat "$state"/logs/*.log >"$data/z3-agent.log" 2>&1 || true
}

z3_uninstall() {
  local code bad=0 path watcher dns_follow_on="" fixes_now=""
  # The system DNS fix in effect when the uninstaller runs (0.4.4): it must put every service's DNS
  # back as it was before the fix, itself (the clean-up's restore_dns comes after this check). From
  # none set by hand, so that the fix writes the services whatever the tunnel's own servers are.
  if pgrep -f "$work/client/config.yaml" >/dev/null 2>&1 && [ -n "$dns_service" ]; then
    sudo -n networksetup -setdnsservers "$dns_service" Empty || bad=1
    dns_snapshot "$work/dns-before-uninstall.json" || bad=1
    helper_status "$data/z3-status-before-uninstall.json" || bad=1
    fixes_now="$(wanted_fixes "$data/z3-status-before-uninstall.json" 2>/dev/null)"
    # The fixes wanted now and the DNS fix: none of the others is turned off by it.
    # shellcheck disable=SC2086  # one fix per word
    if [ -z "$fixes_now" ] || ! set_fixes $fixes_now systemDNSFollowsVPN; then echo "the system DNS fix could not be turned on"; bad=1; fi
    if [ -n "$fixes_now" ] && wait_dns "$dns_follow_on_limit" before-uninstall --all 127.0.0.1; then
      dns_follow_on=1
    else
      echo "the system DNS fix did not take before uninstalling"
      bad=1
    fi
  else
    echo "not run: no tunnel before uninstall (the uninstaller's restore of the system DNS fix)"
    bad=1
  fi
  collect_logs
  # The zone link and the helper's log while the uninstaller runs, and for a few seconds after it:
  # when the link is not back, these say when it moved and what the helper had done (the
  # uninstaller removes the helper's log).
  rm -f "$work/watch.stop"
  sudo -n "$(command -v python3)" "$ZC_ROOT/ci/z3lib.py" watch-link --out "$data/z3-link-during-uninstall.jsonl" \
    --stop "$work/watch.stop" --timeout 420 --keep-log "$helper_data/log" --log-copy "$data/z3-helper-last.log" >/dev/null 2>&1 &
  watcher=$!
  # shellcheck disable=SC2002
  cat "$dist/uninstall.sh" | "$shell" >"$data/z3-uninstall.txt" 2>&1
  code=$?
  # 0.4.6: the SMB keys read every 2 s from here on, in the background, for
  # priv_left_after_uninstall below (ci/z3priv.sh).
  priv_smb_seen_start
  sleep 5
  if [ -n "$dns_follow_on" ]; then
    wait_dns 10 after-uninstall --same "$work/dns-before-uninstall.json" || { echo "the uninstaller left the DNS changed"; bad=1; }
  fi
  touch "$work/watch.stop"
  wait "$watcher" 2>/dev/null
  sudo -n chown "$uid" "$data/z3-link-during-uninstall.jsonl" "$data/z3-helper-last.log" 2>/dev/null
  sudo -n /usr/bin/log show --last 10m --style compact \
    --predicate 'process == "tzlinkd" OR process == "systemsetup" OR process == "writeconfig" OR process == "timed" OR process == "tzd"' \
    2>&1 | tail -n 600 >"$data/z3-zone-log.txt"
  cat "$data/z3-uninstall.txt"
  z3_fact uninstall "code:=$code"
  [ "$code" -eq 0 ] || { echo "the uninstaller exited $code"; bad=1; }
  # The zone the runner had before, by its own name or one with the same rules.
  # Read as this user: a link only root can read (xnu checks read permission on the link in
  # readlink) names no zone to the apps, and Foundation reports GMT.
  same_zone "$(link_zone)" "$(python3 ci/z3lib.py zone "$pristine_link")" \
    || { echo "the zone link reads '$(readlink /etc/localtime)' to this user ($(stat -f '%Sp %Su' /private/etc/localtime 2>&1)), was $pristine_link"; bad=1; }
  for path in "$helper" "$daemon_plist" "$helper_data" "$helper_pub" "$agent_plist" "$installed" "$state"; do
    if sudo -n test -e "$path"; then echo "left: $path"; bad=1; fi
  done
  if security authorizationdb read "$right" >/dev/null 2>&1; then echo "left: the right $right"; bad=1; fi
  if sudo -n launchctl print "system/$label" >/dev/null 2>&1; then echo "left: the helper's job"; bad=1; fi
  if sudo -n launchctl print "system/$label.update" >/dev/null 2>&1; then echo "left: the update job"; bad=1; fi
  if launchctl print "gui/$uid/$agent" >/dev/null 2>&1; then echo "left: the agent's job"; bad=1; fi
  # launchd keeps an override once one was written, and nothing takes it away (H1): none may be.
  { sudo -n launchctl print-disabled system; launchctl print-disabled "gui/$uid"; } >"$data/z3-overrides-after.txt" 2>&1
  if grep -F -e "\"$label\"" "$data/z3-overrides-after.txt"; then echo "left: an override in launchd"; bad=1; fi
  # The Login Items step switched the agent's job off and on as a person would: launchd keeps that
  # override ("enabled", the default) and offers no way to take it away. Any other is left over.
  if grep -F "\"$agent\"" "$data/z3-overrides-after.txt"; then
    if [ -n "$agent_override_made" ] && ! grep -F "\"$agent\"" "$data/z3-overrides-after.txt" | grep -v -q -F '=> enabled'; then
      z3_fact uninstall "agentOverride=enabled, written by the Login Items step"
    else
      echo "left: an override in launchd"; bad=1
    fi
  fi
  if pgrep -f "ZoneCloak.app/Contents/" >/dev/null 2>&1; then echo "left: a process from ZoneCloak.app"; bad=1; fi
  # Nothing protected stays stopped.
  wait_protected running 15 after-uninstall || { echo "a protected app stayed stopped"; bad=1; }
  # 0.4.5: nothing of the local-network fixes left (ci/z3lan.sh).
  lan_left_after_uninstall || bad=1
  # 0.4.6: nothing of the privacy fixes left (ci/z3priv.sh).
  priv_left_after_uninstall || bad=1
  [ "$bad" -eq 0 ]
}

# The update of 0.4.0 and a VPN with its own daemon: files of their own, run as checks below.
# shellcheck source=ci/z3update.sh
. "$ZC_ROOT/ci/z3update.sh"
# shellcheck source=ci/z3mullvad.sh
. "$ZC_ROOT/ci/z3mullvad.sh"
# The released version's own updater, to this build: ci/z3self.sh.
# shellcheck source=ci/z3self.sh
. "$ZC_ROOT/ci/z3self.sh"
# The local-network fixes of 0.4.5: ci/z3lan.sh.
# shellcheck source=ci/z3lan.sh
. "$ZC_ROOT/ci/z3lan.sh"
# The privacy fixes of 0.4.6: ci/z3priv.sh (after z3lan.sh, whose helpers it uses).
# shellcheck source=ci/z3priv.sh
. "$ZC_ROOT/ci/z3priv.sh"

# --- cleanup, on every exit --------------------------------------------------------------------------

# shellcheck disable=SC2317,SC2329  # called from the EXIT trap
clean_up() {
  local pid
  sudo -n rm -f "$hooks_marker" 2>/dev/null
  # The stand-in for GitHub, the hosts file, the throw-away authority; Mullvad, by its own uninstaller.
  update_clean_up
  mullvad_clean_up
  restore_dns
  stop_real_dns
  [ -z "$cores_started" ] || sudo -n pkill -f "$work/bin/mihomo" 2>/dev/null
  sudo -n rm -f "$client_sock" 2>/dev/null
  # The helper and the agent, whatever state the run left them in (also what a failed
  # uninstallation left of them).
  launchctl bootout "gui/$uid/$agent" >/dev/null 2>&1
  rm -f "$agent_plist"
  # A helper the take-back check could not bootstrap again: once more, so that restore-all has a
  # helper to ask (ci/z3priv.sh).
  if [ -n "${priv_helper_lost:-}" ] && ! priv_bootstrap; then
    echo "clean-up: the helper is still not loaded after the take-back's bootout: restore-all cannot run" >&2
  fi
  if sudo -n test -x "$helper"; then
    sudo -n "$helper" admin restore-all >/dev/null 2>&1
  fi
  sudo -n launchctl bootout "system/$label" >/dev/null 2>&1
  sudo -n rm -rf "$helper" "$daemon_plist" "$helper_data" "$helper_pub"
  sudo -n security authorizationdb remove "$right" >/dev/null 2>&1
  # The service back to DHCP, the time server and the pf anchor as the runner had them (0.4.5).
  lan_clean_up
  # The tunnel anchor, the host route, Chrome's Local State and the browsers' domains (0.4.6).
  priv_clean_up
  # Anything still stopped is continued before it is ended.
  for pid in $(pgrep -x "$fixture_exe") $(pgrep -x -u "$uid" Safari); do
    kill -CONT "$pid" 2>/dev/null
  done
  stop_fixture
  if [ -n "$safari_started" ]; then
    bounded 20 osascript -e 'tell application "Safari" to quit' >/dev/null 2>&1 || pkill -x Safari 2>/dev/null
  fi
  [ -z "$user_made" ] || sudo -n sysadminctl -deleteUser "$admin_user" >/dev/null 2>&1
  # The runner's Location Services and names, whatever the run did with them.
  if [ -n "$field_set" ]; then
    [ "$(ls_value)" = "$pristine_ls" ] || ls_set "$pristine_ls"
    [ -z "$pristine_computer" ] || [ "$(name_value ComputerName)" = "$pristine_computer" ] || name_set ComputerName "$pristine_computer"
    [ -z "$pristine_local" ] || [ "$(name_value LocalHostName)" = "$pristine_local" ] || name_set LocalHostName "$pristine_local"
    [ "$(name_value HostName)" = "$pristine_host" ] || name_set HostName "$pristine_host"
    [ -z "$pristine_languages" ] || [ "$(languages_value)" = "$pristine_languages" ] || languages_set "$pristine_languages"
  fi
  # The link the runner had, whatever moved it and whether or not the helper put it back.
  if [ "$(readlink /etc/localtime)" != "$pristine_link" ]; then
    if ! { sudo -n /bin/ln -sf "$pristine_link" /private/etc/.zc-z3-localtime \
           && sudo -n /bin/mv -fh /private/etc/.zc-z3-localtime /private/etc/localtime; }; then
      sudo -n /usr/sbin/systemsetup -settimezone GMT >/dev/null 2>&1
    fi
  fi
  "$zc" quit >/dev/null 2>&1
  pkill -f "ZoneCloak.app/Contents/" 2>/dev/null
  sudo -n rm -rf "$installed" "$fixture" "$work"
  return 0
}

# --- running them ------------------------------------------------------------------------------------

if [ -z "$zip" ] || [ ! -f "$dist/install.sh" ] || [ ! -f "$dist/uninstall.sh" ]; then
  # Not a failure of this job alone: a release without them is refused where the assets are collected.
  step "z3 ($id)" not_run "the build carries no installer"
  verdict Z3 FAIL "the build carries no installer"
  exit 1
fi
# What earlier steps of this job left (the app run from where it was unpacked) would be measured
# instead of this build: cleared first.
pkill -f "ZoneCloak.app/Contents/" 2>/dev/null
[ ! -e "$installed" ] || sudo -n rm -rf "$installed"
trap clean_up EXIT

check "prepare: mihomo, the auth harness, the fixture" z3_prepare || { verdict Z3 FAIL "could not prepare (see the z3 steps)"; exit 1; }
check "the field's Mac: Location Services on, a person's computer name, no HostName" z3_field
check "the SMB names as netbiosd has them before install, kept in the work folder" z3_priv_smb_before
if [ -n "$released" ]; then
  check "the released $released, with apps protected" z3_released
else
  step "z3: the released version with rules ($id)" not_run "ci/plan.json names no update_from"
  failed=1
fi
[ -z "$released" ] || check "the released $released updates itself to this build" z3_self_update
check "install (the README's pipe)" z3_install
[ -z "$released" ] || check "after the update from $released the helper protects the same apps" z3_migrated
check "every part installed as it should be" z3_parts
check "the agent under launchd (H2-gui)" z3_agent
check "the job switched off, then on again: the agent hands over, the advice goes" z3_login_item_again
check "the job's file: nothing said while launchd has the job; restored with one click" z3_job_file
check "the installed agent's item is in the menu bar" z3_menubar
check "the helper's self-test reaches the window" z3_selftest
check "the fixes: Location Services off, the model's names" z3_fixes
check "the SMB names: personal ones written with the generic name off, recorded, the generic name's with it on" z3_priv_smb
check "ipconfig's Wi-Fi redaction with its verbose mode off" z3_lan_hide_wifi
check "the neutral network time server: a regional one replaced, and back with the fix off" z3_lan_time_server
check "the router block: no NAT-PMP, PCP or SSDP to the router with it on, all with it off" z3_lan_router_block
check "the kept lease: DHCP's details gone while online, renewed, given back at a stop and when off" z3_lan_lease_pin
check "the browsers' WebRTC policies: set as the user, back as before with the fix off" z3_priv_webrtc
check "the Chrome country reset: the three keys gone, the rest of Local State kept" z3_priv_chrome_country
check "the take-back at a bootout: policies back, SMB names and Chrome's reset left and on record; applied again once bootstrapped" z3_priv_takeback
check "Wi-Fi off while protected on a Mac without Wi-Fi: it waits, nothing changes" z3_priv_wifi
check "no DNS probe goes to a server outside the tunnel" z3_no_probe_outside
check "a VPN: a node and a client core with TUN" z3_vpn
check "the exit is confirmed through the node and the zone follows" z3_follow
check "the preferred languages' regions follow the exit" z3_languages
check "the Mac's region follows the exit: the kext in the app, its load recorded, region-info back when off" z3_region_fix
check "the tunnel guard: blocks outside the tunnel, paused, dropped with the tunnel, revoked unconfirmed, off as before" z3_priv_tunnel_guard
check "the protected apps run while the lock is clear" z3_running
check "the core stops: frozen within ${freeze_limit} s" z3_freeze
check "a protected app opened during the freeze is stopped" z3_reopen
check "the core comes back: running once confirmed" z3_thaw
check "the node changes: frozen until confirmed" z3_node
check "the session ends: running; it resumes: frozen" z3_session
check "the DNS on this Mac's loopback, fake-IP: running, the exit confirmed" z3_loopback_dns
check "System DNS follows the VPN: off changes nothing, in effect through the client, put back exactly when the tunnel drops" z3_dns_follow
check "update: archives, a stand-in for GitHub, the helper's test trust" z3_update_prepare
check "update refused: a tampered archive, and no Terminal command for it" z3_update_tampered
check "update refused: the bundle of another artifact" z3_update_other_artifact
check "update refused: an older and a development build under a newer release's name" z3_update_lying_names
check "update refused for a broken signature alone: the envelope's key, its payload, the certificate's issuer" z3_update_signatures
check "update refused while staging: a link, a file of root's, a second name, the folder behind a link" z3_update_staging
check "update: checked, downloaded, verified, swapped, the apps frozen throughout" z3_update_swap
check "update: an older version and a development build are not installed" z3_update_not_applicable
check "update: a new helper that does not start is rolled back" z3_update_rollback
check "update refused: a download redirected to a host not on the list" z3_update_redirect_refused
check "update: the test trust and the stand-in for GitHub are gone" z3_update_done
check "Mullvad $mv_version from its own installer: a root daemon in a root app" z3_mullvad_install
check "Mullvad disconnected: recognised, frozen, its advice and the self-test's block" z3_mullvad_disconnected
check "Mullvad disconnected: its DNS is not counted as through the VPN" z3_mullvad_dns
check "Mullvad in its error state: frozen, the window says it blocks the network" z3_mullvad_error
check "Mullvad uninstalled; the run's own VPN back" z3_mullvad_gone
check "the administrator's approval, measured (H1-auth)" z3_auth
if [ -n "$(python3 -c 'import json; print(json.load(open("ci/plan.json")).get("z3_admin_control", ""))')" ]; then
  check "the agent's own administrator path" z3_admin
else
  # By design only a real click can bring up the administrator's dialog (debug press refuses the
  # controls that need it); the helper's side of the approval is measured by z3_auth above.
  skip "z3: the agent's own administrator path ($id)" "a real click only; the helper's side is measured by the H1-auth step"
fi
check "uninstall: the zone is back, nothing is left" z3_uninstall
check "uninstall put Location Services and the names back" z3_field_back
python3 ci/z3lib.py summary "$data" "$data/z3-summary.json"
if [ "$failed" -eq 0 ]; then
  verdict Z3 PASS "installed, followed the exit through a node, froze on a drop and a node change, thawed on confirmation, updated and rolled back under a test trust, recognised Mullvad, approved by an administrator, and uninstalled without leftovers" "data/z3-summary.json"
else
  verdict Z3 FAIL "see the z3 steps" "data/z3-summary.json"
fi
[ "$failed" -eq 0 ]
