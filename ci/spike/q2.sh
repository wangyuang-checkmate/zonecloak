# shellcheck shell=bash disable=SC2154,SC2024,SC2012,SC2143  # redirects are the runner user's files on purpose
# Experiments for 0.4.6 (second half). Sourced by ci/spike.sh, which provides $data, $ZC_RESULTS,
# $ZC_ROOT, verdict, log, probe, quit_browser, browser_path and prepare_browsers. Only labels,
# counts, booleans, key names, modes and flags, process names and port numbers are published: no
# address, country code, domain, service, certificate, printer or computer name of the runner.
# Raw readings stay in $q2_work (mktemp), which q2_cleanup deletes; marker values made up here
# (ZCSpike..., zc-marker-...) may be named.
#
# Q5  The country a browser profile remembers: Chrome's Local State (variations_country,
#     variations_permanent_consistency_country), Firefox's prefs.js (browser.search.region),
#     compared with the runner's exit country (Cloudflare's trace, kept in a shell variable only);
#     then removed with the browser closed: does it come back?
# Q6  The WebRTC policies of Adapters.swift (Chrome WebRtcIPHandling = disable_non_proxied_udp at
#     the user level; Firefox EnterprisePoliciesEnabled + Preferences media.peerconnection.ice.*
#     locked): STUN requests and ICE candidates the verify page sees, by type only.
# Q7  NetBIOS name and SMB server description (com.apple.smb.server): who can read them, do they
#     follow the computer name, can they be written directly and put back byte for byte.
# Q8  The Wi-Fi country code: is there any Wi-Fi at all here, and countryd's cache directory.
# Q10 Names an app can read: network locations, VPN configurations, the proxy auto-config address.
# Q11 Printers: does a plain user (any app) read a queue's location and description.
# Q12 User-installed root certificates: trust-settings counts per domain, with a throw-away CA.
# Q13 Bonjour: how many service types and instances any app sees on this network.

q2_work=""
q2_beacon=""
q2_browsers=""
q2_smb=/Library/Preferences/SystemConfiguration/com.apple.smb.server
# What Q7 changed and what was there before (values in shell variables only, never logged).
q2_names_changed=""; q2_cn=""; q2_cn_set=""; q2_lhn=""; q2_lhn_set=""
q2_smb_changed=""; q2_smb_existed=""; q2_nb=""; q2_nb_set=""; q2_desc=""; q2_desc_set=""
# Q6: "chrome" when WebRtcIPHandling was written here; "keys" or "import" for Firefox's domain.
q2_chrome_policy=""; q2_firefox_policy=""
# Q10, Q11, Q12.
q2_location=""; q2_location_before=""
q2_printer=""
q2_ca=""; q2_rule_saved=""
q2_marker_location=ZCSpikeLocation
q2_marker_printer=ZCSpikePrinter
q2_marker_ca="ZC Spike Marker CA"

q2_prepare() {
  [ -n "$q2_work" ] && return 0
  q2_work="$(mktemp -d /tmp/zc-q2.XXXXXX)"
}

# q2_bounded SECONDS COMMAND...  Runs COMMAND in the background (its standard input is /dev/null)
# and stops it after SECONDS: macOS has no `timeout`. Exit 124 when it was stopped.
q2_bounded() {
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

# q2_tf COMMAND...  "true" when COMMAND succeeds, else "false" (its output is dropped).
q2_tf() { if "$@" >/dev/null 2>&1; then echo true; else echo false; fi; }
# q2_ft COMMAND...  The other way round: "true" when COMMAND fails.
q2_ft() { if "$@" >/dev/null 2>&1; then echo false; else echo true; fi; }

# q2_fact NAME KEY VALUE  One fact of $data/NAME.json. VALUE is parsed as JSON where it is JSON
# (true, 3, {"a": 1}) and kept as a string otherwise; a KEY with dots is nested.
q2_fact() { printf '%s\t%s\n' "$2" "$3" >>"$q2_work/$1.facts"; }

# q2_write NAME  Turns $q2_work/NAME.facts into $data/NAME.json.
q2_write() {
  python3 -I - "$q2_work/$1.facts" "$data/$1.json" <<'PY'
import json, sys
out = {}
try:
    lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
except OSError:
    lines = []
for line in lines:
    key, _, raw = line.partition("\t")
    try:
        value = json.loads(raw)
    except ValueError:
        value = raw
    node = out
    parts = key.split(".")
    for part in parts[:-1]:
        if not isinstance(node.get(part), dict):
            node[part] = {}
        node = node[part]
    node[parts[-1]] = value
with open(sys.argv[2], "w", encoding="utf-8") as handle:
    json.dump(out, handle, indent=1, sort_keys=True)
PY
}


# The runner's exit country, lower case, for comparisons only: never printed or written anywhere.
q2_exit_country() {
  curl -s -m 10 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null \
    | awk -F= '$1 == "loc" { print tolower($2); exit }' | tr -cd '[:lower:]'
}

q2_cleanup() {
  [ -n "$q2_beacon" ] && kill "$q2_beacon" 2>/dev/null
  q2_beacon=""
  if [ -n "$q2_browsers" ]; then
    pkill -x "Google Chrome" 2>/dev/null; pkill -x firefox 2>/dev/null
    q2_browsers=""
  fi
  q2_restore_chrome_policy
  q2_restore_firefox_policy
  q2_restore_names
  q2_restore_smb
  q2_remove_location
  q2_remove_printer
  q2_remove_ca
  q2_restore_rule
  [ -n "$q2_work" ] && rm -rf "$q2_work"
  q2_work=""
  return 0
}

# --- browsers ---------------------------------------------------------------------------------

# q2_launch BROWSER LABEL PROFILE URL  Like launch_browser, with the profile in the work folder (a
# profile holds the remembered country). The probe's record (argv, the page address) is moved out
# of $data at once: only the counts below are published.
q2_launch() {
  local browser="$1" label="$2" profile="$3" url="$4" code
  local arguments=()
  prepare_browsers
  mkdir -p "$profile"
  case "$browser" in
    chrome)
      arguments=(--arg "--user-data-dir=$profile" --arg --no-first-run --arg --no-default-browser-check
                 --arg --use-mock-keychain --arg --disable-search-engine-choice-screen) ;;
    firefox)
      cat >"$profile/user.js" <<'JS'
user_pref("browser.aboutwelcome.enabled", false);
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("startup.homepage_welcome_url", "");
user_pref("startup.homepage_welcome_url.additional", "");
user_pref("datareporting.policy.dataSubmissionPolicyBypassNotification", true);
user_pref("browser.tabs.warnOnClose", false);
user_pref("browser.warnOnQuit", false);
JS
      arguments=(--arg -profile --arg "$profile" --arg -no-remote) ;;
  esac
  q2_browsers=1
  probe "q2-launch-$label" -- launch --app "$(browser_path "$browser")" --new-instance \
    ${arguments[@]+"${arguments[@]}"} --url "$url"
  code=$?
  mv -f "$data/q2-launch-$label.json" "$q2_work/" 2>/dev/null
  return "$code"
}

# q2_chrome_country PROFILE EXIT  One line of JSON: the two keys of Local State, present or not,
# their shape and whether the country in them is the exit's; every other key whose name mentions a
# country, by name. No value is printed.
q2_chrome_country() {
  Q2_EXIT="$2" python3 -I - "$1/Local State" <<'PY'
import json, os, re, sys
exit_cc = os.environ.get("Q2_EXIT", "").strip().lower()
two = re.compile(r"[A-Za-z]{2}")
try:
    state = json.load(open(sys.argv[1], encoding="utf-8"))
except (OSError, ValueError):
    print(json.dumps({"readable": False}))
    sys.exit(0)
def country(v):
    if isinstance(v, str) and two.fullmatch(v):
        return v.lower()
    if isinstance(v, list) and v and isinstance(v[-1], str) and two.fullmatch(v[-1]):
        return v[-1].lower()
    return None
def shape(v):
    if v is None:
        return "absent"
    if isinstance(v, str):
        return "2 letters" if two.fullmatch(v) else "string of %d" % len(v)
    if isinstance(v, list):
        return "list [%s]" % ", ".join("2 letters" if isinstance(x, str) and two.fullmatch(x) else type(x).__name__ for x in v)
    return type(v).__name__
def compare(v):
    c = country(v)
    return (c == exit_cc) if (c and exit_cc) else None
out = {"readable": True}
wanted = ("variations_country", "variations_permanent_consistency_country")
for key in wanted:
    v = state.get(key)
    out[key] = {"present": key in state, "shape": shape(v), "equalsExit": compare(v)}
others = {}
def walk(node, path, depth):
    if depth > 4 or not isinstance(node, dict):
        return
    for k, v in node.items():
        # A part of the path that is not a plain pref name (a profile, a site) is shown as *.
        # Two or three letters may be a country ("jp"), so those are masked as well.
        part = k if re.fullmatch(r"[a-z_]{4,64}", k) and k != exit_cc else "*"
        p = path + "/" + part if path else part
        if "country" in k.lower() and not (depth == 0 and k in wanted):
            others[p] = {"shape": shape(v), "equalsExit": compare(v)}
        walk(v, p, depth + 1)
walk(state, "", 0)
out["otherCountryKeys"] = others
out["variationsKeyNames"] = sorted(k for k in state if k.startswith("variations") and re.fullmatch(r"[a-z_]{1,64}", k))
print(json.dumps(out, sort_keys=True))
PY
}

