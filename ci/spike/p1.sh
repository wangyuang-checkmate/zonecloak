# shellcheck shell=bash disable=SC2154,SC2024,SC2012,SC2143  # redirects are the runner user's files on purpose
# Experiments for 0.4.5. Sourced by ci/spike.sh, which provides $data, $ZC_RESULTS, $ZC_ROOT,
# verdict and log. Only booleans, counts, flags and Apple's own server names are published: no
# address, domain or hardware address of the runner.
#
# P1  pf: does an anchor under com.apple/ take effect with the stock /etc/pf.conf, does it stop
#     NAT-PMP/PCP (UDP 5350, 5351) and SSDP (UDP 1900) from leaving the physical interface, what
#     does `dns-sd -X` (DNSServiceNATPortMappingCreate) say before and after, and does releasing
#     the enable token leave pf as it was.
# P2  The DHCP domain: with Setup: DomainName and SearchDomains written through SCPreferences on
#     the primary service, does the DHCP domain leave `scutil --dns` and the global DNS, and does
#     DHCP's own record (ipconfig getoption) keep it.
# P3  com.apple.IPConfiguration.control.plist: HideWiFiInfo written and read back through
#     SCPreferences, put back after.
# P4  The network time server: how systemsetup reads and writes it, where it is kept, whether a
#     plain user can read it.
# P5  Saved Wi-Fi networks and the Wi-Fi hardware address: what networksetup answers to a plain
#     user and to root on a Mac without Wi-Fi.
# P6  The flags of countryd's cache and of the eligibility files (SIP's "restricted").

p1_work=""
p1_token=""
p1_anchor="com.apple/250.ZoneCloak"

p1_cleanup() {
  sudo -n /sbin/pfctl -a "$p1_anchor" -F all >/dev/null 2>&1 || true
  [ -n "$p1_token" ] && sudo -n /sbin/pfctl -X "$p1_token" >/dev/null 2>&1
  p1_token=""
  [ -n "$p1_work" ] && rm -rf "$p1_work"
  return 0
}

p1_prepare() {
  [ -n "$p1_work" ] && return 0
  p1_work="$(mktemp -d /tmp/zc-p1.XXXXXX)"
  xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos15.0" -o "$p1_work/zcprefs" \
    "$ZC_ROOT/ci/spike/Prefs.swift" >"$data/p-build.txt" 2>&1
}

p1_interface() { route -n get default 2>/dev/null | awk '$1 == "interface:" { print $2; exit }'; }
p1_gateway() { route -n get default 2>/dev/null | awk '$1 == "gateway:" { print $2; exit }'; }

# p1_send GATEWAY  One NAT-PMP external-address request, one PCP-sized datagram, one SSDP search
# to the multicast group and one to the gateway.
p1_send() {
  python3 -I - "$1" <<'PY'
import socket, sys
gw = sys.argv[1]
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 2)
search = b"M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: ssdp:all\r\n\r\n"
for target, payload in (((gw, 5351), b"\x00\x00"), ((gw, 5350), b"\x00\x00"),
                        (("239.255.255.250", 1900), search), ((gw, 1900), search)):
    try:
        s.sendto(payload, target)
        print("sent", target[1])
    except OSError as e:
        print("refused", target[1], e.errno)
PY
}

# p1_capture NAME INTERFACE GATEWAY  Sends the datagrams while tcpdump watches the interface;
# prints how many of them left it.
p1_capture() {
  local name="$1" interface="$2" gateway="$3" pid count
  sudo -n /usr/sbin/tcpdump -i "$interface" -n -w "$p1_work/$name.pcap" \
    'udp and (dst port 5350 or dst port 5351 or dst port 1900)' >/dev/null 2>&1 &
  pid=$!
  sleep 2
  p1_send "$gateway" >"$p1_work/$name-send.txt" 2>&1
  sleep 2
  sudo -n kill "$pid" >/dev/null 2>&1; wait "$pid" 2>/dev/null
  count="$(sudo -n /usr/sbin/tcpdump -n -r "$p1_work/$name.pcap" 2>/dev/null | wc -l | tr -d ' ')"
  sed 's/[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*/A.B.C.D/g' "$p1_work/$name-send.txt" >"$data/p1-$name-send.txt"
  echo "${count:-0}"
}

