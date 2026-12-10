# shellcheck shell=bash disable=SC2154,SC2024
# The privacy fixes of 0.4.6 on the hosted Mac of ci/z3.sh (sourced after z3's helpers and
# ci/z3lan.sh, whose lan_wait, lan_fixes_with/without, lan_router and lan_references it uses; each
# z3_priv_* is one of its checks). The runners have Ethernet, no Wi-Fi, Chrome and Firefox.
#
#   smb before    before the install (right after the field's names): the SMB server's NetBIOSName
#                 and ServerDescription as netbiosd settled them, kept in the run's work folder
#                 only (never in data/), each "set" or "absent" in the facts
#   smb names     right after the fixes: NetBIOSName is the NetBIOS form of the computer name the
#                 helper set (upper case, at most 15, A-Z 0-9 '-') and ServerDescription that name;
#                 a key that was not set before install may stay absent (the helper never creates
#                 one); compared here, only labels recorded
#   webrtc        browserWebRTCPolicy (opt-in), for Chrome and Firefox as installed: on, as the user
#                 Chrome's WebRtcIPHandling is disable_non_proxied_udp, Firefox's
#                 EnterprisePoliciesEnabled 1 and its Preferences hold the media.peerconnection
#                 keys; the undo list next to the record is root's 0600 and starts with its header;
#                 off, every key is back as before (absent if absent); then on again, for the
#                 take-back and the uninstaller
#   chrome        the Chrome country reset (admin reset-browser-country chrome) with Chrome closed:
#                 a Local State with the three country keys (written by this check, the runner's
#                 own file kept byte for byte in the work folder) loses them and keeps every other
#                 key; the helper's record holds them
#   take-back     what an older installer does before it replaces the helper (launchctl bootout):
#                 the policy keys back as before the fix, Chrome's keys back, the SMB names as the
#                 record's originals say (as before install on a fresh one), the tunnel anchor empty;
#                 bootstrapped again, the helper answers and the wanted fixes apply again (the SMB
#                 names the generic name's, the policy keys set); Chrome's country reset again, for
#                 the uninstaller to put back
#   wifi          wifiOffWhileProtected on a Mac without Wi-Fi: it waits (noWiFi), nothing is
#                 recorded or changed; off again
#   tunnel guard  tunnelOutsideBlocked with the run's VPN up, a static host route of a TEST-NET
#                 node (192.0.2.10) through the physical router standing for a client's route to
#                 its server (the run's own node is on 127.0.0.1, which the guard cannot find):
#                 applied within 60 s, the anchor com.apple/251.ZoneCloakTunnel holds its block and
#                 pf one more reference; a ping bound to the physical interface to 198.51.100.7
#                 counts on the block rule, one to the node on the node's pass rule. Then
#                 (a) a captive-login pause (admin pause-tunnel-guard 1) empties the anchor within
#                     10 s, its end (0) applies it again;
#                 (b) the tunnel down (the client core stopped) empties it within 5 s; with the core
#                     back the guard stays off (an apply cut by the drop counts as unconfirmed);
#                 (c) after the fix off and on again (which forgets that), with the rules standing
#                     and no confirmation possible (the local node's own traffic leaves by the
#                     physical interface and is dropped) the anchor is empty within 90 + 45 s,
#                     pf's references as before, the fix not applied (its wait word recorded);
#                 (d) off: the anchor empty, the references as before, no token in the record; the
#                     host route removed and the exit confirmed again for the checks after it
#   uninstall     (priv_left_after_uninstall, in z3's uninstall check) the tunnel anchor empty, no
#                 undo list, the policy keys as before the fix, Chrome's keys as before the reset,
#                 the SMB names as before install (15 s for netbiosd)
#
# What is recorded is labels, counts and booleans: never an address, a name, an interface or a
# country (the values compared are kept in the work folder, which the clean-up removes). Whatever
# this file changes is put back on every exit by priv_clean_up: the anchor flushed, the host route
# removed, Chrome's Local State and the browsers' preference domains as the runner had them.

priv_anchor="com.apple/251.ZoneCloakTunnel"
# Documentation addresses (RFC 5737): the node the static host route names, and one outside.
priv_node=192.0.2.10
priv_outside=198.51.100.7
priv_smb_domain="/Library/Preferences/SystemConfiguration/com.apple.smb.server"
priv_record="$helper_data/record.json"
priv_undo="$helper_data/undo-0.4.6.txt"
priv_domains="com.google.Chrome org.mozilla.firefox"
priv_chrome_state="$HOME/Library/Application Support/Google/Chrome/Local State"
# Set as things are read or changed: what the later checks compare with, and what the clean-up
# puts back.
priv_smb_read=""
priv_policy_read=""
priv_policy_on=""
priv_domains_saved=""
priv_chrome_saved=""
priv_chrome_made=""
priv_chrome_reset=""
priv_route_added=""

# --- small things ------------------------------------------------------------------------------------

# priv_smb KEY  One key of the SMB server's preferences as root reads them (the helper reads them
# with defaults too): "value:<text>" or "absent". The text never leaves the script.
priv_smb() {
  local value
  if value="$(sudo -n /usr/bin/defaults read "$priv_smb_domain" "$1" 2>/dev/null)"; then
    printf 'value:%s\n' "$value"
  else
    echo absent
  fi
}
priv_smb_both() { printf '%s|%s\n' "$(priv_smb NetBIOSName)" "$(priv_smb ServerDescription)"; }

