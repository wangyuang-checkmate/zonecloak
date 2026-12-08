# shellcheck shell=bash disable=SC2154,SC2024
# The update of 0.4.0 end to end, on the hosted Mac of ci/z3.sh, which sources this file after its
# own helpers (z3_fact, helper_status, status_says, wait_status, wait_protected, cdhash_as_root,
# agent_pids, wait_agent, start_real_dns, ...) and runs each z3_update_* below as a check. (SC2154:
# the variables are z3.sh's; SC2024: redirections after sudo are meant to be the job's own files.)
#
# The installed agent is driven as a person drives it (`zonecloak update check | install | status`)
# against a stand-in for GitHub's download hosts on this Mac's loopback (ci/z3040.py serve, with a
# throw-away authority trusted for the scenario only and /etc/hosts pointing the four hosts here).
# The archives are the build's own binaries under other versions (ci/e2e-builds.sh, the build
# job's e2e-<builder> artifact in ZC_E2E), signed under a throw-away Sigstore trust that root puts
# into the helper's folder as its test trust, here and nowhere else.
#
#   prepare        the archives, the authority, the hosts, the stand-in, the test trust (the helper
#                  is restarted to read it and says "testTrust" in its status)
# As GitHub does, the stand-in's github.com never sends a release asset itself: it answers 302 to a
# store (release-assets.githubusercontent.com; objects.githubusercontent.com for the rollback), and
# the swap and the rollback check that the archive came that way.
#   refusals       a tampered archive (one byte more); the bundle of another artifact; an older
#                  archive attested under a newer name (a downgrade by name); a development build
#                  attested under a release's name: the helper refuses each (its log says why), the
#                  agent says that the update does not match the published build, the window offers
#                  no Terminal command, and nothing changed. Each uses bytes of its own: the agent
#                  remembers a refused archive by its SHA-256 for seven days.
#   signatures     three whole archives whose bundles are right in everything but ONE signature
#                  (ci/mkattest.py: the envelope signed by another key, the certificate's key over
#                  another payload, a certificate the intermediate did not sign): refused, and the
#                  helper's log names that signature (envelopeSignature, chainSignature). A signature
#                  check that said yes to everything would install them.
#   staging        what the agent hands over is changed while the stand-in holds the archive half
#                  sent (z3040.py's stall): the bundle's name a link to a file of root's, the bundle
#                  made root's, a second name (hard link) for the archive, the updates folder
#                  replaced by a link. The helper refuses each before it reads anything of it
#                  (local: unreadable, never a provenance check; for the folder, its own log line),
#                  and no stage, marker or job is left.
#   swap           9.0.0 while the apps are frozen: checked and downloaded through the VPN, and
#                  while the stand-in holds the archive half sent, a DNS server on this Mac that
#                  answers for real (as z3_loopback_dns) freezes them; then the helper's
#                  verification, the swap, the new helper and agent answer, the protected list and
#                  the pin are the new ones, update.result says installed and the agent read it
#                  ("Updated to 9.0.0"), no job, marker, stage or background item is left, and the
#                  fixture was never seen running while the swap went on (a timeline of the process
#                  table, every 0.2 s). Then the DNS gate (0.4.1): with that DNS a plain
#                  `update check` is refused (exit 4) naming the DNS, `update status` names the DNS
#                  wait, and the agent fetches nothing by itself
#   not applicable 8.9.9 (older) and 9.1.0-dev (not a release), honestly named: "Up to date", and
#                  neither is downloaded nor handed to the helper
#   rollback       9.0.1, whose helper cannot start: the job puts 9.0.0 back (update.result
#                  rolled-back, helper-start), the old helper answers, and the window shows the
#                  Terminal command for this proven swap failure (the positive control of the
#                  refusals' "no command")
#   redirect refused  github.com's 302 for 9.0.2 goes to codeload.github.com (GitHub's, not on the
#                  updater's list): not followed, nothing asked there, nothing downloaded or handed
#                  to the helper, "Could not download 9.0.2", nothing changed
#   done           the test trust removed (the restarted helper no longer says testTrust), the
#                  stand-in, the hosts and the authority taken away
#
# Without ZC_E2E, or when the build could not make the archives, every check here is recorded as
# not run: a failed step that says why.

e2e="${ZC_E2E:-}"
upd="$work/update"
# GitHub's four hosts of the updater's list, and the decoy (z3040.py: GitHub's, not on the list), so
# that a redirect there which the agent wrongly followed would reach the stand-in and be seen.
upd_names="github.com raw.githubusercontent.com objects.githubusercontent.com release-assets.githubusercontent.com codeload.github.com"
upd_authority="ZoneCloak CI throw-away authority"
upd_ready=""         # the stand-in, the hosts, the authority and the test trust are in place
upd_hosts_set=""
upd_ca_trusted=""
upd_rule_saved=""
upd_server_started=""
upd_trust_put=""
upd_timeline_started=""
upd_swapped=""       # 9.0.0 was installed by the swap

upd_fact() { python3 ci/z3040.py fact --file "$e2e/e2e.json" --key "$1"; }
upd_zip() { printf '%s/ZoneCloak-%s-%s.zip' "$e2e" "$1" "$(upd_fact builder)"; }
upd_name() { printf 'ZoneCloak-%s-%s.zip' "$1" "$(upd_fact builder)"; }

# upd_answers NAME HOST STATUS  How many requests for NAME (the last part of a path; a redirect's
# query is not part of it) the stand-in answered from HOST with STATUS; an empty NAME, HOST or STATUS
# counts any.
upd_answers() {
  python3 - "$upd/server.log" "$@" <<'PY'
import json, sys
log, name, host, status = sys.argv[1:5]
count = 0
try:
    lines = open(log, encoding="utf-8").read().splitlines()
except OSError:
    lines = []
for line in lines:
    try:
        entry = json.loads(line)
    except ValueError:
        continue
    if name in ("", entry.get("file")) and host in ("", entry.get("host")) and status in ("", str(entry.get("status"))):
        count += 1
print(count)
PY
}

# upd_requests NAME  How many times the stand-in sent NAME whole (from whichever host).
upd_requests() { upd_answers "$1" "" 200; }

# upd_redirected CASE NAME STORE BEFORE_302 BEFORE_STORE  NAME was asked at github.com, which
# answered 302 (as GitHub does for a release asset), and the agent followed it to STORE, which sent
# it whole; github.com never sent it itself.
upd_redirected() {
  local bad=0
  [ "$(upd_answers "$2" github.com 302)" -gt "$4" ] || { echo "$1: $2 was not asked at github.com (no 302 there)"; bad=1; }
  [ "$(upd_answers "$2" "$3" 200)" -gt "$5" ] || { echo "$1: $2 did not come from $3 after the redirect"; bad=1; }
  [ "$(upd_answers "$2" github.com 200)" -eq 0 ] || { echo "$1: github.com sent $2 itself"; bad=1; }
  [ "$bad" -eq 0 ]
}