# p1_portmap NAME  What `dns-sd -X udp 0 0 0` prints in 8 s, addresses blanked: the asking for
# the public address an app can do through mDNSResponder.
p1_portmap() {
  local pid
  /usr/bin/dns-sd -X udp 0 0 0 >"$p1_work/$1-portmap.txt" 2>&1 &
  pid=$!
  sleep 8
  kill "$pid" >/dev/null 2>&1; wait "$pid" 2>/dev/null
  sed -E 's/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/A.B.C.D/g' "$p1_work/$1-portmap.txt" >"$data/p1-$1-portmap.txt"
  if grep -E '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' "$p1_work/$1-portmap.txt" | grep -v -E '(^|[^0-9])0\.0\.0\.0([^0-9]|$)' | grep -q -i -E 'add|external'; then
    echo answered
  else
    echo none
  fi
}

p1() {
  p1_prepare
  local interface gateway before after info_before info_after token_line hook anchor_rules map_before map_after
  interface="$(p1_interface)"; gateway="$(p1_gateway)"
  if [ -z "$interface" ] || [ -z "$gateway" ]; then
    verdict P1 INCONCLUSIVE "no default route with a gateway on this runner"
    return 0
  fi
  info_before="$(sudo -n /sbin/pfctl -s info 2>/dev/null | awk 'NR == 1 { print $1, $2 }')"
  sudo -n /sbin/pfctl -s rules >"$p1_work/rules-main.txt" 2>&1
  sudo -n /sbin/pfctl -s Anchors >"$p1_work/anchors.txt" 2>&1
  if grep -q 'anchor "com.apple/\*"' "$p1_work/rules-main.txt"; then hook=yes; else hook=no; fi
  map_before="$(p1_portmap before)"
  before="$(p1_capture before "$interface" "$gateway")"

  token_line="$(sudo -n /sbin/pfctl -E 2>&1 | grep -i token)"
  p1_token="$(printf '%s\n' "$token_line" | awk '{ print $NF }')"
  printf 'block drop out quick proto udp from any to any port { 1900 5350 5351 }\n' \
    | sudo -n /sbin/pfctl -a "$p1_anchor" -f - >"$data/p1-load.txt" 2>&1
  anchor_rules="$(sudo -n /sbin/pfctl -a "$p1_anchor" -s rules 2>/dev/null | wc -l | tr -d ' ')"
  sudo -n /sbin/pfctl -s References >"$data/p1-references.txt" 2>&1
  after="$(p1_capture after "$interface" "$gateway")"
  map_after="$(p1_portmap after)"

  sudo -n /sbin/pfctl -a "$p1_anchor" -F all >/dev/null 2>&1
  sudo -n /sbin/pfctl -X "$p1_token" >"$data/p1-release.txt" 2>&1
  p1_token=""
  info_after="$(sudo -n /sbin/pfctl -s info 2>/dev/null | awk 'NR == 1 { print $1, $2 }')"
  {
    echo "pf before: $info_before"
    echo "pf after release: $info_after"
    echo "main ruleset has anchor \"com.apple/*\": $hook"
    echo "token line shape: $(printf '%s' "$token_line" | sed -E 's/[0-9]+/N/g')"
    echo "rules in $p1_anchor: $anchor_rules"
    echo "datagrams that left $interface without the anchor: $before (of 4)"
    echo "datagrams that left $interface with the anchor: $after (of 4)"
    echo "dns-sd -X external address before: $map_before; with the anchor: $map_after"
    echo "== anchors"; cat "$p1_work/anchors.txt"
    echo "== main ruleset"; cat "$p1_work/rules-main.txt"
  } >"$data/p1-pf.txt"
  if [ "${before:-0}" -gt 0 ] && [ "${after:-1}" -eq 0 ] && [ "$info_before" = "$info_after" ]; then
    verdict P1 PASS "an anchor under com.apple/ stops NAT-PMP, PCP and SSDP on the physical interface; releasing the token leaves pf as it was" data/p1-pf.txt data/p1-references.txt
  else
    verdict P1 FAIL "the anchor did not stop the datagrams, or pf was not left as it was (see p1-pf.txt)" data/p1-pf.txt data/p1-load.txt data/p1-references.txt
  fi
}