# priv_netbios_form NAME  FixPlan.netBIOSName(fromGeneric:): the local host name macOS makes of NAME
# (letters and digits kept, a space or hyphen one hyphen, nothing at either end), in upper case,
# cut to 15, no hyphen at the end.
priv_netbios_form() {
  python3 -c 'import sys
out, hyphen = "", True
for ch in sys.argv[1]:
    if ch.isascii() and ch.isalnum():
        out += ch
        hyphen = False
    elif ch in " -":
        if not hyphen:
            out += "-"
        hyphen = True
out = out[:63].rstrip("-") or "Mac"
print(out.upper()[:15].rstrip("-") or "MAC")' "$1"
}

# priv_smb_fits FOUND WANT KEY  FOUND is WANT, or still absent for a key not set before install
# (the helper never creates one).
priv_smb_fits() {
  [ "$1" = "$2" ] && return 0
  [ "$1" = absent ] && [ "$(cat "$work/priv-smb-$3" 2>/dev/null)" = absent ]
}

# priv_smb_generic_ok  "ok" while both keys are the generic computer name's, as the helper sets them.
priv_smb_generic_ok() {
  local computer form
  computer="$(name_value ComputerName)"
  form="$(priv_netbios_form "$computer")"
  if [ -n "$computer" ] && priv_smb_fits "$(priv_smb NetBIOSName)" "value:$form" NetBIOSName \
     && priv_smb_fits "$(priv_smb ServerDescription)" "value:$computer" ServerDescription; then
    echo ok
  else
    echo no
  fi
}

# priv_smb_label KEY  What the key holds, as a label: generic, absent, beforeInstall or other.
priv_smb_label() {
  local computer found want
  computer="$(name_value ComputerName)"
  found="$(priv_smb "$1")"
  want="value:$computer"
  [ "$1" != NetBIOSName ] || want="value:$(priv_netbios_form "$computer")"
  if [ "$found" = "$want" ]; then echo generic
  elif [ "$found" = absent ]; then echo absent
  elif [ "$found" = "$(cat "$work/priv-smb-$1" 2>/dev/null)" ]; then echo beforeInstall
  else echo other
  fi
}

# priv_smb_as KIND  "ok" while both keys are as the files $work/priv-smb-KIND-<key> say.
priv_smb_as() {
  if [ "$(priv_smb NetBIOSName)" = "$(cat "$work/priv-smb-$1-NetBIOSName" 2>/dev/null)" ] \
     && [ "$(priv_smb ServerDescription)" = "$(cat "$work/priv-smb-$1-ServerDescription" 2>/dev/null)" ]; then
    echo ok
  else
    echo no
  fi
}

# priv_record_says EXPRESSION  Whether the helper's record (root's) satisfies EXPRESSION (Python,
# with its originals as o). Nothing of it is printed.
priv_record_says() {
  sudo -n cat "$priv_record" 2>/dev/null | python3 -c 'import json, sys
try:
    o = json.load(sys.stdin).get("originals") or {}
except Exception:
    sys.exit(2)
sys.exit(0 if eval(sys.argv[1]) else 1)' "$1"
}

# priv_smb_expected KEY  What a take-back leaves of the SMB key (StopTakeBack, three-way): the
# original the record holds for it ("absent" when it holds the key as not set), or, with no
# original on record, the key as it reads now (nothing of it is the helper's to put back);
# "unreadable" when the record cannot be read.
priv_smb_expected() {
  local now
  now="$(priv_smb "$1")"
  sudo -n cat "$priv_record" 2>/dev/null | python3 -c 'import json, sys
try:
    o = json.load(sys.stdin).get("originals") or {}
except Exception:
    print("unreadable")
    sys.exit()
entry = o.get("smb" + sys.argv[1])
if not isinstance(entry, dict):
    print(sys.argv[2])
elif isinstance(entry.get("value"), str):
    print("value:" + entry["value"])
else:
    print("absent")' "$1" "$now"
}

priv_installed() { [ -d "/Applications/$1.app" ] || [ -d "$HOME/Applications/$1.app" ]; }
priv_has_chrome() { priv_installed "Google Chrome"; }
priv_has_firefox() { priv_installed Firefox; }

# priv_policy_keys FILE  The keys browserWebRTCPolicy writes, as the user's preferences hold them
# (defaults export, as the user: the helper writes them as the owner), into FILE as JSON: "domain
# key" to value, a key that is not set left out. A domain that cannot be exported counts as empty.
# [需核实: what `defaults export` does with a domain that does not exist on 15, 26 and 27]
priv_policy_keys() {
  local domain
  for domain in $priv_domains; do
    rm -f "$work/priv-export-$domain.plist"
    defaults export "$domain" "$work/priv-export-$domain.plist" >/dev/null 2>&1 || rm -f "$work/priv-export-$domain.plist"
  done
  python3 - "$1" "$work" <<'PY'
import json, os, plistlib, sys
out, work = sys.argv[1], sys.argv[2]
keys = {"com.google.Chrome": ["WebRtcIPHandling"], "org.mozilla.firefox": ["EnterprisePoliciesEnabled", "Preferences"]}
found = {}
for domain, names in sorted(keys.items()):
    try:
        with open(os.path.join(work, "priv-export-%s.plist" % domain), "rb") as handle:
            values = plistlib.load(handle)
    except Exception:
        values = {}
    for key in names:
        if isinstance(values, dict) and key in values:
            found[domain + " " + key] = values[key]
with open(out, "w", encoding="utf-8") as handle:
    json.dump(found, handle, sort_keys=True, default=str)
PY
}

# priv_policy_same FILE  "yes" while the keys read as FILE holds them.
priv_policy_same() {
  priv_policy_keys "$work/priv-policy-now.json" && cmp -s "$work/priv-policy-now.json" "$1" && { echo yes; return 0; }
  echo no
}