# upd_helper_said TEXT  How many lines of the helper's log hold TEXT.
upd_helper_said() {
  sudo -n sh -c "cat '$helper_data'/log/*.log" 2>/dev/null | grep -c -F "$1" || true
}

upd_stages_left() { sudo -n ls "$helper_data/update" 2>/dev/null | grep -q '^stage\.'; }
upd_pid_of_helper() { sudo -n launchctl print "system/$label" 2>/dev/null | awk '$1 == "pid" && $2 == "=" { print $3; exit }'; }
upd_protected_ids() {
  helper_status "$work/upd-ids.json" || return 1
  python3 -c 'import json, sys
s = json.load(open(sys.argv[1]))
s = s.get("status", s) if isinstance(s, dict) else {}
print(",".join(sorted(app.get("bundleID", "") for app in s.get("protectedApps", []))))' "$work/upd-ids.json"
}

# upd_serve ZIP SERVED VERSION BUNDLE [ROUTES OPTIONS...]  What the stand-in serves from now on: the
# channel's manifest for ZIP under the name SERVED and VERSION, ZIP itself and BUNDLE as its
# provenance (the options of `z3040.py routes`: a stall).
upd_serve() {
  local zip="$1" served="$2" version="$3" bundle="$4"
  shift 4
  python3 ci/z3040.py manifest --zip "$zip" --name "$served" --version "$version" --out "$upd/stable.json" || return 1
  python3 ci/z3040.py routes "$upd/routes.json" "$@" "stable.json=$upd/stable.json" "$served=$zip" "$served.sigstore.json=$bundle" || return 1
  z3_fact updateServed "name=$served" "version=$version" "zip=${zip##*/}" "bundle=${bundle##*/}"
}

# upd_run CASE GATE WANT SECONDS  Asks the agent to check (and to install once something is
# there), then reads `zonecloak update status` every two seconds until it matches the extended
# regular expression WANT. Only lines read after the stand-in sent GATE once more count: the line
# of the case before must not pass for this one's.
upd_run() {
  local cname="$1" gate="$2" said code before
  before="$(upd_requests "$gate")"
  : >"$data/z3-update-$cname-status.txt"
  said="$("$zc" update check 2>&1)"
  code=$?
  z3_fact update "case=$cname" "check=$said" "checkExit:=$code"
  [ "$code" -eq 0 ] || { echo "$cname: zonecloak update check exited $code: $said"; return 1; }
  upd_wait "$cname" "$gate" "$before" "$3" "$4"
}

# upd_wait CASE GATE BEFORE WANT SECONDS  upd_run's reading of `zonecloak update status` after the
# check, for a check asked earlier: lines count once the stand-in has sent GATE more than BEFORE times.
upd_wait() {
  local cname="$1" gate="$2" before="$3" want="$4" deadline=$((SECONDS + $5)) said status="" gated="" last_install=-100
  while [ "$SECONDS" -lt "$deadline" ]; do
    status="$("$zc" update status 2>&1)"
    printf '%s\t%s\n' "$SECONDS" "$status" >>"$data/z3-update-$cname-status.txt"
    [ -n "$gated" ] || [ "$(upd_requests "$gate")" -le "$before" ] || gated=1
    if [ -n "$gated" ] && printf '%s\n' "$status" | grep -Eq "$want"; then
      z3_fact update "case=$cname" "status=$status"
      return 0
    fi
    case "$status" in
      "Version "*" is available"* | *" is downloaded and will be installed"*)
        if [ $((SECONDS - last_install)) -ge 15 ]; then
          said="$("$zc" update install 2>&1)"
          z3_fact update "case=$cname" "install=$said"
          last_install=$SECONDS
        fi ;;
    esac
    sleep 2
  done
  z3_fact update "case=$cname" "status=$status" "met:=false"
  echo "$cname: the update status did not come to match '$want' within $5 s (last: $status; the lines in data/z3-update-$cname-status.txt)"
  return 1
}

# upd_unchanged CASE VERSION HELPER_CDHASH  Nothing of an update that was not installed is left,
# and everything runs as before.
upd_unchanged() {
  local cname="$1" bad=0 tries=0
  [ "$("$zc" version 2>&1)" = "$2" ] || { echo "$cname: the installed version reads $("$zc" version 2>&1), not $2"; bad=1; }
  [ "$(cdhash_as_root "$helper")" = "$3" ] || { echo "$cname: the helper is not the one from before"; bad=1; }
  helper_status "$data/z3-status-update-$cname.json" || { echo "$cname: the helper does not answer"; bad=1; }
  if sudo -n test -e "$helper_data/update.marker"; then echo "$cname: an update marker is left"; bad=1; fi
  if sudo -n launchctl print "system/$label.update" >/dev/null 2>&1; then echo "$cname: the update job is in launchd"; bad=1; fi
  # The helper removes the stage on its own queue, right after its answer.
  while upd_stages_left; do
    [ "$tries" -lt 20 ] || { echo "$cname: a stage is left in the helper's update folder"; bad=1; break; }
    sleep 0.5
    tries=$((tries + 1))
  done
  wait_protected running 60 "update-$cname" || { echo "$cname: the protected apps do not run"; bad=1; }
  [ "$bad" -eq 0 ]
}

# upd_window CASE  The window's Settings and Overview pages as text, for the checks of what it says.
upd_window() {
  "$zc" debug dump --page settings --lang en >"$data/z3-update-$1-settings.txt" 2>&1
  "$zc" debug dump --page overview --lang en >"$data/z3-update-$1-overview.txt" 2>&1
  cat "$data/z3-update-$1-settings.txt" "$data/z3-update-$1-overview.txt" >"$work/upd-window.txt"
}

# upd_refused CASE ZIP SERVED VERSION BUNDLE REFUSAL [WHY]  One archive the helper must refuse on its
# provenance (REFUSAL as its log says it: "provenance: subjectMismatch"); with WHY, the verifier's
# own reason, as the helper's log names it ("the provenance check refused (envelopeSignature)").
upd_refused() {
  local cname="$1" zip="$2" served="$3" version="$4" bundle="$5" refusal="$6" why="${7:-}" bad=0 before_version before_helper said_before why_before=0
  before_version="$("$zc" version 2>&1)"
  before_helper="$(cdhash_as_root "$helper")"
  said_before="$(upd_helper_said "update refused ($refusal)")"
  [ -z "$why" ] || why_before="$(upd_helper_said "the provenance check refused ($why)")"
  upd_serve "$zip" "$served" "$version" "$bundle" || return 1
  upd_run "$cname" "$served" 'does not match the published build' 300 || bad=1
  [ "$(upd_helper_said "update refused ($refusal)")" -gt "$said_before" ] \
    || { echo "$cname: the helper's log has no new line 'update refused ($refusal)'"; bad=1; }
  if [ -n "$why" ] && [ "$(upd_helper_said "the provenance check refused ($why)")" -le "$why_before" ]; then
    echo "$cname: the helper's log has no new line 'the provenance check refused ($why)': refused for another reason, or not by the signature check"
    bad=1
  fi
  upd_unchanged "$cname" "$before_version" "$before_helper" || bad=1
  [ "$bad" -eq 0 ]
}

