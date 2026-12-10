# shellcheck shell=bash disable=SC2154,SC2024
# The local-network fixes of 0.4.5 (workstream B) on the hosted Mac of ci/z3.sh (sourced after z3's
# helpers; each z3_lan_* is one of its checks). They run right after the fixes check, before the
# run's VPN: the default route leaves by the physical interface then, which is the one the fixes
# are about. The runners have Ethernet and no Wi‑Fi.
#
#   hide wifi     ipconfigVerboseOff also sets ipconfig's HideWiFiInfo: on with the fix, as it was
#                 with the fix off, and as it was after the uninstaller
#   new fixes     after an update from 0.4.4 ($released set by ci/z3.sh): the update keeps 0.4.4's
#                 choice, so none of the new fixes is wanted and the Overview offers them
#                 (overview.todo.newFixes); the two the offer turns on (router block, neutral time
#                 server) are then turned on with admin set-fixes before they are measured
#   time server   a regional network time server becomes Apple's neutral one while the fix is
#                 wanted (a fresh install wants it); with the fix off the file comes back byte for
#                 byte, a second, regional server line included (systemsetup would keep only one
#                 line: 0.4.5 spike P4); after the uninstaller /etc/ntp.conf is as before install
#   router block  a fresh install (an updated Mac once it is turned on) blocks NAT-PMP, PCP and
#                 SSDP to the router (pf anchor com.apple/250.ZoneCloak): tcpdump on the physical
#                 interface sees none of the datagrams sent with it on, all of them with it off;
#                 off, the anchor is empty and pf's reference is released; the helper's NAT-PMP
#                 answer is in its status
#   lease pin     the kept lease (opt-in): the service set up by hand with DHCP's values, its
#                 DHCP state without options, ipconfig without the network's DNS, the Mac
#                 online; a renewal forced with admin renew-lease pins it again; a helper that
#                 stops puts it back; off, DHCP is back with the DNS as it was
#
# What is recorded is labels, counts and booleans: never an address, a service's name, a domain or
# a hardware address (the captures are counted and removed).

lan_anchor="com.apple/250.ZoneCloak"
lan_control_plist="/Library/Preferences/SystemConfiguration/com.apple.IPConfiguration.control.plist"
# The runner's /etc/ntp.conf before ZoneCloak was installed (this file is sourced before the
# install check): the uninstaller must leave it byte for byte (put back by lan_clean_up otherwise).
lan_ntp_file="/etc/ntp.conf"
lan_ntp_install_copy="$(mktemp -t zc-ntp)"
cp "$lan_ntp_file" "$lan_ntp_install_copy" 2>/dev/null || : > "$lan_ntp_install_copy"
lan_ntp_install_sum="$(shasum -a 256 "$lan_ntp_install_copy" | cut -d' ' -f1)"
# ipconfig's HideWiFiInfo as it reads with the fix off: what the uninstaller must leave.
lan_hide_off=""
lan_hide_read=""
# The service the lease check may have left set up by hand (put back to DHCP by lan_clean_up).
lan_lease_service=""

# lan_wait SECONDS VALUE COMMAND...  Until COMMAND prints VALUE.
lan_wait() {
  local limit="$1" want="$2" deadline
  shift 2
  deadline=$((SECONDS + limit))
  while [ "$SECONDS" -lt "$deadline" ]; do
    [ "$("$@")" = "$want" ] && return 0
    sleep 1
  done
  return 1
}

# lan_fixes_with FILE FIX / lan_fixes_without FILE FIX  The fixes wanted in the status in FILE, with
# or without FIX, once each, as admin set-fixes takes them.
lan_fixes_with() { { wanted_fixes "$1" | tr ' ' '\n'; echo "$2"; } | grep -v '^$' | sort -u | tr '\n' ' '; }
lan_fixes_without() { wanted_fixes "$1" | tr ' ' '\n' | grep -v -x -e "$2" -e '' | sort -u | tr '\n' ' '; }

