# shellcheck shell=bash disable=SC2154,SC2024
# The privacy fixes of 0.4.6 on the hosted Mac of ci/z3.sh (sourced after z3's helpers and
# ci/z3lan.sh, whose lan_wait, lan_fixes_with/without, lan_router and lan_references it uses; each
# z3_priv_* is one of its checks). The runners have Ethernet, no Wi-Fi, Chrome and Firefox.
#
#   smb before    before the install (right after the field's names): the SMB server's NetBIOSName
#                 and ServerDescription as netbiosd settled them (both reflect the field's name, or
#                 both read the same for 15 s; 45 s at most), kept in the run's work
#                 folder only (never in data/), each "set" or "absent" in the facts ("absent" only
#                 when defaults says the key does not exist; a key that cannot be read fails it)
#   smb names     0.4.6's own SMB handling, also on a Mac updated from 0.4.4 (whose names were
#                 generic already, so that nothing of the keys would be recorded): the generic
#                 name turned off until the computer name is the field's again and the SMB keys
#                 settled (as before install); the keys kept as they read then (the clean-up puts
#                 them back), and personal values written as root (NetBIOSName the field computer
#                 name's upper-case NetBIOS form, ServerDescription a personal label netbiosd never
#                 derives of a name: never one of the generic name's, and the description never
#                 one of the field name's either); the generic name on again. Then the record holds
#                 both written values as the SMB originals, and each key holds a value the helper
#                 takes for its own (FixPlan.smbOurs and isSMBOurs: the NetBIOS form of the
#                 generic name it writes, upper case, at most 15, A-Z 0-9 '-', and the name itself
#                 for the description; or the forms netbiosd may derive, or those numbered), which
#                 one recorded as a label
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
#                 the policy keys back as before the fix; the SMB names left as they were (the
#                 generic name's forms: the stop takes back nothing of them since round 8) and
#                 still on record as the values written while the fix was off, before and after
#                 the bootout; Chrome's country keys left as the reset left them (none of the
#                 three) and still on record. The SMB keys are read from the bootout on
#                 (launchctl bootout runs in the background, as the stop runs while it waits; also
#                 while the old helper exits) and for 15 s after its exit, every reading as before
#                 the bootout; absent or anything else fails it at once (a deletion netbiosd
#                 refills is still a deletion), judged before the policy and Chrome's keys are
#                 looked at; the tunnel anchor, given a harmless rule before the bootout, flushed
#                 by the stop; bootstrapped again (retried for 30 s, the old helper's pid never
#                 taken for a new one; a helper that does not come back or does not answer fails
#                 it, and every later check is not run), the wanted fixes apply again: the policy
#                 keys set (the new helper's first run, which the take-back made necessary), then
#                 the SMB names the generic name's for 15 s on end and the written values on record
#                 still; Chrome's keys still as the reset left them and on record, for the
#                 uninstaller to put back
#   wifi          wifiOffWhileProtected on a Mac without Wi-Fi: it waits (noWiFi), nothing is
#                 recorded (the record read) or changed; off again
#   tunnel guard  tunnelOutsideBlocked with the run's VPN up, a static host route of a TEST-NET
#                 node (192.0.2.10) through the physical router standing for a client's route to
#                 its server (the run's own node is on 127.0.0.1, which the guard cannot find):
#                 applied within 60 s, the anchor com.apple/251.ZoneCloakTunnel holds its block and
#                 pf one more reference; a ping bound to the physical interface to 198.51.100.7
#                 counts on the block rule, one to the node on the node's pass rule. Then
#                 (a) a captive-login pause (admin pause-tunnel-guard 1) empties the anchor within
#                     10 s, its end (0) applies it again;
#                 (b) the tunnel down (the client core stopped) empties it within 5 s; with the core
#                     back the guard holds (an apply cut by the drop counts as unconfirmed): the
#                     fix pending, waiting "holding", the anchor empty;
#                 (c) after the fix off and on again (which forgets the failure and the hold, also
#                     with nothing of the guard on record) it is applied at once; no measurement
#                     after the apply can confirm it (the local node's own traffic leaves by the
#                     physical interface and is dropped), so the anchor is empty within 90 + 45 s,
#                     pf's references as before, the failure counted and the guard held (pending,
#                     "holding") over the next readings;
#                 (d) off: the anchor empty, the references as before, no token in the record; the
#                     host route removed and the exit confirmed again for the checks after it
#   uninstall     (priv_left_after_uninstall, in z3's uninstall check) the tunnel anchor empty, no
#                 undo list, the policy keys as before the fix, Chrome's keys as before the reset,
#                 the SMB names as on record: the values written while the fix was off, written
#                 over netbiosd's derivation of the restored name, never absent; both keys' labels
#                 read every 2 s for 20 s from the uninstaller's end (in the background, started
#                 by z3_uninstall: priv_smb_seen_start), the sequence of each in the
#                 facts (labels only: "never written" told from "written, then overwritten"), the
#                 last reading judged; with no SMB originals on record (the SMB check failed
#                 before), the same sequence recorded, not checkable, and failed
#
# What is recorded is labels, counts and booleans: never an address, a name, an interface or a
# country (the values compared are kept in the work folder, which the clean-up removes). Whatever
# this file changes is put back on every exit by priv_clean_up: the anchor flushed, the host route
# removed, the SMB keys as they read before this file wrote them, Chrome's Local State and the
# browsers' preference domains as the runner had them.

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
# The SMB keys as they read before z3_priv_smb wrote personal values into them (priv_smb_put_back
# writes them back), and whether it wrote them: $work/priv-smb-pristine-<key> and
# $work/priv-smb-written-<key>, as priv_smb prints a reading.
priv_smb_saved=""
priv_smb_written=""
# Whether the helper's record held both written values as its SMB originals when last read (set
# by z3_priv_smb, set or cleared by z3_priv_takeback after the bootstrap): what the uninstaller is
# to put back (priv_left_after_uninstall).
priv_smb_on_record=""
priv_policy_read=""
priv_policy_on=""
priv_domains_saved=""
priv_chrome_saved=""
priv_chrome_made=""
priv_chrome_reset=""
priv_route_added=""

# --- small things ------------------------------------------------------------------------------------

# priv_smb KEY  One key of the SMB server's preferences as root reads them, told apart as the helper
# tells them (HelperExec046.defaultsString): "value:<text>", "absent" only when defaults says the
# key does not exist, "unreadable" for anything else (sudo refused, a plist that does not read, a
# dictionary or an array, 10 s gone). The text never leaves the script.
priv_smb() {
  local value status=0 errors="$work/priv-smb-errors"
  value="$(bounded 10 sudo -n /usr/bin/defaults read "$priv_smb_domain" "$1" 2>"$errors")" || status=$?
  if [ "$status" -eq 0 ]; then
    case "$value" in
      "{"*"}" | "("*")") echo unreadable ;;
      *) printf 'value:%s\n' "$value" ;;
    esac
  elif [ "$status" -ne 124 ] && grep -q "does not exist" "$errors" 2>/dev/null; then
    echo absent
  else
    echo unreadable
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