# q2_chrome_reset PROFILE  Removes both keys from Local State (Chrome closed); prints how many.
q2_chrome_reset() {
  python3 -I - "$1/Local State" <<'PY'
import json, sys
try:
    state = json.load(open(sys.argv[1], encoding="utf-8"))
except (OSError, ValueError):
    print(-1)
    sys.exit(0)
removed = 0
for key in ("variations_country", "variations_permanent_consistency_country"):
    if key in state:
        del state[key]
        removed += 1
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(state, handle)
print(removed)
PY
}

# q2_firefox_region PROFILE EXIT  One line of JSON about browser.search.region in prefs.js, and the
# names of the other prefs that mention a region or a country.
q2_firefox_region() {
  Q2_EXIT="$2" python3 -I - "$1/prefs.js" <<'PY'
import json, os, re, sys
exit_cc = os.environ.get("Q2_EXIT", "").strip().lower()
try:
    text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
except OSError:
    print(json.dumps({"readable": False}))
    sys.exit(0)
prefs = {}
for name, raw in re.findall(r'^user_pref\("([^"]+)",\s*(.*)\);\s*$', text, re.M):
    try:
        prefs[name] = json.loads(raw)
    except ValueError:
        prefs[name] = None
def describe(v):
    if isinstance(v, str) and re.fullmatch(r"[A-Za-z]{2}", v):
        return {"shape": "2 letters", "equalsExit": (v.lower() == exit_cc) if exit_cc else None}
    return {"shape": type(v).__name__, "equalsExit": None}
key = "browser.search.region"
out = {"readable": True, "present": key in prefs}
if key in prefs:
    out.update(describe(prefs[key]))
others = {}
def mask(name):
    # A part of two or three letters ("browser.search.param.de") may be a country: masked.
    return ".".join("*" if re.fullmatch(r"[A-Za-z]{2,3}", p) or p.lower() == exit_cc else p for p in name.split("."))
for name in sorted(prefs):
    if name != key and ("region" in name.lower() or "country" in name.lower()) and re.fullmatch(r"[A-Za-z0-9._-]{1,80}", name):
        others[mask(name)] = describe(prefs[name])
out["otherRegionPrefs"] = others
print(json.dumps(out, sort_keys=True))
PY
}

# q2_firefox_reset PROFILE  Drops browser.search.region from prefs.js (Firefox closed); prints how many lines.
q2_firefox_reset() {
  python3 -I - "$1/prefs.js" <<'PY'
import re, sys
try:
    lines = open(sys.argv[1], encoding="utf-8", errors="replace").read().splitlines(True)
except OSError:
    print(-1)
    sys.exit(0)
keep = [line for line in lines if not re.match(r'^user_pref\("browser\.search\.region",', line)]
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    handle.writelines(keep)
print(len(lines) - len(keep))
PY
}

# q2_q5_round ROUND CHROME FIREFOX  Both browsers (where installed) for 60 s at once, then quit.
q2_q5_round() {
  local round="$1" launched=""
  if [ "$2" = yes ] && q2_launch chrome "q5-chrome-$round" "$q2_work/q5-chrome" "$q2_work/blank.html"; then
    launched="$launched chrome"
  fi
  if [ "$3" = yes ] && q2_launch firefox "q5-firefox-$round" "$q2_work/q5-firefox" "$q2_work/blank.html"; then
    launched="$launched firefox"
  fi
  q2_fact q5 "launched.$round" "${launched# }"
  # Chrome fetches its variations seed some time after the start [需核实 how long]; 60 s as planned.
  sleep 60
  [ "$2" = yes ] && quit_browser chrome "q2-q5-chrome-$round"
  [ "$3" = yes ] && quit_browser firefox "q2-q5-firefox-$round"
  return 0
}

q5() {
  q2_prepare
  local exit_cc chrome=no firefox=no
  exit_cc="$(q2_exit_country)"
  q2_fact q5 exitCountryKnown "$( [ -n "$exit_cc" ] && echo true || echo false)"
  [ -d "$(browser_path chrome)" ] && chrome=yes
  [ -d "$(browser_path firefox)" ] && firefox=yes
  q2_fact q5 chrome.installed "$( [ "$chrome" = yes ] && echo true || echo false)"
  q2_fact q5 firefox.installed "$( [ "$firefox" = yes ] && echo true || echo false)"
  if [ "$chrome" = no ] && [ "$firefox" = no ]; then
    q2_write q5
    verdict Q5 INCONCLUSIVE "neither Chrome nor Firefox is installed on this runner" data/q5.json
    return 0
  fi
  printf '<!doctype html><title>q5</title><p>q5</p>\n' >"$q2_work/blank.html"
  rm -rf "$q2_work/q5-chrome" "$q2_work/q5-firefox"

  q2_q5_round first "$chrome" "$firefox"
  [ "$chrome" = yes ] && q2_fact q5 chrome.first "$(q2_chrome_country "$q2_work/q5-chrome" "$exit_cc")"
  [ "$firefox" = yes ] && q2_fact q5 firefox.first "$(q2_firefox_region "$q2_work/q5-firefox" "$exit_cc")"
  # The reset, with both closed: what a fix would do.
  [ "$chrome" = yes ] && q2_fact q5 chrome.resetRemovedKeys "$(q2_chrome_reset "$q2_work/q5-chrome")"
  [ "$firefox" = yes ] && q2_fact q5 firefox.resetRemovedLines "$(q2_firefox_reset "$q2_work/q5-firefox")"
  [ "$chrome" = yes ] && q2_fact q5 chrome.afterReset "$(q2_chrome_country "$q2_work/q5-chrome" "$exit_cc")"
  [ "$firefox" = yes ] && q2_fact q5 firefox.afterReset "$(q2_firefox_region "$q2_work/q5-firefox" "$exit_cc")"
  if out_of_time; then
    q2_fact q5 again "not run: out of time"
  else
    q2_q5_round again "$chrome" "$firefox"
    [ "$chrome" = yes ] && q2_fact q5 chrome.again "$(q2_chrome_country "$q2_work/q5-chrome" "$exit_cc")"
    [ "$firefox" = yes ] && q2_fact q5 firefox.again "$(q2_firefox_region "$q2_work/q5-firefox" "$exit_cc")"
  fi
  rm -rf "$q2_work/q5-chrome" "$q2_work/q5-firefox"
  q2_write q5

  local summary status
  # Not inside $( ): bash 3.2 misreads a here-document in a command substitution.
  python3 -I - "$data/q5.json" >"$q2_work/q5-summary.txt" <<'PY'
import json, sys
facts = json.load(open(sys.argv[1]))
def chrome_has(view):
    view = view or {}
    return any((view.get(k) or {}).get("present") for k in ("variations_country", "variations_permanent_consistency_country"))
def firefox_has(view):
    return bool((view or {}).get("present"))
c, f = facts.get("chrome", {}), facts.get("firefox", {})
parts, found = [], False
if c.get("installed"):
    first = chrome_has(c.get("first"))
    found = found or first
    parts.append("Chrome keeps a country: %s, back after the reset: %s" % (
        "yes" if first else "no", ("yes" if chrome_has(c.get("again")) else "no") if "again" in c else "not run"))
if f.get("installed"):
    first = firefox_has(f.get("first"))
    found = found or first
    parts.append("Firefox: %s, back: %s" % (
        "yes" if first else "no", ("yes" if firefox_has(f.get("again")) else "no") if "again" in f else "not run"))
print(("PASS " if found else "FAIL ") + "; ".join(parts))
PY
  summary="$(cat "$q2_work/q5-summary.txt" 2>/dev/null)"
  status="${summary%% *}"
  if [ "$status" = PASS ]; then
    verdict Q5 PASS "${summary#* } (comparison with the exit: q5.json)" data/q5.json
  elif [ "$status" = FAIL ]; then
    verdict Q5 FAIL "no browser wrote a country into its profile within 60 s: ${summary#* }" data/q5.json
  else
    verdict Q5 INCONCLUSIVE "the profile readings could not be summarised" data/q5.json
  fi
}

