# shellcheck shell=bash disable=SC2154,SC2024,SC2012
# Experiments for 0.4.6. Sourced by ci/spike.sh, which provides $data, $ZC_RESULTS, $ZC_ROOT,
# verdict, log and out_of_time; K1's pinned mihomo (k1_version, k1_asset, k1_sha256) comes from
# ci/spike/k1.sh. Redirections of commands run with sudo are the runner user's files on purpose
# (SC2024).
#
# PRIVACY: only labels, counts, booleans, key names, modes, flags, process names and port numbers
# are written to $data. Captures and anything else that holds an address, a name or a hardware
# address stay in the work folder ($q1_work), which q1_cleanup deletes. The markers this file
# invents itself (zc-marker.invalid, fd00:5a43::/64, 198.19.200.0/24, 02:5a:43:…) may be logged.
#
# Q1  The captive portal probe (captiveagent): what launchd and the preferences say, whether a
#     network change makes the Mac ask captive.apple.com on the physical interface, whether it
#     still does so from the physical interface while a tunnel holds the default route (mihomo
#     TUN), whether Active=false in com.apple.captive.control stops it (without and after a
#     restart of the agent), and whether the file is put back byte for byte.
# Q2  The physical interface over 120 s, counted by process, protocol and port (pktap); and pf
#     semantics of "outside the tunnel only to the node, DHCP and NDP" on a fake Ethernet pair
#     (feth), next to a 0.4.5-style router anchor, with the enable token released after.
# Q3  DHCP lease files: modes, flags, key names, and who can read them (the runner user, an app,
#     a sandboxed app).
# Q4  IPv6 router advertisements with RDNSS and DNSSL on a fake Ethernet pair, without and with a
#     prefix: where an app can read the advertised server and search domain.
#
# Every step that changes the Mac is undone by q1_cleanup, which ci/spike.sh's EXIT trap calls;
# each experiment also undoes its own changes before its verdict.

q1_work=""
q1_cap_pids=""           # tcpdump processes (their sudo) still running
q1_if_down=""            # the interface a down/up trigger may have left down
q1_captive="/Library/Preferences/SystemConfiguration/com.apple.captive.control.plist"
q1_captive_changed=""    # set while the file may differ from what was there
q1_captive_existed=""
q1_captive_active=""     # Active as it was: true, false, absent, other
q1_kick=""               # how the captive agent was restarted (launchd target or "killall")
q1_core_started=""
q1_pktap=""              # "IFARG|OPTIONS" of tcpdump that named processes, or "none"
q1_pktap_label=""
q1_token=""
q1_anchor_node="com.apple/251.ZoneCloakSpike"
q1_anchor_router="com.apple/250.ZoneCloak"
q1_pf_loaded=""          # anchors this file loaded rules into
q1_feth=""               # interfaces this file created
q1_v6_set=""             # interfaces ipconfig was told to configure IPv6 on
q1_rtadv_before=""       # net.inet6.ip6.accept_rtadv as it was, when Q4 changed it
q1_rc=0
q1_total=0               # what q1_counts and q1_round found last
q1_reason=""
q1_fa=""
q1_fb=""

q1_cleanup() {
  local pid name
  for pid in $q1_cap_pids; do sudo -n kill "$pid" >/dev/null 2>&1; done
  q1_cap_pids=""
  if [ -n "$q1_if_down" ]; then sudo -n /sbin/ifconfig "$q1_if_down" up >/dev/null 2>&1; q1_if_down=""; fi
  [ -n "$q1_core_started" ] && q1_core_stop
  [ -n "$q1_captive_changed" ] && q1_captive_restore /dev/null
  for name in $q1_pf_loaded; do sudo -n /sbin/pfctl -a "$name" -F all >/dev/null 2>&1; done
  q1_pf_loaded=""
  if [ -n "$q1_token" ]; then sudo -n /sbin/pfctl -X "$q1_token" >/dev/null 2>&1; q1_token=""; fi
  for name in $q1_v6_set; do sudo -n /usr/sbin/ipconfig set "$name" NONE-V6 >/dev/null 2>&1; done
  q1_v6_set=""
  for name in $q1_feth; do sudo -n /sbin/ifconfig "$name" destroy >/dev/null 2>&1; done
  q1_feth=""
  if [ -n "$q1_rtadv_before" ]; then
    sudo -n /usr/sbin/sysctl -w "net.inet6.ip6.accept_rtadv=$q1_rtadv_before" >/dev/null 2>&1; q1_rtadv_before=""
  fi
  [ -n "$q1_work" ] && sudo -n rm -rf "$q1_work"
  q1_work=""
  return 0
}

q1_prepare() {
  [ -n "$q1_work" ] && [ -d "$q1_work" ] && return 0
  q1_work="$(mktemp -d /tmp/zc-q1.XXXXXX)"
  chmod 700 "$q1_work"
}

# q1_fact FILE KEY VALUE  One fact; q1_json makes JSON of them (true/false, null and integers typed).
q1_fact() { printf '%s\t%s\n' "$2" "$3" >>"$1"; }

# q1_json FACTS OUT [NAME=JSONFILE,...]  Writes OUT; each NAME=JSONFILE is nested as it is.
q1_json() {
  python3 -I - "$1" "$2" "${3:-}" <<'PY'
import json, sys
facts = {}
try:
    lines = open(sys.argv[1]).read().splitlines()
except OSError:
    lines = []
for line in lines:
    key, _, value = line.partition("\t")
    if value in ("true", "false"):
        facts[key] = value == "true"
    elif value == "null":
        facts[key] = None
    elif value.lstrip("-").isdigit():
        facts[key] = int(value)
    else:
        facts[key] = value
for extra in [e for e in sys.argv[3].split(",") if e]:
    name, _, path = extra.partition("=")
    try:
        facts[name] = json.load(open(path))
    except (OSError, ValueError):
        facts[name] = None
with open(sys.argv[2], "w") as handle:
    json.dump(facts, handle, indent=1, sort_keys=True)
PY
}

q1_bool() { if "$@" >/dev/null 2>&1; then echo true; else echo false; fi; }
q1_interface() { route -n get default 2>/dev/null | awk '$1 == "interface:" { print $2; exit }'; }
q1_online() { curl -s -o /dev/null -m 4 -I https://github.com >/dev/null 2>&1; }
# q1_running PID  The process exists and has not exited (kill -0 cannot see a root process from
# this user; a child that has exited stays a zombie until it is waited for, and does not count).
q1_running() {
  case "$(ps -p "$1" -o state= 2>/dev/null)" in
    ""|Z*) return 1 ;;
    *) return 0 ;;
  esac
}

# q1_stop PID...  Stops processes started with sudo (tcpdump), and waits for them at most about 5 s:
# SIGTERM to sudo (which passes it on), then SIGKILL to sudo's children and sudo. Every wait is on a
# process that has already exited, so none of them can block.
q1_stop() {
  local pid i left
  [ "$#" -gt 0 ] || return 0
  for pid in "$@"; do sudo -n kill "$pid" >/dev/null 2>&1; done
  i=0
  while [ "$i" -lt 20 ]; do
    left=""
    for pid in "$@"; do q1_running "$pid" && left=1; done
    [ -n "$left" ] || break
    sleep 0.25; i=$(( i + 1 ))
  done
  for pid in "$@"; do
    if q1_running "$pid"; then
      sudo -n /usr/bin/pkill -9 -P "$pid" >/dev/null 2>&1
      sudo -n kill -9 "$pid" >/dev/null 2>&1
      sleep 0.2
    fi
  done
  for pid in "$@"; do q1_running "$pid" || wait "$pid" 2>/dev/null; done
  return 0
}

# --- process names on packets (pktap) ------------------------------------------------------------

# q1_pktap_detect INTERFACE  Which tcpdump options name the process of each packet [需核实]: each
# variant is tried for a few seconds while curl makes traffic; the first whose output has "proc "
# wins. Sets q1_pktap ("IFARG|OPTIONS" or "none") and q1_pktap_label.
q1_pktap_detect() {
  [ -n "$q1_pktap" ] && return 0
  local interface="$1" variant ifarg opts pid i
  q1_pktap=none; q1_pktap_label=none
  for variant in "pktap,$interface|-k" "pktap,$interface|-k NP" "pktap|-k" "$interface|-k"; do
    ifarg="${variant%%|*}"; opts="${variant#*|}"
    # shellcheck disable=SC2086  # the options are split on purpose
    sudo -n /usr/sbin/tcpdump -i "$ifarg" $opts -n -q -l -c 40 >"$q1_work/pktap-try.txt" 2>"$q1_work/pktap-try.err" &
    pid=$!
    q1_cap_pids="$q1_cap_pids $pid"
    sleep 1
    curl -s -o /dev/null -m 3 https://github.com >/dev/null 2>&1
    i=0
    while [ "$i" -lt 6 ] && q1_running "$pid"; do sleep 0.5; i=$(( i + 1 )); done
    q1_stop "$pid"
    q1_cap_pids=""
    if grep -q 'proc ' "$q1_work/pktap-try.txt"; then
      q1_pktap="$variant"
      q1_pktap_label="-i $(printf '%s' "$ifarg" | sed "s/$interface/IF/") $opts"
      return 0
    fi
  done
  return 0
}

# q1_procs TEXT REGEX  The process names (proc and eproc) on the lines of a pktap text capture that
# match REGEX, comma separated, sorted; "-" when there are none.
q1_procs() {
  python3 -I - "$1" "$2" <<'PY'
import re, sys
names = set()
try:
    lines = open(sys.argv[1], errors="replace").read().splitlines()
except OSError:
    lines = []
pattern = re.compile(sys.argv[2])
for line in lines:
    if not pattern.search(line):
        continue
    for kind, name in re.findall(r"\b(e?proc) ([^:,()\s]+)", line):
        names.add(("" if kind == "proc" else "e:") + name)
print(",".join(sorted(names)) or "-")
PY
}

# --- Q1: the captive portal probe -----------------------------------------------------------------

