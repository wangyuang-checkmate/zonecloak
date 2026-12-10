# shellcheck shell=bash disable=SC2154
# Round 3 of the 0.4.6 spike. Sourced by ci/spike.sh after q1.sh (it uses q1.sh's q1_fact, q1_json,
# q2_counters and q2_states). Only booleans and counts of made-up loopback addresses are published.
#
# Q2L  pf's rules for "nothing outside the tunnel", on loopback aliases instead of a physical
#      interface (the feth pair of Q2 refuses every send with ENETUNREACH): a node anchor that passes
#      the node and drops the rest, next to a 0.4.5-style router anchor; flushing one anchor leaves
#      the other; two enable tokens (ours and the router block's) are released one at a time.
# Q15  Whether kern.willshutdown exists (how a helper could tell a shutdown from being stopped).

q3_anchor_node="com.apple/251.ZoneCloakSpike"
q3_anchor_router="com.apple/250.ZoneCloakSpikeRouter"
q3_tokens=""
q3_aliases=""
q3_pids=""

q3_cleanup() {
  sudo -n /sbin/pfctl -a "$q3_anchor_node" -F all >/dev/null 2>&1
  sudo -n /sbin/pfctl -a "$q3_anchor_router" -F all >/dev/null 2>&1
  for token in $q3_tokens; do sudo -n /sbin/pfctl -X "$token" >/dev/null 2>&1; done
  q3_tokens=""
  for address in $q3_aliases; do sudo -n /sbin/ifconfig lo0 -alias "$address" >/dev/null 2>&1; done
  q3_aliases=""
  for pid in $q3_pids; do kill "$pid" >/dev/null 2>&1; done
  q3_pids=""
  return 0
}

# q3_listen PORT FILE  A UDP listener on PORT of 127.0.0.2 and 127.0.0.3 that counts what arrives
# into FILE (one line per datagram), for 60 s at most.
q3_listen() {
  python3 -I - "$1" "$2" <<'PY' &
import socket, sys, time
port, out = int(sys.argv[1]), sys.argv[2]
socks = []
for host in ("127.0.0.2", "127.0.0.3"):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind((host, port)); s.settimeout(0.2); socks.append((host, s))
end = time.time() + 60
with open(out, "a") as f:
    while time.time() < end:
        for host, s in socks:
            try:
                s.recv(64); f.write(host + "\n"); f.flush()
            except OSError:
                pass
PY
  q3_pids="$q3_pids $!"
}

# q3_send HOST PORT  Five datagrams; prints how many the stack took.
q3_send() {
  python3 -I - "$1" "$2" <<'PY'
import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sent = 0
for _ in range(5):
    try:
        s.sendto(b"zc-q2l", (sys.argv[1], int(sys.argv[2]))); sent += 1
    except OSError:
        pass
print(sent)
PY
}

# q3_round FACTS LABEL  Sends to the node (127.0.0.2:5555), to another address (127.0.0.3:6666) and
# to the router port (127.0.0.3:1900), records how many of each arrived.
q3_round() {
  local facts="$1" label="$2" dir
  dir="$q3_work/$label"; mkdir -p "$dir"
  q3_listen 5555 "$dir/5555"; q3_listen 6666 "$dir/6666"; q3_listen 1900 "$dir/1900"
  sleep 1
  q1_fact "$facts" "$label.nodeSent" "$(q3_send 127.0.0.2 5555)"
  q1_fact "$facts" "$label.otherSent" "$(q3_send 127.0.0.3 6666)"
  q1_fact "$facts" "$label.routerSent" "$(q3_send 127.0.0.3 1900)"
  sleep 1
  for pid in $q3_pids; do kill "$pid" >/dev/null 2>&1; done
  q3_pids=""
  q1_fact "$facts" "$label.nodeArrived" "$(grep -c -x 127.0.0.2 "$dir/5555" 2>/dev/null || echo 0)"
  q1_fact "$facts" "$label.otherArrived" "$(grep -c -x 127.0.0.3 "$dir/6666" 2>/dev/null || echo 0)"
  q1_fact "$facts" "$label.routerArrived" "$(grep -c -x 127.0.0.3 "$dir/1900" 2>/dev/null || echo 0)"
}

q3_token() { sudo -n /sbin/pfctl -E 2>&1 | grep -i token | awk '{ print $NF }'; }
q3_pf_state() { sudo -n /sbin/pfctl -s info 2>/dev/null | awk 'NR == 1 { print $2 }'; }