# p2_dns_view  Booleans of what scutil --dns and the global DNS say about DOMAIN and home.arpa.
p2_dns_view() {
  local domain="$1" dns global
  dns="$(scutil --dns 2>/dev/null)"
  global="$(printf 'show State:/Network/Global/DNS\n' | scutil 2>/dev/null)"
  printf 'scutil --dns names the DHCP domain: %s\n' "$( [ -n "$domain" ] && printf '%s' "$dns" | grep -q -F "$domain" && echo yes || echo no)"
  printf 'scutil --dns names home.arpa: %s\n' "$(printf '%s' "$dns" | grep -q 'home\.arpa' && echo yes || echo no)"
  printf 'global DNS names the DHCP domain: %s\n' "$( [ -n "$domain" ] && printf '%s' "$global" | grep -q -F "$domain" && echo yes || echo no)"
  printf 'global DNS names home.arpa: %s\n' "$(printf '%s' "$global" | grep -q 'home\.arpa' && echo yes || echo no)"
  printf 'ipconfig getoption still gives the DHCP domain: %s\n' "$( [ -n "$domain" ] && [ "$(ipconfig getoption "$2" domain_name 2>/dev/null)" = "$domain" ] && echo yes || echo no)"
}

p2() {
  p1_prepare
  local interface service domain search_before
  interface="$(p1_interface)"
  service="$(printf 'show State:/Network/Global/IPv4\n' | scutil 2>/dev/null | awk '$1 == "PrimaryService" { print $3 }')"
  domain="$(ipconfig getoption "$interface" domain_name 2>/dev/null)"
  if [ -z "$service" ] || [ ! -x "$p1_work/zcprefs" ]; then
    verdict P2 INCONCLUSIVE "no primary service, or the prefs tool was not built" data/p-build.txt
    return 0
  fi
  search_before="$(ipconfig getoption "$interface" domain_search 2>/dev/null | wc -c | tr -d ' ')"
  {
    echo "DHCP gave a domain (option 15): $( [ -n "$domain" ] && echo yes || echo no)"
    echo "DHCP gave a search list (option 119): $( [ "${search_before:-0}" -gt 1 ] && echo yes || echo no)"
    echo "== Setup DNS before (keys only)"; "$p1_work/zcprefs" dns-show "$service" | grep '^keys='
    echo "== before"; p2_dns_view "$domain" "$interface"
    echo "== dns-set home.arpa: $(sudo -n "$p1_work/zcprefs" dns-set "$service" home.arpa 2>&1 && echo ok)"
    sleep 3
    echo "== with the fix"; p2_dns_view "$domain" "$interface"
    echo "== dns-clear: $(sudo -n "$p1_work/zcprefs" dns-clear "$service" 2>&1 && echo ok)"
    sleep 3
    echo "== Setup DNS after (keys only)"; "$p1_work/zcprefs" dns-show "$service" | grep '^keys='
    echo "== after"; p2_dns_view "$domain" "$interface"
  } >"$data/p2-domain.txt" 2>&1
  if [ -z "$domain" ]; then
    verdict P2 INCONCLUSIVE "DHCP gave this runner no domain: the effect could not be seen" data/p2-domain.txt
  elif grep -A6 '^== with the fix' "$data/p2-domain.txt" | grep -q 'scutil --dns names the DHCP domain: no' \
    && grep -A6 '^== with the fix' "$data/p2-domain.txt" | grep -q 'scutil --dns names home.arpa: yes'; then
    verdict P2 PASS "Setup: DomainName and SearchDomains take the DHCP domain out of scutil --dns" data/p2-domain.txt
  else
    verdict P2 FAIL "the DHCP domain stayed in scutil --dns with Setup: DomainName and SearchDomains written" data/p2-domain.txt
  fi
}