# --- the stand-in, the authority, the hosts --------------------------------------------------------

upd_trust_authority() {
  local how=direct
  if ! bounded 60 sudo -n security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$upd/tls/ca.pem" \
       >"$data/z3-update-authority.txt" 2>&1; then
    # Changing the system's trust settings asks for an administrator's approval, also of root,
    # and nobody can give it here: the rule is opened for this one change and put back at once.
    how="rule opened"
    sudo -n security authorizationdb read com.apple.trust-settings.admin >"$upd/trust-rule.plist" 2>/dev/null \
      || { echo "the trust settings' rule cannot be read:"; cat "$data/z3-update-authority.txt"; return 1; }
    upd_rule_saved=1
    sudo -n security authorizationdb write com.apple.trust-settings.admin allow >/dev/null 2>&1
    bounded 60 sudo -n security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$upd/tls/ca.pem" \
      >>"$data/z3-update-authority.txt" 2>&1 || how=""
    upd_restore_rule
    [ -n "$how" ] || { echo "the throw-away authority could not be trusted:"; cat "$data/z3-update-authority.txt"; return 1; }
  fi
  upd_ca_trusted=1
  z3_fact updateAuthority "how=$how"
  # What the system's own evaluation says of the server's certificate (recorded; the agent's
  # downloads are the check).
  security verify-cert -c "$upd/tls/leaf.pem" -p ssl -s raw.githubusercontent.com -L >"$data/z3-update-verify-cert.txt" 2>&1
  z3_fact updateVerifyCert "exit:=$?"
}

upd_restore_rule() {
  [ -n "$upd_rule_saved" ] || return 0
  # Not bounded: a command run in the background reads /dev/null, and this one reads the rule.
  sudo -n security authorizationdb write com.apple.trust-settings.admin <"$upd/trust-rule.plist" >/dev/null 2>&1 && upd_rule_saved=""
}

upd_point_hosts() {
  local name tries=0
  sudo -n cp /etc/hosts "$upd/hosts.before" || return 1
  upd_hosts_set=1
  {
    cat "$upd/hosts.before"
    echo
    for name in $upd_names; do
      printf '127.0.0.1 %s # zonecloak-ci\n::1 %s # zonecloak-ci\n' "$name" "$name"
    done
  } >"$upd/hosts.new"
  sudo -n cp "$upd/hosts.new" /etc/hosts || return 1
  sudo -n dscacheutil -flushcache
  sudo -n killall -HUP mDNSResponder 2>/dev/null
  # mDNSResponder takes a changed hosts file up by itself on macOS 27 within a second; on 15 and
  # 26 it was not taken up within ten seconds (CI, 0.4.0's first run). A restart of the daemon
  # (launchd brings it back at once) after half a minute.
  until upd_hosts_answer | grep -qx loopback; do
    [ "$tries" -lt 120 ] || { echo "the hosts file is not taken up (the system answers: $(upd_hosts_answer))"; return 1; }
    tries=$((tries + 1))
    if [ "$tries" -eq 60 ]; then
      z3_fact updateHosts "restarted=mDNSResponder" "answer=$(upd_hosts_answer)"
      sudo -n killall mDNSResponder 2>/dev/null
    fi
    sleep 0.5
  done
  z3_fact updateHosts "seconds=$((tries / 2))"
}

# upd_hosts_answer  What the system resolver gives for GitHub's raw host, as a kind only (no address
# is kept): loopback, fake-ip (198.18/15), none or other.
upd_hosts_answer() {
  local found
  found="$(dscacheutil -q host -a name raw.githubusercontent.com 2>/dev/null | awk '/^ip_address:/ { print $2; exit }')"
  case "$found" in
    127.0.0.1) echo loopback ;;
    198.18.* | 198.19.*) echo fake-ip ;;
    "") echo none ;;
    *) echo other ;;
  esac
}

upd_restore_hosts() {
  [ -n "$upd_hosts_set" ] || return 0
  sudo -n cp "$upd/hosts.before" /etc/hosts && upd_hosts_set=""
  sudo -n dscacheutil -flushcache
  sudo -n killall -HUP mDNSResponder 2>/dev/null
}

upd_start_server() {
  local tries=0 code=""
  python3 ci/z3040.py routes "$upd/routes.json" || return 1
  rm -f "$upd/server.stop"
  sudo -n "$(command -v python3)" "$ZC_ROOT/ci/z3040.py" serve --routes "$upd/routes.json" --cert "$upd/tls/leaf.pem" \
    --key "$upd/tls/leaf.key" --log "$upd/server.log" --stop "$upd/server.stop" --port 443 --timeout 3600 \
    >"$data/z3-update-server.txt" 2>&1 &
  upd_server_started=1
  until [ "$code" = 404 ]; do
    [ "$tries" -lt 40 ] || { echo "the stand-in does not answer on 443 (last: $code):"; cat "$data/z3-update-server.txt"; return 1; }
    sleep 0.5
    tries=$((tries + 1))
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 --cacert "$upd/tls/ca.pem" https://raw.githubusercontent.com/zc-ci/updates/none 2>/dev/null)"
  done
}

upd_stop_server() {
  [ -n "$upd_server_started" ] || return 0
  touch "$upd/server.stop"
  sleep 1
  sudo -n pkill -f "z3040.py serve" 2>/dev/null
  upd_server_started=""
}

upd_remove_authority() {
  [ -n "$upd_ca_trusted" ] || return 0
  # Removing a trust setting waits for an administrator's approval in a dialog nobody answers
  # here (CI, macOS 27: the job hung until it was cancelled). The rule is opened first, and every
  # call is bounded.
  if sudo -n security authorizationdb read com.apple.trust-settings.admin >"$upd/trust-rule.plist" 2>/dev/null; then
    upd_rule_saved=1
    bounded 30 sudo -n security authorizationdb write com.apple.trust-settings.admin allow >/dev/null 2>&1
  fi
  bounded 30 sudo -n security remove-trusted-cert -d "$upd/tls/ca.pem" >/dev/null 2>&1
  upd_restore_rule
  bounded 30 sudo -n security delete-certificate -c "$upd_authority" /Library/Keychains/System.keychain >/dev/null 2>&1
  upd_ca_trusted=""
}