# q1_captive_state  true, false, absent (no file or no key) or other: Active as the file holds it.
q1_captive_state() {
  sudo -n /bin/cat "$q1_captive" 2>/dev/null | python3 -I -c '
import plistlib, sys
data = sys.stdin.buffer.read()
if not data:
    print("absent"); sys.exit()
try:
    value = plistlib.loads(data)
except Exception:
    print("unreadable"); sys.exit()
if not isinstance(value, dict) or "Active" not in value:
    print("absent")
elif isinstance(value["Active"], bool):
    print("true" if value["Active"] else "false")
else:
    print("other")'
}

# q1_captive_keys  The file's top-level key names, comma separated ("-" for none).
q1_captive_keys() {
  sudo -n /bin/cat "$q1_captive" 2>/dev/null | python3 -I -c '
import plistlib, sys
try:
    value = plistlib.loads(sys.stdin.buffer.read())
    print(",".join(sorted(str(k) for k in value)) if isinstance(value, dict) and value else "-")
except Exception:
    print("-")'
}

q1_sha() { sudo -n /usr/bin/shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1; }
q1_stat() { sudo -n /usr/bin/stat -f '%Sp %Su:%Sg %Sf' "$1" 2>/dev/null || echo absent; }

# q1_captive_false FACTS  Keeps the file's bytes (or that there was none) and writes Active=false the
# way it is usually written (defaults, through cfprefsd) [需核实 whether captiveagent reads it so].
q1_captive_false() {
  local facts="$1"
  q1_captive_active="$(q1_captive_state)"
  if sudo -n /bin/test -e "$q1_captive"; then
    q1_captive_existed=yes
    sudo -n /bin/cp -p "$q1_captive" "$q1_work/captive.orig" || return 1
    q1_sha "$q1_captive" >"$q1_work/captive.sha"
    q1_stat "$q1_captive" >"$q1_work/captive.stat"
  else
    q1_captive_existed=no
  fi
  q1_captive_changed=1
  sudo -n /usr/bin/defaults write "${q1_captive%.plist}" Active -bool false >/dev/null 2>&1
  q1_fact "$facts" writeExit "$?"
  sleep 1
  q1_fact "$facts" activeAfterWrite "$(q1_captive_state)"
  q1_fact "$facts" fileAfterWrite "$(q1_stat "$q1_captive")"
}

# q1_captive_restore FACTS  First the way a fix would undo it (the old value written back, or the
# key deleted), compared with the old bytes; then the old bytes themselves (or no file), compared.
q1_captive_restore() {
  local facts="$1" before_sha="" after_sha
  [ -n "$q1_captive_changed" ] || return 0
  [ -f "$q1_work/captive.sha" ] && before_sha="$(cat "$q1_work/captive.sha")"
  case "$q1_captive_active" in
    true|false) sudo -n /usr/bin/defaults write "${q1_captive%.plist}" Active -bool "$q1_captive_active" >/dev/null 2>&1 ;;
    *) sudo -n /usr/bin/defaults delete "${q1_captive%.plist}" Active >/dev/null 2>&1 ;;
  esac
  q1_fact "$facts" semanticRestoreExit "$?"
  sleep 1
  after_sha="$(q1_sha "$q1_captive")"
  q1_fact "$facts" activeAfterSemanticRestore "$(q1_captive_state)"
  if [ "$q1_captive_existed" = yes ]; then
    q1_fact "$facts" semanticRestoreByteIdentical "$( [ -n "$before_sha" ] && [ "$before_sha" = "$after_sha" ] && echo true || echo false)"
    sudo -n /bin/cp -p "$q1_work/captive.orig" "$q1_captive"
    q1_fact "$facts" byteRestoreExit "$?"
  else
    q1_fact "$facts" fileLeftBySemanticRestore "$( [ -n "$after_sha" ] && echo true || echo false)"
    q1_fact "$facts" keysLeftBySemanticRestore "$(q1_captive_keys)"
    sudo -n /bin/rm -f "$q1_captive"
    q1_fact "$facts" byteRestoreExit "$?"
  fi
  sleep 1
  after_sha="$(q1_sha "$q1_captive")"
  if [ "$q1_captive_existed" = yes ]; then
    q1_fact "$facts" restoreByteIdentical "$( [ -n "$before_sha" ] && [ "$before_sha" = "$after_sha" ] && echo true || echo false)"
    q1_fact "$facts" restoreSameModeOwnerFlags "$( [ "$(cat "$q1_work/captive.stat" 2>/dev/null)" = "$(q1_stat "$q1_captive")" ] && echo true || echo false)"
  else
    q1_fact "$facts" restoreByteIdentical "$( [ -z "$after_sha" ] && echo true || echo false)"
  fi
  # What cfprefsd answers afterwards: it may still hold the value it wrote [需核实].
  q1_fact "$facts" defaultsReadsAfterRestore "$(sudo -n /usr/bin/defaults read "${q1_captive%.plist}" Active 2>/dev/null || echo absent)"
  q1_fact "$facts" activeAfterRestore "$(q1_captive_state)"
  q1_captive_changed=""
}

# q1_kickstart FACTS LABEL  Restarts the captive agent: launchd's kickstart where a job is known,
# else killall (launchd starts it again on demand) [需核实].
q1_kickstart() {
  local facts="$1" label="$2" target="" rc
  if sudo -n /bin/launchctl print system/com.apple.captiveagent >/dev/null 2>&1; then
    target=system/com.apple.captiveagent
  elif /bin/launchctl print "gui/$(id -u)/com.apple.captiveagent" >/dev/null 2>&1; then
    target="gui/$(id -u)/com.apple.captiveagent"
  fi
  if [ -n "$target" ]; then
    sudo -n /bin/launchctl kickstart -k "$target" >/dev/null 2>&1; rc=$?
    q1_kick="${target%%/*}"
  else
    sudo -n /usr/bin/killall captiveagent >/dev/null 2>&1; rc=$?
    q1_kick=killall
  fi
  sleep 3
  q1_fact "$facts" "${label}KickMethod" "$q1_kick"
  q1_fact "$facts" "${label}KickExit" "$rc"
  q1_fact "$facts" "${label}AgentRunning" "$(q1_bool pgrep -x captiveagent)"
}

# q1_is_dhcp INTERFACE  The interface holds a DHCP lease now (so "ipconfig set IF DHCP" asks for
# what it already had; on a manually configured interface it would leave the runner without an
# address, so the gentle trigger is not used there).
q1_is_dhcp() { [ -n "$(/usr/sbin/ipconfig getpacket "$1" 2>/dev/null)" ]; }

# q1_trigger KIND INTERFACE  A network change. gentle: DHCP started again on the interface
# (ipconfig set IF DHCP); downup: the interface down for 2 s and up again, in one root shell that
# ignores HUP, INT and TERM (and so do sleep and ifconfig, which inherit it), so that it comes back
# up even if this script, or sudo passing a signal on, stops it in between. Sets q1_rc.
q1_trigger() {
  case "$1" in
    gentle) sudo -n /usr/sbin/ipconfig set "$2" DHCP >/dev/null 2>&1; q1_rc=$? ;;
    downup)
      q1_if_down="$2"
      # shellcheck disable=SC2016  # expanded by the root shell
      sudo -n /bin/sh -c 'trap "" HUP INT TERM; /sbin/ifconfig "$1" down; sleep 2; /sbin/ifconfig "$1" up' sh "$2" >/dev/null 2>&1; q1_rc=$?
      q1_if_down="" ;;
  esac
}

# q1_recover INTERFACE  When the runner is not back online after a round: the interface up again,
# and DHCP asked again if it had a lease before (q1_was_dhcp). Waits up to 20 s more.
q1_was_dhcp=""
q1_recover() {
  local t0=$SECONDS
  sudo -n /sbin/ifconfig "$1" up >/dev/null 2>&1
  [ "$q1_was_dhcp" = yes ] && sudo -n /usr/sbin/ipconfig set "$1" DHCP >/dev/null 2>&1
  while ! q1_online && [ $(( SECONDS - t0 )) -lt 20 ]; do sleep 1; done
  q1_online
}

# q1_cap_start NAME INTERFACE  A pcap of DNS and web traffic on INTERFACE, and with pktap a text
# capture that names processes (everything; filtered when read).
q1_cap_start() {
  local name="$1" interface="$2" ifarg opts
  sudo -n /usr/sbin/tcpdump -i "$interface" -n -s 0 -w "$q1_work/$name.pcap" \
    'port 53 or tcp port 80 or tcp port 443' >/dev/null 2>&1 &
  q1_cap_pids="$q1_cap_pids $!"
  if [ "$q1_pktap" != none ]; then
    ifarg="${q1_pktap%%|*}"; opts="${q1_pktap#*|}"
    # shellcheck disable=SC2086  # the options are split on purpose
    sudo -n /usr/sbin/tcpdump -i "$ifarg" $opts -n -l >"$q1_work/$name.pktap.txt" 2>/dev/null &
    q1_cap_pids="$q1_cap_pids $!"
  fi
  sleep 2
}

q1_cap_stop() {
  # shellcheck disable=SC2086  # a list of process ids
  q1_stop $q1_cap_pids
  q1_cap_pids=""
}