# lan_new_fixes_on NAME  After an update from $released (0.4.4) only, before a check measures one
# of the new fixes. The first call checks the updated Mac's rule: the helper kept 0.4.4's choice,
# so it wants none of the new fixes, and the agent's Overview offers them (overview.todo.newFixes,
# "New privacy fixes are available"). Every call then turns on, with admin set-fixes, the two the
# offer's one click turns on (the router block and the neutral time server; never the opt-in lease
# pin), keeping every fix wanted so far.
lan_offer_looked=""
lan_new_fixes_on() {
  local bad=0 file="$data/z3-status-lan-update-$1.json" offered=false fixes
  helper_status "$file" || { echo "the helper did not answer admin status"; return 1; }
  if [ -z "$lan_offer_looked" ]; then
    lan_offer_looked=1
    status_says "$file" "not ({'routerAddressQueriesBlocked', 'neutralTimeServer', 'localNetworkDetailsHidden'} & set(s.get('fixes', {})))" \
      || { echo "after the update from $released the helper wants a new fix by itself"; bad=1; }
    if dump_says lan-offer 'New privacy fixes are available' 60; then
      offered=true
    else
      echo "after the update from $released the Overview does not offer the new fixes"; bad=1
    fi
    z3_fact lanUpdate "from=$released" "offered:=$offered"
  fi
  fixes="$({ wanted_fixes "$file" | tr ' ' '\n'; echo routerAddressQueriesBlocked; echo neutralTimeServer; } | grep -v '^$' | sort -u | tr '\n' ' ')"
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $fixes || { echo "the new fixes could not be turned on"; return 1; }
  [ "$bad" -eq 0 ]
}

# lan_router  The default route's gateway (the physical router, before the VPN).
lan_router() { route -n get default 2>/dev/null | awk '$1 == "gateway:" { print $2; exit }'; }

# lan_service_id DEVICE  The ID of the network service whose IPv4 state is on DEVICE.
lan_service_id() {
  local key
  for key in $(printf 'list State:/Network/Service/[^/]+/IPv4\n' | scutil 2>/dev/null | awk '{ print $4 }'); do
    if printf 'show %s\n' "$key" | scutil 2>/dev/null | grep -q -E "InterfaceName : $1\$"; then
      printf '%s\n' "$key" | awk -F/ '{ print $4 }'
      return 0
    fi
  done
  return 1
}

# lan_dhcp_options ID  How many DHCP options the service's state holds (0 when it has none).
lan_dhcp_options() { printf 'show State:/Network/Service/%s/DHCP\n' "$1" | scutil 2>/dev/null | grep -c 'Option_' || true; }

lan_has_options() { if [ "$(lan_dhcp_options "$1")" -gt 0 ]; then echo yes; else echo no; fi; }

# lan_method SERVICE  "DHCP Configuration" or "Manual Configuration".
lan_method() { networksetup -getinfo "$1" 2>/dev/null | head -n 1; }

# lan_online  Whether a page out on the Internet answers.
lan_online() {
  [ "$(curl -s -m 15 -o /dev/null -w '%{http_code}' https://www.apple.com/library/test/success.html 2>/dev/null)" = 200 ]
}

lan_hide_value() { sudo -n /usr/libexec/PlistBuddy -c 'Print :HideWiFiInfo' "$lan_control_plist" 2>/dev/null || echo absent; }
lan_time_server() { sudo -n systemsetup -getnetworktimeserver 2>/dev/null | sed -n 's/^Network Time Server: //p'; }
# lan_ntp_sum  The checksum of /etc/ntp.conf; lan_ntp_servers its server names, one line.
lan_ntp_sum() { shasum -a 256 "$lan_ntp_file" 2>/dev/null | cut -d' ' -f1; }
lan_ntp_servers() { awk '$1 == "server" || $1 == "pool" { printf "%s ", $2 }' "$lan_ntp_file" 2>/dev/null; }
lan_anchor_rules() { sudo -n pfctl -a "$lan_anchor" -s rules 2>/dev/null | grep -c 'block' || true; }
lan_references() { sudo -n pfctl -s References 2>/dev/null | grep -c -E '^[[:space:]]*[0-9]+[[:space:]]' || true; }

# lan_log_names_none VALUE...  Whether no line of the helper's about these fixes holds one of VALUEs.
lan_log_names_none() {
  local value
  for value in "$@"; do
    [ -n "$value" ] || continue
    if helper_log | grep -e 'lease-pin' -e 'router-block' | grep -q -F -e "$value"; then return 1; fi
  done
  return 0
}