# priv_policy_set FILE  Whether the keys in FILE (priv_policy_keys) are the fix's for every
# browser installed; says which browser's are not.
priv_policy_set() {
  local chrome=no firefox=no
  ! priv_has_chrome || chrome=yes
  ! priv_has_firefox || firefox=yes
  python3 - "$1" "$chrome" "$firefox" <<'PY'
import json, sys
found = json.load(open(sys.argv[1], encoding="utf-8"))
bad = []
if sys.argv[2] == "yes" and found.get("com.google.Chrome WebRtcIPHandling") != "disable_non_proxied_udp":
    bad.append("Chrome's WebRtcIPHandling")
if sys.argv[3] == "yes":
    if found.get("org.mozilla.firefox EnterprisePoliciesEnabled") not in (True, 1):
        bad.append("Firefox's EnterprisePoliciesEnabled")
    preferences = found.get("org.mozilla.firefox Preferences")
    wanted = ("media.peerconnection.ice.default_address_only", "media.peerconnection.ice.no_host",
              "media.peerconnection.ice.proxy_only_if_behind_proxy")
    if not isinstance(preferences, dict) or not all(key in preferences for key in wanted):
        bad.append("Firefox's Preferences (the media.peerconnection keys)")
if bad:
    print("not set: " + ", ".join(bad))
sys.exit(1 if bad else 0)
PY
}

# priv_domains_save  The two preference domains as the runner has them, into the work folder
# (a file each, or a mark that it does not exist), once: what the clean-up puts back.
priv_domains_save() {
  local domain
  [ -z "$priv_domains_saved" ] || return 0
  for domain in $priv_domains; do
    if defaults read "$domain" >/dev/null 2>&1; then
      defaults export "$domain" "$work/priv-domain-$domain.plist" || return 1
    else
      : >"$work/priv-domain-$domain.absent"
    fi
  done
  priv_domains_saved=1
}

# priv_domains_put_back  The fix's keys taken away, then each domain as it was (imported from its
# copy, or deleted when there was none). Only when the keys are not as they were before the fix.
# [需核实: that `defaults import` of an exported domain gives back every key on 15, 26 and 27]
priv_domains_put_back() {
  local domain key
  [ -n "$priv_domains_saved" ] || return 0
  if [ -n "$priv_policy_read" ] && [ "$(priv_policy_same "$work/priv-policy-pristine.json")" = yes ]; then
    priv_domains_saved=""
    return 0
  fi
  for domain in $priv_domains; do
    if [ -f "$work/priv-domain-$domain.absent" ]; then
      defaults delete "$domain" >/dev/null 2>&1
    elif [ -f "$work/priv-domain-$domain.plist" ]; then
      for key in WebRtcIPHandling EnterprisePoliciesEnabled Preferences; do
        defaults delete "$domain" "$key" >/dev/null 2>&1
      done
      defaults import "$domain" "$work/priv-domain-$domain.plist" >/dev/null 2>&1
    fi
  done
  priv_domains_saved=""
}

# --- Chrome's Local State ----------------------------------------------------------------------------

priv_chrome_pids() { pgrep -x -u "$uid" "Google Chrome" 2>/dev/null; }

# priv_chrome_quit  Chrome closed (it writes Local State when it quits), and left closed. Never
# asked to quit when it does not run: "tell application" would start it.
priv_chrome_quit() {
  local deadline=$((SECONDS + 30))
  [ -n "$(priv_chrome_pids)" ] || return 0
  bounded 20 osascript -e 'tell application "Google Chrome" to quit' >/dev/null 2>&1
  while [ -n "$(priv_chrome_pids)" ]; do
    [ "$SECONDS" -lt "$deadline" ] || { pkill -9 -x -u "$uid" "Google Chrome" 2>/dev/null; sleep 1; break; }
    sleep 1
  done
  [ -z "$(priv_chrome_pids)" ]
}

# priv_chrome_prepare  The runner's Local State kept byte for byte (or that there was none, and
# which folder this run makes for it), then a Local State with the three country keys: the
# runner's own keys if it had a readable one, a small one otherwise. The codes are plausible ones;
# they are never recorded. A copy of it as written is what the later checks compare with.
priv_chrome_prepare() {
  local folder
  folder="$(dirname "$priv_chrome_state")"
  if [ -z "$priv_chrome_saved" ]; then
    if [ -f "$priv_chrome_state" ]; then
      cp -p "$priv_chrome_state" "$work/priv-local-state-runner" || return 1
      priv_chrome_saved="file"
    else
      priv_chrome_saved=absent
      if [ ! -d "$HOME/Library/Application Support/Google" ]; then
        priv_chrome_made="$HOME/Library/Application Support/Google"
      elif [ ! -d "$folder" ]; then
        priv_chrome_made="$folder"
      fi
    fi
  fi
  mkdir -p "$folder" || return 1
  python3 - "$work/priv-local-state-runner" "$work/priv-local-state-prepared" <<'PY' || return 1
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        state = json.load(handle)
    if not isinstance(state, dict):
        raise ValueError
except Exception:
    state = {"browser": {"enabled_labs_experiments": []}, "user_experience_metrics": {"stability": {"exited_cleanly": True}}}
state["variations_country"] = "nz"
state["variations_permanent_consistency_country"] = ["131.0.6778.86", "nz"]
state["variations_safe_seed_session_consistency_country"] = "nz"
with open(sys.argv[2], "w", encoding="utf-8") as handle:
    handle.write(json.dumps(state, separators=(",", ":")))
PY
  cp "$work/priv-local-state-prepared" "$priv_chrome_state"
}