# q1_counts NAME FACTS  Counts of what went to captive.apple.com in capture NAME, into FACTS as
# NAME.*; q1_total is the sum of DNS queries and web requests. (Not run in a subshell: the
# processes it and q1_round start must stay known to q1_cleanup.)
q1_counts() {
  local name="$1" facts="$2" pcap="$q1_work/$1.pcap" dns apple http host sni syn80 procs
  dns="$(sudo -n /usr/sbin/tcpdump -n -r "$pcap" 'udp dst port 53' 2>/dev/null | grep -c -i 'captive\.apple\.com')"
  apple="$(sudo -n /usr/sbin/tcpdump -n -r "$pcap" 'udp dst port 53' 2>/dev/null | grep -c -i 'apple\.com')"
  http="$(sudo -n /usr/sbin/tcpdump -n -A -r "$pcap" 'tcp dst port 80' 2>/dev/null | grep -c 'GET /hotspot-detect')"
  host="$(sudo -n /usr/sbin/tcpdump -n -A -r "$pcap" 'tcp dst port 80' 2>/dev/null | grep -c -i 'Host: captive\.apple\.com')"
  sni="$(sudo -n /usr/sbin/tcpdump -n -A -r "$pcap" 'tcp dst port 443' 2>/dev/null | grep -c -i 'captive\.apple\.com')"
  syn80="$(sudo -n /usr/sbin/tcpdump -n -r "$pcap" 'tcp dst port 80 and tcp[tcpflags] & tcp-syn != 0 and tcp[tcpflags] & tcp-ack == 0' 2>/dev/null | wc -l | tr -d ' ')"
  q1_fact "$facts" "$name.dnsCaptive" "${dns:-0}"
  q1_fact "$facts" "$name.dnsAppleAny" "${apple:-0}"
  q1_fact "$facts" "$name.httpHotspotGet" "${http:-0}"
  q1_fact "$facts" "$name.httpHostCaptive" "${host:-0}"
  q1_fact "$facts" "$name.tlsNamesCaptive" "${sni:-0}"
  q1_fact "$facts" "$name.tcpSyn80" "${syn80:-0}"
  if [ "$q1_pktap" != none ]; then
    procs="$(q1_procs "$q1_work/$name.pktap.txt" 'captive\.apple\.com')"
    q1_fact "$facts" "$name.captiveDnsProcesses" "$procs"
    procs="$(q1_procs "$q1_work/$name.pktap.txt" '\.80: Flags \[S\]')"
    q1_fact "$facts" "$name.syn80Processes" "$procs"
  fi
  q1_total=$(( ${dns:-0} + ${http:-0} + ${host:-0} + ${sni:-0} ))
}

# q1_round NAME KIND INTERFACE FACTS  DNS cache flushed, capture, trigger, 20 s, counts (q1_total).
q1_round() {
  local name="$1" kind="$2" interface="$3" facts="$4" t0
  q1_total=0
  if [ "$kind" = gentle ] && [ "$q1_was_dhcp" != yes ]; then
    q1_fact "$facts" "$name.skipped" "interface not on DHCP"
    return 0
  fi
  sudo -n /usr/bin/dscacheutil -flushcache >/dev/null 2>&1
  sudo -n /usr/bin/killall -HUP mDNSResponder >/dev/null 2>&1
  q1_cap_start "$name" "$interface"
  t0=$SECONDS
  q1_trigger "$kind" "$interface"
  q1_fact "$facts" "$name.triggerExit" "$q1_rc"
  while ! q1_online && [ $(( SECONDS - t0 )) -lt 30 ]; do sleep 1; done
  q1_fact "$facts" "$name.onlineAfterSeconds" "$(( SECONDS - t0 ))"
  if q1_online; then
    q1_fact "$facts" "$name.online" true
  else
    q1_fact "$facts" "$name.online" false
    q1_fact "$facts" "$name.recovered" "$(q1_bool q1_recover "$interface")"
  fi
  while [ $(( SECONDS - t0 )) -lt 20 ]; do sleep 1; done
  q1_cap_stop
  q1_counts "$name" "$facts"
  q1_agent_log "$name" "$facts" "$(( SECONDS - t0 + 5 ))"
}

# q1_agent_log NAME FACTS SECONDS  What captiveagent (and anything naming "captive") logged in the
# round: a line count and the message templates, with numbers, addresses, interface and host names
# blanked, so that why it did or did not probe can be read without any value of the runner.
q1_agent_log() {
  local name="$1" facts="$2" seconds="$3" raw="$q1_work/q1-log-$1.txt"
  /usr/bin/log show --last "${seconds}s" --style compact \
    --predicate 'process == "captiveagent" OR subsystem CONTAINS[c] "captive" OR eventMessage CONTAINS[c] "captive"' \
    >"$raw" 2>/dev/null
  q1_fact "$facts" "$name.logLines" "$(grep -c -v -e '^Timestamp' -e '^Filtering' "$raw" 2>/dev/null || echo 0)"
  python3 -I - "$raw" "$data/q1-log-$name.txt" <<'PY'
import re, sys
seen, out = set(), []
for line in open(sys.argv[1], errors="replace"):
    if line.startswith(("Timestamp", "Filtering")):
        continue
    text = line.split(" ", 4)[-1] if line[:4].isdigit() else line
    text = re.sub(r"[0-9a-fA-F]{2}(:[0-9a-fA-F]{1,2}){5}", "<mac>", text)
    text = re.sub(r"\b\d{1,3}(\.\d{1,3}){3}\b", "<ip>", text)
    text = re.sub(r"\b[0-9a-fA-F:]*:[0-9a-fA-F:]+\b", "<ip6>", text)
    text = re.sub(r"\b(en|utun|feth|bridge|awdl|llw|ap)\d+\b", "<if>", text)
    text = re.sub(r"\b[\w-]+(\.[\w-]+)+\.(com|net|org|cn|jp|io|local|arpa)\b", "<host>", text, flags=re.I)
    text = re.sub(r"\d+", "#", text).strip()[:200]
    if text and text not in seen:
        seen.add(text); out.append(text)
open(sys.argv[2], "w").write("\n".join(out[:40]) + "\n")
PY
}

# --- Q1c: a tunnel that holds the default route (mihomo TUN, K1's pinned build) -------------------
# Rule mode: captive.apple.com is refused inside the tunnel and everything else goes DIRECT from the
# core. A probe that follows the default route therefore never reaches the physical interface as
# captive traffic; one that is bound to the physical interface does [需核实 fake-ip answers without
# asking upstream, so the core itself never looks the name up].

q1_tunnel_interface() { route -n get 1.1.1.1 2>/dev/null | awk '$1 == "interface:" { print $2; exit }'; }
q1_through_tunnel() { case "$(q1_tunnel_interface)" in utun*) return 0 ;; *) return 1 ;; esac; }

# q1_core_start  Sets q1_reason when it fails. Called without a subshell, so that q1_cleanup knows
# the core runs.
q1_core_start() {
  local dns tries=0 got
  q1_reason=""
  [ "$(uname -m)" = arm64 ] || { q1_reason="not arm64"; return 1; }
  mkdir -p "$q1_work/core" "$q1_work/bin"
  # Q1 and Q2 both start it: the download is made once per work folder.
  if [ ! -x "$q1_work/bin/mihomo" ]; then
    curl -fsSL --retry 3 --retry-all-errors -o "$q1_work/$k1_asset" \
      "https://github.com/MetaCubeX/mihomo/releases/download/$k1_version/$k1_asset" || { q1_reason="download failed"; return 1; }
    got="$(shasum -a 256 "$q1_work/$k1_asset" | cut -d' ' -f1)"
    [ "$got" = "$k1_sha256" ] || { q1_reason="not the recorded file"; return 1; }
    if ! gunzip -c "$q1_work/$k1_asset" >"$q1_work/bin/mihomo" || ! chmod 755 "$q1_work/bin/mihomo"; then
      rm -f "$q1_work/bin/mihomo"; q1_reason="gunzip failed"; return 1
    fi
  fi
  dns="$(scutil --dns 2>/dev/null | awk '$1 == "nameserver[0]" { print $3; exit }')"
  case "$dns" in ""|127.*|::1|198.18.*|*:*) dns=1.1.1.1 ;; esac
  printf '%s\n' "mode: rule" "log-level: warning" "ipv6: false" "allow-lan: false" "find-process-mode: off" \
    "dns:" "  enable: true" "  ipv6: false" "  enhanced-mode: fake-ip" "  fake-ip-range: 198.18.0.1/16" \
    "  nameserver:" "    - $dns" \
    "tun:" "  enable: true" "  stack: system" "  auto-route: true" "  auto-detect-interface: true" "  dns-hijack:" "    - any:53" \
    "rules:" "  - DOMAIN,captive.apple.com,REJECT" "  - DOMAIN-SUFFIX,captive.apple.com,REJECT" "  - MATCH,DIRECT" \
    "profile:" "  store-selected: false" "  store-fake-ip: false" >"$q1_work/core/config.yaml"
  sudo -n "$q1_work/bin/mihomo" -d "$q1_work/core" -f "$q1_work/core/config.yaml" >"$q1_work/core.log" 2>&1 &
  q1_core_started=1
  while ! q1_through_tunnel; do
    [ "$tries" -lt 100 ] || { q1_reason="no tunnel route within 20 s"; return 1; }
    sleep 0.2; tries=$(( tries + 1 ))
  done
  return 0
}

q1_core_stop() {
  local tries=0
  [ -n "$q1_work" ] || return 0
  sudo -n /usr/bin/pkill -f "$q1_work/core/config.yaml" >/dev/null 2>&1
  while pgrep -f "$q1_work/core/config.yaml" >/dev/null 2>&1; do
    [ "$tries" -lt 50 ] || { sudo -n /usr/bin/pkill -9 -f "$q1_work/core/config.yaml" >/dev/null 2>&1; break; }
    sleep 0.1; tries=$(( tries + 1 ))
  done
  q1_core_started=""
}