# lan_capture DEVICE ROUTER NAME  Sends NAT-PMP, PCP and SSDP datagrams out of DEVICE (bound to it)
# while tcpdump watches it; prints how many of each it saw: "natpmp pcp ssdp". The capture holds
# this runner's addresses: it is counted and removed.
lan_capture() {
  local device="$1" router="$2" capture="$work/lan-capture-$3.txt" pid natpmp pcp ssdp
  : >"$capture"
  sudo -n tcpdump -i "$device" -n -l -s 128 'udp and (dst port 5350 or dst port 5351 or dst port 1900)' >"$capture" 2>/dev/null &
  pid=$!
  sleep 2
  python3 - "$device" "$router" <<'PY' >/dev/null 2>&1
import socket, sys
device, router = sys.argv[1], sys.argv[2]
index = socket.if_nametoindex(device)
search = b'M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: "ssdp:discover"\r\nMX: 1\r\nST: ssdp:all\r\n\r\n'
for _ in range(3):
    # SSDP both ways: the multicast search does not leave a runner (no multicast route; spike P1),
    # the same search sent to the router does, and the block's rule is by port either way.
    for host, port, payload in ((router, 5351, b"\x00\x00"), (router, 5350, b"\x02\x01" + b"\x00" * 58),
                                ("239.255.255.250", 1900, search), (router, 1900, search)):
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.setsockopt(socket.IPPROTO_IP, 25, index)  # IP_BOUND_IF
            s.sendto(payload, (host, port))
        except OSError:
            pass
        finally:
            s.close()
PY
  sleep 2
  sudo -n kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  natpmp="$(grep -c -E '\.5351: ' "$capture" || true)"
  pcp="$(grep -c -E '\.5350: ' "$capture" || true)"
  ssdp="$(grep -c -E '\.1900: ' "$capture" || true)"
  rm -f "$capture"
  echo "${natpmp:-0} ${pcp:-0} ${ssdp:-0}"
}

# ipconfigVerboseOff (0.3) also sets HideWiFiInfo (0.4.5): on with the fix (a fresh install wants
# it), as it was with the fix off, on again with it.
z3_lan_hide_wifi() {
  local bad=0 with without
  helper_status "$data/z3-status-lan-hide-0.json" || { echo "the helper did not answer admin status"; return 1; }
  with="$(lan_fixes_with "$data/z3-status-lan-hide-0.json" ipconfigVerboseOff)"
  without="$(lan_fixes_without "$data/z3-status-lan-hide-0.json" ipconfigVerboseOff)"
  lan_wait 60 true lan_hide_value || { echo "HideWiFiInfo is not on with ipconfigVerboseOff wanted ($(lan_hide_value))"; bad=1; }
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $without || { echo "the fixes could not be chosen"; return 1; }
  sleep 5
  lan_hide_off="$(lan_hide_value)"
  lan_hide_read=1
  [ "$lan_hide_off" != true ] || { echo "HideWiFiInfo stayed on with ipconfigVerboseOff off"; bad=1; }
  # shellcheck disable=SC2086
  set_fixes $with || { echo "the fixes could not be chosen again"; return 1; }
  lan_wait 60 true lan_hide_value || { echo "HideWiFiInfo is not on again with the fix ($(lan_hide_value))"; bad=1; }
  z3_fact lanHideWiFi "on:=$([ "$bad" -eq 0 ] && echo true || echo false)" "offValue=$lan_hide_off"
  [ "$bad" -eq 0 ]
}