p3() {
  p1_prepare
  local prefs=com.apple.IPConfiguration.control.plist before after back
  before="$("$p1_work/zcprefs" get "$prefs" HideWiFiInfo 2>&1)"
  {
    echo "file: $(ls -lO /Library/Preferences/SystemConfiguration/$prefs 2>&1 | awk '{ print $1, $3, $4, $5 }')"
    echo "Verbose: $("$p1_work/zcprefs" get "$prefs" Verbose 2>&1)"
    echo "HideWiFiInfo before: $before"
    echo "set: $(sudo -n "$p1_work/zcprefs" setbool "$prefs" HideWiFiInfo true 2>&1 && echo ok)"
    after="$("$p1_work/zcprefs" get "$prefs" HideWiFiInfo 2>&1)"
    echo "HideWiFiInfo after (read by a plain user): $after"
    echo "ipconfig getsummary lines: $(ipconfig getsummary "$(p1_interface)" 2>/dev/null | wc -l | tr -d ' ')"
    if [ "$before" = "(none)" ]; then
      echo "put back: $(sudo -n "$p1_work/zcprefs" remove "$prefs" HideWiFiInfo 2>&1 && echo ok)"
    else
      echo "put back: $(sudo -n "$p1_work/zcprefs" setbool "$prefs" HideWiFiInfo "$( [ "$before" = 1 ] && echo true || echo false)" 2>&1 && echo ok)"
    fi
    back="$("$p1_work/zcprefs" get "$prefs" HideWiFiInfo 2>&1)"
    echo "HideWiFiInfo back: $back"
  } >"$data/p3-ipconfig.txt" 2>&1
  if grep -q '^HideWiFiInfo after (read by a plain user): 1' "$data/p3-ipconfig.txt" && grep -q "^HideWiFiInfo back: $before\$" "$data/p3-ipconfig.txt"; then
    verdict P3 PASS "HideWiFiInfo is written through SCPreferences, read back by a plain user and put back as it was" data/p3-ipconfig.txt
  else
    verdict P3 FAIL "HideWiFiInfo was not written, read or put back as expected" data/p3-ipconfig.txt
  fi
}

# p4_server  The server systemsetup names, Apple's names kept and anything else shown as "other".
p4_server() { awk -F': *' '/Network Time Server/ { if ($2 ~ /^[a-z0-9.-]*apple\.com$/) print $2; else print "other" }'; }
# p4_ntp  /etc/ntp.conf with any server that is not Apple's shown as "other".
p4_ntp() { awk '$1 == "server" { if ($2 ~ /apple\.com$/) print "server", $2; else print "server other"; next } { print }' /etc/ntp.conf 2>/dev/null; }

p4() {
  local before user_view ntp_before ntp_set server_set back
  before="$(sudo -n /usr/sbin/systemsetup -getnetworktimeserver 2>&1 | p4_server)"
  user_view="$(/usr/sbin/systemsetup -getnetworktimeserver 2>&1 | head -1 | sed -E 's/: .+$/: …/')"
  ntp_before="$(p4_ntp)"
  {
    echo "root: systemsetup says: ${before:-?}"
    echo "plain user: systemsetup says: $user_view"
    echo "/etc/ntp.conf: $(ls -lO /etc/ntp.conf 2>&1 | awk '{ print $1, $3, $4, $5 }')"
    echo "/etc/ntp.conf readable by a plain user: $( [ -r /etc/ntp.conf ] && echo yes || echo no)"
    echo "== /etc/ntp.conf before"; printf '%s\n' "$ntp_before"
    echo "== timed preferences (keys)"; defaults read /Library/Preferences/com.apple.timed 2>&1 | grep -oE '^ *"?[A-Za-z]+"? =' | tr -d ' "=' | sort -u
    echo "set time.asia.apple.com: $(sudo -n /usr/sbin/systemsetup -setnetworktimeserver time.asia.apple.com 2>&1 | tr '\n' ' ')"
    server_set="$(sudo -n /usr/sbin/systemsetup -getnetworktimeserver 2>&1 | p4_server)"
    echo "root: systemsetup then says: $server_set"
    ntp_set="$(p4_ntp)"
    echo "== /etc/ntp.conf then"; printf '%s\n' "$ntp_set"
    echo "put back: $(sudo -n /usr/sbin/systemsetup -setnetworktimeserver "${before:-time.apple.com}" 2>&1 | tr '\n' ' ')"
    back="$(sudo -n /usr/sbin/systemsetup -getnetworktimeserver 2>&1 | p4_server)"
    echo "root: systemsetup says after: $back"
  } >"$data/p4-time.txt" 2>&1
  if [ "$server_set" = time.asia.apple.com ] && [ "$back" = "$before" ]; then
    verdict P4 PASS "systemsetup reads, sets and puts back the network time server (where it is kept: p4-time.txt)" data/p4-time.txt
  else
    verdict P4 FAIL "the time server was not set or not put back as read" data/p4-time.txt
  fi
}