q1() {
  q1_prepare
  local facts="$q1_work/q1.facts" interface started=$SECONDS base_gentle=0 base_downup=0 base trigger tunnel_total="" \
    off_now="" off_kick="" on_again="" reason user
  : >"$facts"
  interface="$(q1_interface)"
  if [ -z "$interface" ]; then
    q1_fact "$facts" defaultRoute false
    q1_json "$facts" "$data/q1.json"
    verdict Q1 INCONCLUSIVE "no default route on this runner" data/q1.json; return 0
  fi
  q1_fact "$facts" interfaceKind "$(printf '%s' "$interface" | sed -E 's/[0-9]+$//')"
  if q1_is_dhcp "$interface"; then q1_was_dhcp=yes; else q1_was_dhcp=no; fi
  q1_fact "$facts" interfaceOnDhcp "$( [ "$q1_was_dhcp" = yes ] && echo true || echo false)"

  # a) what is there before anything is done
  q1_fact "$facts" fileExists "$(q1_bool sudo -n /bin/test -e "$q1_captive")"
  q1_fact "$facts" fileWithoutSuffixExists "$(q1_bool sudo -n /bin/test -e "${q1_captive%.plist}")"
  q1_fact "$facts" fileModeOwnerFlags "$(q1_stat "$q1_captive")"
  q1_fact "$facts" fileKeys "$(q1_captive_keys)"
  q1_fact "$facts" activeBefore "$(q1_captive_state)"
  sudo -n /bin/launchctl print system/com.apple.captiveagent >/dev/null 2>&1
  q1_fact "$facts" launchdSystemJobExit "$?"
  /bin/launchctl print "gui/$(id -u)/com.apple.captiveagent" >/dev/null 2>&1
  q1_fact "$facts" launchdGuiJobExit "$?"
  q1_fact "$facts" daemonPlistExists "$(q1_bool test -e /System/Library/LaunchDaemons/com.apple.captiveagent.plist)"
  q1_fact "$facts" agentPlistExists "$(q1_bool test -e /System/Library/LaunchAgents/com.apple.captiveagent.plist)"
  q1_fact "$facts" agentRunning "$(q1_bool pgrep -x captiveagent)"
  # The account as a label: a system account (_name) is Apple's and kept; the login user is not named.
  user="$(ps -axo user=,comm= 2>/dev/null | awk '$2 ~ /captiveagent$/ { print $1; exit }')"
  case "$user" in
    "") user=none ;;
    root|_*) ;;
    "$(id -un)") user=login-user ;;
    *) user=other ;;
  esac
  q1_fact "$facts" agentUser "$user"
  q1_fact "$facts" configdRestarted false

  q1_pktap_detect "$interface"
  q1_fact "$facts" pktapVariant "$q1_pktap_label"

  # b) without a tunnel: the gentle change first, then down and up
  q1_round base-gentle gentle "$interface" "$facts"; base_gentle=$q1_total
  q1_round base-downup downup "$interface" "$facts"; base_downup=$q1_total
  q1_fact "$facts" baselineProbes "$(( base_gentle + base_downup ))"
  if [ "$base_gentle" -gt 0 ]; then trigger=gentle; else trigger=downup; fi
  q1_fact "$facts" triggerUsed "$trigger"
  base="$( [ "$trigger" = gentle ] && echo "$base_gentle" || echo "$base_downup")"

  # c) with a tunnel holding the default route
  if out_of_time || [ $(( SECONDS - started )) -gt 120 ]; then
    q1_fact "$facts" tunnel "skipped: time"
  elif q1_core_start; then
    q1_fact "$facts" tunnel up
    q1_round tunnel "$trigger" "$interface" "$facts"; tunnel_total=$q1_total
    q1_fact "$facts" tunnelStillTunnel "$(q1_bool q1_through_tunnel)"
    q1_core_stop
    sleep 2
    q1_fact "$facts" routeBackToPhysical "$( [ "$(q1_tunnel_interface)" = "$interface" ] && echo true || echo false)"
    q1_fact "$facts" tunnelCaptiveOnPhysical "$( [ "$tunnel_total" -gt 0 ] && echo true || echo false)"
  else
    q1_core_stop
    q1_fact "$facts" tunnel "not up: $q1_reason"
  fi

  # d) Active=false, without and after a restart of the agent
  if out_of_time || [ $(( SECONDS - started )) -gt 200 ]; then
    q1_fact "$facts" activeFalse "skipped: time"
  elif q1_captive_false "$facts"; then
    q1_round off-norestart "$trigger" "$interface" "$facts"; off_now=$q1_total
    q1_kickstart "$facts" off
    q1_round off-restarted "$trigger" "$interface" "$facts"; off_kick=$q1_total
    # e) put back, then the agent restarted once more so that it reads what is there again
    q1_captive_restore "$facts"
    q1_kickstart "$facts" restored
    # Control: the same trigger with the file as it was. Without probes here, a zero above may be the
    # agent's own caching of the network or an agent that did not come back, not Active=false.
    q1_round on-restored "$trigger" "$interface" "$facts"; on_again=$q1_total
    q1_fact "$facts" fileExistsAtEnd "$(q1_bool sudo -n /bin/test -e "$q1_captive")"
    q1_fact "$facts" activeAtEnd "$(q1_captive_state)"
  else
    q1_fact "$facts" activeFalse "could not keep the file's bytes"
  fi
  q1_fact "$facts" seconds "$(( SECONDS - started ))"
  q1_json "$facts" "$data/q1.json"

  reason="probes without tunnel: $base; Active=false: ${off_now:-?} at once, ${off_kick:-?} after a restart; restored: ${on_again:-?}; tunnel: ${tunnel_total:-not run}"
  if [ "$(( base_gentle + base_downup ))" -eq 0 ]; then
    verdict Q1 INCONCLUSIVE "no captive probe seen after a network change on this runner's ${interface%%[0-9]*} (only a Mac on Wi-Fi can tell); $reason" data/q1.json
  elif [ -z "$off_now" ]; then
    verdict Q1 INCONCLUSIVE "probes seen, but Active=false was not tried (time, or the file could not be kept); $reason" data/q1.json
  elif ! grep -q $'^restoreByteIdentical\ttrue$' "$facts"; then
    verdict Q1 FAIL "com.apple.captive.control was not put back byte for byte; $reason" data/q1.json
  elif { [ "${off_now:-1}" -eq 0 ] || [ "${off_kick:-1}" -eq 0 ]; } && [ "${on_again:-0}" -eq 0 ]; then
    verdict Q1 INCONCLUSIVE "no probe with Active=false, but none either after the file was put back (the agent's caching, or the agent did not come back), so the zero proves nothing; $reason" data/q1.json
  elif [ "${off_now:-1}" -eq 0 ] || [ "${off_kick:-1}" -eq 0 ]; then
    verdict Q1 PASS "Active=false stops the captive probe ($( [ "${off_now:-1}" -eq 0 ] && echo "without a restart" || echo "only after the agent is restarted")); $reason" data/q1.json
  else
    verdict Q1 FAIL "the captive probe went on with Active=false; $reason" data/q1.json
  fi
}

# --- Q2: the physical interface by process, and pf on a fake Ethernet pair -----------------------

# q1_feth_pair  Creates the first free pair fethN/fethN+1 (N even), peers them and brings them up:
# q1_fa and q1_fb. Returns 1 when feth cannot be created here [需核实 `ifconfig fethA peer fethB`].
q1_feth_pair() {
  local n=0 a b
  while [ "$n" -lt 20 ]; do
    a="feth$n"; b="feth$(( n + 1 ))"
    if ! /sbin/ifconfig "$a" >/dev/null 2>&1 && ! /sbin/ifconfig "$b" >/dev/null 2>&1; then break; fi
    n=$(( n + 2 ))
  done
  sudo -n /sbin/ifconfig "$a" create >/dev/null 2>&1 || return 1
  q1_feth="$q1_feth $a"
  if ! sudo -n /sbin/ifconfig "$b" create >/dev/null 2>&1; then
    sudo -n /sbin/ifconfig "$a" destroy >/dev/null 2>&1
    return 1
  fi
  q1_feth="$q1_feth $b"
  sudo -n /sbin/ifconfig "$a" peer "$b" >/dev/null 2>&1; q1_rc=$?
  sudo -n /sbin/ifconfig "$a" up >/dev/null 2>&1
  sudo -n /sbin/ifconfig "$b" up >/dev/null 2>&1
  q1_fa="$a"; q1_fb="$b"
  return 0
}

q1_feth_destroy() {
  sudo -n /sbin/ifconfig "$1" destroy >/dev/null 2>&1
  sudo -n /sbin/ifconfig "$2" destroy >/dev/null 2>&1
}

# q2_send PORT COUNT  UDP datagrams to the stand-in node; prints "sent N errors M".
q2_send() {
  python3 -I - "$1" "$2" <<'PY'
import socket, sys
port, count = int(sys.argv[1]), int(sys.argv[2])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sent = errors = 0
for _ in range(count):
    try:
        s.sendto(b"zc-q2", ("198.19.200.2", port)); sent += 1
    except OSError:
        errors += 1
print("sent", sent, "errors", errors)
PY
}

# q2_pair_state FACTS LABEL IF  The fake interface's flags and status, whether it holds the test
# address, and which interface a packet to the node would leave by (a label, not a value).
q2_pair_state() {
  local facts="$1" label="$2" ifname="$3" shown via waited=0
  while [ "$waited" -lt 5 ]; do
    /sbin/ifconfig "$ifname" 2>/dev/null | grep -q 'status: active' && break
    sleep 1; waited=$(( waited + 1 ))
  done
  shown="$(/sbin/ifconfig "$ifname" 2>/dev/null)"
  q1_fact "$facts" "$label.up" "$(printf '%s' "$shown" | head -1 | grep -q '<UP' && echo true || echo false)"
  q1_fact "$facts" "$label.running" "$(printf '%s' "$shown" | head -1 | grep -q 'RUNNING' && echo true || echo false)"
  q1_fact "$facts" "$label.statusActive" "$(printf '%s' "$shown" | grep -q 'status: active' && echo true || echo false)"
  q1_fact "$facts" "$label.hasAddress" "$(printf '%s' "$shown" | grep -q 'inet 198\.19\.200\.1 ' && echo true || echo false)"
  via="$(route -n get 198.19.200.2 2>/dev/null | awk '$1 == "interface:" { print $2; exit }')"
  case "$via" in
    "$ifname") via=pair ;; utun*) via=tunnel ;; "") via=none ;; *) via=other ;;
  esac
  q1_fact "$facts" "$label.routeVia" "$via"
}