# priv_local_state MODE  Chrome's Local State against the one priv_chrome_prepare wrote: "gone"
# (none of the three keys), "rest" (every other key as written), "back" (the whole of it as
# written); "yes", "no" or "unreadable".
priv_local_state() {
  python3 - "$priv_chrome_state" "$work/priv-local-state-prepared" "$1" <<'PY'
import json, sys
keys = ("variations_country", "variations_permanent_consistency_country", "variations_safe_seed_session_consistency_country")
try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        now = json.load(handle)
    with open(sys.argv[2], encoding="utf-8") as handle:
        written = json.load(handle)
except Exception:
    print("unreadable")
    sys.exit()
if sys.argv[3] == "gone":
    ok = isinstance(now, dict) and not any(key in now for key in keys)
elif sys.argv[3] == "rest":
    ok = isinstance(now, dict) and {k: v for k, v in now.items() if k not in keys} == {k: v for k, v in written.items() if k not in keys}
else:
    ok = now == written
print("yes" if ok else "no")
PY
}

# priv_chrome_put_back  The runner's Local State as it was: its bytes, or none (with the folder
# this run made for it).
priv_chrome_put_back() {
  case "$priv_chrome_saved" in
    file) cmp -s "$work/priv-local-state-runner" "$priv_chrome_state" || cp -p "$work/priv-local-state-runner" "$priv_chrome_state" ;;
    absent)
      rm -f "$priv_chrome_state"
      [ -z "$priv_chrome_made" ] || rm -rf "$priv_chrome_made"
      ;;
  esac
  priv_chrome_saved=""
}

# --- pf ------------------------------------------------------------------------------------------------

# priv_anchor_lines  How many rules the tunnel guard's anchor holds; priv_anchor_blocks its blocks.
priv_anchor_lines() { sudo -n pfctl -a "$priv_anchor" -s rules 2>/dev/null | grep -c -E '^(pass|block)' || true; }
priv_anchor_blocks() { sudo -n pfctl -a "$priv_anchor" -s rules 2>/dev/null | grep -c -E '^block' || true; }

# priv_packets DEVICE KIND  The packets counted on the anchor's block rule for DEVICE (KIND block)
# or on its pass rule to the test node (KIND node), from pfctl -v ("[ Evaluations: .. Packets: ..
# ]" under each rule); "unread" when no such rule or count is found. [需核实: the -v form on 15,
# 26 and 27]
priv_packets() {
  sudo -n pfctl -a "$priv_anchor" -v -s rules 2>/dev/null | python3 -c 'import re, sys
device, kind, node = sys.argv[1:4]
total, seen, rule = 0, False, None
for line in sys.stdin:
    text = line.strip()
    if text.startswith("pass") or text.startswith("block"):
        words = text.split()
        on = "on" in words and words.index("on") + 1 < len(words) and words[words.index("on") + 1] == device
        if kind == "block":
            rule = on and words[0] == "block"
        else:
            rule = on and words[0] == "pass" and re.search(r"\bto %s(/32)?(\s|$)" % re.escape(node), text) is not None
        continue
    match = re.search(r"Packets:\s*(\d+)", text)
    if rule and match:
        total += int(match.group(1))
        seen = True
        rule = None
print(total if seen else "unread")' "$1" "$2" "$priv_node"
}

# priv_grew BEFORE AFTER  Both counts read, and AFTER larger.
priv_grew() {
  case "$1$2" in *unread* | "") return 1 ;; esac
  [ "$2" -gt "$1" ]
}

priv_route_remove() {
  [ -n "$priv_route_added" ] || return 0
  sudo -n route -n delete -host "$priv_node" >/dev/null 2>&1
  priv_route_added=""
}

# --- the checks --------------------------------------------------------------------------------------

# Before the install, once the field's names are set: the SMB names as netbiosd settled them
# (until two readings 5 s apart agree, 30 s at most), kept in the work folder.
z3_priv_smb_before() {
  local deadline=$((SECONDS + 30)) last now nb sd
  last="$(priv_smb_both)"
  while [ "$SECONDS" -lt "$deadline" ]; do
    sleep 5
    now="$(priv_smb_both)"
    [ "$now" != "$last" ] || break
    last="$now"
  done
  priv_smb NetBIOSName >"$work/priv-smb-NetBIOSName" || return 1
  priv_smb ServerDescription >"$work/priv-smb-ServerDescription" || return 1
  priv_smb_read=1
  nb="set"
  sd="set"
  [ "$(cat "$work/priv-smb-NetBIOSName")" != absent ] || nb=absent
  [ "$(cat "$work/priv-smb-ServerDescription")" != absent ] || sd=absent
  z3_fact privSMB "phase=beforeInstall" "netBIOSName=$nb" "serverDescription=$sd"
}

# Right after the fixes: the SMB names follow the generic computer name (the helper waits up to
# HelperFixes.netbiosdFollow for netbiosd, then writes what it did not).
# [需核实: the spelling netbiosd derives by itself, when the helper finds its keys "ours" already]
z3_priv_smb() {
  local bad=0
  [ -n "$priv_smb_read" ] || { echo "not checkable: the SMB names were not read before install"; return 1; }
  lan_wait 30 ok priv_smb_generic_ok \
    || { echo "the SMB names are not the generic name's: NetBIOS name $(priv_smb_label NetBIOSName), description $(priv_smb_label ServerDescription)"; bad=1; }
  z3_fact privSMB "phase=fixes" "netBIOSName=$(priv_smb_label NetBIOSName)" "serverDescription=$(priv_smb_label ServerDescription)"
  [ "$bad" -eq 0 ]
}