# upd_restart_helper NAME  launchd starts the helper again (it reads the test trust at its start);
# a helper that starts holds the apps until the exit is confirmed again.
upd_restart_helper() {
  sudo -n launchctl kickstart -k "system/$label" >/dev/null 2>&1 || { echo "the helper could not be restarted"; return 1; }
}

# update_clean_up [keep-authority]  Called by z3.sh's clean_up, on every exit: nothing of the
# scenario stays on the runner (the helper's folder with the test trust goes with the helper there).
# keep-authority (the self-update, before the update scenario): the throw-away authority stays
# trusted for the scenario to use. Trusting a second one in the same run waits for an
# administrator's approval nobody gives (CI, 0.4.1: both tries timed out on macOS 15 and 27).
update_clean_up() {
  [ -z "$upd_timeline_started" ] || { touch "$upd/timeline.stop" 2>/dev/null; upd_timeline_started=""; }
  [ ! -d "$upd" ] || touch "$upd/stall.go" "$upd/swap.go" 2>/dev/null
  upd_staging_undo folder "$HOME/Library/Application Support/ZoneCloak/updates" ""
  upd_stop_server
  upd_restore_hosts
  upd_restore_rule
  [ "${1:-}" = keep-authority ] || upd_remove_authority
  if [ -n "$upd_trust_put" ]; then sudo -n rm -f "$helper_data/test-trust.json"; upd_trust_put=""; fi
  return 0
}

# --- the checks ------------------------------------------------------------------------------------

z3_update_prepare() {
  local status version candidate certs=""
  [ -n "$e2e" ] && [ -f "$e2e/e2e.json" ] || { not_run "no archives for the update scenario (ZC_E2E: the build's e2e artifact)"; return 1; }
  status="$(upd_fact status)"
  [ "$status" = ok ] || { echo "not run: the build made no archives for the update scenario: $status"; return 1; }
  for version in 9.0.0 8.9.9 9.1.0-dev 9.0.1; do
    [ -f "$(upd_zip "$version")" ] && [ -f "$(upd_zip "$version").sigstore.json" ] || { echo "not run: $(upd_name "$version") or its bundle is missing"; return 1; }
  done
  for candidate in trust.json tampered.zip other-bytes.zip wrong-subject.sigstore.json older-as-newer.sigstore.json dev-as-release.sigstore.json \
                   sig-other-key.zip sig-other-key.sigstore.json sig-other-payload.zip sig-other-payload.sigstore.json \
                   sig-forged-cert.zip sig-forged-cert.sigstore.json; do
    [ -f "$e2e/$candidate" ] || { echo "not run: $candidate is missing"; return 1; }
  done
  mkdir -p "$upd" || return 1
  if [ -n "$upd_ca_trusted" ] && [ -f "$upd/tls/ca.pem" ] && [ -f "$upd/tls/leaf.pem" ]; then
    # The self-update's authority, still trusted (update_clean_up keep-authority).
    z3_fact updateCerts "reused=the self-update's authority"
  else
    for candidate in $(openssl_candidates); do
      if python3 ci/z3040.py certs --dir "$upd/tls" --openssl "$candidate" >"$data/z3-update-certs.txt" 2>&1; then
        certs="$candidate"
        break
      fi
    done
    [ -n "$certs" ] || { echo "no openssl could make the throw-away authority:"; cat "$data/z3-update-certs.txt"; return 1; }
    z3_fact updateCerts "openssl=$certs"
    upd_trust_authority || return 1
  fi
  upd_point_hosts || return 1
  upd_start_server || return 1
  sudo -n install -o root -g wheel -m 600 "$e2e/trust.json" "$helper_data/test-trust.json" || return 1
  upd_trust_put=1
  upd_restart_helper || return 1
  wait_status "s.get('testTrust') is True" 60 update-test-trust || return 1
  wait_status "not s.get('lock', {}).get('frozen') and s.get('exit', {}).get('state') == 'confirmed'" 300 update-prepared || return 1
  wait_protected running 60 update-prepared || return 1
  upd_ready=1
}

z3_update_tampered() {
  local served bad=0
  [ -n "$upd_ready" ] || { not_run "the update scenario was not prepared"; return 1; }
  served="$(upd_name 9.0.0)"
  upd_refused tampered "$e2e/tampered.zip" "$served" 9.0.0 "$(upd_zip 9.0.0).sigstore.json" "provenance: provenance" || bad=1
  # No Terminal command after a refusal on provenance: whoever replaced the asset could otherwise
  # walk the user into running their script. The rollback below shows the command (positive control).
  upd_window tampered
  grep -q -F "does not match the published build" "$work/upd-window.txt" \
    || { echo "the window does not say that the update does not match the published build"; bad=1; }
  if grep -n -F "/install.sh | bash" "$work/upd-window.txt"; then echo "the window offers an install command after a refusal on provenance"; bad=1; fi
  if grep -F "does not match the published build" "$work/upd-window.txt" | grep -q -i "terminal"; then
    echo "the window's line about the refusal mentions Terminal"; bad=1
  fi
  if "$zc" update status 2>&1 | grep -q -i -e terminal -e "curl "; then echo "the status line offers a command"; bad=1; fi
  [ "$bad" -eq 0 ]
}

z3_update_other_artifact() {
  [ -n "$upd_ready" ] || { not_run "the update scenario was not prepared"; return 1; }
  # A valid bundle, of the 8.9.9 archive, served with bytes of their own under 9.0.0's name.
  upd_refused other-artifact "$e2e/other-bytes.zip" "$(upd_name 9.0.0)" 9.0.0 "$e2e/wrong-subject.sigstore.json" "provenance: provenance"
}

z3_update_lying_names() {
  local bad=0
  [ -n "$upd_ready" ] || { not_run "the update scenario was not prepared"; return 1; }
  # 8.9.9's bytes, attested and served as 9.0.5: proven, and its own Info.plist says 8.9.9.
  upd_refused older-as-newer "$(upd_zip 8.9.9)" "$(upd_name 9.0.5)" 9.0.5 "$e2e/older-as-newer.sigstore.json" "provenance: subjectMismatch" || bad=1
  # 9.1.0-dev's bytes, attested and served as the release 9.1.0.
  upd_refused dev-as-release "$(upd_zip 9.1.0-dev)" "$(upd_name 9.1.0)" 9.1.0 "$e2e/dev-as-release.sigstore.json" "provenance: subjectMismatch" || bad=1
  [ "$bad" -eq 0 ]
}