# q2_dhcp IF  As root: three BOOTP-sized datagrams from port 68 to the broadcast address's port 67,
# bound to IF (IP_BOUND_IF, 25 on macOS [需核实]). Prints "sent N" or what failed.
q2_dhcp() {
  sudo -n python3 -I - "$1" <<'PY'
import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
for option in (socket.SO_REUSEADDR, getattr(socket, "SO_REUSEPORT", 0x200), socket.SO_BROADCAST):
    try:
        s.setsockopt(socket.SOL_SOCKET, option, 1)
    except OSError:
        pass
try:
    s.setsockopt(socket.IPPROTO_IP, 25, socket.if_nametoindex(sys.argv[1]))
except OSError as e:
    print("bound-if-errno", e.errno); sys.exit()
try:
    s.bind(("0.0.0.0", 68))
except OSError as e:
    print("bind-errno", e.errno); sys.exit()
sent = 0
for _ in range(3):
    try:
        s.sendto(b"\x01\x01\x06\x00" + b"\x00" * 296, ("255.255.255.255", 67)); sent += 1
    except OSError as e:
        print("send-errno", e.errno)
print("sent", sent)
PY
}

# q2_seen PCAP FILTER  How many packets of the capture match FILTER.
q2_seen() { sudo -n /usr/sbin/tcpdump -n -r "$1" "$2" 2>/dev/null | wc -l | tr -d ' '; }

# q2_counters ANCHOR  "packets of rule 1,rule 2,..." from pfctl -v.
q2_counters() {
  sudo -n /sbin/pfctl -a "$1" -v -s rules 2>/dev/null \
    | awk '/Packets:/ { for (i = 1; i <= NF; i++) if ($i == "Packets:") { printf "%s%s", sep, $(i + 1); sep = "," } } END { print "" }'
}

# q2_states  pf's current state entries (pfctl -s info), or "unknown".
q2_states() {
  local n
  n="$(sudo -n /sbin/pfctl -s info 2>/dev/null | awk '$1 == "current" && $2 == "entries" { print $3; exit }')"
  echo "${n:-unknown}"
}