# The browsers' WebRTC policies (opt-in): on, off back as before, on again.
z3_priv_webrtc() {
  local bad=0 with without chrome=false firefox=false on=false off=false
  ! priv_has_chrome || chrome=true
  ! priv_has_firefox || firefox=true
  [ "$chrome" = true ] || [ "$firefox" = true ] || { echo "not run: neither Chrome nor Firefox is installed"; return 1; }
  helper_status "$data/z3-status-priv-webrtc-0.json" || { echo "the helper did not answer admin status"; return 1; }
  with="$(lan_fixes_with "$data/z3-status-priv-webrtc-0.json" browserWebRTCPolicy)"
  without="$(lan_fixes_without "$data/z3-status-priv-webrtc-0.json" browserWebRTCPolicy)"
  # Opt-in: wanted already (by an earlier run's record), it is turned off first, so that "before"
  # is the user's own.
  if ! status_says "$data/z3-status-priv-webrtc-0.json" "'browserWebRTCPolicy' not in s.get('fixes', {})"; then
    echo "the opt-in policy fix is wanted before this check turned it on"
    bad=1
    # shellcheck disable=SC2086  # one fix per word
    set_fixes $without || { echo "the fixes could not be chosen"; return 1; }
    wait_status "'browserWebRTCPolicy' not in s.get('fixes', {})" 60 priv-webrtc-was-on || bad=1
  fi
  priv_domains_save || { echo "the browsers' preference domains could not be kept"; return 1; }
  priv_policy_keys "$work/priv-policy-pristine.json" || { echo "the browsers' preferences could not be read"; return 1; }
  priv_policy_read=1
  # shellcheck disable=SC2086
  set_fixes $with || { echo "the fixes could not be chosen"; return 1; }
  if wait_status "s.get('fixes', {}).get('browserWebRTCPolicy') == 'applied'" 90 priv-webrtc-on; then
    priv_policy_keys "$work/priv-policy-on.json" && priv_policy_set "$work/priv-policy-on.json" && on=true
    [ "$on" = true ] || bad=1
    root_says "$priv_undo" root 600 || bad=1
    [ "$(sudo -n head -n 1 "$priv_undo" 2>/dev/null)" = "zonecloak-undo 1" ] || { echo "the undo list does not start with its header"; bad=1; }
  else
    bad=1
  fi
  # shellcheck disable=SC2086
  set_fixes $without || { echo "the fixes could not be chosen"; return 1; }
  wait_status "'browserWebRTCPolicy' not in s.get('fixes', {})" 60 priv-webrtc-off || bad=1
  if lan_wait 30 yes priv_policy_same "$work/priv-policy-pristine.json"; then
    off=true
  else
    echo "with the fix off the browsers' keys are not as before"; bad=1
  fi
  # On again: the take-back and the uninstaller take them back.
  # shellcheck disable=SC2086
  set_fixes $with || { echo "the fixes could not be chosen again"; return 1; }
  if wait_status "s.get('fixes', {}).get('browserWebRTCPolicy') == 'applied'" 90 priv-webrtc-again \
     && lan_wait 30 yes priv_policy_same "$work/priv-policy-on.json"; then
    priv_policy_on=1
  else
    echo "the policy is not set again with the fix on again"; bad=1
  fi
  z3_fact privWebRTC "chrome:=$chrome" "firefox:=$firefox" "set:=$on" "backWhenOff:=$off" "again:=$([ -n "$priv_policy_on" ] && echo true || echo false)"
  [ "$bad" -eq 0 ]
}

# The Chrome country reset: Chrome closed, a Local State with the three keys, the reset by an
# administrator's word; the keys gone, every other key kept, the originals on record.
z3_priv_chrome_country() {
  local bad=0 gone=false rest=false recorded=false
  priv_chrome_quit || { echo "Chrome could not be quit"; return 1; }
  priv_chrome_prepare || { echo "Chrome's Local State could not be prepared"; return 1; }
  sudo -n "$helper" admin reset-browser-country chrome >/dev/null || { echo "admin reset-browser-country chrome failed"; bad=1; }
  if lan_wait 20 yes priv_local_state gone; then
    gone=true
    priv_chrome_reset=1
  else
    echo "Chrome's country keys are still there ($(priv_local_state gone))"; bad=1
  fi
  [ "$(priv_local_state rest)" = yes ] && rest=true
  [ "$rest" = true ] || { echo "the reset changed other keys of Local State"; bad=1; }
  priv_record_says "bool(o.get('browserCountry'))" && recorded=true
  [ "$recorded" = true ] || { echo "the helper's record holds no Chrome country"; bad=1; }
  z3_fact privChromeCountry "keysGone:=$gone" "otherKeysKept:=$rest" "recorded:=$recorded"
  [ "$bad" -eq 0 ]
}