# --- Q6: WebRTC ---------------------------------------------------------------------------------

# A beacon of Q6's own, its state and log in the work folder: the results it logs carry more than
# the counts Q6 publishes.
q2_beacon_start() {
  python3 "$ZC_ROOT/ci/beacon.py" --state-file "$q2_work/beacon-state.json" --log "$q2_work/beacon-log.jsonl" \
    --stun --stun-host "$1" >"$q2_work/beacon.txt" 2>&1 &
  q2_beacon=$!
  wait_for "$q2_work/beacon-state.json" 20
}

q2_page_url() {
  python3 -I - "$q2_work/beacon-state.json" "$1" <<'PY'
import json, sys, time, urllib.parse
state = json.load(open(sys.argv[1]))
query = {"run": sys.argv[2], "alt": state["altPort"], "ft": state["frameToken"], "lm": int(time.time()),
         "stun": "%s:%s" % (state["stunHost"], state["stunPort"])}
print("http://127.0.0.1:%d/%s/?%s" % (state["port"], state["token"], urllib.parse.urlencode(query)))
PY
}

q2_wait_result() {
  python3 -I - "$q2_work/beacon-log.jsonl" "$1" "${2:-45}" <<'PY'
import json, sys, time
path, label, limit = sys.argv[1], sys.argv[2], float(sys.argv[3])
deadline = time.time() + limit
while time.time() < deadline:
    try:
        for line in open(path, encoding="utf-8"):
            entry = json.loads(line)
            if entry.get("kind") == "result" and entry.get("run") == label:
                sys.exit(0)
    except (OSError, ValueError):
        pass
    time.sleep(0.5)
sys.exit(1)
PY
}

# q2_webrtc_run BROWSER LABEL  One page load; prints one line of JSON: STUN requests seen while it
# ran, and the ICE candidates the page reported, counted by type, protocol and kind of address.
q2_webrtc_run() {
  local browser="$1" label="$2" t0 t1 url
  t0="$(date +%s)"
  url="$(q2_page_url "$label")"
  rm -rf "$q2_work/profile-$label"
  if q2_launch "$browser" "$label" "$q2_work/profile-$label" "$url" >&2; then
    q2_wait_result "$label" 40
  fi
  quit_browser "$browser" "q2-$label" >&2
  t1="$(date +%s)"
  rm -rf "$q2_work/profile-$label"
  python3 -I - "$q2_work/beacon-log.jsonl" "$label" "$t0" "$t1" <<'PY'
import json, sys
path, label, t0, t1 = sys.argv[1], sys.argv[2], float(sys.argv[3]) - 1, float(sys.argv[4]) + 2
stun, result = 0, None
try:
    for line in open(path, encoding="utf-8"):
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if entry.get("kind") == "stun" and t0 <= entry.get("t", 0) <= t1:
            stun += 1
        elif entry.get("kind") == "result" and entry.get("run") == label:
            result = entry.get("result")
except OSError:
    pass
out = {"result": result is not None, "stunRequests": stun}
if isinstance(result, dict):
    w = result.get("webrtc") or {}
    if isinstance(w.get("candidates"), list):
        out["state"] = "ran"
        found = w["candidates"]
        def count(field, known):
            counts = {}
            for c in found:
                value = (c or {}).get(field)
                value = value if value in known else "unknown"
                counts[value] = counts.get(value, 0) + 1
            return counts
        out["candidates"] = len(found)
        out["byType"] = count("type", ("host", "srflx", "prflx", "relay"))
        out["byProtocol"] = count("protocol", ("udp", "tcp"))
        # verify.html's own labels; "other" is a name, not an address: an mDNS .local name.
        out["byAddress"] = count("address", ("loopback", "private", "public", "other"))
        out["host"] = out["byType"].get("host", 0)
    else:
        out["state"] = next((k for k in ("unsupported", "skipped", "timeout", "error") if k in w), "unknown")
print(json.dumps(out, sort_keys=True))
PY
}

q2_restore_chrome_policy() {
  [ -n "$q2_chrome_policy" ] || return 0
  defaults delete com.google.Chrome WebRtcIPHandling >/dev/null 2>&1
  q2_chrome_policy=""
}

q2_restore_firefox_policy() {
  [ -n "$q2_firefox_policy" ] || return 0
  if [ "$q2_firefox_policy" = keys ]; then
    defaults delete org.mozilla.firefox Preferences >/dev/null 2>&1
    defaults delete org.mozilla.firefox EnterprisePoliciesEnabled >/dev/null 2>&1
  elif [ -n "$q2_work" ] && [ -s "$q2_work/firefox-before.plist" ]; then
    defaults import org.mozilla.firefox "$q2_work/firefox-before.plist" >/dev/null 2>&1
  fi
  q2_firefox_policy=""
}

# q2_firefox_policy_write  The payload of Adapters.swift for the strict mode, merged into what the
# domain holds (defaults import replaces the whole domain).
# A domain that exists but cannot be exported is left alone (return 1): import would replace it.
q2_firefox_policy_write() {
  local code
  rm -f "$q2_work/firefox-before.plist"
  defaults export org.mozilla.firefox "$q2_work/firefox-before.plist" >/dev/null 2>&1
  code=$?
  q2_fact q6 firefox.exportExit "$code"
  if [ "$code" -ne 0 ] || [ ! -s "$q2_work/firefox-before.plist" ]; then
    # [需核实] what export does for a domain that does not exist (an error, or an empty dict).
    defaults read org.mozilla.firefox >/dev/null 2>&1 && return 1
    rm -f "$q2_work/firefox-before.plist"
  fi
  python3 -I - "$q2_work/firefox-before.plist" "$q2_work/firefox-policy.plist" <<'PY'
import plistlib, sys
try:
    with open(sys.argv[1], "rb") as handle:
        domain = plistlib.load(handle)
    if not isinstance(domain, dict):
        domain = {}
except Exception:
    domain = {}
locked = {"Value": True, "Status": "locked"}
domain["EnterprisePoliciesEnabled"] = True
domain["Preferences"] = {
    "media.peerconnection.ice.default_address_only": dict(locked),
    "media.peerconnection.ice.no_host": dict(locked),
    "media.peerconnection.ice.proxy_only_if_behind_proxy": dict(locked),
}
with open(sys.argv[2], "wb") as handle:
    plistlib.dump(domain, handle)
PY
  [ -s "$q2_work/firefox-policy.plist" ] || return 1
  defaults import org.mozilla.firefox "$q2_work/firefox-policy.plist" >/dev/null 2>&1
  return 0
}