# q2_pf FACTS  The anchors on a fake pair; returns 1 when the pair could not be made.
q2_pf() {
  local facts="$1" a b mac pid0 pid1 info_before info_after token_line router_before anchors line
  if ! q1_feth_pair; then
    q1_fact "$facts" fethCreated false
    return 1
  fi
  a="$q1_fa"; b="$q1_fb"
  # Every rule below names $a: never let an empty name reach pfctl.
  case "$a" in feth[0-9]*) ;; *) q1_fact "$facts" fethCreated false; return 1 ;; esac
  q1_fact "$facts" fethCreated true
  q1_fact "$facts" fethPeerExit "$q1_rc"
  sudo -n /sbin/ifconfig "$a" inet 198.19.200.1 netmask 255.255.255.0 up >/dev/null 2>&1
  q1_fact "$facts" fethAddressExit "$?"
  # Round 1 sent nothing (ENETUNREACH): whether the address stays, the pair is running, and where a
  # packet to the node is routed; configd may take an address it does not manage back [需核实].
  q2_pair_state "$facts" afterIfconfig "$a"
  if ! /sbin/ifconfig "$a" 2>/dev/null | grep -q 'inet 198\.19\.200\.1 '; then
    sudo -n /usr/sbin/ipconfig set "$a" MANUAL 198.19.200.1 255.255.255.0 >/dev/null 2>&1
    q1_fact "$facts" fethIpconfigManualExit "$?"
    sleep 3
    q2_pair_state "$facts" afterIpconfig "$a"
  fi
  mac="$(/sbin/ifconfig "$b" ether 2>/dev/null | awk '$1 == "ether" { print $2; exit }')"
  # The node's address is on no interface: a static ARP entry sends its packets out of $a to $b's
  # hardware address [需核实 ifscope].
  sudo -n /usr/sbin/arp -s 198.19.200.2 "${mac:-02:5a:43:00:00:02}" ifscope "$a" >/dev/null 2>&1 \
    || sudo -n /usr/sbin/arp -s 198.19.200.2 "${mac:-02:5a:43:00:00:02}" >/dev/null 2>&1
  q1_fact "$facts" staticArpExit "$?"

  # control: no anchor, everything leaves $a (seen on $a after pf, and arriving on $b)
  sudo -n /usr/sbin/tcpdump -i "$a" -n -w "$q1_work/q2-control-a.pcap" udp >/dev/null 2>&1 & pid0=$!
  sudo -n /usr/sbin/tcpdump -i "$b" -n -w "$q1_work/q2-control-b.pcap" udp >/dev/null 2>&1 & pid1=$!
  q1_cap_pids="$q1_cap_pids $pid0 $pid1"
  sleep 2
  q1_fact "$facts" controlSend "$(q2_send 6666 5)"
  sleep 1
  q1_stop "$pid0" "$pid1"; q1_cap_pids=""
  q1_fact "$facts" controlLeftA "$(q2_seen "$q1_work/q2-control-a.pcap" 'udp dst port 6666')"
  q1_fact "$facts" controlArrivedB "$(q2_seen "$q1_work/q2-control-b.pcap" 'udp dst port 6666')"

  # pf: the enable token, then both anchors
  info_before="$(sudo -n /sbin/pfctl -s info 2>/dev/null | awk 'NR == 1 { print $2 }')"
  q1_fact "$facts" pfBefore "${info_before:-unknown}"
  router_before="$(sudo -n /sbin/pfctl -a "$q1_anchor_router" -s rules 2>/dev/null | wc -l | tr -d ' ')"
  if [ "${router_before:-0}" -gt 0 ]; then
    q1_anchor_router="com.apple/250.ZoneCloakSpikeRouter"
    q1_fact "$facts" routerAnchorHadRules true
  fi
  q1_fact "$facts" routerAnchor "$q1_anchor_router"
  q1_fact "$facts" mainRulesetHasComApple "$(sudo -n /sbin/pfctl -s rules 2>/dev/null | grep -q 'anchor "com.apple/\*"' && echo true || echo false)"
  token_line="$(sudo -n /sbin/pfctl -E 2>&1 | grep -i token)"
  q1_token="$(printf '%s\n' "$token_line" | awk '{ print $NF }')"
  q1_fact "$facts" tokenTaken "$( [ -n "$q1_token" ] && echo true || echo false)"
  q1_pf_loaded="$q1_anchor_node $q1_anchor_router"
  {
    echo "pass out quick on $a proto { tcp udp } from any to 198.19.200.2 port 5555"
    echo "pass out quick on $a proto udp from any port 68 to any port 67"
    echo "pass out quick on $a inet6 proto icmp6 icmp6-type { neighbrsol neighbradv routersol }"
    echo "block drop out quick on $a all"
  } | sudo -n /sbin/pfctl -a "$q1_anchor_node" -f - >"$q1_work/q2-load-node.txt" 2>&1
  q1_fact "$facts" nodeAnchorLoadExit "$?"
  echo "block drop out quick on $a proto udp from any to any port { 1900 5350 5351 }" \
    | sudo -n /sbin/pfctl -a "$q1_anchor_router" -f - >"$q1_work/q2-load-router.txt" 2>&1
  q1_fact "$facts" routerAnchorLoadExit "$?"
  anchors="$(sudo -n /sbin/pfctl -a com.apple -s Anchors 2>/dev/null)"
  q1_fact "$facts" anchorsListed "$( { printf '%s\n' "$anchors" | grep -c -x -F "  $q1_anchor_node"; printf '%s\n' "$anchors" | grep -c -x -F "  $q1_anchor_router"; } | awk '{ n += ($1 > 0) } END { print n + 0 }')"
  q1_fact "$facts" anchorsListedLoose "$( { printf '%s\n' "$anchors" | grep -c -F "${q1_anchor_node#com.apple/}"; printf '%s\n' "$anchors" | grep -c -F "${q1_anchor_router#com.apple/}"; } | awk '{ n += ($1 > 0) } END { print n + 0 }')"
  q1_fact "$facts" nodeAnchorRules "$(sudo -n /sbin/pfctl -a "$q1_anchor_node" -s rules 2>/dev/null | wc -l | tr -d ' ')"
  q1_fact "$facts" routerAnchorRules "$(sudo -n /sbin/pfctl -a "$q1_anchor_router" -s rules 2>/dev/null | wc -l | tr -d ' ')"

  sudo -n /usr/sbin/tcpdump -i "$a" -n -w "$q1_work/q2-pf-a.pcap" udp >/dev/null 2>&1 & pid0=$!
  sudo -n /usr/sbin/tcpdump -i "$b" -n -w "$q1_work/q2-pf-b.pcap" udp >/dev/null 2>&1 & pid1=$!
  q1_cap_pids="$q1_cap_pids $pid0 $pid1"
  sleep 2
  q1_fact "$facts" nodeSend "$(q2_send 5555 5)"
  q1_fact "$facts" otherSend "$(q2_send 6666 5)"
  q1_fact "$facts" routerPortSend "$(q2_send 1900 5)"
  q1_fact "$facts" dhcpSend "$(q2_dhcp "$a" 2>&1 | tr '\n' ' ' | sed 's/ $//')"
  sleep 1
  q1_stop "$pid0" "$pid1"; q1_cap_pids=""
  for line in "node 5555" "other 6666" "routerPort 1900" "dhcp 67"; do
    q1_fact "$facts" "${line%% *}LeftA" "$(q2_seen "$q1_work/q2-pf-a.pcap" "udp dst port ${line#* }")"
    q1_fact "$facts" "${line%% *}ArrivedB" "$(q2_seen "$q1_work/q2-pf-b.pcap" "udp dst port ${line#* }")"
  done
  # Packets per rule: node anchor (pass node, pass DHCP, pass NDP, block), router anchor (block).
  q1_fact "$facts" nodeAnchorRulePackets "$(q2_counters "$q1_anchor_node")"
  q1_fact "$facts" routerAnchorRulePackets "$(q2_counters "$q1_anchor_router")"

  # Does "-a ANCHOR -F all" (what 0.4.5's helper and uninstall.sh run) also clear pf's global state
  # table, which Mullvad's connections would be in? Counts of state entries around the flush
  # [需核实: pfctl may scope "all" to the anchor's rules and tables].
  q1_fact "$facts" statesBeforeAnchorFlush "$(q2_states)"
  sudo -n /sbin/pfctl -a "$q1_anchor_node" -F all >/dev/null 2>&1
  sudo -n /sbin/pfctl -a "$q1_anchor_router" -F all >/dev/null 2>&1
  q1_fact "$facts" statesAfterAnchorFlush "$(q2_states)"
  q1_pf_loaded=""
  sudo -n /sbin/pfctl -X "$q1_token" >/dev/null 2>&1
  q1_fact "$facts" tokenReleaseExit "$?"
  q1_token=""
  info_after="$(sudo -n /sbin/pfctl -s info 2>/dev/null | awk 'NR == 1 { print $2 }')"
  q1_fact "$facts" pfAfterRelease "${info_after:-unknown}"
  q1_fact "$facts" pfSameAsBefore "$( [ "$info_before" = "$info_after" ] && echo true || echo false)"
  q1_fact "$facts" anchorsEmptyAfter "$( [ -z "$(sudo -n /sbin/pfctl -a "$q1_anchor_node" -s rules 2>/dev/null)$(sudo -n /sbin/pfctl -a "$q1_anchor_router" -s rules 2>/dev/null)" ] && echo true || echo false)"
  sudo -n /usr/sbin/arp -d 198.19.200.2 >/dev/null 2>&1
  q1_feth_destroy "$a" "$b"
  q1_fact "$facts" fethGone "$( /sbin/ifconfig "$a" >/dev/null 2>&1 && echo false || echo true)"
  return 0
}

# q2_aggregate TEXT OUT INTERFACE CORE  The pktap text capture as [{process, proto, port, direction,
# packets}]: the remote port (destination going out, source coming in). Process names only. Lines
# whose metadata names another interface (a capture of all interfaces) are only counted; packets
# of the tunnel's own core (CORE, its process name) are the tunnel itself, the rest went around it.
q2_aggregate() {
  python3 -I - "$1" "$2" "$3" "$4" <<'PY'
import json, re, sys
counts = {}
lines = with_proc = other_if = core = outside = 0
iface, core_name = sys.argv[3], sys.argv[4]
try:
    text = open(sys.argv[1], errors="replace").read().splitlines()
except OSError:
    text = []
for line in text:
    meta = re.search(r"\(([^()]*\bproc [^()]*)\)", line)
    if meta:
        parts = [p.strip() for p in meta.group(1).split(",")]
        if parts and re.match(r"^[a-z]+[0-9]+$", parts[0]) and parts[0] != iface:
            other_if += 1
            continue
    lines += 1
    if meta:
        with_proc += 1
        proc = re.search(r"\bproc ([^:,()\s]+)", meta.group(1))
        process = proc.group(1) if proc else "(none)"
        direction = "out" if "out" in parts else "in" if "in" in parts else "?"
    else:
        process, direction = "(none)", "?"
    ports = re.search(r"\bIP6? \S+?\.(\d+) > \S+?\.(\d+):", line)
    rest = line[ports.end():] if ports else line
    if ports:
        port = int(ports.group(1) if direction == "in" else ports.group(2))
        proto = "tcp" if re.match(r"\s*tcp\b", rest) or "Flags [" in rest else "udp" if re.match(r"\s*UDP\b", rest) else "other"
    else:
        port = 0
        proto = "icmp" if "ICMP" in line else "arp" if "ARP" in line else "other"
    key = (process, proto, port, direction)
    counts[key] = counts.get(key, 0) + 1
    if process == core_name:
        core += 1
    elif process != "(none)":
        outside += 1
rows = [{"process": k[0], "proto": k[1], "port": k[2], "direction": k[3], "packets": v} for k, v in counts.items()]
rows.sort(key=lambda r: -r["packets"])
json.dump({"lines": lines, "linesWithProcess": with_proc, "linesOtherInterfaces": other_if,
           "packetsOfTunnelCore": core, "packetsOfOtherProcesses": outside,
           "otherProcesses": len({r["process"] for r in rows if r["process"] not in (core_name, "(none)")}),
           "rows": rows[:80], "rowsTotal": len(rows)},
          open(sys.argv[2], "w"), indent=1, sort_keys=True)
print(lines)
PY
}

q2() {
  q1_prepare
  local facts="$q1_work/q2.facts" interface help ifarg opts pid t0 lines=0 pf_done=no a_ok b_ok extra="" tunnel=no
  : >"$facts"
  interface="$(q1_interface)"
  if [ -z "$interface" ]; then
    q1_fact "$facts" defaultRoute false
    q1_json "$facts" "$data/q2.json"
    verdict Q2 INCONCLUSIVE "no default route on this runner" data/q2.json; return 0
  fi
  help="$(/usr/sbin/tcpdump -h 2>&1)"
  q1_fact "$facts" tcpdumpHelpHasK "$(printf '%s' "$help" | grep -q -- '-k' && echo true || echo false)"
  q1_fact "$facts" tcpdumpHelpHasQ "$(printf '%s' "$help" | grep -q -- '-Q' && echo true || echo false)"
  q1_fact "$facts" tcpdumpHelpHasPktap "$(printf '%s' "$help" | grep -q -i 'pktap' && echo true || echo false)"
  q1_fact "$facts" tcpdumpHelpHasAppleMd "$(printf '%s' "$help" | grep -q -- '--apple' && echo true || echo false)"
  q1_pktap_detect "$interface"
  q1_fact "$facts" pktapVariant "$q1_pktap_label"

  # a) 120 s of the physical interface by process, while a tunnel (mihomo TUN, as in Q1c) holds
  # the default route: what its core sends is the tunnel itself, every other process went around it.
  if [ "$q1_pktap" != none ]; then
    if q1_core_start; then
      tunnel=yes; q1_fact "$facts" auditTunnel up
    else
      q1_core_stop; q1_fact "$facts" auditTunnel "not up: $q1_reason"
    fi
    ifarg="${q1_pktap%%|*}"; opts="${q1_pktap#*|}"
    # shellcheck disable=SC2086  # the options are split on purpose
    sudo -n /usr/sbin/tcpdump -i "$ifarg" $opts -n -q -l >"$q1_work/q2-audit.txt" 2>/dev/null &
    pid=$!
    q1_cap_pids="$q1_cap_pids $pid"
    t0=$SECONDS
    while [ $(( SECONDS - t0 )) -lt 120 ] && ! out_of_time; do sleep 5; done
    q1_fact "$facts" auditSeconds "$(( SECONDS - t0 ))"
    q1_stop "$pid"; q1_cap_pids=""
    if [ "$tunnel" = yes ]; then
      q1_fact "$facts" auditStillTunnel "$(q1_bool q1_through_tunnel)"
      q1_core_stop
    fi
    lines="$(q2_aggregate "$q1_work/q2-audit.txt" "$q1_work/q2-audit.json" "$interface" mihomo)"
    extra="audit=$q1_work/q2-audit.json"
  fi
  q1_fact "$facts" auditLines "${lines:-0}"

  # b) pf on the fake pair
  if out_of_time; then
    q1_fact "$facts" pf "skipped: time"
  elif q2_pf "$facts"; then
    pf_done=yes
  fi
  q1_json "$facts" "$data/q2.json" "$extra"

  a_ok=no; b_ok=no
  [ "${lines:-0}" -gt 0 ] && a_ok=yes
  if [ "$pf_done" = yes ] && python3 -I - "$data/q2.json" <<'PY'
import json, sys
f = json.load(open(sys.argv[1]))
ok = (f.get("controlLeftA", 0) > 0 and f.get("nodeLeftA", 0) > 0 and f.get("otherLeftA", 1) == 0
      and f.get("routerPortLeftA", 1) == 0 and f.get("anchorsListedLoose") == 2 and f.get("pfSameAsBefore") is True
      and f.get("anchorsEmptyAfter") is True)
sys.exit(0 if ok else 1)
PY
  then b_ok=yes; fi
  a_ok="$a_ok (tunnel: $tunnel)"
  if [ "$pf_done" != yes ] || ! grep -q $'^controlLeftA\t[1-9]' "$facts"; then
    verdict Q2 INCONCLUSIVE "audit by process: $a_ok ($q1_pktap_label); the pf test could not run on a fake pair (feth) or nothing left it without pf" data/q2.json
  elif [ "$b_ok" != yes ] && grep -q $'^mainRulesetHasComApple\tfalse$' "$facts"; then
    verdict Q2 INCONCLUSIVE "audit by process: $a_ok; pf's main ruleset on this runner does not evaluate com.apple/*, so the anchors could not take effect (see q2.json)" data/q2.json
  elif [ "$b_ok" = yes ]; then
    verdict Q2 PASS "audit by process: $a_ok ($q1_pktap_label); on feth the node anchor passes only the node and blocks the rest next to the router anchor, and releasing the token leaves pf as it was" data/q2.json
  else
    verdict Q2 FAIL "audit by process: $a_ok; the anchors on feth did not behave as planned, or pf was not left as it was (see q2.json)" data/q2.json
  fi
}

# --- Q3: DHCP lease files --------------------------------------------------------------------------

q3_dir="/var/db/dhcpclient/leases"

# q3_root_facts OUT  As root: per lease file its name's shape, mode, owner, flags, extended
# attribute names, whether it has an ACL, its plist key names and value types, and which DHCP
# options its PacketData holds. No name, value or address.
q3_root_facts() {
  sudo -n python3 -I - "$q3_dir" >"$1" <<'PY'
import grp, json, os, plistlib, pwd, re, stat, subprocess, sys
folder = sys.argv[1]
def owner(st):
    try: u = pwd.getpwuid(st.st_uid).pw_name
    except KeyError: u = str(st.st_uid)
    try: g = grp.getgrgid(st.st_gid).gr_name
    except KeyError: g = str(st.st_gid)
    return u + ":" + g
FLAGS = {"UF_NODUMP": 0x1, "UF_IMMUTABLE": 0x2, "UF_APPEND": 0x4, "UF_OPAQUE": 0x8, "UF_HIDDEN": 0x8000,
         "SF_ARCHIVED": 0x10000, "SF_IMMUTABLE": 0x20000, "SF_APPEND": 0x40000, "SF_RESTRICTED": 0x80000,
         "SF_NOUNLINK": 0x100000}
def flags(st):
    return [n for n, v in sorted(FLAGS.items()) if getattr(st, "st_flags", 0) & v]
def xattrs(path):
    out = subprocess.run(["/usr/bin/xattr", path], capture_output=True, text=True)
    return sorted(set(out.stdout.split())) if out.returncode == 0 else ["?"]
def acl(path):
    out = subprocess.run(["/bin/ls", "-led", path], capture_output=True, text=True)
    return max(0, len(out.stdout.splitlines()) - 1)
def shape(name):
    m = re.match(r"^[a-z]+[0-9]+", name)
    head = m.group(0) if m else ""
    rest = re.sub(r"[0-9A-Fa-f]{1,2}(:[0-9A-Fa-f]{1,2}){5}", "MAC", name[len(head):])
    rest = re.sub(r"[0-9A-Za-z]", "x", rest.replace("MAC", "\0")).replace("\0", "MAC")
    return head + rest
def options(packet):
    # BOOTP: 236 bytes, the magic cookie, then options (code, length, value)
    codes = []
    if not isinstance(packet, bytes) or len(packet) < 240 or packet[236:240] != b"\x63\x82\x53\x63":
        return None
    i = 240
    while i < len(packet):
        code = packet[i]
        if code == 255: break
        if code == 0: i += 1; continue
        if i + 1 >= len(packet): break
        codes.append(code); i += 2 + packet[i + 1]
    return codes
result = {"folder": None, "files": []}
try:
    st = os.lstat(folder)
    result["folder"] = {"mode": oct(stat.S_IMODE(st.st_mode)), "owner": owner(st), "flags": flags(st),
                        "xattrs": xattrs(folder), "aclEntries": acl(folder)}
    names = sorted(os.listdir(folder))
except OSError as e:
    result["error"] = e.errno; names = []
interesting = ["SSID", "SSIDData", "NetworkID", "RouterHardwareAddress", "RouterIPAddress", "PacketData",
               "IPAddress", "ClientIdentifier", "LeaseStartDate", "LeaseLength", "BSSID", "NetworkName"]
for name in names:
    path = os.path.join(folder, name)
    entry = {"nameShape": shape(name)}
    try:
        st = os.lstat(path)
        entry.update({"mode": oct(stat.S_IMODE(st.st_mode)), "owner": owner(st), "flags": flags(st),
                      "xattrs": xattrs(path), "aclEntries": acl(path), "isFile": stat.S_ISREG(st.st_mode)})
        with open(path, "rb") as handle:
            value = plistlib.load(handle)
        if isinstance(value, dict):
            entry["keys"] = sorted(value)
            entry["types"] = {k: type(v).__name__ for k, v in sorted(value.items())}
            entry["has"] = {k: k in value for k in interesting}
            entry["packetOptions"] = options(value.get("PacketData"))
            entry["packetBytes"] = len(value["PacketData"]) if isinstance(value.get("PacketData"), bytes) else 0
    except Exception as e:
        entry["error"] = type(e).__name__
    result["files"].append(entry)
result["count"] = len(names)
json.dump(result, sys.stdout, indent=1, sort_keys=True)
PY
}

# q3_bundle APP BUNDLE_ID [ENTITLEMENTS]  ZCReadFile as a small app, signed ad hoc.
q3_bundle() {
  local bundle="$1" identifier="$2" entitlements="${3:-}"
  rm -rf "$bundle" && mkdir -p "$bundle/Contents/MacOS" || return 1
  cp "$q1_work/zcreadfile" "$bundle/Contents/MacOS/zcreadfile" || return 1
  python3 "$ZC_ROOT/ci/spike/zonelab.py" infoplist "$bundle/Contents/Info.plist" "$identifier" zcreadfile || return 1
  if [ -n "$entitlements" ]; then
    codesign --force --sign - --timestamp=none --entitlements "$entitlements" "$bundle"
  else
    codesign --force --sign - --timestamp=none "$bundle"
  fi
}

# q3_read plain|sandboxed FILE  One copy started through LaunchServices; its report (booleans and
# error codes only) lands in data/q3-read-WHICH.json.
q3_read() {
  local which="$1" file="$2" bundle identifier out name container waited=0
  case "$which" in
    plain) bundle="$q1_work/ZCReadFile.app"; identifier=org.zcspike.readfile ;;
    *) bundle="$q1_work/ZCReadFileSandboxed.app"; identifier=org.zcspike.readfile.sandboxed ;;
  esac
  out="$data/q3-read-$which.json"
  name="$(basename "$out")"
  container="$HOME/Library/Containers/$identifier/Data/tmp"
  rm -f "$out" "$container/$name"
  # open's messages stay in the work folder: they could name the lease file (a hardware address).
  open -n -g "$bundle" --args --dir "$q3_dir" --file "$file" --out "$out" >>"$q1_work/q3-open.txt" 2>&1 || return 1
  while [ "$waited" -lt 60 ]; do
    [ -s "$out" ] && return 0
    if [ -s "$container/$name" ]; then cp "$container/$name" "$out"; return 0; fi
    sleep 0.5; waited=$(( waited + 1 ))
  done
  pkill -f "$bundle/Contents/MacOS/zcreadfile" 2>/dev/null
  return 1
}