# The take-back at a stop: what an older installer does before it replaces the helper.
# [需核实: that kern.willshutdown reads 0 at a bootout (else the stop takes back nothing but the
# guard), and that the take-back's short time limits (5 s each) fit within launchd's exit timeout]
z3_priv_takeback() {
  local bad=0 key old_pid deadline policy=skipped chrome=skipped smb=false anchor=false back=false again=false before=true
  [ -n "$priv_policy_on" ] || { echo "not checkable in full: the WebRTC check did not leave the policy applied"; bad=1; }
  [ -n "$priv_chrome_reset" ] || { echo "not checkable in full: the Chrome check did not reset the country"; bad=1; }
  [ -n "$priv_smb_read" ] || { echo "not checkable in full: the SMB names were not read before install"; bad=1; }
  for key in NetBIOSName ServerDescription; do
    priv_smb_expected "$key" >"$work/priv-smb-expected-$key"
    [ "$(cat "$work/priv-smb-expected-$key")" != unreadable ] || { echo "the helper's record could not be read"; bad=1; }
    # A fresh install recorded a key that was set as it was before install: what the take-back
    # puts back. One that was not set is never created by the helper, nor recorded: it stays as
    # netbiosd has it.
    if [ -z "$released" ] && [ -n "$priv_smb_read" ] && [ "$(cat "$work/priv-smb-$key")" != absent ] \
       && ! cmp -s "$work/priv-smb-expected-$key" "$work/priv-smb-$key"; then
      before=false
    fi
  done
  [ "$before" = true ] || { echo "the record's SMB originals are not the names as they were before install"; bad=1; }
  old_pid="$(helper_pid)"
  [ -n "$old_pid" ] || { echo "the helper does not run"; return 1; }
  sudo -n launchctl bootout "system/$label" >/dev/null 2>&1 || { echo "launchctl bootout failed"; bad=1; }
  deadline=$((SECONDS + 60))
  while sudo -n kill -0 "$old_pid" 2>/dev/null; do
    [ "$SECONDS" -lt "$deadline" ] || { echo "the helper did not exit within 60 s of the bootout"; bad=1; break; }
    sleep 0.5
  done
  if [ -n "$priv_policy_read" ]; then
    policy=false
    [ "$(priv_policy_same "$work/priv-policy-pristine.json")" = yes ] && policy=true
    [ "$policy" = true ] || { echo "after the bootout the browsers' keys are not as before the fix"; bad=1; }
  fi
  if [ -n "$priv_chrome_reset" ]; then
    chrome=false
    [ "$(priv_local_state back)" = yes ] && chrome=true
    [ "$chrome" = true ] || { echo "after the bootout Chrome's country keys are not back"; bad=1; }
  fi
  if lan_wait 15 ok priv_smb_as expected; then smb=true; else echo "after the bootout the SMB names are not as the record's originals say"; bad=1; fi
  [ "$(priv_anchor_lines)" -eq 0 ] && anchor=true
  [ "$anchor" = true ] || { echo "after the bootout the tunnel guard's anchor holds rules"; bad=1; }
  # Back as the installer would have it, whatever the above found.
  sudo -n launchctl bootstrap system "$daemon_plist" >/dev/null 2>&1 || { echo "launchctl bootstrap failed"; bad=1; }
  if wait_status "isinstance(s.get('fixes'), dict)" 90 priv-takeback-back; then
    back=true
    if wait_status "s.get('fixes', {}).get('genericComputerName') == 'applied' and ('$priv_policy_on' == '' or s.get('fixes', {}).get('browserWebRTCPolicy') == 'applied')" \
         120 priv-takeback-again \
       && lan_wait 30 ok priv_smb_generic_ok \
       && { [ -z "$priv_policy_on" ] || lan_wait 30 yes priv_policy_same "$work/priv-policy-on.json"; }; then
      again=true
    else
      echo "the wanted fixes did not apply again after the bootstrap (SMB names $(priv_smb_label NetBIOSName), $(priv_smb_label ServerDescription))"; bad=1
    fi
  else
    echo "the helper did not answer after the bootstrap"; bad=1
  fi
  # Reset again, for the uninstaller to put back (priv_left_after_uninstall).
  if [ -n "$priv_chrome_reset" ] && [ "$back" = true ]; then
    sudo -n "$helper" admin reset-browser-country chrome >/dev/null || { echo "the second reset failed"; bad=1; }
    lan_wait 20 yes priv_local_state gone || { echo "the second reset left the keys"; bad=1; }
  fi
  z3_fact privTakeBack "policy=$policy" "chrome=$chrome" "smb:=$smb" "smbOriginalsAsBeforeInstall:=$before" "anchorEmpty:=$anchor" \
    "answeredAgain:=$back" "appliedAgain:=$again"
  [ "$bad" -eq 0 ]
}

# Wi-Fi off while protected, on a runner without Wi-Fi: it waits, and changes nothing.
z3_priv_wifi() {
  local bad=0 with without word wired recorded=false
  if networksetup -listallhardwareports 2>/dev/null | grep -q -E '^Hardware Port: (Wi-Fi|AirPort)$'; then
    echo "not run: this runner has a Wi-Fi interface, and the check is written for one without"
    return 1
  fi
  helper_status "$data/z3-status-priv-wifi-0.json" || { echo "the helper did not answer admin status"; return 1; }
  with="$(lan_fixes_with "$data/z3-status-priv-wifi-0.json" wifiOffWhileProtected)"
  without="$(lan_fixes_without "$data/z3-status-priv-wifi-0.json" wifiOffWhileProtected)"
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $with || { echo "the fixes could not be chosen"; return 1; }
  wait_status "s.get('fixes', {}).get('wifiOffWhileProtected') == 'pending' and s.get('wifiPower') == 'noWiFi'" 60 priv-wifi-on || bad=1
  word="$(status_value "$data/z3-status-priv-wifi-on.json" wifiPower)"
  wired="$(status_value "$data/z3-status-priv-wifi-on.json" wiredNetwork)"
  priv_record_says "bool(o.get('wifiPower'))" && recorded=true
  [ "$recorded" = false ] || { echo "the record holds a Wi-Fi power on a Mac without Wi-Fi"; bad=1; }
  # shellcheck disable=SC2086
  set_fixes $without || { echo "the fixes could not be chosen"; return 1; }
  wait_status "'wifiOffWhileProtected' not in s.get('fixes', {}) and not s.get('wifiPower')" 60 priv-wifi-off || bad=1
  z3_fact privWiFi "waits=${word:-none}" "wiredNetwork=${wired:-unknown}" "recorded:=$recorded"
  [ "$bad" -eq 0 ]
}