# One signature broken, everything else right: the archive is whole, its digest and 9.0.0's name
# are what the bundle states, the identity is the trust's. Only the signature check can refuse
# these, and the helper's log must name the signature it found broken.
z3_update_signatures() {
  local bad=0 served
  [ -n "$upd_ready" ] || { not_run "the update scenario was not prepared"; return 1; }
  served="$(upd_name 9.0.0)"
  upd_refused sig-other-key "$e2e/sig-other-key.zip" "$served" 9.0.0 "$e2e/sig-other-key.sigstore.json" "provenance: provenance" envelopeSignature || bad=1
  upd_refused sig-other-payload "$e2e/sig-other-payload.zip" "$served" 9.0.0 "$e2e/sig-other-payload.sigstore.json" "provenance: provenance" envelopeSignature || bad=1
  upd_refused sig-forged-cert "$e2e/sig-forged-cert.zip" "$served" 9.0.0 "$e2e/sig-forged-cert.sigstore.json" "provenance: provenance" chainSignature || bad=1
  [ "$bad" -eq 0 ]
}

# upd_staging_change CASE DIR ZIPNAME BUNDLENAME  What is done to the agent's updates folder DIR while
# the stand-in holds the archive half sent: the bundle is whole in the folder by then, and the
# agent writes the rest of the archive through the descriptor it holds. It hands both to the
# helper as soon as the archive is complete and is what the manifest says (it checks the archive
# without following a link, as a file of its own; the bundle it does not look at again).
upd_staging_change() {
  local cname="$1" dir="$2" zn="$3" bn="$4"
  case "$cname" in
    link)
      # The bundle's name is a link to a file of root's (a copy of the genuine bundle).
      sudo -n install -o root -g wheel -m 644 "$dir/$bn" "$upd/root-bundle.json" || return 1
      rm -f "$dir/$bn" && ln -s "$upd/root-bundle.json" "$dir/$bn" ;;
    owner)
      sudo -n chown root:wheel "$dir/$bn" ;;
    hardlink)
      # A second name for the archive: somebody else could change it through that one.
      ln "$dir/$zn" "$dir/zc-ci-second-name" ;;
    folder)
      # The updates folder itself replaced by a link to a folder with the same files.
      mv "$dir" "$dir.zc-ci" && ln -s "$dir.zc-ci" "$dir" ;;
    *) return 1 ;;
  esac
}

# upd_staging_undo CASE DIR BUNDLENAME  Whatever upd_staging_change left (the agent empties a real
# updates folder after a refusal; never one behind a link).
upd_staging_undo() {
  local cname="$1" dir="$2" bn="$3"
  case "$cname" in
    link) rm -f "$dir/$bn"; sudo -n rm -f "$upd/root-bundle.json" ;;
    owner) sudo -n rm -f "$dir/$bn" ;;
    hardlink) rm -f "$dir/zc-ci-second-name" ;;
    folder) if [ -L "$dir" ]; then rm -f "$dir"; rm -rf "$dir.zc-ci"; fi ;;
  esac
  return 0
}