p5() {
  local port device
  {
    echo "== hardware ports"; /usr/sbin/networksetup -listallhardwareports 2>&1 | grep -E '^(Hardware Port|Device)'
    device="$(/usr/sbin/networksetup -listallhardwareports 2>&1 | awk '/^Hardware Port: Wi-Fi/ { getline; print $2; exit }')"
    echo "Wi-Fi device: ${device:-none}"
    for port in ${device:-en0} en1; do
      echo "== -listpreferredwirelessnetworks $port as a plain user"
      /usr/sbin/networksetup -listpreferredwirelessnetworks "$port" 2>&1 | head -2 | sed -E 's/\t.*/\t(name)/'
      echo "exit: ${PIPESTATUS[0]}"
      echo "== as root"
      sudo -n /usr/sbin/networksetup -listpreferredwirelessnetworks "$port" 2>&1 | head -2 | sed -E 's/\t.*/\t(name)/'
      echo "exit: ${PIPESTATUS[0]}"
      echo "== -getmacaddress $port (shape)"
      /usr/sbin/networksetup -getmacaddress "$port" 2>&1 | sed -E 's/([0-9a-f]{2}:){5}[0-9a-f]{2}/XX:XX:XX:XX:XX:XX/g'
      echo "same as ifconfig ether: $( [ -n "$(/usr/sbin/networksetup -getmacaddress "$port" 2>/dev/null | grep -oE '([0-9a-f]{2}:){5}[0-9a-f]{2}')" ] \
        && [ "$(/usr/sbin/networksetup -getmacaddress "$port" 2>/dev/null | grep -oE '([0-9a-f]{2}:){5}[0-9a-f]{2}')" = "$(/sbin/ifconfig "$port" ether 2>/dev/null | awk '$1 == "ether" { print $2 }')" ] && echo yes || echo no)"
    done
  } >"$data/p5-wifi.txt" 2>&1
  verdict P5 PASS "what networksetup answers about saved Wi-Fi networks and hardware addresses is recorded" data/p5-wifi.txt
}

p6() {
  local path
  {
    echo "SIP: $(csrutil status 2>&1)"
    for path in /private/var/db/com.apple.countryd /private/var/db/os_eligibility /private/var/db/eligibilityd; do
      echo "== $path"
      sudo -n /bin/ls -lOd@ "$path" 2>&1 | awk '{ print $1, $3, $4, $5, $NF }'
      sudo -n /bin/ls -lO@ "$path" 2>&1 | awk 'NR > 1 { print $1, $3, $4, $5, $NF }'
    done
  } >"$data/p6-flags.txt" 2>&1
  verdict P6 PASS "the flags of countryd's cache and the eligibility files are recorded (runners run with SIP off: flags only)" data/p6-flags.txt
}

# P7  Pinning the lease: the primary service switched from DHCP to a manual configuration with the
#     very address, mask and router DHCP gave. Does DHCP's record leave the dynamic store and
#     ipconfig, does the Mac stay connected (and for how long was it not), and does switching back
#     to DHCP get a lease again. Runs last: the job's results go out over this network.
p7_state() { # INTERFACE SERVICE_ID  booleans of what an app can read of DHCP
  local interface="$1" service="$2"
  printf 'dynamic store has the DHCP entity: %s\n' "$(printf 'show State:/Network/Service/%s/DHCP\n' "$service" | scutil 2>/dev/null | grep -q 'Option_' && echo yes || echo no)"
  printf 'ipconfig getoption gives DNS servers: %s\n' "$( [ -n "$(ipconfig getoption "$interface" domain_name_server 2>/dev/null)" ] && echo yes || echo no)"
  printf 'ipconfig getpacket gives a packet: %s\n' "$( [ -n "$(ipconfig getpacket "$interface" 2>/dev/null)" ] && echo yes || echo no)"
  printf 'global DNS has servers: %s\n' "$(printf 'show State:/Network/Global/DNS\n' | scutil 2>/dev/null | grep -q 'ServerAddresses' && echo yes || echo no)"
}