# The neutral time server: a fresh install wants it (an updated Mac turns it on first:
# lan_new_fixes_on); a file whose second server is regional, set
# while it is wanted, becomes one line naming Apple's neutral server; with the fix off the file is
# back byte for byte (three-way: the setting still held the fix's value); the file as the check
# found it is put back with the fix off, and the fix wanted again leaves a file that names no
# region as it is.
z3_lan_time_server() {
  local bad=0 with without kept=true start regional regional_sum
  start="$(mktemp -t zc-ntp-start)"
  sudo -n cat "$lan_ntp_file" > "$start" 2>/dev/null || { echo "the time servers' file could not be read"; return 1; }
  if [ -n "$released" ]; then
    lan_new_fixes_on time || bad=1
  fi
  helper_status "$data/z3-status-lan-time-0.json" || { echo "the helper did not answer admin status"; return 1; }
  if [ -z "$released" ]; then
    status_says "$data/z3-status-lan-time-0.json" "s.get('fixes', {}).get('neutralTimeServer') in ('applied', 'pending')" \
      || { echo "a fresh install does not want the neutral time server"; bad=1; }
  fi
  with="$(lan_fixes_with "$data/z3-status-lan-time-0.json" neutralTimeServer)"
  without="$(lan_fixes_without "$data/z3-status-lan-time-0.json" neutralTimeServer)"
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $without || { echo "the fixes could not be chosen"; bad=1; }
  regional="$(mktemp -t zc-ntp-regional)"
  printf 'server time.apple.com\nserver time.asia.apple.com iburst\n# a line of the runner\n' > "$regional"
  regional_sum="$(shasum -a 256 "$regional" | cut -d' ' -f1)"
  sudo -n cp "$regional" "$lan_ntp_file" || { echo "a regional file could not be set"; return 1; }
  # shellcheck disable=SC2086
  set_fixes $with || { echo "the fixes could not be chosen"; bad=1; }
  lan_wait 60 "time.apple.com " lan_ntp_servers || { echo "the file with a regional second server was not made the neutral one"; bad=1; }
  # shellcheck disable=SC2086
  set_fixes $without || { echo "the fixes could not be chosen"; bad=1; }
  lan_wait 60 "$regional_sum" lan_ntp_sum || { echo "the file was not put back byte for byte with the fix off"; bad=1; }
  sudo -n cp "$start" "$lan_ntp_file" || bad=1
  # shellcheck disable=SC2086
  set_fixes $with || bad=1
  sleep 5
  # A file that names no region: the fix wanted again leaves it as it is.
  if awk '$1 == "server" || $1 == "pool" { print $2 }' "$start" | grep -q -E '(^|\.)(asia|euro|[a-z][a-z])\.(pool\.ntp\.org|apple\.com)$'; then
    kept=regional
  elif [ "$(lan_ntp_sum)" != "$(shasum -a 256 "$start" | cut -d' ' -f1)" ]; then
    kept=false
  fi
  rm -f "$start" "$regional"
  z3_fact lanTimeServer "ok:=$([ "$bad" -eq 0 ] && echo true || echo false)" "runnerFileKept=$kept"
  [ "$bad" -eq 0 ]
}