q2l() {
  q1_prepare
  local facts="$q1_work/q2l.facts" before t1 t2 ok=yes
  : >"$facts"
  q3_work="$q1_work/q2l"; mkdir -p "$q3_work"
  q1_fact "$facts" mainRulesetHasComApple "$(sudo -n /sbin/pfctl -s rules 2>/dev/null | grep -q 'anchor "com.apple/\*"' && echo true || echo false)"
  q1_fact "$facts" skipsLoopback "$(grep -q '^[[:space:]]*set skip on.*lo0' /etc/pf.conf 2>/dev/null && echo true || echo false)"
  for address in 127.0.0.2 127.0.0.3; do
    if sudo -n /sbin/ifconfig lo0 alias "$address" up >/dev/null 2>&1; then q3_aliases="$q3_aliases $address"; fi
  done
  q3_round "$facts" control

  before="$(q3_pf_state)"
  q1_fact "$facts" pfBefore "${before:-unknown}"
  t1="$(q3_token)"; [ -n "$t1" ] && q3_tokens="$q3_tokens $t1"
  t2="$(q3_token)"; [ -n "$t2" ] && q3_tokens="$q3_tokens $t2"
  # shellcheck disable=SC2086  # one token per word on purpose
  q1_fact "$facts" tokens "$(printf '%s\n' $q3_tokens | grep -c .)"
  {
    echo "pass out quick on lo0 proto { tcp udp } from any to 127.0.0.2 port 5555"
    echo "block drop out quick on lo0 from any to { 127.0.0.2 127.0.0.3 }"
  } | sudo -n /sbin/pfctl -a "$q3_anchor_node" -f - >/dev/null 2>&1
  q1_fact "$facts" nodeLoadExit "$?"
  echo "block drop out quick on lo0 proto udp from any to 127.0.0.3 port { 1900 5350 5351 }" \
    | sudo -n /sbin/pfctl -a "$q3_anchor_router" -f - >/dev/null 2>&1
  q1_fact "$facts" routerLoadExit "$?"
  q3_round "$facts" both
  q1_fact "$facts" nodeRulePackets "$(q2_counters "$q3_anchor_node")"
  q1_fact "$facts" routerRulePackets "$(q2_counters "$q3_anchor_router")"

  # The node anchor flushed (as the fix does when the tunnel goes): the router anchor stays.
  q1_fact "$facts" statesBeforeFlush "$(q2_states)"
  sudo -n /sbin/pfctl -a "$q3_anchor_node" -F all >/dev/null 2>&1
  q1_fact "$facts" statesAfterFlush "$(q2_states)"
  q3_round "$facts" routerOnly

  # One token released: pf stays on for the other; the second released: pf as it was.
  sudo -n /sbin/pfctl -X "$t1" >/dev/null 2>&1; q1_fact "$facts" releaseOneExit "$?"
  q1_fact "$facts" pfAfterOne "$(q3_pf_state)"
  q3_round "$facts" afterOneToken
  sudo -n /sbin/pfctl -X "$t2" >/dev/null 2>&1; q1_fact "$facts" releaseTwoExit "$?"
  q3_tokens=""
  q1_fact "$facts" pfAfterBoth "$(q3_pf_state)"
  sudo -n /sbin/pfctl -a "$q3_anchor_router" -F all >/dev/null 2>&1
  q1_fact "$facts" pfSameAsBefore "$( [ "$(q3_pf_state)" = "$before" ] && echo true || echo false)"
  for address in $q3_aliases; do sudo -n /sbin/ifconfig lo0 -alias "$address" >/dev/null 2>&1; done
  q3_aliases=""
  q1_json "$facts" "$data/q2l.json"

  python3 -I - "$data/q2l.json" <<'PY' || ok=no
import json, sys
d = json.load(open(sys.argv[1]))
want = {
  "control.nodeArrived": 5, "control.otherArrived": 5, "control.routerArrived": 5,
  "both.nodeArrived": 5, "both.otherArrived": 0, "both.routerArrived": 0,
  "routerOnly.otherArrived": 5, "routerOnly.routerArrived": 0,
  "afterOneToken.routerArrived": 0,
}
bad = [k for k, v in want.items() if int(d.get(k, -1)) != v]
sys.exit(1 if bad or d.get("pfSameAsBefore") is not True else 0)
PY
  if [ "$ok" = yes ]; then
    verdict Q2L PASS "on loopback: the node anchor passes the node and drops the rest next to the router anchor; flushing it leaves the router anchor; pf stays on until the last of two tokens goes, then is as it was" data/q2l.json
  else
    verdict Q2L FAIL "pf did not behave as the fix needs (see q2l.json)" data/q2l.json
  fi
}

q15() {
  local value rc
  value="$(/usr/sbin/sysctl -n kern.willshutdown 2>/dev/null)"; rc=$?
  python3 -I - "$data/q15.json" "$rc" "$value" <<'PY'
import json, sys
json.dump({"sysctlExit": int(sys.argv[2]), "value": sys.argv[3]}, open(sys.argv[1], "w"))
PY
  if [ "$rc" -eq 0 ]; then
    verdict Q15 PASS "kern.willshutdown exists (value now: ${value:-empty})" data/q15.json
  else
    verdict Q15 FAIL "kern.willshutdown does not exist here" data/q15.json
  fi
}