q6() {
  q2_prepare
  local started run browser label skip chrome_pre firefox_pre_enabled firefox_pre_prefs
  started="$(date +%s)"
  # The STUN logger listens on the loopback, so that no address of the runner is in the page
  # address, the logs or the probe's records. The judgement rests on the candidates the page
  # gathers (host candidates do not need the server); the STUN count is recorded beside them
  # [需核实 whether Chrome and Firefox send STUN to a loopback server at all: a count of 0 in the
  # base runs means they do not, and srflx is then missing for that reason].
  q2_fact q6 stunListensOn loopback
  if ! q2_beacon_start 127.0.0.1; then
    q2_write q6
    verdict Q6 INCONCLUSIVE "the beacon with its STUN logger did not start" data/q6.json
    return 0
  fi
  defaults read com.google.Chrome WebRtcIPHandling >/dev/null 2>&1 && chrome_pre=true || chrome_pre=false
  defaults read org.mozilla.firefox EnterprisePoliciesEnabled >/dev/null 2>&1 && firefox_pre_enabled=true || firefox_pre_enabled=false
  defaults read org.mozilla.firefox Preferences >/dev/null 2>&1 && firefox_pre_prefs=true || firefox_pre_prefs=false
  q2_fact q6 chrome.policyBefore "$chrome_pre"
  q2_fact q6 firefox.enabledBefore "$firefox_pre_enabled"
  q2_fact q6 firefox.preferencesBefore "$firefox_pre_prefs"

  # Set here: q2_launch runs inside $( ) below, where its own assignment is lost to the cleanup.
  q2_browsers=1
  for run in chrome-base chrome-policy chrome-back firefox-base firefox-policy firefox-back; do
    browser="${run%%-*}"; label="q6-$run"
    if [ ! -d "$(browser_path "$browser")" ]; then q2_fact q6 "runs.$run" '"not installed"'; continue; fi
    if out_of_time || [ $(( $(date +%s) - started )) -ge 230 ]; then q2_fact q6 "runs.$run" '"not run: out of time"'; continue; fi
    skip=""
    case "$run" in
      chrome-policy)
        if [ "$chrome_pre" = true ]; then
          skip="a WebRtcIPHandling was there before: not overwritten"
        else
          q2_chrome_policy=chrome
          defaults write com.google.Chrome WebRtcIPHandling -string disable_non_proxied_udp
          q2_fact q6 chrome.written "$( [ "$(defaults read com.google.Chrome WebRtcIPHandling 2>/dev/null)" = disable_non_proxied_udp ] && echo true || echo false)"
        fi ;;
      chrome-back)
        if [ "$chrome_pre" = true ]; then
          skip="the policy run was skipped"
        else
          q2_restore_chrome_policy
          q2_fact q6 chrome.removed "$(q2_ft defaults read com.google.Chrome WebRtcIPHandling)"
        fi ;;
      firefox-policy)
        if [ "$firefox_pre_enabled" = true ] || [ "$firefox_pre_prefs" = true ]; then q2_firefox_policy=import; else q2_firefox_policy=keys; fi
        if q2_firefox_policy_write; then
          q2_fact q6 firefox.written "$(defaults read org.mozilla.firefox Preferences 2>/dev/null | grep -c 'media.peerconnection.ice')"
        else
          q2_firefox_policy=""
          skip="the Firefox domain exists and could not be saved first: not written"
        fi ;;
      firefox-back)
        [ -z "$q2_firefox_policy" ] && skip="the policy run was skipped"
        q2_restore_firefox_policy
        q2_fact q6 firefox.preferencesAfter "$(q2_tf defaults read org.mozilla.firefox Preferences)"
        q2_fact q6 firefox.enabledAfter "$(q2_tf defaults read org.mozilla.firefox EnterprisePoliciesEnabled)" ;;
    esac
    if [ -n "$skip" ]; then q2_fact q6 "runs.$run" "\"skipped: $skip\""; continue; fi
    q2_fact q6 "runs.$run" "$(q2_webrtc_run "$browser" "$label")"
  done
  q2_restore_chrome_policy
  q2_restore_firefox_policy
  kill "$q2_beacon" 2>/dev/null
  q2_beacon=""
  q2_write q6

  local summary status
  # Not inside $( ): bash 3.2 misreads a here-document in a command substitution.
  python3 -I - "$data/q6.json" >"$q2_work/q6-summary.txt" <<'PY'
import json, sys
facts = json.load(open(sys.argv[1]))
runs = facts.get("runs", {})
def run(name):
    value = runs.get(name)
    return value if isinstance(value, dict) and value.get("state") == "ran" else None
judged, parts = {}, []
for browser in ("chrome", "firefox"):
    base, policy, back = run(browser + "-base"), run(browser + "-policy"), run(browser + "-back")
    if not (base and policy):
        parts.append("%s: no reading" % browser)
        continue
    if browser == "chrome":
        exposed = lambda r: r["candidates"] + r["stunRequests"]
        effect = exposed(base) > 0 and policy["candidates"] == 0
    else:
        exposed = lambda r: r.get("host", 0)
        effect = exposed(base) > 0 and exposed(policy) == 0
    if exposed(base) == 0:
        judged[browser] = None
        parts.append("%s: nothing to hide without the policy" % browser)
        continue
    judged[browser] = effect
    parts.append("%s: policy %s, without it again %s" % (
        browser, "took effect" if effect else "did not take effect",
        ("yes" if back and exposed(back) > 0 else "no") if back else "not read"))
facts["judged"] = judged
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(facts, handle, indent=1, sort_keys=True)
values = [v for v in judged.values() if v is not None]
status = "INCONCLUSIVE" if not values else ("PASS" if all(values) else "FAIL")
print(status + " " + "; ".join(parts))
PY
  summary="$(cat "$q2_work/q6-summary.txt" 2>/dev/null)"
  status="${summary%% *}"
  case "$status" in
    PASS) verdict Q6 PASS "the WebRTC policies of Adapters.swift hide the candidates (${summary#* })" data/q6.json ;;
    FAIL) verdict Q6 FAIL "a WebRTC policy of Adapters.swift did not hide the candidates (${summary#* })" data/q6.json ;;
    *) verdict Q6 INCONCLUSIVE "no browser gave a reading to judge (${summary#* })" data/q6.json ;;
  esac
}

# --- Q7: NetBIOS name and SMB server description ------------------------------------------------

# q2_smb_view  One line of JSON: the plist's key names, and how its two names compare with the
# computer's names at this moment and with the markers.
q2_smb_view() {
  local cn lhn copy="$q2_work/smb-view.plist"
  cn="$(scutil --get ComputerName 2>/dev/null)"
  lhn="$(scutil --get LocalHostName 2>/dev/null)"
  rm -f "$copy"
  sudo -n /bin/cat "$q2_smb.plist" >"$copy" 2>/dev/null
  Q2_CN="$cn" Q2_LHN="$lhn" python3 -I - "$copy" <<'PY'
import json, os, plistlib, re, sys
cn, lhn = os.environ.get("Q2_CN", ""), os.environ.get("Q2_LHN", "")
try:
    with open(sys.argv[1], "rb") as handle:
        values = plistlib.load(handle)
except Exception:
    print(json.dumps({"exists": os.path.getsize(sys.argv[1]) > 0 if os.path.exists(sys.argv[1]) else False, "parsed": False}))
    sys.exit(0)
def same(a, b):
    return bool(a) and bool(b) and isinstance(a, str) and a.lower() == b.lower()
def squeeze(text):
    return re.sub(r"[^A-Za-z0-9-]", "", text or "")[:15]
nb, desc = values.get("NetBIOSName"), values.get("ServerDescription")
print(json.dumps({
    "exists": True, "parsed": True,
    "keys": sorted(k for k in values if re.fullmatch(r"[A-Za-z0-9_.-]{1,64}", k)),
    "netbiosEqualsLocalHostName": same(nb, lhn),
    "netbiosEqualsLocalHostName15": same(nb, squeeze(lhn)),
    "netbiosEqualsComputerName": same(nb, cn),
    "netbiosEqualsComputerName15": same(nb, squeeze(cn)),
    "netbiosIsMarker": same(nb, "ZCSpikeMarker") or same(nb, "ZCSPIKEMARKER2"),
    "descriptionEqualsComputerName": same(desc, cn),
    "descriptionIsMarker": same(desc, "ZCSpikeMarker") or same(desc, "zc-spike-description"),
}, sort_keys=True))
PY
  rm -f "$copy"
}

q2_shasum_smb() { sudo -n /usr/bin/shasum -a 256 "$q2_smb.plist" 2>/dev/null | awk '{ print $1 }'; }

q2_restore_names() {
  [ -n "$q2_names_changed" ] || return 0
  [ -n "$q2_cn_set" ] && sudo -n /usr/sbin/scutil --set ComputerName "$q2_cn" >/dev/null 2>&1
  [ -n "$q2_lhn_set" ] && sudo -n /usr/sbin/scutil --set LocalHostName "$q2_lhn" >/dev/null 2>&1
  q2_names_changed=""
}

# q2_smb_put KEY ORIGINAL WAS_SET  Puts one key back through defaults (cfprefsd), or removes it.
q2_smb_put() {
  if [ -n "$3" ]; then
    sudo -n /usr/bin/defaults write "$q2_smb" "$1" -string "$2" >/dev/null 2>&1
  else
    sudo -n /usr/bin/defaults delete "$q2_smb" "$1" >/dev/null 2>&1
  fi
}

# q2_smb_back KEY ORIGINAL WAS_SET  "true" when the key holds its first value again, or is absent
# again when it was absent.
q2_smb_back() {
  local now
  if now="$(sudo -n /usr/bin/defaults read "$q2_smb" "$1" 2>/dev/null)"; then
    [ -n "$3" ] && [ "$now" = "$2" ] && echo true || echo false
  else
    [ -z "$3" ] && echo true || echo false
  fi
}

# q2_restore_smb  Both keys as they were; a file that was not there is removed; a file that is
# still not the same bytes is copied back from the copy taken first.
q2_restore_smb() {
  [ -n "$q2_smb_changed" ] || return 0
  q2_smb_put NetBIOSName "$q2_nb" "$q2_nb_set"
  q2_smb_put ServerDescription "$q2_desc" "$q2_desc_set"
  if [ -z "$q2_smb_existed" ]; then
    sudo -n /usr/bin/defaults delete "$q2_smb" >/dev/null 2>&1
    sudo -n /bin/rm -f "$q2_smb.plist"
  elif [ -n "$q2_work" ] && [ -f "$q2_work/smb-before.plist" ] \
       && ! sudo -n /usr/bin/cmp -s "$q2_work/smb-before.plist" "$q2_smb.plist"; then
    sudo -n /bin/cp -p "$q2_work/smb-before.plist" "$q2_smb.plist"
  fi
  q2_smb_changed=""
}