# upd_staged_refusal CASE  One submission the helper must refuse while staging (`local: unreadable`),
# before anything of it is copied, hashed or verified: the agent downloads bytes of their own
# (it remembers a refused archive) and the folder is changed under it while the archive is half
# sent (upd_staging_change).
upd_staged_refusal() {
  local cname="$1" bad=0 dir served zip status deadline last_install=-100 changed="" \
        before_version before_helper before_submitted before_refused before_folder before_provenance
  dir="$HOME/Library/Application Support/ZoneCloak/updates"
  served="$(upd_name 9.0.0)"
  zip="$upd/staging-$cname.zip"
  cp "$(upd_zip 9.0.0)" "$zip" && printf 'staging %s' "$cname" >>"$zip" || return 1
  before_version="$("$zc" version 2>&1)"
  before_helper="$(cdhash_as_root "$helper")"
  before_submitted="$(upd_helper_said "an update was submitted")"
  before_refused="$(upd_helper_said "update refused (local: unreadable)")"
  before_folder="$(upd_helper_said "the updates folder cannot be opened as the owner's without a link")"
  before_provenance="$(upd_helper_said "the provenance check refused")"
  rm -f "$upd/stall.reached" "$upd/stall.go"
  upd_serve "$zip" "$served" 9.0.0 "$(upd_zip 9.0.0).sigstore.json" \
    --stall "$served" --reached "$upd/stall.reached" --go "$upd/stall.go" --seconds 120 || return 1
  : >"$data/z3-update-staging-$cname-status.txt"
  status="$("$zc" update check 2>&1)" || { echo "$cname: zonecloak update check: $status"; touch "$upd/stall.go"; return 1; }
  # Until the stand-in holds the archive half sent; then the change, then the rest of it.
  deadline=$((SECONDS + 120))
  until [ -e "$upd/stall.reached" ]; do
    if [ "$SECONDS" -ge "$deadline" ]; then echo "$cname: the archive was not asked for within 120 s"; bad=1; break; fi
    status="$("$zc" update status 2>&1)"
    case "$status" in
      "Version "*" is available"*)
        if [ $((SECONDS - last_install)) -ge 15 ]; then "$zc" update install >/dev/null 2>&1; last_install=$SECONDS; fi ;;
    esac
    sleep 0.5
  done
  if [ "$bad" -eq 0 ]; then
    if upd_staging_change "$cname" "$dir" "$served" "$served.sigstore.json"; then
      changed=1
    else
      echo "$cname: the updates folder could not be changed"; bad=1
    fi
  fi
  touch "$upd/stall.go"
  z3_fact updateStaging "case=$cname" "changed:=$([ -n "$changed" ] && echo true || echo false)"
  # The helper's refusal, and the agent's word on it.
  deadline=$((SECONDS + 180))
  while [ -n "$changed" ]; do
    status="$("$zc" update status 2>&1)"
    printf '%s\t%s\n' "$SECONDS" "$status" >>"$data/z3-update-staging-$cname-status.txt"
    if [ "$(upd_helper_said "update refused (local: unreadable)")" -gt "$before_refused" ] \
       && printf '%s\n' "$status" | grep -q -F "Something went wrong on this Mac"; then
      break
    fi
    case "$status" in
      *" is downloaded and will be installed"*)
        if [ $((SECONDS - last_install)) -ge 15 ]; then "$zc" update install >/dev/null 2>&1; last_install=$SECONDS; fi ;;
    esac
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "$cname: no refusal while staging within 180 s (last status: $status)"; bad=1; break
    fi
    sleep 2
  done
  upd_staging_undo "$cname" "$dir" "$served.sigstore.json"
  [ -n "$changed" ] || return 1
  # It reached the helper, which refused it before anything of it was read; for the folder, at the
  # folder.
  [ "$(upd_helper_said "an update was submitted")" -gt "$before_submitted" ] || { echo "$cname: nothing was handed to the helper"; bad=1; }
  [ "$(upd_helper_said "update refused (local: unreadable)")" -gt "$before_refused" ] \
    || { echo "$cname: the helper's log has no new line 'update refused (local: unreadable)'"; bad=1; }
  [ "$(upd_helper_said "the provenance check refused")" -eq "$before_provenance" ] \
    || { echo "$cname: the helper read the submission as far as its provenance: it took what it must not open"; bad=1; }
  if [ "$cname" = folder ]; then
    [ "$(upd_helper_said "the updates folder cannot be opened as the owner's without a link")" -gt "$before_folder" ] \
      || { echo "$cname: the helper did not refuse the updates folder behind a link"; bad=1; }
  else
    [ "$(upd_helper_said "the updates folder cannot be opened as the owner's without a link")" -eq "$before_folder" ] \
      || { echo "$cname: the helper refused the updates folder, not the file"; bad=1; }
  fi
  upd_unchanged "staging-$cname" "$before_version" "$before_helper" || bad=1
  [ "$bad" -eq 0 ]
}

# Submitted files the helper must not take, whatever the agent handed over: a link in place of the
# bundle (to a file of root's), a bundle of root's, an archive with a second name (hard link), the
# updates folder replaced by a link.
z3_update_staging() {
  local bad=0 cname
  [ -n "$upd_ready" ] || { not_run "the update scenario was not prepared"; return 1; }
  for cname in link owner hardlink folder; do
    upd_staged_refusal "$cname" || bad=1
  done
  [ "$bad" -eq 0 ]
}

z3_update_swap() {
  local bad=0 name want_app want_helper before_helper_pid before_agent protected_before tries=0 result before_302 before_store btm_exit btm_entries \
        said deadline reached_at last_install=-100 before_archive before_manifest gate_exit
  [ -n "$upd_ready" ] || { not_run "the update scenario was not prepared"; return 1; }
  [ -n "$dns_service" ] || { echo "the DNS was not set by the VPN step"; return 1; }
  name="$(upd_name 9.0.0)"
  want_app="$(upd_fact archives/9.0.0/cdhash/app)"
  want_helper="$(upd_fact archives/9.0.0/cdhash/helper)"
  protected_before="$(upd_protected_ids)"
  # The check and the download go through the VPN as a whole, route and DNS (0.4.1: the agent asks
  # for nothing otherwise without a yes in the window, which no script can give), and the stand-in
  # holds the archive half sent. Only then the DNS server on this Mac that answers for real: the
  # apps are frozen (dnsUnknown) before the swap, and must stay frozen through it and after it. The
  # agent judged the archive's way when it asked for it. URLSession gives up after 30 s without a
  # byte (UpdateTransport): the stall lasts 25 s at most, and the apps are held within 5 s of the
  # change (z3_loopback_dns, real_dns_limit).
  start_real_dns || { stop_real_dns; return 1; }
  rm -f "$upd/swap.reached" "$upd/swap.go"
  before_302="$(upd_answers "$name" github.com 302)"
  before_store="$(upd_answers "$name" release-assets.githubusercontent.com 200)"
  before_archive="$(upd_requests "$name")"
  upd_serve "$(upd_zip 9.0.0)" "$name" 9.0.0 "$(upd_zip 9.0.0).sigstore.json" \
    --stall "$name" --reached "$upd/swap.reached" --go "$upd/swap.go" --seconds 25 || bad=1
  : >"$data/z3-update-swap-status.txt"
  said="$("$zc" update check 2>&1)" || { echo "swap: zonecloak update check through the VPN was not taken: $said"; bad=1; }
  z3_fact update "case=swap" "check=$said"
  deadline=$((SECONDS + 180))
  until [ -e "$upd/swap.reached" ]; do
    if [ "$SECONDS" -ge "$deadline" ]; then echo "swap: the archive was not asked for within 180 s"; bad=1; break; fi
    said="$("$zc" update status 2>&1)"
    printf '%s\t%s\n' "$SECONDS" "$said" >>"$data/z3-update-swap-status.txt"
    case "$said" in
      "Version "*" is available"*)
        if [ $((SECONDS - last_install)) -ge 15 ]; then "$zc" update install >/dev/null 2>&1; last_install=$SECONDS; fi ;;
    esac
    sleep 0.5
  done
  reached_at=$SECONDS
  sudo -n networksetup -setdnsservers "$dns_service" 127.0.0.2 || { touch "$upd/swap.go"; stop_real_dns; return 1; }
  wait_status "'dnsUnknown' in s.get('lock', {}).get('reasons', []) and s.get('lock', {}).get('frozen')" 15 update-frozen-before || bad=1
  wait_protected stopped 6 update-frozen-before || bad=1
  before_helper_pid="$(upd_pid_of_helper)"
  before_agent="$(agent_pids)"
  rm -f "$upd/timeline.stop"
  sudo -n "$(command -v python3)" "$ZC_ROOT/ci/z3040.py" timeline --out "$upd/timeline.jsonl" --stop "$upd/timeline.stop" \
    --fixture "$fixture_exe" --timeout 900 >/dev/null 2>&1 &
  upd_timeline_started=1
  sleep 1
  z3_fact update "case=swap" "heldWithinStall:=$((SECONDS - reached_at))"
  if [ $((SECONDS - reached_at)) -ge 25 ]; then
    echo "swap: the apps were not seen held before the stand-in's stall ran out ($((SECONDS - reached_at)) s): the swap may have found them running"
    bad=1
  fi
  touch "$upd/swap.go"
  upd_wait swap "$name" "$before_archive" '^Updated to 9\.0\.0' 600 || bad=1
  # As from GitHub: the release's address answered 302, and the archive came from the store.
  upd_redirected swap "$name" release-assets.githubusercontent.com "$before_302" "$before_store" || bad=1
  touch "$upd/timeline.stop"
  upd_timeline_started=""
  sleep 1
  sudo -n chown "$uid" "$upd/timeline.jsonl" 2>/dev/null
  cp "$upd/timeline.jsonl" "$data/z3-update-timeline.jsonl" 2>/dev/null
  python3 ci/z3040.py timeline-judge "$data/z3-update-timeline.jsonl" --frozen-throughout >"$data/z3-update-timeline-verdict.json" \
    || { echo "the fixture ran during the swap:"; cat "$data/z3-update-timeline-verdict.json"; bad=1; }
  [ "$("$zc" version 2>&1)" = 9.0.0 ] || { echo "the installed version reads $("$zc" version 2>&1), not 9.0.0"; bad=1; }
  [ "$(cdhash_as_root "$installed")" = "$want_app" ] || { echo "the installed app is not 9.0.0's"; bad=1; }
  [ "$(cdhash_as_root "$helper")" = "$want_helper" ] || { echo "the installed helper is not 9.0.0's"; bad=1; }
  [ "$(sudo -n cat "$helper_data/pin" 2>/dev/null)" = "$want_app" ] || { echo "the pin is not 9.0.0's app"; bad=1; }
  helper_status "$data/z3-status-update-swapped.json" || { echo "the new helper does not answer"; bad=1; }
  [ "$(upd_pid_of_helper)" != "$before_helper_pid" ] || { echo "the helper was not restarted by the swap"; bad=1; }
  wait_agent "$before_agent" 60 >/dev/null || { echo "no new agent runs (before: $before_agent, now: $(agent_pids))"; bad=1; }
  [ "$(upd_protected_ids)" = "$protected_before" ] || { echo "the protected list changed: $protected_before, now $(upd_protected_ids)"; bad=1; }
  result="$(cat "$helper_pub/update.result" 2>/dev/null)"
  printf '%s\n' "$result" >"$data/z3-update-result-swap.txt"
  printf '%s\n' "$result" | grep -qx 'outcome=installed' || { echo "update.result does not say installed: $result"; bad=1; }
  printf '%s\n' "$result" | grep -qx 'version=9.0.0' || { echo "update.result is not about 9.0.0"; bad=1; }
  if sudo -n test -e "$helper_data/update.marker"; then echo "the update marker is left"; bad=1; fi
  if sudo -n launchctl print "system/$label.update" >/dev/null 2>&1; then echo "the update job is left in launchd"; bad=1; fi
  while upd_stages_left; do
    [ "$tries" -lt 30 ] || { echo "a stage is left in the helper's update folder"; bad=1; break; }
    sleep 1
    tries=$((tries + 1))
  done
  # The background items' records, read whole first: sfltool exited 0 and listed entries (the
  # runner's own are there), or whether the job left one is not known, and the step says so. The
  # records name this Mac's user and paths: they stay in the work folder, only counts are kept.
  sudo -n sfltool dumpbtm >"$work/upd-btm.txt" 2>&1
  btm_exit=$?
  btm_entries="$(grep -c -E '^[[:space:]]*#[0-9]+:' "$work/upd-btm.txt" || true)"
  z3_fact updateBackgroundItems "exit:=$btm_exit" "entries:=${btm_entries:-0}"
  if [ "$btm_exit" -ne 0 ] || [ "${btm_entries:-0}" -eq 0 ]; then
    echo "not checkable: sfltool dumpbtm exited $btm_exit and listed ${btm_entries:-0} entries, so whether the update job left a background item record is not known"
    bad=1
  elif grep -q -F "$label.update" "$work/upd-btm.txt"; then
    echo "the update job left a background item record"; bad=1
  fi
  # Still held: the DNS answers for real, whatever was swapped.
  if ! { helper_status "$data/z3-status-update-held.json" \
         && status_says "$data/z3-status-update-held.json" "s.get('lock', {}).get('frozen')"; }; then
    echo "the new helper does not hold the apps"; bad=1
  fi
  # The DNS gate (0.4.1), with the route the tunnel's and DNS that cannot be confirmed through the
  # VPN (the server on this Mac, which the held helper does not vouch for): a plain check is refused
  # and sends the user to the window, `update status` names the DNS wait, and the agent asks the
  # stand-in for nothing by itself meanwhile.
  before_manifest="$(upd_requests stable.json)"
  said="$("$zc" update check 2>&1)"
  gate_exit=$?
  z3_fact updateDNSGate "check=$said" "checkExit:=$gate_exit"
  [ "$gate_exit" -eq 4 ] || { echo "update check with DNS outside the VPN exited $gate_exit, not 4 (refused): $said"; bad=1; }
  printf '%s\n' "$said" | grep -q -F "cannot confirm that this Mac's DNS goes through the VPN" \
    || { echo "update check with DNS outside the VPN does not name the DNS: $said"; bad=1; }
  said="$("$zc" update status 2>&1)"
  z3_fact updateDNSGate "status=$said"
  printf '%s\n' "$said" | grep -q -F "automatic checks and downloads wait until it can" \
    || { echo "update status does not name the DNS wait: $said"; bad=1; }
  sleep 10
  [ "$(upd_requests stable.json)" -eq "$before_manifest" ] \
    || { echo "the agent asked for the channel's manifest with DNS outside the VPN"; bad=1; }
  # The checks after this one need 9.0.0 in place, whatever else failed here.
  [ "$("$zc" version 2>&1)" != 9.0.0 ] || upd_swapped=1
  # Back into the tunnel: the apps run again once the exit is confirmed.
  sudo -n networksetup -setdnsservers "$dns_service" 198.18.0.2
  stop_real_dns
  wait_status "not s.get('lock', {}).get('frozen') and s.get('exit', {}).get('state') == 'confirmed'" 300 update-after-swap || bad=1
  wait_protected running 60 update-after-swap || bad=1
  if [ "$bad" -ne 0 ]; then
    sudo -n cat "$helper_data/update/update.log" >"$data/z3-update-job-swap.log" 2>&1
    tail -n 40 "$data/z3-update-job-swap.log"
  fi
  [ "$bad" -eq 0 ]
}