# q3_reads WHICH  true/false/none: whether that copy of the app read the lease file.
q3_reads() {
  python3 -I -c 'import json,sys
try:
    r = json.load(open(sys.argv[1]))
    print("true" if r.get("readOK") else "false")
except Exception:
    print("none")' "$data/q3-read-$1.json"
}

q3() {
  q1_prepare
  local facts="$q1_work/q3.facts" first got=0 count
  : >"$facts"
  q3_root_facts "$q1_work/q3-root.json"
  q1_fact "$facts" rootFactsExit "$?"
  count="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("count", 0))' "$q1_work/q3-root.json" 2>/dev/null || echo 0)"
  first="$(sudo -n /bin/ls -1 "$q3_dir" 2>/dev/null | head -n 1)"
  [ -n "$first" ] && first="$q3_dir/$first"
  q1_fact "$facts" userListsFolder "$(q1_bool ls "$q3_dir")"
  q1_fact "$facts" userListsFolderNonEmpty "$( [ -n "$(ls "$q3_dir" 2>/dev/null)" ] && echo true || echo false)"
  if [ -n "$first" ]; then
    q1_fact "$facts" userReadsFirstFile "$(q1_bool cat "$first")"
    q1_fact "$facts" userTestR "$( [ -r "$first" ] && echo true || echo false)"
    q1_fact "$facts" userPlutilReads "$(q1_bool /usr/bin/plutil -p "$first")"
    q1_fact "$facts" userIpconfigGetpacketNonEmpty "$( [ -n "$(ipconfig getpacket "$(q1_interface)" 2>/dev/null)" ] && echo true || echo false)"
  fi
  if [ -n "$first" ] && xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos15.0" -o "$q1_work/zcreadfile" \
      "$ZC_ROOT/ci/spike/ReadFile.swift" >"$data/q3-build.txt" 2>&1; then
    q3_bundle "$q1_work/ZCReadFile.app" org.zcspike.readfile >>"$data/q3-build.txt" 2>&1
    q3_bundle "$q1_work/ZCReadFileSandboxed.app" org.zcspike.readfile.sandboxed "$ZC_ROOT/packaging/ZCProbe-sandbox.entitlements" >>"$data/q3-build.txt" 2>&1
    q3_read plain "$first" && got=$(( got + 1 ))
    q3_read sandboxed "$first" && got=$(( got + 1 ))
  fi
  q1_fact "$facts" appReports "$got"
  q1_fact "$facts" appReads "$(q3_reads plain)"
  q1_fact "$facts" sandboxedAppReads "$(q3_reads sandboxed)"
  q1_json "$facts" "$data/q3.json" "root=$q1_work/q3-root.json,app=$data/q3-read-plain.json,sandboxedApp=$data/q3-read-sandboxed.json"
  if [ "${count:-0}" -eq 0 ]; then
    verdict Q3 INCONCLUSIVE "no lease file on this runner (folder facts recorded)" data/q3.json
  elif [ "$got" -eq 2 ]; then
    verdict Q3 PASS "lease files: $count; plain user reads one: $(grep $'^userReadsFirstFile\t' "$facts" | cut -f2); app reads one: $(q3_reads plain); sandboxed app reads one: $(q3_reads sandboxed)" data/q3.json
  else
    verdict Q3 INCONCLUSIVE "lease files: $count; a copy of the reading app did not report ($got of 2)" data/q3.json data/q3-build.txt
  fi
}

# --- Q4: router advertisements with RDNSS and DNSSL ------------------------------------------------

q4_server="fd00:5a43::53"
q4_domain="zc-marker.invalid"