# priv_smb_form NAME KEY FOUND  Which of the helper's own values for the computer name NAME a
# reading FOUND of KEY ("value:<text>", as priv_smb prints it) is, as the helper judges it
# (FixPlan.smbOurs and FixPlan.isSMBOurs, for the generic name: NAME without the " (n)" macOS
# adds to a name another device uses): "helperForm" (what the helper writes into KEY: the NetBIOS
# form for NetBIOSName, the generic name for ServerDescription), "netbiosdForm" (another value of
# smbOurs: the generic name, or its local host name cut to 15 as it is, in upper or lower case,
# which netbiosd may have derived itself), "numbered" (one of them numbered as macOS numbers a
# name in use), "spelled" (netbiosd's own spelling of the name, FixPlan.netbiosdDerives: at most 15
# characters, the name's letters and digits from its start in either case, any separators, all of
# it or a cut of at least 12), or "no". The helper leaves any of these but "no" as it is.
priv_smb_form() {
  python3 -c 'import sys
name, key, found = sys.argv[1:4]
def numbered(value, base, open_, close):
    head = base + open_
    if len(value) <= len(head) + len(close) or not value.startswith(head) or not value.endswith(close):
        return False
    number = value[len(head):len(value) - len(close)]
    return len(number) <= 4 and not number.startswith("0") and all("0" <= ch <= "9" for ch in number)
def local_host(text):
    out, hyphen = "", True
    for ch in text:
        if ch.isascii() and ch.isalnum():
            out += ch
            hyphen = False
        elif ch in " -":
            if not hyphen:
                out += "-"
            hyphen = True
    return out[:63].rstrip("-") or "Mac"
def netbios(text):
    return local_host(text).upper()[:15].rstrip("-") or "MAC"
generic = name
if name.endswith(")") and " (" in name and numbered(name, name[:name.rindex(" (")], " (", ")"):
    generic = name[:name.rindex(" (")]
local = local_host(generic)[:15]
ours = {generic, netbios(generic), local, local.upper(), local.lower()}
def fold(text):
    return "".join(ch for ch in text if ch.isascii() and ch.isalnum()).upper()
def derives(value, base):
    mine, whole = fold(value), fold(base)
    return 0 < len(value) <= 15 and mine != "" and whole.startswith(mine) and (mine == whole or len(value) >= 12)
def unnumbered(value):
    for open_, close in ((" (", ")"), ("-", "")):
        if value.endswith(close) and open_ in value:
            head = value[:value.rindex(open_)]
            if head and numbered(value, head, open_, close):
                return head
    return value
value = found[len("value:"):] if found.startswith("value:") else None
if value is None:
    print("no")
elif value == (netbios(generic) if key == "NetBIOSName" else generic):
    print("helperForm")
elif value in ours:
    print("netbiosdForm")
elif numbered(value, generic, " (", ")") or any(numbered(value, one, "-", "") for one in ours):
    print("numbered")
elif derives(unnumbered(value), generic):
    print("spelled")
else:
    print("no")' "$1" "$2" "$3"
}

# priv_smb_shape NAME FOUND  A label of how a reading FOUND of NetBIOSName ("value:<text>") spells
# NAME, never the value: "<case>-<separators>-<cut>-<length>", the case upper, lower, mixed or
# none; the separators found ("space", "hyphen", "apostrophe", "underscore", "other", joined by
# "+", or "none"); "whole", "cut" or "notOfName" (FixPlan.netbiosdDerives); the length in
# characters. "absent" or "unreadable" as priv_smb prints them. netbiosd's exact spelling of a
# long name with an apostrophe is not known [需核实]: this records its shape.
priv_smb_shape() {
  python3 -c 'import sys
name, found = sys.argv[1:3]
if not found.startswith("value:"):
    print(found); sys.exit(0)
value = found[len("value:"):]
letters = [ch for ch in value if ch.isascii() and ch.isalpha()]
case = "none" if not letters else "upper" if all(ch.isupper() for ch in letters) else "lower" if all(ch.islower() for ch in letters) else "mixed"
kinds = {" ": "space", "-": "hyphen", "\x27": "apostrophe", "_": "underscore"}
seps = sorted({kinds.get(ch, "other") for ch in value if not (ch.isascii() and ch.isalnum())}) or ["none"]
def fold(text):
    return "".join(ch for ch in text if ch.isascii() and ch.isalnum()).upper()
mine, whole = fold(value), fold(name)
cut = "notOfName" if not mine or not whole.startswith(mine) else "whole" if mine == whole else "cut"
print("%s-%s-%s-%d" % (case, "+".join(seps), cut, len(value)))' "$1" "$2"
}

# priv_smb_generic_ok  "ok" while both keys hold one of the helper's own values for the computer
# name (priv_smb_form), and that name is no longer the field's: judged against the field's name
# itself, netbiosd's forms of it would pass for the helper's own when the name fix did nothing.
# Both keys are judged: z3_priv_smb wrote both, so neither may be absent.
priv_smb_generic_ok() {
  local computer key
  computer="$(name_value ComputerName)"
  [ -n "$computer" ] || { echo no; return 0; }
  case "$computer" in *Jane* | *Appleseed*) echo no; return 0 ;; esac
  [ "$computer" != "$field_computer" ] || { echo no; return 0; }
  for key in NetBIOSName ServerDescription; do
    [ "$(priv_smb_form "$computer" "$key" "$(priv_smb "$key")")" != no ] || { echo no; return 0; }
  done
  echo ok
}

# priv_smb_label KEY  What the key holds, as a label: written (what z3_priv_smb wrote while the fix
# was off), helperForm, netbiosdForm or numbered (one of the helper's own values, priv_smb_form),
# absent, unreadable, beforeInstall or other.
priv_smb_label() {
  local found form
  found="$(priv_smb "$1")"
  case "$found" in
    absent | unreadable) echo "$found"; return 0 ;;
  esac
  if [ "$found" = "$(cat "$work/priv-smb-written-$1" 2>/dev/null)" ]; then echo written; return 0; fi
  form="$(priv_smb_form "$(name_value ComputerName)" "$1" "$found")"
  if [ "$form" != no ]; then echo "$form"
  elif [ "$found" = "$(cat "$work/priv-smb-$1" 2>/dev/null)" ]; then echo beforeInstall
  else echo other
  fi
}

# priv_smb_checkable  Whether z3_priv_smb wrote personal values into both SMB keys: only then is
# there something of 0.4.6's own SMB handling to compare (the record's originals, the take-back,
# the uninstaller), also on a Mac updated from a version whose names were generic already.
priv_smb_checkable() {
  [ -n "$priv_smb_written" ] || return 1
  case "$(cat "$work/priv-smb-written-NetBIOSName" 2>/dev/null)" in value:*) ;; *) return 1 ;; esac
  case "$(cat "$work/priv-smb-written-ServerDescription" 2>/dev/null)" in value:*) ;; *) return 1 ;; esac
}