q7() {
  q2_prepare
  local before_sum after_defaults after_final
  q2_cn="$(scutil --get ComputerName 2>/dev/null)" && q2_cn_set=1
  q2_lhn="$(scutil --get LocalHostName 2>/dev/null)" && q2_lhn_set=1
  q2_fact q7 computerNameSet "$( [ -n "$q2_cn_set" ] && echo true || echo false)"
  q2_fact q7 localHostNameSet "$( [ -n "$q2_lhn_set" ] && echo true || echo false)"
  if sudo -n /bin/test -f "$q2_smb.plist"; then q2_smb_existed=1; fi
  q2_fact q7 file.exists "$( [ -n "$q2_smb_existed" ] && echo true || echo false)"
  q2_fact q7 file.mode "$(ls -lO "$q2_smb.plist" 2>/dev/null | awk '{ print $1, $3, $4, $5 }')"
  q2_fact q7 file.userCanRead "$( [ -r "$q2_smb.plist" ] && echo true || echo false)"
  defaults read "$q2_smb" >/dev/null 2>&1
  q2_fact q7 file.userDefaultsReadExit "$?"
  q2_nb="$(sudo -n /usr/bin/defaults read "$q2_smb" NetBIOSName 2>/dev/null)" && q2_nb_set=1
  q2_desc="$(sudo -n /usr/bin/defaults read "$q2_smb" ServerDescription 2>/dev/null)" && q2_desc_set=1
  [ -n "$q2_smb_existed" ] && sudo -n /bin/cp -p "$q2_smb.plist" "$q2_work/smb-before.plist"
  before_sum="$(q2_shasum_smb)"
  q2_fact q7 view.before "$(q2_smb_view)"
  q2_fact q7 netbiosd.running "$(q2_tf pgrep -x netbiosd)"
  # [需核实] the job's label; only whether launchd knows it is recorded.
  q2_fact q7 netbiosd.launchdExit "$(sudo -n /bin/launchctl print system/com.apple.netbiosd >/dev/null 2>&1; echo $?)"

  # Does the SMB server's record follow a new computer name by itself?
  if [ -n "$q2_cn_set" ] && [ -n "$q2_lhn_set" ]; then
    q2_names_changed=1; q2_smb_changed=1
    sudo -n /usr/sbin/scutil --set ComputerName ZCSpikeMarker >/dev/null 2>&1
    q2_fact q7 rename.computerNameExit "$?"
    sudo -n /usr/sbin/scutil --set LocalHostName ZCSpikeMarker >/dev/null 2>&1
    q2_fact q7 rename.localHostNameExit "$?"
    sleep 10
    q2_fact q7 view.after10s "$(q2_smb_view)"
    sleep 50
    q2_fact q7 view.after60s "$(q2_smb_view)"
    q2_restore_names
    sleep 5
    q2_fact q7 rename.computerNameBack "$( [ "$(scutil --get ComputerName 2>/dev/null)" = "$q2_cn" ] && echo true || echo false)"
    q2_fact q7 rename.localHostNameBack "$( [ "$(scutil --get LocalHostName 2>/dev/null)" = "$q2_lhn" ] && echo true || echo false)"
    q2_fact q7 view.namesBack "$(q2_smb_view)"
  else
    q2_fact q7 rename "not run: a name was not set"
  fi

  # Written directly.
  q2_smb_changed=1
  sudo -n /usr/bin/defaults write "$q2_smb" NetBIOSName -string ZCSPIKEMARKER2 >/dev/null 2>&1
  q2_fact q7 direct.netbiosWriteExit "$?"
  sudo -n /usr/bin/defaults write "$q2_smb" ServerDescription -string zc-spike-description >/dev/null 2>&1
  q2_fact q7 direct.descriptionWriteExit "$?"
  q2_fact q7 direct.userReadsNetbiosMarker "$( [ "$(defaults read "$q2_smb" NetBIOSName 2>/dev/null)" = ZCSPIKEMARKER2 ] && echo true || echo false)"
  q2_fact q7 direct.userReadsDescriptionMarker "$( [ "$(defaults read "$q2_smb" ServerDescription 2>/dev/null)" = zc-spike-description ] && echo true || echo false)"
  q2_fact q7 view.direct "$(q2_smb_view)"
  sleep 3
  # [需核实] whether `smbutil status` asks netbiosd for the names of this Mac; exit code and
  # whether the marker shows, nothing else.
  q2_bounded 15 /usr/bin/smbutil status 127.0.0.1 >"$q2_work/smbutil.txt" 2>&1
  q2_fact q7 direct.smbutilStatusExit "$?"
  q2_fact q7 direct.smbutilShowsMarker "$(q2_tf grep -q -i ZCSPIKEMARKER2 "$q2_work/smbutil.txt")"
  q2_fact q7 direct.smbutilAnswered "$( [ -s "$q2_work/smbutil.txt" ] && echo true || echo false)"

  # Put back: through defaults first (what the helper would do), measured, then byte for byte.
  q2_smb_put NetBIOSName "$q2_nb" "$q2_nb_set"
  q2_smb_put ServerDescription "$q2_desc" "$q2_desc_set"
  sleep 2
  after_defaults="$(q2_shasum_smb)"
  q2_restore_smb
  sleep 1
  after_final="$(q2_shasum_smb)"
  if [ -n "$q2_smb_existed" ]; then
    q2_fact q7 restore.byDefaultsByteIdentical "$( [ -n "$before_sum" ] && [ "$after_defaults" = "$before_sum" ] && echo true || echo false)"
    q2_fact q7 restore.byteIdentical "$( [ -n "$before_sum" ] && [ "$after_final" = "$before_sum" ] && echo true || echo false)"
  else
    q2_fact q7 restore.fileGone "$(q2_tf sudo -n /bin/test ! -e "$q2_smb.plist")"
  fi
  q2_fact q7 restore.netbiosBack "$(q2_smb_back NetBIOSName "$q2_nb" "$q2_nb_set")"
  q2_fact q7 restore.descriptionBack "$(q2_smb_back ServerDescription "$q2_desc" "$q2_desc_set")"
  q2_fact q7 restore.computerNameBack "$( [ -z "$q2_cn_set" ] || [ "$(scutil --get ComputerName 2>/dev/null)" = "$q2_cn" ] && echo true || echo false)"
  q2_fact q7 restore.localHostNameBack "$( [ -z "$q2_lhn_set" ] || [ "$(scutil --get LocalHostName 2>/dev/null)" = "$q2_lhn" ] && echo true || echo false)"
  q2_write q7

  # byDefaultsByteIdentical is a finding (does a defaults round trip keep the bytes?), not a
  # failure to put back: the byte-for-byte copy after it is the restore.
  if python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])).get("restore", {}); sys.exit(0 if r and all(v is True for k, v in r.items() if k != "byDefaultsByteIdentical") else 1)' "$data/q7.json"; then
    verdict Q7 PASS "who reads the SMB names, whether they follow the computer name and a direct write are recorded; everything put back" data/q7.json
  else
    verdict Q7 FAIL "the SMB names or the computer names were not put back exactly (see restore in q7.json)" data/q7.json
  fi
}

# --- Q8: Wi-Fi country code ---------------------------------------------------------------------