# The tunnel guard (opt-in), with the run's VPN up. Once the fix is wanted, every way out of this
# function goes through its end: the fix off, the anchor empty, the host route gone, the exit
# confirmed again.
# [需核实: that `route -n add -host` gives a row netstat -rn flags static (UGHS) and the helper
# takes it for a node (TunnelGuard.nodes); that the helper finds the resolvers safe with the
# service's DNS on 198.18.0.2 (routed into utun), else it waits dnsOnPhysical; that ping's -b binds
# to the interface on 15, 26 and 27; that the agent does not confirm the exit from a state carried
# over from before the apply (TunnelGuardFix.noteAgentExit), else (c) finds the rules standing]
z3_priv_tunnel_guard() {
  local bad=0 device router with without refs_before refs_on block_before block_after node_before node_after
  local dropped=false passed=false word_paused="" word_down="" word_back="" word_revoked="" applied_at=0 took=-1 on=""
  device="$(physical_interface)"
  router="$(lan_router)"
  [ -n "$device" ] && [ -n "$router" ] || { echo "no physical interface or router"; return 1; }
  case "$(tunnel_interface)" in utun*) ;; *) echo "not checkable: the run's VPN does not carry the traffic"; return 1 ;; esac
  helper_status "$data/z3-status-priv-guard-0.json" || { echo "the helper did not answer admin status"; return 1; }
  status_says "$data/z3-status-priv-guard-0.json" "'tunnelOutsideBlocked' not in s.get('fixes', {})" \
    || { echo "the opt-in guard is reported before anyone wanted it"; bad=1; }
  with="$(lan_fixes_with "$data/z3-status-priv-guard-0.json" tunnelOutsideBlocked)"
  without="$(lan_fixes_without "$data/z3-status-priv-guard-0.json" tunnelOutsideBlocked)"
  [ "$(priv_anchor_lines)" -eq 0 ] || { echo "the anchor holds rules before the guard is wanted"; bad=1; }
  # A VPN client's route to its server: a static host route through the physical router.
  sudo -n route -n delete -host "$priv_node" >/dev/null 2>&1
  sudo -n route -n add -host "$priv_node" "$router" >/dev/null 2>&1 || { echo "the test node's host route could not be added"; return 1; }
  priv_route_added=1
  refs_before="$(lan_references)"
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $with || { echo "the fixes could not be chosen"; bad=1; }
  if wait_status "s.get('fixes', {}).get('tunnelOutsideBlocked') == 'applied'" 60 priv-guard-on; then
    on=1
  else
    echo "the guard was not applied; it waits: $(status_value "$data/z3-status-priv-guard-on.json" tunnelGuard)"; bad=1
  fi
  if [ -n "$on" ]; then
    [ "$(priv_anchor_blocks)" -gt 0 ] || { echo "the anchor holds no block"; bad=1; }
    refs_on="$(lan_references)"
    [ "${refs_on:-0}" -gt "${refs_before:-0}" ] || { echo "pf holds no reference of the guard's"; bad=1; }
    block_before="$(priv_packets "$device" block)"
    node_before="$(priv_packets "$device" node)"
    ping -b "$device" -c 2 -t 2 "$priv_outside" >/dev/null 2>&1
    ping -b "$device" -c 2 -t 2 "$priv_node" >/dev/null 2>&1
    block_after="$(priv_packets "$device" block)"
    node_after="$(priv_packets "$device" node)"
    if priv_grew "$block_before" "$block_after"; then dropped=true; else echo "the block rule did not count the ping outside the tunnel ($block_before, then $block_after)"; bad=1; fi
    if priv_grew "$node_before" "$node_after"; then passed=true; else echo "the node's pass rule did not count the ping to the node ($node_before, then $node_after)"; bad=1; fi
    z3_fact privTunnelGuard "phase=on" "blockCounted:=$dropped" "nodePassed:=$passed" "referencesBefore:=${refs_before:-0}" "referencesOn:=${refs_on:-0}"

    # (a) A captive-login pause, and its end.
    sudo -n "$helper" admin pause-tunnel-guard 1 >/dev/null || { echo "admin pause-tunnel-guard 1 failed"; bad=1; }
    lan_wait 10 0 priv_anchor_lines || { echo "the anchor still holds rules 10 s into a pause"; bad=1; }
    helper_status "$data/z3-status-priv-guard-paused.json" && word_paused="$(status_value "$data/z3-status-priv-guard-paused.json" tunnelGuard)"
    sudo -n "$helper" admin pause-tunnel-guard 0 >/dev/null || { echo "admin pause-tunnel-guard 0 failed"; bad=1; }
    wait_status "s.get('fixes', {}).get('tunnelOutsideBlocked') == 'applied'" 30 priv-guard-resumed \
      || { echo "the guard was not applied again when the pause ended"; bad=1; }

    # (b) The tunnel down while the apply waits for its confirmation: taken back at once, and
    # counted as unconfirmed, so that it is not loaded again as soon as the tunnel is back.
    stop_client
    lan_wait 5 0 priv_anchor_lines || { echo "the anchor still holds rules 5 s after the tunnel went down"; bad=1; }
    helper_status "$data/z3-status-priv-guard-down.json" && word_down="$(status_value "$data/z3-status-priv-guard-down.json" tunnelGuard)"
    start_client "Z3 Node A" || { echo "the client core did not start again"; bad=1; }
    sleep 10
    helper_status "$data/z3-status-priv-guard-tunnel-back.json" && word_back="$(status_value "$data/z3-status-priv-guard-tunnel-back.json" tunnelGuard)"
    [ "$(priv_anchor_lines)" -eq 0 ] || { echo "the guard was loaded again as soon as the tunnel was back (it waits: ${word_back:-none})"; bad=1; }
    z3_fact privTunnelGuard "phase=pauseAndDrop" "paused=${word_paused:-none}" "tunnelDown=${word_down:-none}" "tunnelBack=${word_back:-none}"

    # (c) Off and on again (forgets the failure), then nothing can confirm it: the local node's
    # own traffic leaves by the physical interface and is dropped. Revoked within the
    # confirmation window and some slack, the references as before.
    # shellcheck disable=SC2086
    set_fixes $without || bad=1
    wait_status "'tunnelOutsideBlocked' not in s.get('fixes', {})" 30 priv-guard-reset || bad=1
    # shellcheck disable=SC2086
    set_fixes $with || bad=1
    if wait_status "s.get('fixes', {}).get('tunnelOutsideBlocked') == 'applied'" 60 priv-guard-again; then
      # TunnelGuard.confirmWindow (90 s) and 45 s for the helper's next look.
      applied_at=$SECONDS
      if lan_wait 135 0 priv_anchor_lines; then
        took=$((SECONDS - applied_at))
      else
        echo "the guard stood more than 135 s with nothing able to confirm the exit"; bad=1
      fi
      lan_wait 15 "$refs_before" lan_references || { echo "pf's references are not as before after the revoke"; bad=1; }
      wait_status "s.get('fixes', {}).get('tunnelOutsideBlocked') != 'applied' and s.get('tunnelGuard')" 15 priv-guard-revoked || bad=1
      word_revoked="$(status_value "$data/z3-status-priv-guard-revoked.json" tunnelGuard)"
    else
      # Turning the fix off forgets an unconfirmed apply (TunnelGuard.noteNotWanted): "holding"
      # here means it did not.
      echo "the guard was not applied again after the fix was turned off and on; it waits: $(status_value "$data/z3-status-priv-guard-again.json" tunnelGuard)"
      bad=1
    fi
    z3_fact privTunnelGuard "phase=unconfirmed" "revokedAfter:=$took" "waits=${word_revoked:-none}"
  fi

  # (d) Off: nothing of it left; the run's VPN as the checks after this one need it.
  # shellcheck disable=SC2086
  set_fixes $without || { echo "the fixes could not be chosen"; bad=1; }
  lan_wait 10 0 priv_anchor_lines || { echo "the anchor still holds rules with the guard off"; bad=1; }
  wait_status "'tunnelOutsideBlocked' not in s.get('fixes', {}) and not s.get('tunnelGuard')" 30 priv-guard-off || bad=1
  lan_wait 15 "$refs_before" lan_references || { echo "pf's references are not as before with the guard off"; bad=1; }
  priv_record_says "not (o.get('tunnelGuard') or {}).get('token')" || { echo "the record still holds pf's token of the guard"; bad=1; }
  priv_route_remove
  case "$(tunnel_interface)" in utun*) ;; *) start_client "Z3 Node A" || bad=1 ;; esac
  wait_status "s.get('exit', {}).get('state') == 'confirmed'" 300 priv-guard-follow || { echo "the exit was not confirmed again after the guard"; bad=1; }
  z3_fact privTunnelGuard "phase=off" "ok:=$([ "$bad" -eq 0 ] && echo true || echo false)"
  [ "$bad" -eq 0 ]
}