# priv_smb_on_record_now  "yes" when the helper's record holds both SMB originals as values equal
# to what z3_priv_smb wrote ($work/priv-smb-written-<key>), "no" otherwise (an entry missing, held
# as not set, or another value), "unreadable" when the record cannot be read. Nothing is printed
# of the values.
priv_smb_on_record_now() {
  sudo -n cat "$priv_record" 2>/dev/null | python3 -c 'import json, sys
try:
    o = json.load(sys.stdin).get("originals") or {}
except Exception:
    print("unreadable")
    sys.exit()
ok = True
for key, path in zip(("NetBIOSName", "ServerDescription"), sys.argv[1:3]):
    try:
        written = open(path, encoding="utf-8").read().rstrip("\n")
    except Exception:
        written = ""
    entry = o.get("smb" + key)
    value = entry.get("value") if isinstance(entry, dict) else None
    ok = ok and written.startswith("value:") and isinstance(value, str) and "value:" + value == written
print("yes" if ok else "no")' "$work/priv-smb-written-NetBIOSName" "$work/priv-smb-written-ServerDescription"
}

# priv_steady LIMIT HOLD WANT COMMAND...  COMMAND prints WANT within LIMIT seconds, and then on every
# reading for HOLD seconds on end; a reading that is not WANT in that time fails it at once.
priv_steady() {
  local limit="$1" hold="$2" want="$3" ends
  shift 3
  lan_wait "$limit" "$want" "$@" || return 1
  ends=$((SECONDS + hold))
  while [ "$SECONDS" -lt "$ends" ]; do
    sleep 1
    [ "$("$@")" = "$want" ] || return 1
  done
}

# priv_smb_as PREFIX  "ok" while both keys read and are as the files $work/PREFIX<key> say (a key
# that cannot be read is never as anything).
priv_smb_as() {
  local key found
  for key in NetBIOSName ServerDescription; do
    found="$(priv_smb "$key")"
    if [ "$found" = unreadable ] || [ "$found" != "$(cat "$work/$1$key" 2>/dev/null)" ]; then
      echo no
      return 0
    fi
  done
  echo ok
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

# priv_smb_record_clear  "yes" when the helper's record holds no SMB original (neither
# smbNetBIOSName nor smbServerDescription among its originals: with the generic name off, its own
# restore is done and forgotten), "no" while one is there, "unreadable" when the record cannot be
# read.
priv_smb_record_clear() {
  local status=0
  priv_record_says "'smbNetBIOSName' not in o and 'smbServerDescription' not in o" || status=$?
  case "$status" in
    0) echo yes ;;
    1) echo no ;;
    *) echo unreadable ;;
  esac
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

# priv_smb_follows_field  Whether both keys already reflect the field's computer name: each one of
# the forms netbiosd may derive of it (priv_smb_form, with the field's name for the generic one).
# Both: they are separate keys, and nothing shows that netbiosd writes them together, so a
# NetBIOSName that has followed says nothing of ServerDescription.
priv_smb_follows_field() {
  [ "$(priv_smb_form "$field_computer" NetBIOSName "$(priv_smb NetBIOSName)")" != no ] \
    && [ "$(priv_smb_form "$field_computer" ServerDescription "$(priv_smb ServerDescription)")" != no ]
}

# priv_settle_seconds / priv_settle_limit  The SMB names count as settled before install once
# both keys reflect the field's name, or once both have read the same for priv_settle_seconds
# (HelperFixes.netbiosdFollow is 10 s; netbiosd is given 15), within priv_settle_limit.
priv_settle_seconds=15
priv_settle_limit=45

# priv_smb_settle [stable]  Until the SMB keys settled after the names changed: both reflect the
# field's name (priv_smb_follows_field; not with "stable", where netbiosd may still write another
# form of it), or both read the same for priv_settle_seconds; within priv_settle_limit. Sets
# priv_settled to fieldName or stable; empty, and 1, when they did not settle.
priv_settled=""
priv_smb_settle() {
  local deadline=$((SECONDS + priv_settle_limit)) since=$SECONDS last now
  priv_settled=""
  last="$(priv_smb_both)"
  while [ "$SECONDS" -lt "$deadline" ]; do
    if [ "${1:-}" != stable ] && priv_smb_follows_field; then priv_settled=fieldName; return 0; fi
    if [ $((SECONDS - since)) -ge "$priv_settle_seconds" ]; then priv_settled=stable; return 0; fi
    sleep 1
    now="$(priv_smb_both)"
    if [ "$now" != "$last" ]; then
      last="$now"
      since=$SECONDS
    fi
  done
  return 1
}

# Before the install, once the field's names are set: the SMB names as netbiosd settled them,
# kept in the work folder. Neither key may be unreadable: "absent" is said only when defaults says
# so.
z3_priv_smb_before() {
  local nb sd settled shape
  priv_smb_settle || { echo "the SMB names did not settle within $priv_settle_limit s of the field's names"; return 1; }
  settled="$priv_settled"
  priv_smb NetBIOSName >"$work/priv-smb-NetBIOSName" || return 1
  priv_smb ServerDescription >"$work/priv-smb-ServerDescription" || return 1
  nb="$(cat "$work/priv-smb-NetBIOSName")"
  sd="$(cat "$work/priv-smb-ServerDescription")"
  case "$nb" in value:*) nb="set" ;; esac
  case "$sd" in value:*) sd="set" ;; esac
  shape="$(priv_smb_shape "$field_computer" "$(cat "$work/priv-smb-NetBIOSName")")"
  z3_fact privSMB "phase=beforeInstall" "netBIOSName=$nb" "serverDescription=$sd" "settled=$settled" "netBIOSShape=$shape"
  if [ "$nb" = unreadable ] || [ "$sd" = unreadable ]; then
    echo "the SMB server's preferences could not be read as root (NetBIOS name $nb, description $sd)"
    return 1
  fi
  priv_smb_read=1
}

# priv_names_field  "yes" while the computer name is the field's.
priv_names_field() {
  if [ "$(name_value ComputerName)" = "$field_computer" ]; then echo yes; else echo no; fi
}

# priv_smb_personal_description  The ServerDescription z3_priv_smb writes: a person's own value,
# which netbiosd never derives of a computer name (it follows a restored name: run 8392880c), and
# in no form of the generic name or of the field computer name (FixPlan.smbOurs), so that after
# the uninstaller only the record's original put back can read so. Kept in the work folder only.
priv_smb_personal_description="Jane Appleseed's Files"

# priv_smb_write  The SMB keys as they read now, kept once (what priv_smb_put_back writes back on
# every exit), then personal values written into them as root, the way the helper writes them
# (defaults write -string): NetBIOSName the field computer name's NetBIOS form
# (priv_netbios_form), ServerDescription priv_smb_personal_description; neither is one of the
# generic name's (FixPlan.smbOurs), so the helper takes both for the user's. Refused while a key
# cannot be read: there would be nothing to put back.
priv_smb_write() {
  local key value
  if [ -z "$priv_smb_saved" ]; then
    for key in NetBIOSName ServerDescription; do
      priv_smb "$key" >"$work/priv-smb-pristine-$key"
      [ "$(cat "$work/priv-smb-pristine-$key")" != unreadable ] || return 1
    done
    priv_smb_saved=1
  fi
  printf 'value:%s\n' "$(priv_netbios_form "$field_computer")" >"$work/priv-smb-written-NetBIOSName"
  printf 'value:%s\n' "$priv_smb_personal_description" >"$work/priv-smb-written-ServerDescription"
  for key in NetBIOSName ServerDescription; do
    value="$(cat "$work/priv-smb-written-$key")"
    sudo -n /usr/bin/defaults write "$priv_smb_domain" "$key" -string "${value#value:}" >/dev/null 2>&1 || return 1
  done
  priv_smb_written=1
}