q8() {
  q2_prepare
  local ports ioreg_count names state dir
  ports="$(/usr/sbin/networksetup -listallhardwareports 2>/dev/null | grep -c '^Hardware Port: Wi-Fi')"
  q2_fact q8 hardwarePortsWiFi "${ports:-0}"
  # Instances of the class or of classes derived from it [需核实 the class name on every model].
  ioreg_count="$(ioreg -r -c IO80211Interface 2>/dev/null | grep -c '+-o')"
  q2_fact q8 ioregIO80211Interface "${ioreg_count:-0}"
  q2_fact q8 ioregAnyIO80211 "$(ioreg -l -w0 2>/dev/null | grep -c 'class IO80211')"
  # The names of the properties that mention a country, if a Wi-Fi interface is there (names only).
  q2_fact q8 countryPropertyNames "$(ioreg -r -c IO80211Interface -l -w0 2>/dev/null | grep -o -E '"[A-Za-z0-9_]*[Cc]ountry[A-Za-z0-9_]*"' | sort -u | tr -d '"' | paste -s -d , -)"
  cat >"$q2_work/wlan.swift" <<'SWIFT'
import CoreWLAN
// Booleans and counts only: never the country code, the network or an address.
// [需核实] whether countryCode() is nil without Location Services permission for this binary:
// countryCodePresent=false with powerOn=true may mean "not allowed", not "no code".
let names = CWWiFiClient.interfaceNames() ?? []
print("interfaceNames=\(names.count)")
if let interface = CWWiFiClient.shared().interface() {
    print("interface=present")
    print("powerOn=\(interface.powerOn())")
    print("countryCodePresent=\(interface.countryCode() != nil)")
} else {
    print("interface=nil")
}
SWIFT
  q2_bounded 180 xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos15.0" -o "$q2_work/wlan" \
    "$q2_work/wlan.swift" >"$q2_work/wlan-build.txt" 2>&1
  q2_fact q8 coreWLAN.buildExit "$?"
  if [ -x "$q2_work/wlan" ]; then
    q2_bounded 20 "$q2_work/wlan" >"$q2_work/wlan.txt" 2>/dev/null
    q2_fact q8 coreWLAN.runExit "$?"
    q2_fact q8 coreWLAN.interfaceNames "$(awk -F= '$1 == "interfaceNames" { print $2 + 0 }' "$q2_work/wlan.txt")"
    q2_fact q8 coreWLAN.interface "$(awk -F= '$1 == "interface" && ($2 == "nil" || $2 == "present") { print $2 }' "$q2_work/wlan.txt")"
    q2_fact q8 coreWLAN.powerOn "$(awk -F= '$1 == "powerOn" && ($2 == "true" || $2 == "false") { print $2 }' "$q2_work/wlan.txt")"
    q2_fact q8 coreWLAN.countryCodePresent "$(awk -F= '$1 == "countryCodePresent" && ($2 == "true" || $2 == "false") { print $2 }' "$q2_work/wlan.txt")"
  fi
  dir=/private/var/db/com.apple.countryd
  q2_fact q8 countryd.exists "$(q2_tf sudo -n /bin/test -d "$dir")"
  q2_fact q8 countryd.directory "$(sudo -n /bin/ls -leOd@ "$dir" 2>/dev/null | awk 'NR == 1 { print $1, $3, $4, $5 }')"
  q2_fact q8 countryd.aclLines "$(sudo -n /bin/ls -leOd@ "$dir" 2>/dev/null | grep -c -E '^ [0-9]+: ')"
  q2_fact q8 countryd.userCanList "$(q2_tf /bin/ls "$dir")"
  q2_fact q8 countryd.files "$(sudo -n /bin/ls -1A "$dir" 2>/dev/null | grep -c .)"
  # No file name is published (one could be a country code or name, "JP.plist"): only the
  # known extensions and whether a name mentions a cache or a country.
  sudo -n /bin/ls -1A "$dir" >"$q2_work/countryd.txt" 2>/dev/null
  q2_fact q8 countryd.extensions "$(sed -n -E 's/^.*\.([A-Za-z]{1,10})$/\1/p' "$q2_work/countryd.txt" | tr '[:upper:]' '[:lower:]' \
    | grep -x -E 'plist|db|sqlite|sqlite-wal|sqlite-shm|json|dat|bin|cache|log' | sort -u | paste -s -d , -)"
  q2_fact q8 countryd.nameMentionsCache "$(q2_tf grep -q -i cache "$q2_work/countryd.txt")"
  q2_fact q8 countryd.nameMentionsCountry "$(q2_tf grep -q -i country "$q2_work/countryd.txt")"
  q2_write q8
  state="$(awk -F= '$1 == "interface" { print $2 }' "$q2_work/wlan.txt" 2>/dev/null)"
  names="$(awk -F= '$1 == "interfaceNames" { print $2 + 0 }' "$q2_work/wlan.txt" 2>/dev/null)"
  if [ "${ports:-0}" -eq 0 ] && [ "${ioreg_count:-0}" -eq 0 ] && [ "${state:-nil}" != present ] && [ "${names:-0}" -eq 0 ]; then
    verdict Q8 INCONCLUSIVE "no Wi-Fi on the runner: only on the user's Mac (countryd's directory recorded)" data/q8.json
  else
    verdict Q8 PASS "a Wi-Fi interface is there: whether CoreWLAN gives a country code and the property names are recorded" data/q8.json
  fi
}

# --- Q10: names an app can read -----------------------------------------------------------------

q2_current_location() { /usr/sbin/networksetup -getcurrentlocation 2>/dev/null; }

q2_remove_location() {
  [ -n "$q2_location" ] || return 0
  local current
  current="$(q2_current_location)"
  if [ -n "$q2_location_before" ] && [ "$current" != "$q2_location_before" ]; then
    q2_bounded 30 sudo -n /usr/sbin/networksetup -switchtolocation "$q2_location_before" >/dev/null 2>&1
    current="$(q2_current_location)"
  fi
  # The location the Mac is in is never deleted: q2_location stays set, the cleanup tries again,
  # and marker.gone reads false.
  [ "$current" = "$q2_marker_location" ] && return 0
  q2_bounded 30 sudo -n /usr/sbin/networksetup -deletelocation "$q2_marker_location" >/dev/null 2>&1
  q2_location=""
}

# q2_sets  Counts of Sets in preferences.plist read as a plain user: "SETS NAMED" or "unreadable".
q2_sets() {
  python3 -I - /Library/Preferences/SystemConfiguration/preferences.plist "$q2_marker_location" <<'PY'
import plistlib, sys
try:
    with open(sys.argv[1], "rb") as handle:
        prefs = plistlib.load(handle)
except Exception:
    print("unreadable")
    sys.exit(0)
sets = prefs.get("Sets") or {}
named = [s for s in sets.values() if isinstance(s, dict) and s.get("UserDefinedName")]
marker = any(s.get("UserDefinedName") == sys.argv[2] for s in named)
print(len(sets), len(named), "true" if marker else "false")
PY
}

q10() {
  q2_prepare
  local count after sets
  /usr/sbin/networksetup -listlocations >"$q2_work/locations.txt" 2>/dev/null
  q2_fact q10 locations.listExit "$?"
  count="$(grep -c . "$q2_work/locations.txt")"
  q2_fact q10 locations.count "${count:-0}"
  q2_location_before="$(q2_current_location)"
  q2_fact q10 locations.currentReadable "$( [ -n "$q2_location_before" ] && echo true || echo false)"
  q2_fact q10 locations.dynamicStoreSetupKeys "$(printf 'list Setup:/.*\n' | scutil 2>/dev/null | grep -c 'subKey')"
  printf 'show Setup:/\n' | scutil >"$q2_work/setup.txt" 2>/dev/null
  q2_fact q10 locations.dynamicStoreSetupHasName "$(q2_tf grep -q 'UserDefinedName' "$q2_work/setup.txt")"
  q2_fact q10 locations.preferencesUserCanRead "$( [ -r /Library/Preferences/SystemConfiguration/preferences.plist ] && echo true || echo false)"
  sets="$(q2_sets)"
  q2_fact q10 locations.preferencesSets "$(printf '%s' "$sets" | awk '{ print $1 }')"
  q2_fact q10 locations.preferencesNamedSets "$(printf '%s' "$sets" | awk '{ print $2 }')"
  q2_fact q10 services.count "$(/usr/sbin/networksetup -listallnetworkservices 2>/dev/null | tail -n +2 | grep -c .)"
  scutil --nc list >"$q2_work/nc.txt" 2>&1
  q2_fact q10 vpn.ncListExit "$?"
  q2_fact q10 vpn.configurations "$(tail -n +2 "$q2_work/nc.txt" | grep -c .)"
  scutil --proxy >"$q2_work/proxy.txt" 2>&1
  q2_fact q10 proxy.readExit "$?"
  q2_fact q10 proxy.autoConfigURLPresent "$(q2_tf grep -q 'ProxyAutoConfigURLString' "$q2_work/proxy.txt")"
  q2_fact q10 proxy.autoConfigEnabled "$(q2_tf grep -q -E 'ProxyAutoConfigEnable *: *1' "$q2_work/proxy.txt")"
  q2_fact q10 proxy.autoDiscoveryEnabled "$(q2_tf grep -q -E 'ProxyAutoDiscoveryEnable *: *1' "$q2_work/proxy.txt")"

  # A location of our own, never switched to: can a plain user read its name?
  if [ -z "$q2_location_before" ]; then
    q2_fact q10 marker "not run: the current location could not be read"
  else
    q2_location=1
    sudo -n /usr/sbin/networksetup -createlocation "$q2_marker_location" populate >/dev/null 2>&1
    q2_fact q10 marker.createExit "$?"
    sleep 2
    q2_fact q10 marker.currentUnchanged "$( [ "$(q2_current_location)" = "$q2_location_before" ] && echo true || echo false)"
    /usr/sbin/networksetup -listlocations >"$q2_work/locations-with.txt" 2>/dev/null
    q2_fact q10 marker.inListAsUser "$(q2_tf grep -q -x -F "$q2_marker_location" "$q2_work/locations-with.txt")"
    q2_fact q10 marker.inPreferencesAsUser "$(q2_sets | awk '{ print ($3 == "true") ? "true" : "false" }')"
    # Setup:/ names the current set only; the marker is never current, so false is expected here.
    printf 'show Setup:/\n' | scutil >"$q2_work/setup-with.txt" 2>/dev/null
    q2_fact q10 marker.inDynamicStore "$(q2_tf grep -q -F "$q2_marker_location" "$q2_work/setup-with.txt")"
    q2_remove_location
    sleep 1
    /usr/sbin/networksetup -listlocations >"$q2_work/locations-after.txt" 2>/dev/null
    q2_fact q10 marker.listAfterExit "$?"
    after="$(grep -c . "$q2_work/locations-after.txt")"
    # Gone only when the list could be read and does not name it.
    q2_fact q10 marker.gone "$( [ -s "$q2_work/locations-after.txt" ] && ! grep -q -x -F "$q2_marker_location" "$q2_work/locations-after.txt" && echo true || echo false)"
    q2_fact q10 marker.countBack "$( [ "${after:-0}" = "${count:-0}" ] && echo true || echo false)"
    q2_fact q10 marker.currentStill "$( [ "$(q2_current_location)" = "$q2_location_before" ] && echo true || echo false)"
  fi
  q2_write q10
  if grep -q '"inListAsUser": true' "$data/q10.json" && grep -q '"gone": true' "$data/q10.json"; then
    verdict Q10 PASS "a plain user reads the network location names (a made-up one included), the VPN configurations and whether a PAC address is set; the made-up location is gone" data/q10.json
  elif grep -q '"gone": false' "$data/q10.json"; then
    verdict Q10 FAIL "the made-up network location was not removed" data/q10.json
  else
    verdict Q10 INCONCLUSIVE "the made-up location could not be created or read (counts recorded)" data/q10.json
  fi
}