# q4_ra IF VARIANT COUNT  As root, COUNT router advertisements written to IF through BPF from
# fe80::5a43:1 (02:5a:43:00:00:01) to ff02::1, one a second, carrying RDNSS and DNSSL. Variant A:
# router lifetime 0, no prefix; B: with prefix fd00:5a43::/64 (L, A); C: router lifetime 600, no
# prefix. BIOCSETIF 0x8020426c and BIOCSHDRCMPLT 0x80044275 [需核实 the ioctl numbers on arm64].
q4_ra() {
  sudo -n python3 -I - "$1" "$2" "$3" "$q4_server" "$q4_domain" <<'PY'
import fcntl, os, socket, struct, sys, time
ifname, variant, count, server, domain = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5]
A6 = socket.AF_INET6
src_mac, dst_mac = bytes.fromhex("025a43000001"), bytes.fromhex("333300000001")
src, dst = socket.inet_pton(A6, "fe80::5a43:1"), socket.inet_pton(A6, "ff02::1")
sll = struct.pack("!BB", 1, 1) + src_mac
rdnss = struct.pack("!BBHI", 25, 3, 0, 600) + socket.inet_pton(A6, server)
name = b"".join(bytes([len(p)]) + p for p in domain.encode().split(b".")) + b"\x00"
body = struct.pack("!BBHI", 31, 0, 0, 600) + name
body += b"\x00" * ((-len(body)) % 8)
dnssl = body[:1] + bytes([len(body) // 8]) + body[2:]
prefix = struct.pack("!BBBBIII", 3, 4, 64, 0xC0, 1800, 900, 0) + socket.inet_pton(A6, "fd00:5a43::")
lifetime = 600 if variant == "C" else 0
msg = struct.pack("!BBHBBHII", 134, 0, 0, 64, 0, lifetime, 0, 0) + sll + rdnss + dnssl + (prefix if variant == "B" else b"")
def checksum(data):
    if len(data) % 2:
        data += b"\x00"
    total = sum(struct.unpack("!%dH" % (len(data) // 2), data))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return (~total) & 0xFFFF
pseudo = src + dst + struct.pack("!I", len(msg)) + b"\x00\x00\x00\x3a"
msg = msg[:2] + struct.pack("!H", checksum(pseudo + msg)) + msg[4:]
frame = dst_mac + src_mac + b"\x86\xdd" + struct.pack("!IHBB", 6 << 28, len(msg), 58, 255) + src + dst + msg
fd = None
for i in range(256):
    try:
        fd = os.open("/dev/bpf%d" % i, os.O_RDWR); break
    except OSError:
        continue
if fd is None:
    print("no-bpf"); sys.exit()
try:
    fcntl.ioctl(fd, 0x8020426C, struct.pack("16s16x", ifname.encode()))
    fcntl.ioctl(fd, 0x80044275, struct.pack("I", 1))
except OSError as e:
    print("ioctl-errno", e.errno); sys.exit()
sent = 0
for _ in range(count):
    try:
        os.write(fd, frame); sent += 1
    except OSError as e:
        print("write-errno", e.errno)
    time.sleep(1)
print("sent", sent)
PY
}

# q4_seen LABEL IF FACTS  Where the marker server and domain can be read, as the runner user
# (booleans; exit codes for ipconfig's subcommands, which may not exist [需核实]).
q4_seen() {
  local label="$1" interface="$2" facts="$3" text key services=0 service_hit=false out rc
  text="$(scutil --dns 2>/dev/null)"
  q1_fact "$facts" "$label.scutilDnsServer" "$(printf '%s' "$text" | grep -q -i -F "$q4_server" && echo true || echo false)"
  q1_fact "$facts" "$label.scutilDnsDomain" "$(printf '%s' "$text" | grep -q -i -F "$q4_domain" && echo true || echo false)"
  text="$(printf 'show State:/Network/Global/DNS\n' | scutil 2>/dev/null)"
  q1_fact "$facts" "$label.globalDnsHasMarker" "$(printf '%s' "$text" | grep -q -i -e "$q4_server" -e "$q4_domain" && echo true || echo false)"
  for key in $(printf 'list State:/Network/Service/[^/]+/DNS\n' | scutil 2>/dev/null | awk '{ print $NF }'); do
    services=$(( services + 1 ))
    printf 'show %s\n' "$key" | scutil 2>/dev/null | grep -q -i -e "$q4_server" -e "$q4_domain" && service_hit=true
  done
  q1_fact "$facts" "$label.serviceDnsEntries" "$services"
  q1_fact "$facts" "$label.serviceDnsHasMarker" "$service_hit"
  text="$(printf 'show State:/Network/Interface/%s/IPv6\n' "$interface" | scutil 2>/dev/null)"
  q1_fact "$facts" "$label.interfaceIPv6HasPrefix" "$(printf '%s' "$text" | grep -q -i 'fd00:5a43:' && echo true || echo false)"
  q1_fact "$facts" "$label.ifconfigHasPrefix" "$(/sbin/ifconfig "$interface" 2>/dev/null | grep -q -i 'fd00:5a43:' && echo true || echo false)"
  for key in getra getv6packet getsummary; do
    out="$(/usr/sbin/ipconfig "$key" "$interface" 2>&1)"; rc=$?
    q1_fact "$facts" "$label.ipconfig-$key.exit" "$rc"
    q1_fact "$facts" "$label.ipconfig-$key.nonEmpty" "$( [ -n "$out" ] && echo true || echo false)"
    q1_fact "$facts" "$label.ipconfig-$key.server" "$(printf '%s' "$out" | grep -q -i -F "$q4_server" && echo true || echo false)"
    q1_fact "$facts" "$label.ipconfig-$key.domain" "$(printf '%s' "$out" | grep -q -i -F "$q4_domain" && echo true || echo false)"
  done
  q1_fact "$facts" "$label.defaultRouterV6" "$(netstat -rn -f inet6 2>/dev/null | awk -v i="$interface" '$1 == "default" && $NF == i' | grep -q . && echo true || echo false)"
}

# q4_any LABEL FACTS  true when any place showed the server or the domain under LABEL.
q4_any() {
  grep -E "^$1\.(scutilDns(Server|Domain)|globalDnsHasMarker|serviceDnsHasMarker|ipconfig-[a-z0-9]+\.(server|domain))"$'\t'"true\$" "$2" >/dev/null \
    && echo true || echo false
}

q4() {
  q1_prepare
  local facts="$q1_work/q4.facts" a b pid waited=0 variant received rtadv any=false
  : >"$facts"
  if ! q1_feth_pair; then
    q1_fact "$facts" fethCreated false
    q1_json "$facts" "$data/q4.json"
    verdict Q4 INCONCLUSIVE "a fake Ethernet pair (feth) could not be made here" data/q4.json
    return 0
  fi
  a="$q1_fa"; b="$q1_fb"
  q1_fact "$facts" fethCreated true
  q1_fact "$facts" fethPeerExit "$q1_rc"
  rtadv="$(sysctl -n net.inet6.ip6.accept_rtadv 2>/dev/null)"
  q1_fact "$facts" acceptRtadvSysctl "${rtadv:-unknown}"
  q1_v6_set="$q1_v6_set $a"
  sudo -n /usr/sbin/ipconfig set "$a" AUTOMATIC-V6 >/dev/null 2>&1
  q1_fact "$facts" automaticV6Exit "$?"
  while ! /sbin/ifconfig "$a" 2>/dev/null | grep -q 'inet6 fe80:' && [ "$waited" -lt 10 ]; do sleep 1; waited=$(( waited + 1 )); done
  q1_fact "$facts" linkLocalAfterSeconds "$waited"
  q1_fact "$facts" linkLocal "$(/sbin/ifconfig "$a" 2>/dev/null | grep -q 'inet6 fe80:' && echo true || echo false)"
  q4_seen before "$a" "$facts"

  sudo -n /usr/sbin/tcpdump -i "$a" -n -w "$q1_work/q4-ra.pcap" 'icmp6 and ip6[40] == 134' >/dev/null 2>&1 & pid=$!
  q1_cap_pids="$q1_cap_pids $pid"
  sleep 2
  for variant in A B C; do
    out_of_time && break
    q1_fact "$facts" "ra$variant.send" "$(q4_ra "$b" "$variant" 3 2>&1 | tr '\n' ' ' | sed 's/ $//')"
    sleep 4
    q4_seen "ra$variant" "$a" "$facts"
    [ "$(q4_any "ra$variant" "$facts")" = true ] && any=true
  done
  # Nothing read anywhere although the advertisements arrived: once more with the global switch on.
  q1_stop "$pid"; q1_cap_pids=""
  received="$(q2_seen "$q1_work/q4-ra.pcap" 'icmp6')"
  q1_fact "$facts" raReceivedOnInterface "${received:-0}"
  if [ "$any" = false ] && [ "${received:-0}" -gt 0 ] && [ "$rtadv" = 0 ] && ! out_of_time; then
    q1_rtadv_before="$rtadv"
    sudo -n /usr/sbin/sysctl -w net.inet6.ip6.accept_rtadv=1 >/dev/null 2>&1
    q1_fact "$facts" acceptRtadvSetExit "$?"
    q1_fact "$facts" "raA-sysctl.send" "$(q4_ra "$b" A 3 2>&1 | tr '\n' ' ' | sed 's/ $//')"
    sleep 4
    q4_seen "raA-sysctl" "$a" "$facts"
    [ "$(q4_any "raA-sysctl" "$facts")" = true ] && any=true
    sudo -n /usr/sbin/sysctl -w "net.inet6.ip6.accept_rtadv=$rtadv" >/dev/null 2>&1
    q1_rtadv_before=""
  fi
  sudo -n /usr/sbin/ipconfig set "$a" NONE-V6 >/dev/null 2>&1
  q1_fact "$facts" noneV6Exit "$?"
  # IPv6 off on the interface (what the IPv6 fix does to a service [需核实 networksetup -setv6off is
  # ipconfig NONE-V6]): is what the last advertisement said gone, and does a new one come back?
  if ! out_of_time; then
    sleep 3
    q4_seen "v6off" "$a" "$facts"
    q1_fact "$facts" "v6off.any" "$(q4_any v6off "$facts")"
    q1_fact "$facts" "v6offAgain.send" "$(q4_ra "$b" C 3 2>&1 | tr '\n' ' ' | sed 's/ $//')"
    sleep 4
    q4_seen "v6offAgain" "$a" "$facts"
    q1_fact "$facts" "v6offAgain.any" "$(q4_any v6offAgain "$facts")"
  fi
  q1_v6_set=""
  q1_feth_destroy "$a" "$b"
  q1_fact "$facts" fethGone "$( /sbin/ifconfig "$a" >/dev/null 2>&1 && echo false || echo true)"
  q1_fact "$facts" markerReadableSomewhere "$any"
  q1_fact "$facts" markerInScutilAfterCleanup "$(scutil --dns 2>/dev/null | grep -q -i -e "$q4_server" -e "$q4_domain" && echo true || echo false)"
  q1_json "$facts" "$data/q4.json"
  if [ "${received:-0}" -eq 0 ]; then
    verdict Q4 INCONCLUSIVE "the advertisements did not arrive on the fake interface (see q4.json)" data/q4.json
  elif [ "$any" = true ]; then
    verdict Q4 PASS "an app can read an advertised DNS server or search domain without any public IPv6 (where: q4.json)" data/q4.json
  else
    verdict Q4 FAIL "advertisements arrived, but neither the server nor the domain was readable anywhere an app looks (q4.json)" data/q4.json
  fi
}