p7_online() { curl -s -o /dev/null -m 5 -I https://github.com && echo yes || echo no; }

p7() {
  local interface service name address mask router dns waited outage_start outage=0 back
  interface="$(p1_interface)"
  service="$(printf 'show State:/Network/Global/IPv4\n' | scutil 2>/dev/null | awk '$1 == "PrimaryService" { print $3 }')"
  name="$(/usr/sbin/networksetup -listnetworkserviceorder 2>/dev/null | awk -v dev="$interface" '
    /^\([0-9*]+\) / { sub(/^\([0-9*]+\) /, ""); current = $0 }
    index($0, "Device: " dev ")") { print current; exit }')"
  address="$(ipconfig getifaddr "$interface" 2>/dev/null)"
  mask="$(ipconfig getoption "$interface" subnet_mask 2>/dev/null)"
  router="$(ipconfig getoption "$interface" router 2>/dev/null)"
  dns="$(ipconfig getoption "$interface" domain_name_server 2>/dev/null)"
  if [ -z "$name" ] || [ -z "$address" ] || [ -z "$mask" ] || [ -z "$router" ]; then
    verdict P7 INCONCLUSIVE "the primary service's lease could not be read" ; return 0
  fi
  {
    echo "== with DHCP"; p7_state "$interface" "$service"; echo "online: $(p7_online)"
    echo "setmanual: $(sudo -n /usr/sbin/networksetup -setmanual "$name" "$address" "$mask" "$router" 2>&1 && echo ok)"
    # Without DHCP the service has no DNS servers of its own: the router's address, as the fix
    # would set when the router answers DNS, else the servers DHCP gave (kept for this test only).
    echo "setdnsservers: $(sudo -n /usr/sbin/networksetup -setdnsservers "$name" "${dns:-$router}" 2>&1 && echo ok)"
    outage_start=$SECONDS; waited=0
    while [ "$(p7_online)" != yes ] && [ "$waited" -lt 30 ]; do sleep 1; waited=$(( waited + 1 )); done
    outage=$(( SECONDS - outage_start ))
    echo "online again after: ${outage}s"
    sleep 5
    echo "== pinned"; p7_state "$interface" "$service"; echo "online: $(p7_online)"
    echo "same address: $( [ "$(ipconfig getifaddr "$interface" 2>/dev/null)" = "$address" ] && echo yes || echo no)"
    echo "setdhcp: $(sudo -n /usr/sbin/networksetup -setdhcp "$name" 2>&1 && echo ok)"
    echo "setdnsservers Empty: $(sudo -n /usr/sbin/networksetup -setdnsservers "$name" Empty 2>&1 && echo ok)"
    waited=0
    while [ -z "$(ipconfig getoption "$interface" router 2>/dev/null)" ] && [ "$waited" -lt 30 ]; do sleep 1; waited=$(( waited + 1 )); done
    echo "lease again after: ${waited}s"
    sleep 3
    echo "== back on DHCP"; p7_state "$interface" "$service"; back="$(p7_online)"; echo "online: $back"
    echo "same address: $( [ "$(ipconfig getifaddr "$interface" 2>/dev/null)" = "$address" ] && echo yes || echo no)"
  } >"$data/p7-pin.txt" 2>&1
  # Whatever happened above: DHCP and no DNS of our own.
  sudo -n /usr/sbin/networksetup -setdhcp "$name" >/dev/null 2>&1
  sudo -n /usr/sbin/networksetup -setdnsservers "$name" Empty >/dev/null 2>&1
  if grep -A4 '^== pinned' "$data/p7-pin.txt" | grep -q 'dynamic store has the DHCP entity: no' \
    && grep -A4 '^== pinned' "$data/p7-pin.txt" | grep -q 'ipconfig getoption gives DNS servers: no' \
    && grep -A5 '^== pinned' "$data/p7-pin.txt" | grep -q '^online: yes' && [ "$back" = yes ]; then
    verdict P7 PASS "with the lease pinned as a manual configuration, DHCP's record is gone from the dynamic store and ipconfig, the Mac stays online, and DHCP comes back" data/p7-pin.txt
  else
    verdict P7 FAIL "pinning the lease did not clear DHCP's record, or the Mac went offline (see p7-pin.txt)" data/p7-pin.txt
  fi
}