# --- Q11: printers ------------------------------------------------------------------------------

q2_remove_printer() {
  [ -n "$q2_printer" ] || return 0
  q2_bounded 30 sudo -n /usr/sbin/lpadmin -x "$q2_marker_printer" >/dev/null 2>&1
  q2_printer=""
}

# q2_printer_try LABEL LPADMIN-ARGUMENTS...  One way of creating the queue; its exit code and the
# kind of complaint (known phrases only) are recorded. True when the queue exists afterwards.
q2_printer_try() {
  local label="$1" code
  shift
  q2_printer=1
  q2_bounded 30 sudo -n /usr/sbin/lpadmin -p "$q2_marker_printer" "$@" >"$q2_work/lpadmin-$label.txt" 2>&1
  code=$?
  q2_fact q11 "create.$label.exit" "$code"
  q2_fact q11 "create.$label.said" "$(grep -o -i -E 'file device uris have been disabled|raw queues are deprecated|printer drivers are deprecated|deprecated|unable to [a-z ]+|bad device-uri|not found|forbidden|unauthorized' "$q2_work/lpadmin-$label.txt" | tr '[:upper:]' '[:lower:]' | sort -u | paste -s -d , -)"
  lpstat -p "$q2_marker_printer" >/dev/null 2>&1
}

q11() {
  q2_prepare
  local made="" ppd test_file uri
  q2_fact q11 otherQueues "$(lpstat -e 2>/dev/null | grep -c .)"
  set -- -E -L zc-marker-location -D zc-marker-info
  # [需核实] which of these the runner's CUPS takes: no model, raw, a generic PPD, IPP Everywhere.
  if q2_printer_try file "$@" -v file:///dev/null; then made="file"
  elif q2_printer_try file-raw "$@" -v file:///dev/null -m raw; then made=file-raw
  else
    ppd="/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/PrintCore.framework/Versions/A/Resources/Generic.ppd"
    if [ -f "$ppd" ] && q2_printer_try ipp-generic "$@" -v ipp://127.0.0.1:9/ipp/print -P "$ppd"; then made=ipp-generic
    elif q2_printer_try ipp-raw "$@" -v ipp://127.0.0.1:9/ipp/print -m raw; then made=ipp-raw
    elif q2_printer_try ipp-everywhere "$@" -v ipp://127.0.0.1:9/ipp/print -m everywhere; then made=ipp-everywhere
    fi
  fi
  set --
  q2_fact q11 createdWith "${made:-none}"
  if [ -z "$made" ]; then
    q2_remove_printer
    q2_write q11
    verdict Q11 INCONCLUSIVE "no throw-away print queue could be created (lpadmin exit codes in q11.json)" data/q11.json
    return 0
  fi
  lpstat -l -p "$q2_marker_printer" >"$q2_work/lpstat.txt" 2>&1
  q2_fact q11 user.lpstatExit "$?"
  q2_fact q11 user.lpstatShowsLocation "$(q2_tf grep -q -F zc-marker-location "$q2_work/lpstat.txt")"
  q2_fact q11 user.lpstatShowsInfo "$(q2_tf grep -q -F zc-marker-info "$q2_work/lpstat.txt")"
  lpoptions -p "$q2_marker_printer" >"$q2_work/lpoptions.txt" 2>&1
  q2_fact q11 user.lpoptionsExit "$?"
  q2_fact q11 user.lpoptionsShowsLocation "$(q2_tf grep -q -F zc-marker-location "$q2_work/lpoptions.txt")"
  q2_fact q11 user.lpoptionsShowsInfo "$(q2_tf grep -q -F zc-marker-info "$q2_work/lpoptions.txt")"
  # The IPP request any app can make to the local scheduler.
  test_file="$q2_work/get-attributes.test"
  cat >"$test_file" <<'IPP'
{
  NAME "q11"
  OPERATION Get-Printer-Attributes
  GROUP operation-attributes-tag
  ATTR charset attributes-charset utf-8
  ATTR naturalLanguage attributes-natural-language en
  ATTR uri printer-uri $uri
  ATTR keyword requested-attributes printer-location,printer-info,printer-is-shared
  STATUS successful-ok
}
IPP
  uri="ipp://localhost/printers/$q2_marker_printer"
  q2_bounded 20 /usr/bin/ipptool -t -v "$uri" "$test_file" >"$q2_work/ipptool.txt" 2>&1
  q2_fact q11 user.ipptoolExit "$?"
  q2_fact q11 user.ipptoolShowsLocation "$(q2_tf grep -q -F zc-marker-location "$q2_work/ipptool.txt")"
  q2_fact q11 user.ipptoolShowsInfo "$(q2_tf grep -q -F zc-marker-info "$q2_work/ipptool.txt")"
  q2_fact q11 queueShared "$(q2_tf grep -q -E 'printer-is-shared \(boolean\) = true' "$q2_work/ipptool.txt")"
  q2_fact q11 sandbox "not checked"
  q2_remove_printer
  q2_fact q11 gone "$(lpstat -p "$q2_marker_printer" >/dev/null 2>&1 && echo false || echo true)"
  q2_write q11
  if grep -q '"gone": false' "$data/q11.json"; then
    verdict Q11 FAIL "the throw-away print queue was not removed" data/q11.json
  elif grep -q -E '"(lpstat|lpoptions|ipptool)ShowsLocation": true' "$data/q11.json"; then
    verdict Q11 PASS "a plain user reads a queue's location (and description) through lpstat, lpoptions or IPP; the sandboxed reader was not checked" data/q11.json
  else
    verdict Q11 FAIL "a plain user did not see the queue's location through lpstat, lpoptions or IPP" data/q11.json
  fi
}

# --- Q12: user-installed root certificates ------------------------------------------------------

# q2_trust_count [FLAG]  "COUNT EXIT" of `security dump-trust-settings` in that domain, as the user.
q2_trust_count() {
  local out code count
  out="$(q2_bounded 30 /usr/bin/security dump-trust-settings "$@" 2>&1)"
  code=$?
  count="$(printf '%s\n' "$out" | awk -F'= *' '/Number of trusted certs/ { print $2 + 0; exit }')"
  echo "${count:-0} $code"
}

q2_restore_rule() {
  [ -n "$q2_rule_saved" ] || return 0
  [ -n "$q2_work" ] && [ -f "$q2_work/trust-rule.plist" ] || return 0
  # Not bounded: a command run in the background reads /dev/null, and this one reads the rule.
  sudo -n /usr/bin/security authorizationdb write com.apple.trust-settings.admin <"$q2_work/trust-rule.plist" >/dev/null 2>&1 \
    && q2_rule_saved=""
}