# The router block: on with a fresh install (an updated Mac turns it on first: lan_new_fixes_on),
# off and on again by admin set-fixes, measured with tcpdump on the physical interface; the
# helper's NAT-PMP answer in its status.
z3_lan_router_block() {
  local bad=0 device router with without seen refs_off refs_on kind="a fresh install's"
  device="$(physical_interface)"
  router="$(lan_router)"
  [ -n "$device" ] && [ -n "$router" ] || { echo "no physical interface or router"; return 1; }
  if [ -n "$released" ]; then
    kind="after the update from $released, the turned-on"
    lan_new_fixes_on router || bad=1
  fi
  wait_status "s.get('fixes', {}).get('routerAddressQueriesBlocked') == 'applied'" 60 lan-router-on \
    || { echo "$kind router block is not in effect"; bad=1; }
  [ "$(lan_anchor_rules)" -gt 0 ] || { echo "the anchor holds no rule"; bad=1; }
  seen="$(lan_capture "$device" "$router" on)"
  z3_fact lanRouterBlock "phase=on" "seen=$seen"
  [ "$seen" = "0 0 0" ] || { echo "datagrams left with the block on (NAT-PMP, PCP, SSDP): $seen"; bad=1; }
  with="$(lan_fixes_with "$data/z3-status-lan-router-on.json" routerAddressQueriesBlocked)"
  without="$(lan_fixes_without "$data/z3-status-lan-router-on.json" routerAddressQueriesBlocked)"
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $without || { echo "the fixes could not be chosen"; return 1; }
  lan_wait 30 0 lan_anchor_rules || { echo "the anchor still holds rules with the block off"; bad=1; }
  wait_status "'routerAddressQueriesBlocked' not in s.get('fixes', {}) and isinstance(s.get('routerAnswers'), bool)" 60 lan-router-off \
    || { echo "the block is still reported, or the router was not asked"; bad=1; }
  refs_off="$(lan_references)"
  seen="$(lan_capture "$device" "$router" off)"
  z3_fact lanRouterBlock "phase=off" "seen=$seen" "references:=${refs_off:-0}" \
    "routerAnswers=$(status_value "$data/z3-status-lan-router-off.json" routerAnswers)"
  case "$seen" in
    "0 "* | *" 0 "* | *" 0") echo "not checkable: tcpdump did not see every kind with the block off: $seen"; bad=1 ;;
  esac
  # shellcheck disable=SC2086
  set_fixes $with || { echo "the fixes could not be chosen again"; return 1; }
  wait_status "s.get('fixes', {}).get('routerAddressQueriesBlocked') == 'applied'" 60 lan-router-again || bad=1
  refs_on="$(lan_references)"
  [ "${refs_on:-0}" -gt "${refs_off:-0}" ] || { echo "pf holds no reference of the helper's with the block on"; bad=1; }
  seen="$(lan_capture "$device" "$router" again)"
  z3_fact lanRouterBlock "phase=again" "seen=$seen" "references:=${refs_on:-0}"
  [ "$seen" = "0 0 0" ] || { echo "datagrams left with the block on again: $seen"; bad=1; }
  lan_log_names_none "$router" || { echo "the helper's log names the router's address"; bad=1; }
  [ "$bad" -eq 0 ]
}

# The kept lease (opt-in): pinned, renewed by force, put back by a stopping helper, and off.
z3_lan_lease_pin() {
  local bad=0 service device id router dns_before with without pins renewals stops old_pid written
  service="$(primary_service)"
  device="$(physical_interface)"
  router="$(lan_router)"
  id="$(lan_service_id "$device")"
  [ -n "$service" ] && [ -n "$device" ] && [ -n "$id" ] || { echo "no network service for the physical interface"; return 1; }
  [ "$(lan_method "$service")" = "DHCP Configuration" ] || { echo "not checkable: the service is not set up by DHCP"; return 1; }
  [ "$(lan_dhcp_options "$id")" -gt 0 ] || { echo "not checkable: DHCP gave no option"; return 1; }
  dns_before="$(dns_of "$service")"
  helper_status "$data/z3-status-lan-lease-0.json" || { echo "the helper did not answer admin status"; return 1; }
  status_says "$data/z3-status-lan-lease-0.json" "'localNetworkDetailsHidden' not in s.get('fixes', {})" \
    || { echo "the opt-in fix is reported before anyone wanted it"; bad=1; }
  with="$(lan_fixes_with "$data/z3-status-lan-lease-0.json" localNetworkDetailsHidden)"
  without="$(lan_fixes_without "$data/z3-status-lan-lease-0.json" localNetworkDetailsHidden)"
  lan_lease_service="$service"
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $with || { echo "the fixes could not be chosen"; return 1; }
  wait_status "s.get('fixes', {}).get('localNetworkDetailsHidden') == 'applied'" 90 lan-lease-on || bad=1
  [ "$(lan_method "$service")" = "Manual Configuration" ] || { echo "the service is not set up by hand"; bad=1; }
  [ "$(lan_dhcp_options "$id")" -eq 0 ] || { echo "the service's DHCP state still holds options"; bad=1; }
  [ -z "$(ipconfig getoption "$device" domain_name_server 2>/dev/null)" ] || { echo "ipconfig still gives the network's DNS"; bad=1; }
  lan_online || { echo "offline with the lease kept"; bad=1; }
  written=true
  case "$(dns_of "$service")" in *"aren't any"*) written=false ;; esac
  z3_fact lanLeasePin "phase=on" "dnsWritten:=$written"
  # A renewal brought forward: back to DHCP, then pinned again.
  pins="$(helper_log_count 'lease-pin: pin')"
  renewals="$(helper_log_count 'lease-pin: renew')"
  sudo -n "$helper" admin renew-lease >/dev/null || { echo "admin renew-lease failed"; bad=1; }
  wait_log_count 'lease-pin: renew' "$renewals" 30 || { echo "no renewal was started"; bad=1; }
  wait_log_count 'lease-pin: pin' "$pins" 60 || { echo "the lease was not kept again after the renewal"; bad=1; }
  wait_status "s.get('fixes', {}).get('localNetworkDetailsHidden') == 'applied'" 60 lan-lease-renewed || bad=1
  lan_wait 30 "Manual Configuration" lan_method "$service" || { echo "the service is not set up by hand after the renewal"; bad=1; }
  lan_online || { echo "offline after the renewal"; bad=1; }
  # A helper that stops (launchd's SIGTERM) gives the service back to DHCP; the next one keeps it again.
  stops="$(helper_log_count 'lease-pin: restore (helperStopping)')"
  old_pid="$(helper_pid)"
  sudo -n launchctl kill SIGTERM "system/$label" >/dev/null 2>&1 || bad=1
  wait_new_helper "$old_pid" 60 || { echo "the helper did not run again"; bad=1; }
  wait_log_count 'lease-pin: restore (helperStopping)' "$stops" 10 || { echo "the stopping helper did not give the lease back"; bad=1; }
  wait_status "s.get('fixes', {}).get('localNetworkDetailsHidden') == 'applied'" 90 lan-lease-restarted || bad=1
  # Off: DHCP back, with the DNS as it was.
  # shellcheck disable=SC2086
  set_fixes $without || { echo "the fixes could not be chosen"; bad=1; }
  lan_wait 30 "DHCP Configuration" lan_method "$service" || { echo "DHCP is not back with the fix off"; bad=1; }
  [ "$(dns_of "$service")" = "$dns_before" ] || { echo "the service's DNS is not as it was"; bad=1; }
  lan_wait 30 yes lan_has_options "$id" || { echo "DHCP gave no lease after the fix was turned off"; bad=1; }
  lan_online || { echo "offline with the fix off"; bad=1; }
  [ "$(lan_method "$service")" != "DHCP Configuration" ] || lan_lease_service=""
  lan_log_names_none "$router" "$service" || { echo "the helper's log names the router or the service"; bad=1; }
  z3_fact lanLeasePin "phase=off" "ok:=$([ "$bad" -eq 0 ] && echo true || echo false)"
  [ "$bad" -eq 0 ]
}