# 0.4.6's own SMB handling, on whatever Mac this is. After an update from 0.4.4 the names were
# generic before 0.4.6 took over and netbiosd had followed: nothing of the keys is the user's
# then, nothing is recorded, and a helper without any SMB code would pass. So the generic name is
# turned off (the names back as the record's originals say: the field's), the SMB keys are given
# personal values as root once netbiosd is done with the names, and the generic name is turned on
# again: the helper records both values as the user's (HelperFixes.smbOriginal: a value that is
# not one of the generic name's), and the keys then hold one of its own values (the helper waits
# up to HelperFixes.netbiosdFollow for netbiosd, then writes what it did not; FixPlan.smbOurs,
# isSMBOurs), which one recorded as a label. Whatever happens once the fix is off, it is turned on
# again: every check after this one counts on it.
# [需核实: the spelling netbiosd derives by itself, when the helper finds its keys "ours" already]
z3_priv_smb() {
  local bad=0 with without back=false forgotten=false written=false recorded=false generic=false
  # The name fix as z3_fixes left it: the fixes to turn it off and on with.
  wait_status "s.get('fixes', {}).get('genericComputerName') == 'applied'" 60 priv-smb-names \
    || { echo "the generic computer name is not applied before the SMB check"; return 1; }
  with="$(lan_fixes_with "$data/z3-status-priv-smb-names.json" genericComputerName)"
  without="$(lan_fixes_without "$data/z3-status-priv-smb-names.json" genericComputerName)"
  # shellcheck disable=SC2086  # one fix per word
  set_fixes $without || { echo "the fixes could not be chosen"; return 1; }
  # (1) Off: the computer name the field's again, the keys as netbiosd leaves them (stable for
  # priv_settle_seconds: it may still be writing a form of the field's name).
  if wait_status "s.get('fixes', {}).get('genericComputerName') in (None, 'notWanted')" 60 priv-smb-off \
     && lan_wait 60 yes priv_names_field; then
    back=true
  else
    echo "with the generic name off the computer name is not the field's again"; bad=1
  fi
  # (2) Personal values, kept as they stand for a few readings: only once the helper's own restore
  # with the fix off is done (no SMB original left on record: it writes the recorded originals
  # back after the names, and forgets them), and netbiosd is done with the names.
  if [ "$back" = true ]; then
    if lan_wait 60 yes priv_smb_record_clear; then
      forgotten=true
    else
      echo "the helper's record still holds SMB originals 60 s after the generic name went off ($(priv_smb_record_clear)): its own restore is not done, and nothing is written"; bad=1
    fi
  fi
  if [ "$forgotten" = true ]; then
    if ! priv_smb_settle stable; then
      echo "the SMB names did not settle within $priv_settle_limit s of the field's names put back"; bad=1
    elif priv_smb_write && priv_steady 10 5 ok priv_smb_as priv-smb-written-; then
      written=true
    else
      echo "the personal SMB names could not be written as root, or did not stay: NetBIOS name $(priv_smb_label NetBIOSName), description $(priv_smb_label ServerDescription)"; bad=1
    fi
  fi
  # (3) On again, whatever happened above.
  # shellcheck disable=SC2086
  set_fixes $with || { echo "the fixes could not be chosen again"; bad=1; }
  wait_status "s.get('fixes', {}).get('genericComputerName') == 'applied'" 90 priv-smb-on \
    || { echo "the generic computer name is not applied again: the SMB names have nothing to follow"; bad=1; }
  # (4) The generic name's values in both keys (judged against the generic name, never the
  # field's: priv_smb_generic_ok answers no while the computer name is the field's), and the
  # written values on record as the originals.
  if lan_wait 30 ok priv_smb_generic_ok; then
    generic=true
    priv_smb_during_save
  else
    echo "the SMB names are not the generic name's: NetBIOS name $(priv_smb_label NetBIOSName), description $(priv_smb_label ServerDescription)"; bad=1
  fi
  if [ "$written" = true ]; then
    if lan_wait 10 yes priv_smb_on_record_now; then
      recorded=true
      priv_smb_on_record=1
    else
      echo "the helper's record does not hold the written SMB names as their originals ($(priv_smb_on_record_now)): 0.4.6's own SMB handling did not record them"; bad=1
    fi
  fi
  z3_fact privSMB "phase=fixes" "namesBack:=$back" "originalsForgotten:=$forgotten" "written:=$written" "recorded:=$recorded" "generic:=$generic" \
    "netBIOSName=$(priv_smb_label NetBIOSName)" "serverDescription=$(priv_smb_label ServerDescription)"
  [ "$bad" -eq 0 ]
}

# priv_smb_during_save  While protected: the generic computer name and both SMB keys as they read
# now, kept in the work folder: what the uninstaller's check tells apart (priv_smb_after_uninstall)
# once the computer name is the field's again.
priv_smb_during_save() {
  local key
  name_value ComputerName >"$work/priv-generic-name"
  for key in NetBIOSName ServerDescription; do
    priv_smb "$key" >"$work/priv-smb-during-$key"
  done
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

# priv_anchor_probe  A harmless rule (UDP to the discard port of a loopback address nothing
# listens on) for the tunnel guard's anchor: loaded before the bootout, so that an empty anchor
# afterwards shows the stop flushed it (TunnelGuardFix.flushTunnelGuardOnStop flushes it whatever
# the record holds). priv_clean_up flushes it on every exit.
priv_anchor_probe="block drop out quick on lo0 inet proto udp from any to 127.0.0.254 port 9"

# priv_bootstrap_limit  How long the helper is given to be back under launchd after a bootout.
priv_bootstrap_limit=30
# Set when the helper could not be bootstrapped again, or did not answer once it was: every later
# check is then not run (z3's check), and the clean-up tries once more before it asks for
# restore-all. Read by ci/z3.sh only.
priv_helper_lost=""

# priv_switched_off  Whether launchd keeps a "disabled" override for the helper's job (written by
# "launchctl disable"; macOS 15 to 27 list it as '"<label>" => disabled', earlier systems as
# '=> true'), asked as the installer asks (r_switched_off). A listing that cannot be read is none.
priv_switched_off() {
  local listing
  listing="$(sudo -n launchctl print-disabled system 2>/dev/null </dev/null)" || return 1
  case "$listing" in
    *"\"$label\" => disabled"* | *"\"$label\" => true"*) return 0 ;;
  esac
  return 1
}

# priv_bootstrap [OLD_PID]  The helper back under launchd as the installer has it, retried every
# 2 s for priv_bootstrap_limit (launchd may still be tearing the job down right after a bootout:
# error 5 or 37): switched on only while launchd keeps it off, bootstrapped while launchd does not
# list it, started while it is listed with no pid (priv_bootstrap_once); done once launchd shows a
# pid other than OLD_PID. The helper
# just booted out may still be listed while it exits (or hangs in its stop): its pid is no helper
# back.
priv_bootstrap() {
  local old="${1:-}" deadline=$((SECONDS + priv_bootstrap_limit)) pid
  priv_bootstrap_once "$old"
  pid="$(helper_pid)"
  while [ -z "$pid" ] || [ "$pid" = "$old" ]; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 2
    priv_bootstrap_once "$old"
    pid="$(helper_pid)"
  done
}