# Honest manifests the agent itself turns down: nothing is downloaded, nothing reaches the helper.
z3_update_not_applicable() {
  local bad=0 cname version before_zip before_submitted before_helper
  [ -n "$upd_ready" ] || { not_run "the update scenario was not prepared"; return 1; }
  [ -n "$upd_swapped" ] || { not_run "9.0.0 was not installed (see the swap)"; return 1; }
  before_helper="$(cdhash_as_root "$helper")"
  for version in 8.9.9 9.1.0-dev; do
    case "$version" in 8.9.9) cname=downgrade ;; *) cname=not-release ;; esac
    before_zip="$(upd_requests "$(upd_name "$version")")"
    before_submitted="$(upd_helper_said "an update was submitted")"
    upd_serve "$(upd_zip "$version")" "$(upd_name "$version")" "$version" "$(upd_zip "$version").sigstore.json" || { bad=1; continue; }
    upd_run "$cname" stable.json '^Up to date' 180 || bad=1
    # Time enough for a download the agent should not start.
    sleep 15
    [ "$(upd_requests "$(upd_name "$version")")" -eq "$before_zip" ] || { echo "$cname: the agent downloaded $version"; bad=1; }
    [ "$(upd_helper_said "an update was submitted")" -eq "$before_submitted" ] || { echo "$cname: $version reached the helper"; bad=1; }
    upd_unchanged "$cname" 9.0.0 "$before_helper" || bad=1
  done
  [ "$bad" -eq 0 ]
}