# lan_left_after_uninstall  Nothing of the local-network fixes left: the anchor empty, no service
# set up by hand by the lease check, HideWiFiInfo as it read with the fix off.
lan_left_after_uninstall() {
  local bad=0
  [ "$(lan_anchor_rules)" -eq 0 ] || { echo "left: rules in the pf anchor"; bad=1; }
  if [ -n "$lan_lease_service" ] && [ "$(lan_method "$lan_lease_service")" != "DHCP Configuration" ]; then
    echo "left: the service set up by hand"; bad=1
  fi
  if [ -n "$lan_hide_read" ] && [ "$(lan_hide_value)" != "$lan_hide_off" ]; then echo "left: HideWiFiInfo changed"; bad=1; fi
  [ "$(lan_ntp_sum)" = "$lan_ntp_install_sum" ] || { echo "left: /etc/ntp.conf differs from before the install"; bad=1; }
  [ "$bad" -eq 0 ]
}

# lan_clean_up  On every exit, after the helper is gone: the service back to DHCP, /etc/ntp.conf as
# the runner had it before the install, the anchor empty.
lan_clean_up() {
  if [ -n "$lan_lease_service" ] && [ "$(lan_method "$lan_lease_service")" != "DHCP Configuration" ]; then
    sudo -n networksetup -setdhcp "$lan_lease_service" >/dev/null 2>&1
  fi
  lan_lease_service=""
  if [ "$(lan_ntp_sum)" != "$lan_ntp_install_sum" ]; then
    sudo -n cp "$lan_ntp_install_copy" "$lan_ntp_file" >/dev/null 2>&1
  fi
  sudo -n pfctl -a "$lan_anchor" -F all >/dev/null 2>&1
  return 0
}