# priv_bootstrap_once [OLD_PID]  One try of priv_bootstrap's. A job still listed with OLD_PID is the
# old helper that did not exit at the bootout: it is ended (SIGKILL, by the pid launchd lists for
# the job), so that launchd lets the job go and the next try bootstraps it. "launchctl enable"
# writes an override of its own ('=> enabled') that no command takes away and that outlasts the
# uninstaller (z3's uninstall check finds it: H1), so it is run only for a job switched off.
priv_bootstrap_once() {
  local old="${1:-}" pid
  ! priv_switched_off || sudo -n launchctl enable "system/$label" >/dev/null 2>&1
  if ! sudo -n launchctl print "system/$label" >/dev/null 2>&1; then
    sudo -n launchctl bootstrap system "$daemon_plist" >/dev/null 2>&1
  else
    pid="$(helper_pid)"
    if [ -z "$pid" ]; then
      sudo -n launchctl kickstart "system/$label" >/dev/null 2>&1
    elif [ -n "$old" ] && [ "$pid" = "$old" ]; then
      sudo -n kill -9 "$old" >/dev/null 2>&1
    fi
  fi
  return 0
}

# priv_smb_once  One reading of both SMB keys from the bootout on: "ok" while both read as before
# the bootout ($work/priv-smb-prebootout-<key>: the generic name's forms), else "absent KEY",
# "unreadable KEY" or "other KEY" for the first that does not (a key deleted and filled again by
# netbiosd a second later was still deleted). The stop takes back nothing of the SMB names
# (StopTakeBack, round 8): while the fix is applied the computer names are generic, and the
# person's own NetBIOS name or description put back next to them would give the person away; the
# names stay generic at a stop as well. So any change from the bootout on is the stop's.
priv_smb_once() {
  local key found
  for key in NetBIOSName ServerDescription; do
    found="$(priv_smb "$key")"
    [ "$found" != "$(cat "$work/priv-smb-prebootout-$key" 2>/dev/null)" ] || continue
    case "$found" in
      absent | unreadable) echo "$found $key" ;;
      *) echo "other $key" ;;
    esac
    return 0
  done
  echo ok
}

# priv_smb_left HOLD  After the bootout, the old helper gone: both SMB keys as before the bootout
# at a reading at once and then at one a second for HOLD seconds (netbiosd follows a change of the
# names within HelperFixes.netbiosdFollow, so whatever it would do shows by then); "ok", or the
# first reading that is not (priv_smb_once), at once.
priv_smb_left() {
  local ends=$((SECONDS + $1)) now
  now="$(priv_smb_once)"
  while [ "$now" = ok ] && [ "$SECONDS" -lt "$ends" ]; do
    sleep 1
    now="$(priv_smb_once)"
  done
  echo "$now"
}

# priv_smb_follow  How long the SMB names are to read as expected on end after the new helper's
# first run, and as before the bootout after the old helper's exit: HelperFixes.netbiosdFollow
# (10 s) and 5.
priv_smb_follow=15

# priv_chrome_left  "yes" while Chrome's country keys are as the reset left them (none of the
# three) and the helper's record still holds them (what restore-all and the uninstaller put back);
# "no" otherwise.
priv_chrome_left() {
  if [ "$(priv_local_state gone)" = yes ] && priv_record_says "bool(o.get('browserCountry'))"; then
    echo yes
  else
    echo no
  fi
}