z3_update_rollback() {
  local bad=0 name want_app want_helper result command_at before_302 before_store
  [ -n "$upd_ready" ] || { not_run "the update scenario was not prepared"; return 1; }
  [ -n "$upd_swapped" ] || { not_run "9.0.0 was not installed (see the swap)"; return 1; }
  name="$(upd_name 9.0.1)"
  want_app="$(upd_fact archives/9.0.0/cdhash/app)"
  want_helper="$(upd_fact archives/9.0.0/cdhash/helper)"
  before_302="$(upd_answers "$name" github.com 302)"
  before_store="$(upd_answers "$name" objects.githubusercontent.com 200)"
  # Redirected to GitHub's other store this time: both are on the updater's list.
  upd_serve "$(upd_zip 9.0.1)" "$name" 9.0.1 "$(upd_zip 9.0.1).sigstore.json" --redirect objects.githubusercontent.com || return 1
  upd_run rollback "$name" 'could not be put in place, and the previous version is back' 600 || bad=1
  upd_redirected rollback "$name" objects.githubusercontent.com "$before_302" "$before_store" || bad=1
  result="$(cat "$helper_pub/update.result" 2>/dev/null)"
  printf '%s\n' "$result" >"$data/z3-update-result-rollback.txt"
  printf '%s\n' "$result" | grep -qx 'outcome=rolled-back' || { echo "update.result does not say rolled-back: $result"; bad=1; }
  printf '%s\n' "$result" | grep -qx 'version=9.0.1' || { echo "update.result is not about 9.0.1"; bad=1; }
  printf '%s\n' "$result" | grep -q '^reason=helper-start' || { echo "update.result does not name the helper's start"; bad=1; }
  [ "$("$zc" version 2>&1)" = 9.0.0 ] || { echo "the installed version reads $("$zc" version 2>&1), not 9.0.0 again"; bad=1; }
  [ "$(cdhash_as_root "$installed")" = "$want_app" ] || { echo "the app is not 9.0.0's again"; bad=1; }
  [ "$(cdhash_as_root "$helper")" = "$want_helper" ] || { echo "the helper is not 9.0.0's again"; bad=1; }
  [ "$(sudo -n cat "$helper_data/pin" 2>/dev/null)" = "$want_app" ] || { echo "the pin is not 9.0.0's app again"; bad=1; }
  wait_status "not s.get('lock', {}).get('frozen') and s.get('exit', {}).get('state') == 'confirmed'" 300 update-after-rollback || bad=1
  upd_unchanged rollback 9.0.0 "$want_helper" || bad=1
  # The positive control of "no command after a refusal": this proven swap failure has it.
  upd_window rollback
  if [ -n "${GITHUB_REPOSITORY:-}" ]; then
    command_at="https://github.com/$GITHUB_REPOSITORY/releases/download/v9.0.1/install.sh | bash"
    grep -q -F "$command_at" "$work/upd-window.txt" || { echo "the window does not show the install command for 9.0.1"; bad=1; }
  fi
  grep -q -F "could not be put in place, and the previous version is back" "$work/upd-window.txt" \
    || { echo "the window does not say that the previous version is back"; bad=1; }
  if [ "$bad" -ne 0 ]; then
    sudo -n cat "$helper_data/update/update.log" >"$data/z3-update-job-rollback.log" 2>&1
    tail -n 40 "$data/z3-update-job-rollback.log"
  fi
  [ "$bad" -eq 0 ]
}

# A release download whose redirect goes to a host that is not on the updater's list (the decoy:
# codeload.github.com, GitHub's own): not followed. Nothing is asked there, nothing downloaded or
# handed to the helper, and the agent says it could not download. Bytes of its own, under a name of
# its own (9.0.2), after everything else: the agent waits an hour after a failed download.
z3_update_redirect_refused() {
  local bad=0 name zip before_version before_helper before_302 before_decoy before_submitted
  [ -n "$upd_ready" ] || { not_run "the update scenario was not prepared"; return 1; }
  name="$(upd_name 9.0.2)"
  zip="$upd/redirect.zip"
  cp "$(upd_zip 9.0.0)" "$zip" && printf 'redirect' >>"$zip" || return 1
  before_version="$("$zc" version 2>&1)"
  before_helper="$(cdhash_as_root "$helper")"
  before_302="$(upd_answers "" github.com 302)"
  before_decoy="$(upd_answers "" codeload.github.com "")"
  before_submitted="$(upd_helper_said "an update was submitted")"
  upd_serve "$zip" "$name" 9.0.2 "$(upd_zip 9.0.0).sigstore.json" --redirect codeload.github.com || return 1
  upd_run redirect-refused stable.json '^Could not download 9\.0\.2' 180 || bad=1
  [ "$(upd_answers "" github.com 302)" -gt "$before_302" ] || { echo "redirect-refused: nothing was asked at github.com (no 302 to refuse)"; bad=1; }
  [ "$(upd_answers "" codeload.github.com "")" -eq "$before_decoy" ] \
    || { echo "redirect-refused: the agent followed the redirect to codeload.github.com, which is not on its list"; bad=1; }
  [ "$(upd_requests "$name")" -eq 0 ] && [ "$(upd_requests "$name.sigstore.json")" -eq 0 ] \
    || { echo "redirect-refused: 9.0.2 or its bundle was sent"; bad=1; }
  [ "$(upd_helper_said "an update was submitted")" -eq "$before_submitted" ] || { echo "redirect-refused: 9.0.2 reached the helper"; bad=1; }
  upd_unchanged redirect-refused "$before_version" "$before_helper" || bad=1
  [ "$bad" -eq 0 ]
}

z3_update_done() {
  local bad=0
  [ -n "$e2e" ] && [ -d "$upd" ] || { not_run "the update scenario did not start"; return 1; }
  upd_stop_server
  sudo -n chown "$uid" "$upd/server.log" 2>/dev/null
  cp "$upd/server.log" "$data/z3-update-server.jsonl" 2>/dev/null
  # The agent sends nothing of the person's: no cookie, no credential.
  if grep -q -e '"cookie": true' -e '"authorization": true' "$data/z3-update-server.jsonl" 2>/dev/null; then
    echo "a request to the download hosts carried a cookie or a credential"; bad=1
  fi
  upd_restore_hosts
  if grep -q 'zonecloak-ci' /etc/hosts; then echo "/etc/hosts still points GitHub here"; bad=1; fi
  upd_remove_authority
  if security find-certificate -c "$upd_authority" /Library/Keychains/System.keychain >/dev/null 2>&1; then
    echo "the throw-away authority is still in the system keychain"; bad=1
  fi
  if [ -n "$upd_trust_put" ]; then
    sudo -n rm -f "$helper_data/test-trust.json" || bad=1
    upd_trust_put=""
    upd_restart_helper || bad=1
    wait_status "not s.get('testTrust')" 60 update-no-test-trust || { echo "the helper still uses the test trust"; bad=1; }
    wait_status "not s.get('lock', {}).get('frozen') and s.get('exit', {}).get('state') == 'confirmed'" 300 update-done || bad=1
    wait_protected running 60 update-done || bad=1
  fi
  upd_ready=""
  [ "$bad" -eq 0 ]
}