# Changing the admin trust settings asks for an administrator's approval, also of root (ci/z3update.sh):
# the rule is opened for the one change and put back at once.
# The original is read once: while it is saved (q2_rule_saved), the rule may stand at "allow"
# from an aborted step, and reading it again would put "allow" back as the original.
q2_open_rule() {
  if [ -z "$q2_rule_saved" ] || [ ! -s "$q2_work/trust-rule.plist" ]; then
    sudo -n /usr/bin/security authorizationdb read com.apple.trust-settings.admin >"$q2_work/trust-rule.plist" 2>/dev/null || return 1
    [ -s "$q2_work/trust-rule.plist" ] || return 1
    q2_rule_saved=1
  fi
  q2_bounded 30 sudo -n /usr/bin/security authorizationdb write com.apple.trust-settings.admin allow >/dev/null 2>&1
}

q2_remove_ca() {
  [ -n "$q2_ca" ] || return 0
  [ -n "$q2_work" ] && [ -f "$q2_work/ca/cert.pem" ] || return 0
  q2_open_rule
  q2_bounded 30 sudo -n /usr/bin/security remove-trusted-cert -d "$q2_work/ca/cert.pem" >/dev/null 2>&1
  q2_restore_rule
  q2_bounded 30 sudo -n /usr/bin/security delete-certificate -c "$q2_marker_ca" /Library/Keychains/System.keychain >/dev/null 2>&1
  q2_ca=""
}

q2_keychain_count() {
  /usr/bin/security find-certificate -a /Library/Keychains/System.keychain 2>/dev/null | grep -c '^keychain: '
}

q12() {
  q2_prepare
  local user admin system keychain before how="" ca="$q2_work/ca" addext=true
  user="$(q2_trust_count)"; admin="$(q2_trust_count -d)"; system="$(q2_trust_count -s)"
  keychain="$(q2_keychain_count)"
  before="$user $admin $system $keychain"
  q2_fact q12 before.user "${user% *}"; q2_fact q12 before.userExit "${user#* }"
  q2_fact q12 before.admin "${admin% *}"; q2_fact q12 before.adminExit "${admin#* }"
  q2_fact q12 before.system "${system% *}"; q2_fact q12 before.systemExit "${system#* }"
  q2_fact q12 before.systemKeychainCertificates "${keychain:-0}"
  mkdir -p "$ca"
  if ! /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$ca/key.pem" -out "$ca/cert.pem" -days 2 \
       -subj "/CN=$q2_marker_ca" -addext "basicConstraints=critical,CA:TRUE" \
       -addext "keyUsage=critical,keyCertSign,cRLSign" >"$q2_work/openssl.txt" 2>&1; then
    # [需核实] LibreSSL's req without -addext: v3_ca from its own configuration, if it has one.
    addext=false
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$ca/key.pem" -out "$ca/cert.pem" -days 2 \
      -subj "/CN=$q2_marker_ca" >>"$q2_work/openssl.txt" 2>&1
  fi
  q2_fact q12 ca.addext "$addext"
  if [ ! -s "$ca/cert.pem" ]; then
    q2_write q12
    verdict Q12 INCONCLUSIVE "no throw-away CA could be made with openssl (counts recorded)" data/q12.json
    return 0
  fi
  q2_ca=1
  if q2_bounded 60 sudo -n /usr/bin/security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$ca/cert.pem" \
       >"$q2_work/add.txt" 2>&1; then
    how=direct
  else
    if q2_open_rule; then
      q2_bounded 60 sudo -n /usr/bin/security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$ca/cert.pem" \
        >>"$q2_work/add.txt" 2>&1 && how="rule opened"
    fi
    # Also when opening failed half-way (read, but not written to "allow").
    q2_restore_rule
  fi
  q2_fact q12 ca.trusted "${how:-no}"
  user="$(q2_trust_count)"; admin="$(q2_trust_count -d)"
  q2_fact q12 with.user "${user% *}"
  q2_fact q12 with.admin "${admin% *}"; q2_fact q12 with.adminExit "${admin#* }"
  q2_fact q12 with.systemKeychainCertificates "$(q2_keychain_count)"
  q2_bounded 30 /usr/bin/security dump-trust-settings -d >"$q2_work/trust-admin.txt" 2>/dev/null
  q2_fact q12 with.userSeesMarkerInAdminTrust "$(q2_tf grep -q -F "$q2_marker_ca" "$q2_work/trust-admin.txt")"
  q2_fact q12 with.userFindsMarkerInSystemKeychain "$(q2_tf q2_bounded 30 /usr/bin/security find-certificate -c "$q2_marker_ca" /Library/Keychains/System.keychain)"
  q2_fact q12 with.sandbox "not checked"
  q2_remove_ca
  user="$(q2_trust_count)"; admin="$(q2_trust_count -d)"; system="$(q2_trust_count -s)"
  q2_fact q12 after.user "${user% *}"
  q2_fact q12 after.admin "${admin% *}"
  q2_fact q12 after.system "${system% *}"
  q2_fact q12 after.backToBaseline "$( [ "$user $admin $system $(q2_keychain_count)" = "$before" ] && echo true || echo false)"
  q2_fact q12 after.markerGone "$(q2_ft q2_bounded 30 /usr/bin/security find-certificate -c "$q2_marker_ca" /Library/Keychains/System.keychain)"
  q2_fact q12 after.ruleRestored "$( [ -z "$q2_rule_saved" ] && echo true || echo false)"
  q2_write q12
  if [ -z "$how" ]; then
    verdict Q12 INCONCLUSIVE "the throw-away CA could not be trusted in the admin domain (counts recorded)" data/q12.json
  elif grep -q '"markerGone": false' "$data/q12.json"; then
    verdict Q12 FAIL "the throw-away CA was not removed again" data/q12.json
  else
    verdict Q12 PASS "trust-settings counts per domain recorded with and without a throw-away root; the sandboxed reader was not checked" data/q12.json
  fi
}

# --- Q13: Bonjour -------------------------------------------------------------------------------

q13() {
  q2_prepare
  local pid pids="" types count=0 type instances
  /usr/bin/dns-sd -B _services._dns-sd._udp local. >"$q2_work/bonjour-types.txt" 2>&1 &
  pid=$!
  sleep 6
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  q2_fact q13 metaBrowseExit "$?"
  q2_fact q13 metaBrowseStarted "$(q2_tf grep -q 'STARTING' "$q2_work/bonjour-types.txt")"
  # kDNSServiceErr_PolicyDenied is -65570 [需核实 the text dns-sd prints with it].
  q2_fact q13 metaBrowseDenied "$(q2_tf grep -q -i -E 'denied|not permitted|-65570' "$q2_work/bonjour-types.txt")"
  # In the meta browse the "instance name" is the service and the type column its protocol.
  types="$(awk '$2 == "Add" { proto = $6; sub(/\..*/, "", proto); if ($7 ~ /^_[A-Za-z0-9-]+$/ && proto ~ /^_(tcp|udp)$/) print $7 "." proto }' \
    "$q2_work/bonjour-types.txt" | sort -u)"
  q2_fact q13 serviceTypes "$(printf '%s\n' "$types" | grep -c .)"
  for type in $types; do
    count=$((count + 1))
    [ "$count" -gt 20 ] && break
    /usr/bin/dns-sd -B "$type" local. >"$q2_work/bonjour-$count.txt" 2>&1 &
    pids="$pids $!"
  done
  if [ -n "$pids" ]; then
    sleep 4
    for pid in $pids; do kill "$pid" 2>/dev/null; done
    for pid in $pids; do wait "$pid" 2>/dev/null; done
  fi
  instances=0
  if [ "$count" -gt 0 ]; then
    # Domain, type and name, without the time and the interface: one instance seen on two interfaces counts once.
    instances="$(cat "$q2_work"/bonjour-[0-9]*.txt 2>/dev/null | awk '$2 == "Add" { $1 = $2 = $3 = $4 = ""; print }' | sort -u | grep -c .)"
  fi
  q2_fact q13 serviceTypesBrowsed "$( [ "$count" -gt 20 ] && echo 20 || echo "$count")"
  q2_fact q13 instances "${instances:-0}"
  q2_fact q13 note "counts include this Mac's own services"
  q2_write q13
  if grep -q '"metaBrowseStarted": true' "$data/q13.json"; then
    verdict Q13 PASS "a plain process browses Bonjour without any permission prompt: counts of service types and instances recorded" data/q13.json
  else
    verdict Q13 INCONCLUSIVE "dns-sd did not start browsing (see q13.json)" data/q13.json
  fi
}