# The take-back at a stop: what an older installer does before it replaces the helper. It also
# runs at every other stop by a bootout (launchctl kickstart -k, the installer's restart), and the
# next start applies again. Since round 8 it takes back the browsers' policies, the Wi-Fi power and
# the tunnel guard only: the SMB names stay the generic name's (the person's own next to a generic
# computer name would give them away) and Chrome's country reset stays done (a one-off the person
# asked for, which nothing would do again); both stay on record for restore-all and the
# uninstaller.
# [需核实: that kern.willshutdown reads 0 at a bootout (else the stop takes back nothing but the
# guard), and that the take-back's short time limits (5 s each) fit within launchd's exit timeout]
z3_priv_takeback() {
  local bad=0 key old_pid deadline policy=skipped chrome=skipped chrome_again=skipped smb=false anchor=false loaded=false back=false
  local again=false written=true smb_again=skipped found booted=false gone reading recorded_again=skipped recorded_stop=skipped
  local booting bootout_status=""
  [ -n "$priv_policy_on" ] || { echo "not checkable in full: the WebRTC check did not leave the policy applied"; bad=1; }
  [ -n "$priv_chrome_reset" ] || { echo "not checkable in full: the Chrome check did not reset the country"; bad=1; }
  priv_smb_checkable || { echo "not checkable in full: the SMB check wrote no personal SMB names, so nothing of them is 0.4.6's to keep on record"; written=false; bad=1; }
  for key in NetBIOSName ServerDescription; do
    # Before the bootout: the key as it reads (the generic name's form), which the stop is to
    # leave as it is.
    priv_smb "$key" >"$work/priv-smb-prebootout-$key"
    found="$(cat "$work/priv-smb-prebootout-$key")"
    case "$found" in
      value:*) ;;
      *) if priv_smb_checkable; then echo "the SMB key $key does not read as set before the bootout ($found)"; bad=1; fi ;;
    esac
  done
  # The record's originals are what the SMB check wrote while the fix was off (the helper took
  # them for the user's): what restore-all and the uninstaller put back, never the stop.
  if priv_smb_checkable && [ "$(priv_smb_on_record_now)" != yes ]; then
    written=false
    echo "the record's SMB originals are not the names written while the fix was off"; bad=1
  fi
  old_pid="$(helper_pid)"
  [ -n "$old_pid" ] || { echo "the helper does not run"; return 1; }
  # A rule in the guard's anchor, which the stop must flush: without one an empty anchor would
  # prove nothing (the guard is first applied after this check).
  printf '%s\n' "$priv_anchor_probe" | sudo -n pfctl -a "$priv_anchor" -f - >/dev/null 2>&1
  if [ "$(priv_anchor_lines)" -gt 0 ]; then
    loaded=true
  else
    echo "not checkable: no rule could be loaded into the tunnel guard's anchor before the bootout"; bad=1
  fi
  # launchctl bootout returns only once the job is gone, and the old helper's stop takes back while
  # it waits: the bootout runs in the background, its exit status into a file, so that the keys
  # are read during it.
  rm -f "$work/priv-bootout-status"
  { sudo -n launchctl bootout "system/$label" >/dev/null 2>&1; echo "$?" >"$work/priv-bootout-status"; } &
  booting=$!
  deadline=$((SECONDS + 60))
  gone=""
  # Until the bootout returned and the old pid is gone (a bootout that failed leaves the helper
  # running: nothing more to wait for), 60 s at most.
  while :; do
    bootout_status="$(cat "$work/priv-bootout-status" 2>/dev/null)"
    [ "$SECONDS" -lt "$deadline" ] || { echo "the helper did not exit within 60 s of the bootout"; bad=1; break; }
    if [ -n "$bootout_status" ]; then
      [ "$bootout_status" = 0 ] || break
      sudo -n kill -0 "$old_pid" 2>/dev/null || break
    fi
    # The stop runs while the old helper exits: the SMB keys are read from the bootout on (where
    # the SMB check wrote both), and a reading that is not as before the bootout decides at once.
    if [ -z "$gone" ] && priv_smb_checkable; then
      reading="$(priv_smb_once)"
      [ "$reading" = ok ] || gone="$reading"
    fi
    sleep 0.5
  done
  # Reaped once it returned; one still running after 60 s is left (the check failed already).
  if [ -n "$bootout_status" ]; then
    wait "$booting" 2>/dev/null
    [ "$bootout_status" = 0 ] || { echo "launchctl bootout failed"; bad=1; }
  fi
  # Compared only where the SMB check wrote both keys, straight after the exit: every reading from
  # the bootout on, and for priv_smb_follow seconds after the exit, as before the bootout.
  if priv_smb_checkable; then
    [ -n "$gone" ] || gone="$(priv_smb_left "$priv_smb_follow")"
    case "$gone" in
      ok) smb=true ;;
      *) echo "after the bootout the SMB key ${gone#* } read ${gone%% *}, not as before the bootout: the stop changed or deleted it (it is to leave the SMB names as they are)"; bad=1 ;;
    esac
    # Still on record: restore-all and the uninstaller put them back.
    recorded_stop=false
    [ "$(priv_smb_on_record_now)" = yes ] && recorded_stop=true
    [ "$recorded_stop" = true ] || { echo "after the bootout the helper's record no longer holds the written SMB names as their originals: the stop forgot them"; bad=1; }
  fi
  if [ -n "$priv_policy_read" ]; then
    policy=false
    [ "$(priv_policy_same "$work/priv-policy-pristine.json")" = yes ] && policy=true
    [ "$policy" = true ] || { echo "after the bootout the browsers' keys are not as before the fix"; bad=1; }
  fi
  # Chrome's reset is a one-off the person asked for: the stop leaves it done, and on record.
  if [ -n "$priv_chrome_reset" ]; then
    chrome=false
    [ "$(priv_chrome_left)" = yes ] && chrome=true
    [ "$chrome" = true ] || { echo "after the bootout Chrome's country keys are not as the reset left them, or no longer on record: the stop put the reset back or forgot it"; bad=1; }
  fi
  if [ "$loaded" = true ]; then
    [ "$(priv_anchor_lines)" -eq 0 ] && anchor=true
    [ "$anchor" = true ] || { echo "after the bootout the tunnel guard's anchor still holds the rule loaded before it: the stop did not flush it"; bad=1; }
  fi
  # Whatever the stop left there, not for the checks after this one.
  sudo -n pfctl -a "$priv_anchor" -F all >/dev/null 2>&1
  # Back as the installer would have it, whatever the above found; without it the rest of the
  # run has no helper, and says so.
  if priv_bootstrap "$old_pid"; then
    booted=true
  else
    echo "the helper could not be bootstrapped again within $priv_bootstrap_limit s of the bootout: the rest of the run has no helper"
    bad=1
  fi
  if [ "$booted" = true ]; then
    if wait_status "isinstance(s.get('fixes'), dict)" 90 priv-takeback-back; then
      back=true
      # The status says "applied" from the saved state before the new helper's first run: the
      # policy keys, which the take-back removed, set again show that run; only then are the SMB
      # names judged, as the generic name's for priv_smb_follow seconds on end.
      if wait_status "s.get('fixes', {}).get('genericComputerName') == 'applied' and ('$priv_policy_on' == '' or s.get('fixes', {}).get('browserWebRTCPolicy') == 'applied')" \
           120 priv-takeback-again \
         && { [ -z "$priv_policy_on" ] || lan_wait 30 yes priv_policy_same "$work/priv-policy-on.json"; } \
         && { ! priv_smb_checkable || priv_steady 30 "$priv_smb_follow" ok priv_smb_generic_ok; }; then
        again=true
        if priv_smb_checkable; then
          smb_again=generic
          priv_smb_during_save
        fi
      else
        echo "the wanted fixes did not apply again after the bootstrap, or did not stay (SMB names $(priv_smb_label NetBIOSName), $(priv_smb_label ServerDescription); the generic name's for $priv_smb_follow s on end expected)"; bad=1
      fi
      # The written values stay the record's originals: what the uninstaller is to put back.
      if priv_smb_checkable; then
        recorded_again=false
        priv_smb_on_record=""
        if lan_wait 10 yes priv_smb_on_record_now; then
          recorded_again=true
          priv_smb_on_record=1
        else
          echo "after the bootstrap the helper's record does not hold the written SMB names as their originals: the uninstaller would not put them back"; bad=1
        fi
      fi
      # The new helper leaves the reset done and on record too, for the uninstaller to put back
      # (priv_left_after_uninstall).
      if [ -n "$priv_chrome_reset" ]; then
        chrome_again=false
        [ "$(priv_chrome_left)" = yes ] && chrome_again=true
        [ "$chrome_again" = true ] || { echo "after the bootstrap Chrome's country keys are not as the reset left them, or no longer on record"; bad=1; }
      fi
    else
      # Listed with a pid, and silent: whatever follows would fail for that alone.
      echo "the helper did not answer after the bootstrap: the rest of the run has no helper"; bad=1
    fi
  fi
  # Not bootstrapped, or silent once it was: the later checks are not run (z3's check).
  if [ "$booted" != true ] || [ "$back" != true ]; then
    # shellcheck disable=SC2034  # read by ci/z3.sh's check and clean_up
    priv_helper_lost=1
  fi
  z3_fact privTakeBack "policy=$policy" "chromeLeft=$chrome" "chromeAfterBootstrap=$chrome_again" "smbLeft:=$smb" \
    "smbOnRecordAtStop=$recorded_stop" "smbOriginalsAsWritten:=$written" \
    "anchorLoaded:=$loaded" "anchorEmpty:=$anchor" "bootstrapped:=$booted" "answeredAgain:=$back" \
    "appliedAgain:=$again" "smbAfterBootstrap=$smb_again" "smbOnRecordAgain=$recorded_again"
  [ "$bad" -eq 0 ]
}

# Wi-Fi off while protected, on a runner without Wi-Fi: it waits, and changes nothing.
z3_priv_wifi() {
  local bad=0 with without word wired status recorded=false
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
  # The record read (exit 2 when it cannot be read or parsed: that is no "nothing recorded").
  status=0
  priv_record_says "bool(o.get('wifiPower'))" || status=$?
  case "$status" in
    0) recorded=true ;;
    1) ;;
    *) recorded=unread; echo "the helper's record could not be read"; bad=1 ;;
  esac
  [ "$recorded" != true ] || { echo "the record holds a Wi-Fi power on a Mac without Wi-Fi"; bad=1; }
  # shellcheck disable=SC2086
  set_fixes $without || { echo "the fixes could not be chosen"; return 1; }
  wait_status "'wifiOffWhileProtected' not in s.get('fixes', {}) and not s.get('wifiPower')" 60 priv-wifi-off || bad=1
  z3_fact privWiFi "waits=${word:-none}" "wiredNetwork=${wired:-unknown}" "recorded:=$recorded"
  [ "$bad" -eq 0 ]
}