# priv_left_after_uninstall  Nothing of 0.4.6's fixes left after the uninstaller.
priv_left_after_uninstall() {
  local bad=0
  [ "$(priv_anchor_lines)" -eq 0 ] || { echo "left: rules in the tunnel guard's pf anchor"; bad=1; }
  if sudo -n test -e "$priv_undo"; then echo "left: the undo list"; bad=1; fi
  if [ -n "$priv_policy_read" ] && ! lan_wait 15 yes priv_policy_same "$work/priv-policy-pristine.json"; then
    echo "left: the browsers' WebRTC keys are not as before the fix"; bad=1
  fi
  if [ -n "$priv_chrome_reset" ] && [ "$(priv_local_state back)" != yes ]; then
    echo "left: Chrome's country keys are not as before the reset"; bad=1
  fi
  if [ -n "$priv_smb_read" ] && ! lan_wait 15 ok priv_smb_as_before; then
    echo "left: the SMB names are not as before install (NetBIOS name $(priv_smb_label NetBIOSName), description $(priv_smb_label ServerDescription))"; bad=1
  fi
  [ "$bad" -eq 0 ]
}

# priv_smb_as_before  "ok" while both SMB keys are as before install (absent stays absent).
priv_smb_as_before() {
  if [ "$(priv_smb NetBIOSName)" = "$(cat "$work/priv-smb-NetBIOSName" 2>/dev/null)" ] \
     && [ "$(priv_smb ServerDescription)" = "$(cat "$work/priv-smb-ServerDescription" 2>/dev/null)" ]; then
    echo ok
  else
    echo no
  fi
}

# priv_clean_up  On every exit, after the helper is gone and before the work folder goes: the
# tunnel anchor flushed, the host route removed, Chrome's Local State and the browsers'
# preference domains as the runner had them.
priv_clean_up() {
  sudo -n pfctl -a "$priv_anchor" -F all >/dev/null 2>&1
  priv_route_remove
  priv_chrome_put_back
  priv_domains_put_back
  return 0
}