# The tunnel guard's times, as the helper keeps them: TunnelGuard.confirmWindow; the slack for the
# helper's next look after it (one at every reading of the network, every 10 s, each running pfctl
# and netstat); how long to wait past a change so that a reading made after it has been looked at.
priv_confirm_window=90
priv_look_slack=45
priv_look_seconds=15
# The status of a guard counted as unconfirmed and held (TunnelGuard.status and waitReason with
# one or two failures): the fix pending, waiting "holding".
priv_guard_held="s.get('fixes', {}).get('tunnelOutsideBlocked') == 'pending' and s.get('tunnelGuard') == 'holding'"

# The tunnel guard (opt-in), with the run's VPN up. Once the fix is wanted, every way out of this
# function goes through its end: the fix off, the anchor empty, the host route gone, the exit
# confirmed again.
# [需核实: that `route -n add -host` gives a row netstat -rn flags static (UGHS) and the helper
# takes it for a node (TunnelGuard.nodes); that the helper finds the resolvers safe with the
# service's DNS on 198.18.0.2 (routed into utun), else it waits dnsOnPhysical; that ping's -b binds
# to the interface on 15, 26 and 27]
z3_priv_tunnel_guard() {
  local bad=0 device router with without refs_before refs_on block_before block_after node_before node_after
  local dropped=false passed=false word_paused="" word_down="" word_back="" word_revoked="" applied_at=0 took=-1 on=""
  local held_back=false held=false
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

    # (b) The tunnel down while the apply waits for its confirmation (nothing confirms it here, as
    # in (c)): taken back at once and counted as unconfirmed (TunnelGuard.decide gives
    # .restore(.notConfirmed) for the tunnel gone while an apply waits, and the helper counts it,
    # noteFailed), so that with the tunnel back the guard holds (TunnelGuard.hold, 600 s): the
    # fix pending, waiting "holding", the anchor empty, after the helper's next readings.
    stop_client
    lan_wait 5 0 priv_anchor_lines || { echo "the anchor still holds rules 5 s after the tunnel went down"; bad=1; }
    helper_status "$data/z3-status-priv-guard-down.json" && word_down="$(status_value "$data/z3-status-priv-guard-down.json" tunnelGuard)"
    start_client "Z3 Node A" || { echo "the client core did not start again"; bad=1; }
    sleep "$priv_look_seconds"
    if wait_status "$priv_guard_held" 30 priv-guard-tunnel-back; then
      held_back=true
    else
      echo "with the tunnel back the guard does not hold: the drop was not counted as an unconfirmed apply"; bad=1
    fi
    word_back="$(status_value "$data/z3-status-priv-guard-tunnel-back.json" tunnelGuard)"
    [ "$(priv_anchor_lines)" -eq 0 ] || { echo "the guard was loaded again as soon as the tunnel was back (it waits: ${word_back:-none})"; bad=1; }
    z3_fact privTunnelGuard "phase=pauseAndDrop" "paused=${word_paused:-none}" "tunnelDown=${word_down:-none}" "tunnelBack=${word_back:-none}" \
      "heldWithTunnelBack:=$held_back"

    # (c) Off and on again: turning the fix off forgets the failure and the hold
    # (TunnelGuard.noteNotWanted, also with nothing of the guard on record), so it is applied at
    # once. Then nothing can confirm it: the helper counts only a measurement the agent sent with
    # the apply in hand (TunnelGuard.submissionConfirms), and with the local node every such
    # measurement fails (the node's own connections leave by the physical interface and are
    # dropped). Revoked within TunnelGuard.confirmWindow and the helper's next look, pf's
    # references as before, counted as unconfirmed and held over the helper's next readings.
    # shellcheck disable=SC2086
    set_fixes $without || bad=1
    wait_status "'tunnelOutsideBlocked' not in s.get('fixes', {}) and not s.get('tunnelGuard')" 30 priv-guard-reset || bad=1
    # shellcheck disable=SC2086
    set_fixes $with || bad=1
    if wait_status "s.get('fixes', {}).get('tunnelOutsideBlocked') == 'applied'" 60 priv-guard-again; then
      applied_at=$SECONDS
      if lan_wait "$((priv_confirm_window + priv_look_slack))" 0 priv_anchor_lines; then
        took=$((SECONDS - applied_at))
      else
        echo "the guard stood more than $((priv_confirm_window + priv_look_slack)) s though nothing could confirm the exit through it"; bad=1
      fi
      lan_wait 15 "$refs_before" lan_references || { echo "pf's references are not as before after the revoke"; bad=1; }
      if wait_status "$priv_guard_held" 15 priv-guard-revoked; then
        sleep "$priv_look_seconds"
        if [ "$(priv_anchor_lines)" -eq 0 ] && wait_status "$priv_guard_held" 5 priv-guard-held; then
          held=true
        else
          echo "the revoked guard was not held over the helper's next readings"; bad=1
        fi
      else
        echo "the revoke was not counted as an unconfirmed apply and held"; bad=1
      fi
      word_revoked="$(status_value "$data/z3-status-priv-guard-revoked.json" tunnelGuard)"
    else
      # "holding" here means turning the fix off did not forget the failure of (b).
      echo "the guard was not applied again after the fix was turned off and on; it waits: $(status_value "$data/z3-status-priv-guard-again.json" tunnelGuard)"
      bad=1
    fi
    z3_fact privTunnelGuard "phase=unconfirmed" "revokedAfter:=$took" "waits=${word_revoked:-none}" "held:=$held"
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
  local bad=0 nb sd nb_seen sd_seen
  [ "$(priv_anchor_lines)" -eq 0 ] || { echo "left: rules in the tunnel guard's pf anchor"; bad=1; }
  if sudo -n test -e "$priv_undo"; then echo "left: the undo list"; bad=1; fi
  if [ -n "$priv_policy_read" ] && ! lan_wait 15 yes priv_policy_same "$work/priv-policy-pristine.json"; then
    echo "left: the browsers' WebRTC keys are not as before the fix"; bad=1
  fi
  if [ -n "$priv_chrome_reset" ] && [ "$(priv_local_state back)" != yes ]; then
    echo "left: Chrome's country keys are not as before the reset"; bad=1
  fi
  # The SMB names: decided by what the record held (priv_smb_on_record, from the record as
  # z3_priv_smb and the take-back read it), never by which version the Mac was updated from.
  # netbiosd follows the names the uninstaller restores (run 8392880c), and may do so after the
  # helper wrote the recorded originals over its derivation (run f4256be5): both keys are read
  # every 2 s for 20 s from the uninstaller's end (priv_smb_seen_start; here, where it was not
  # started), the sequence of labels recorded; one more reading at this check ends it and is judged.
  if [ -n "$priv_smb_on_record$priv_smb_read$priv_smb_written" ]; then
    if [ -n "$priv_smb_seen_pid" ]; then
      wait "$priv_smb_seen_pid" 2>/dev/null
      priv_smb_seen_pid=""
    else
      priv_smb_seen_after_uninstall
    fi
    # One more reading of each key now, appended, so that the reading judged is the keys as they
    # are at this check, not the sampler's last one (review of round 7).
    priv_smb_seen_now
    nb="$(priv_smb_seen_last NetBIOSName)"
    sd="$(priv_smb_seen_last ServerDescription)"
    nb_seen="$(cat "$work/priv-smb-seen-NetBIOSName" 2>/dev/null)"
    sd_seen="$(cat "$work/priv-smb-seen-ServerDescription" 2>/dev/null)"
  fi
  if [ -n "$priv_smb_on_record" ]; then
    # The written values were the record's originals: put back exactly, never absent.
    z3_fact privSMB "phase=uninstalled" "netBIOSName=$nb" "serverDescription=$sd" "onRecord:=true" \
      "netBIOSNameSeen=$nb_seen" "serverDescriptionSeen=$sd_seen"
    [ "$nb $sd" = "written written" ] \
      || { echo "left: the SMB names are not the originals on record, the values written while the fix was off (NetBIOS name $nb, description $sd; read every 2 s from the uninstaller's end: $nb_seen / $sd_seen)"; bad=1; }
  elif [ -n "$priv_smb_read$priv_smb_written" ]; then
    # Nothing of them on record (the SMB check, or the take-back's bootstrap, failed before):
    # nothing to compare the uninstaller with. Never deleted all the same.
    z3_fact privSMB "phase=uninstalled" "netBIOSName=$nb" "serverDescription=$sd" "onRecord:=false" \
      "netBIOSNameSeen=$nb_seen" "serverDescriptionSeen=$sd_seen"
    echo "not checkable: no SMB originals were on record (NetBIOS name $nb, description $sd)"; bad=1
  fi
  [ "$bad" -eq 0 ]
}

# priv_smb_seen_readings  How many readings priv_smb_seen_after_uninstall takes, 2 s apart: 20 s.
priv_smb_seen_readings=11

# priv_smb_seen_after_uninstall  Both keys' labels (priv_smb_after_uninstall) read
# priv_smb_seen_readings times, 2 s apart, each key's joined by commas into
# $work/priv-smb-seen-<key>: a key that never read "written" was never put back (or not before
# netbiosd followed the restored name), one that read "written" and then something else was
# overwritten later. Labels only, never a value.
priv_smb_seen_after_uninstall() {
  local readings=0 key seen
  for key in NetBIOSName ServerDescription; do : >"$work/priv-smb-seen-$key"; done
  while [ "$readings" -lt "$priv_smb_seen_readings" ]; do
    [ "$readings" -eq 0 ] || sleep 2
    for key in NetBIOSName ServerDescription; do
      seen="$(cat "$work/priv-smb-seen-$key")"
      printf '%s\n' "${seen:+$seen,}$(priv_smb_after_uninstall "$key")" >"$work/priv-smb-seen-$key"
    done
    readings=$((readings + 1))
  done
}

# priv_smb_seen_now  One more reading of each key, appended to $work/priv-smb-seen-<key>.
priv_smb_seen_now() {
  local key seen
  for key in NetBIOSName ServerDescription; do
    seen="$(cat "$work/priv-smb-seen-$key" 2>/dev/null)"
    printf '%s\n' "${seen:+$seen,}$(priv_smb_after_uninstall "$key")" >"$work/priv-smb-seen-$key"
  done
}

# priv_smb_seen_pid  The readings priv_smb_seen_start runs in the background, until
# priv_left_after_uninstall waits for them.
priv_smb_seen_pid=""

# priv_smb_seen_start  Straight after the uninstaller returned (z3_uninstall), where an SMB check
# ran: priv_smb_seen_after_uninstall in the background, so that the readings start at the
# uninstaller's end, not after the checks that come before priv_left_after_uninstall (netbiosd
# may overwrite a key within seconds of the uninstaller's restore).
priv_smb_seen_start() {
  [ -n "$priv_smb_on_record$priv_smb_read$priv_smb_written" ] || return 0
  priv_smb_seen_after_uninstall &
  priv_smb_seen_pid=$!
}

# priv_smb_seen_last KEY  The last label priv_smb_seen_after_uninstall read of the key.
priv_smb_seen_last() {
  local seen
  seen="$(cat "$work/priv-smb-seen-$1" 2>/dev/null)"
  echo "${seen##*,}"
}

# priv_smb_after_uninstall KEY  What the uninstaller left of the key, as a label: "written" (what
# z3_priv_smb wrote while the fix was off, the record's original), "pristine" (as before install),
# "unchanged" (as it read while protected: priv_smb_during_save, after the fixes and again after
# the take-back's bootstrap), "generic" (another of the helper's own values for the generic name it
# read then, priv_smb_form), "fieldName" (a form netbiosd derives of the field's computer name the
# uninstaller restored, priv_smb_form with that name, left where the record's original was to be
# written over it), "absent", "unreadable" or "other".
priv_smb_after_uninstall() {
  local found
  found="$(priv_smb "$1")"
  case "$found" in absent | unreadable) echo "$found"; return 0 ;; esac
  if [ "$found" = "$(cat "$work/priv-smb-written-$1" 2>/dev/null)" ]; then
    echo written
  elif [ "$found" = "$(cat "$work/priv-smb-$1" 2>/dev/null)" ]; then
    echo pristine
  elif [ "$found" = "$(cat "$work/priv-smb-during-$1" 2>/dev/null)" ]; then
    echo unchanged
  elif [ -s "$work/priv-generic-name" ] && [ "$(priv_smb_form "$(cat "$work/priv-generic-name")" "$1" "$found")" != no ]; then
    echo generic
  elif [ "$(priv_smb_form "$field_computer" "$1" "$found")" != no ]; then
    echo fieldName
  else
    echo other
  fi
}

# priv_smb_put_back  The SMB keys as they read before z3_priv_smb wrote personal values into them
# (priv_smb_write), as root: written back, or deleted where a key was not set; a key that reads so
# already is left alone. Once.
priv_smb_put_back() {
  local key saved
  [ -n "$priv_smb_saved" ] || return 0
  for key in NetBIOSName ServerDescription; do
    saved="$(cat "$work/priv-smb-pristine-$key" 2>/dev/null)"
    [ "$(priv_smb "$key")" != "$saved" ] || continue
    case "$saved" in
      value:*) sudo -n /usr/bin/defaults write "$priv_smb_domain" "$key" -string "${saved#value:}" >/dev/null 2>&1 ;;
      absent) sudo -n /usr/bin/defaults delete "$priv_smb_domain" "$key" >/dev/null 2>&1 ;;
    esac
  done
  priv_smb_saved=""
}

# priv_clean_up  On every exit, after the helper is gone and before the work folder goes: the
# tunnel anchor flushed, the host route removed, the SMB keys as before this file wrote them,
# Chrome's Local State and the browsers' preference domains as the runner had them.
priv_clean_up() {
  sudo -n pfctl -a "$priv_anchor" -F all >/dev/null 2>&1
  priv_route_remove
  priv_smb_put_back
  priv_chrome_put_back
  priv_domains_put_back
  return 0
}
