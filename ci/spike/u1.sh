# shellcheck shell=bash disable=SC2154,SC2024,SC2009
# Experiments for the updater and for a VPN with its own daemon (0.4.0). Sourced by ci/spike.sh,
# which provides $app, $data, verdict and log. (SC2024: redirections after sudo are meant to be
# written by the job's own user, into the job's results.)
#
# U1  What a root helper needs to replace the installation by itself:
#       job      a one-shot root job loaded from a plist OUTSIDE /Library/LaunchDaemons
#                (`launchctl bootstrap system <path>`): does it load and run, does it leave a
#                background-item record, can it take itself out of launchd as its last step
#       agent    from that job (launchd's child in the system domain, no session): restart a
#                LaunchAgent of the console user (`launchctl kickstart -k gui/<uid>/<label>`)
#       swap     from that job: move an app bundle in /Applications aside, put another in its place,
#                move the old one back
#     The runners have SIP off: what passes here may still be refused on a Mac with SIP on (App
#     Management), so `swap` is an upper bound and is said so in its verdict.
# U2  Mullvad as its installer leaves it, with no account (so: never connected): where its files
#     are and whose they are, what runs as whom, who answers on port 53, what its command line
#     prints in the disconnected state, and what 0.3's own probes make of it. Its status as JSON
#     is kept only through ci/z3040.py mullvad-status (no address, no place of this Mac).
# U3  Which hosts a release asset's download is redirected through (the updater's allow-list).

u1_dir=""
U1_JOB="dev.lumen.spike.job"
U1_AGENT="dev.lumen.spike.agent"
U1_STAGE="/Library/Application Support/dev.lumen.spike"
U1_APP="/Applications/ZCSpikeSwap.app"

u1_cleanup() {
  local uid; uid="$(id -u)"
  sudo -n /bin/launchctl bootout "system/$U1_JOB" >/dev/null 2>&1 || true
  /bin/launchctl bootout "gui/$uid/$U1_AGENT" >/dev/null 2>&1 || true
  rm -f "$HOME/Library/LaunchAgents/$U1_AGENT.plist"
  sudo -n rm -rf "$U1_STAGE" "$U1_APP" "$U1_APP.old" "$U1_APP.new" >/dev/null 2>&1 || true
  [ -n "$u1_dir" ] && rm -rf "$u1_dir"
  return 0
}

u1_agent_pid() {
  /bin/launchctl print "gui/$(id -u)/$U1_AGENT" 2>/dev/null | awk '$1 == "pid" && $2 == "=" { print $3; exit }'
}

u1_btm_count() {
  # sfltool needs root for the full dump; the number of lines naming the label is what is compared.
  sudo -n /usr/bin/sfltool dumpbtm 2>/dev/null | grep -c "$1" || true
}

u1() {
  u1_dir="$(mktemp -d /tmp/zc-u1.XXXXXX)"
  local uid; uid="$(id -u)"
  csrutil status >"$data/u1-sip.txt" 2>&1 || true

  # A LaunchAgent of this user that stays up, for the job to restart.
  mkdir -p "$HOME/Library/LaunchAgents"
  cat >"$HOME/Library/LaunchAgents/$U1_AGENT.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$U1_AGENT</string>
<key>ProgramArguments</key><array><string>/bin/sleep</string><string>100000</string></array>
<key>KeepAlive</key><true/>
<key>RunAtLoad</key><true/>
</dict></plist>
EOF
  /bin/launchctl bootstrap "gui/$uid" "$HOME/Library/LaunchAgents/$U1_AGENT.plist" >"$data/u1-agent-bootstrap.txt" 2>&1 || true
  sleep 2
  local agent_before; agent_before="$(u1_agent_pid)"

  # Two app bundles to swap: the probe app under two names, root's, in /Applications.
  sudo -n rm -rf "$U1_APP" "$U1_APP.new" "$U1_APP.old"
  sudo -n /usr/bin/ditto "$app/Contents/Helpers/ZCProbe.app" "$U1_APP" >/dev/null 2>&1 || true
  sudo -n /usr/bin/ditto "$app/Contents/Helpers/ZCProbe.app" "$U1_APP.new" >/dev/null 2>&1 || true
  sudo -n /usr/bin/touch "$U1_APP.new/Contents/zc-new-copy"
  sudo -n /usr/sbin/chown -R root:wheel "$U1_APP" "$U1_APP.new"

  # The job: a root-only script and plist in a root-only folder that is not a launchd folder.
  cat >"$u1_dir/job.sh" <<EOF
#!/bin/bash
out="$U1_STAGE/out"
{
  echo "id: \$(/usr/bin/id -u) ppid: \$PPID"
  echo "kickstart:"
  /bin/launchctl kickstart -k "gui/$uid/$U1_AGENT"; echo "kickstart-status=\$?"
  echo "swap:"
  /bin/mv "$U1_APP" "$U1_APP.old"; echo "aside-status=\$?"
  /bin/mv "$U1_APP.new" "$U1_APP"; echo "place-status=\$?"
  [ -e "$U1_APP/Contents/zc-new-copy" ] && echo "new-in-place=yes" || echo "new-in-place=no"
  /bin/mv "$U1_APP" "$U1_APP.new"; echo "undo-status=\$?"
  /bin/mv "$U1_APP.old" "$U1_APP"; echo "back-status=\$?"
  [ -e "$U1_APP/Contents/zc-new-copy" ] && echo "old-back=no" || echo "old-back=yes"
  echo "done"
} >"\$out" 2>&1
/bin/sleep 3
# Its last step: take itself out of launchd. What follows this line may never run.
/bin/launchctl bootout "system/$U1_JOB" >>"\$out" 2>&1
echo "after-bootout" >>"\$out"
EOF
  cat >"$u1_dir/job.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$U1_JOB</string>
<key>ProgramArguments</key><array><string>/bin/bash</string><string>$U1_STAGE/job.sh</string></array>
<key>RunAtLoad</key><true/>
<key>ProcessType</key><string>Background</string>
</dict></plist>
EOF
  sudo -n /bin/mkdir -p "$U1_STAGE"
  sudo -n /bin/chmod 700 "$U1_STAGE"
  sudo -n /bin/cp "$u1_dir/job.sh" "$u1_dir/job.plist" "$U1_STAGE/"
  sudo -n /usr/sbin/chown -R root:wheel "$U1_STAGE"
  sudo -n /bin/chmod 600 "$U1_STAGE/job.plist"
  sudo -n /bin/chmod 700 "$U1_STAGE/job.sh"

  local btm_before; btm_before="$(u1_btm_count "$U1_JOB")"
  local bootstrap_status=0
  sudo -n /bin/launchctl bootstrap system "$U1_STAGE/job.plist" >"$data/u1-job-bootstrap.txt" 2>&1 || bootstrap_status=$?
  echo "bootstrap-status=$bootstrap_status" >>"$data/u1-job-bootstrap.txt"
  local waited=0
  while [ "$waited" -lt 40 ]; do
    sudo -n /bin/test -s "$U1_STAGE/out" && sudo -n /usr/bin/grep -q '^done' "$U1_STAGE/out" 2>/dev/null && break
    sleep 0.5; waited=$((waited + 1))
  done
  sudo -n /bin/launchctl print "system/$U1_JOB" >"$data/u1-job-print-running.txt" 2>&1 || true
  sleep 6
  sudo -n /bin/cat "$U1_STAGE/out" >"$data/u1-job-out.txt" 2>&1 || true
  local still_loaded=no
  sudo -n /bin/launchctl print "system/$U1_JOB" >"$data/u1-job-print-after.txt" 2>&1 && still_loaded=yes
  local btm_after; btm_after="$(u1_btm_count "$U1_JOB")"
  sudo -n /usr/bin/sfltool dumpbtm 2>/dev/null | grep -B4 -A12 "$U1_JOB" | h1_redact >"$data/u1-btm.txt" 2>/dev/null || true
  local agent_after; agent_after="$(u1_agent_pid)"
  ls -le "$U1_APP" >"$data/u1-swap-after.txt" 2>&1 || true

  python3 - "$data" "$bootstrap_status" "$still_loaded" "$btm_before" "$btm_after" "$agent_before" "$agent_after" <<'PY'
import json, os, sys
data, bootstrap, loaded, before, after, pid_before, pid_after = sys.argv[1:8]
out = {}
try:
    for line in open(os.path.join(data, "u1-job-out.txt"), encoding="utf-8", errors="replace"):
        line = line.strip()
        if "=" in line and " " not in line:
            key, value = line.split("=", 1)
            out[key] = value
        elif line in ("done", "after-bootout"):
            out[line] = "yes"
        elif line.startswith("id:"):
            out["identity"] = line
except OSError:
    pass
summary = {
    "bootstrapStatus": int(bootstrap), "jobRan": out.get("done") == "yes", "identity": out.get("identity"),
    "stillLoadedAfterSelfBootout": loaded == "yes", "ranPastItsOwnBootout": out.get("after-bootout") == "yes",
    "backgroundItemLinesBefore": before, "backgroundItemLinesAfter": after,
    "agentPidBefore": pid_before, "agentPidAfter": pid_after, "kickstartStatus": out.get("kickstart-status"),
    "swap": {k: out.get(k) for k in ("aside-status", "place-status", "new-in-place", "undo-status", "back-status", "old-back")},
}
json.dump(summary, open(os.path.join(data, "u1-summary.json"), "w"), indent=1, sort_keys=True)
print(json.dumps(summary, indent=1, sort_keys=True))
PY
  local summary="$data/u1-summary.json"
  u1_is() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2], {"d": d}) else 1)' "$summary" "$1"; }
  if u1_is 'd["bootstrapStatus"] == 0 and d["jobRan"]'; then
    if u1_is 'd["backgroundItemLinesAfter"] == d["backgroundItemLinesBefore"] and not d["stillLoadedAfterSelfBootout"]'; then
      verdict U1-job PASS "a root job loaded from a plist outside the launchd folders runs, leaves no background-item record and takes itself out" data/u1-summary.json data/u1-job-out.txt
    else
      verdict U1-job PASS "a root job loaded from a plist outside the launchd folders runs; see the data for its background-item record and whether it took itself out" data/u1-summary.json data/u1-btm.txt data/u1-job-print-after.txt
    fi
  else
    verdict U1-job FAIL "a root job could not be loaded from a plist outside the launchd folders, or did not run" data/u1-summary.json data/u1-job-bootstrap.txt
  fi
  if u1_is 'd["jobRan"] and d["kickstartStatus"] == "0" and d["agentPidBefore"] and d["agentPidAfter"] and d["agentPidBefore"] != d["agentPidAfter"]'; then
    verdict U1-agent PASS "a root job without a session restarted the user's LaunchAgent (its pid changed)" data/u1-summary.json
  elif u1_is 'not d["jobRan"] or not d["agentPidBefore"]'; then
    verdict U1-agent INCONCLUSIVE "the job did not run or the user's agent was not up" data/u1-summary.json data/u1-agent-bootstrap.txt
  else
    verdict U1-agent FAIL "a root job without a session could not restart the user's LaunchAgent" data/u1-summary.json data/u1-job-out.txt
  fi
  if u1_is 'd["jobRan"] and all(d["swap"].get(k) == "0" for k in ("aside-status", "place-status", "undo-status", "back-status")) and d["swap"].get("new-in-place") == "yes" and d["swap"].get("old-back") == "yes"'; then
    verdict U1-swap PASS "a root job moved an app in /Applications aside, put another in its place and moved the old one back (SIP is off here: an upper bound)" data/u1-summary.json data/u1-sip.txt
  elif u1_is 'not d["jobRan"]'; then
    verdict U1-swap INCONCLUSIVE "the job did not run" data/u1-summary.json
  else
    verdict U1-swap FAIL "a root job could not swap an app in /Applications" data/u1-summary.json data/u1-job-out.txt
  fi
  u1_cleanup
}

# --- U2 ----------------------------------------------------------------------------------------

U2_APP="/Applications/Mullvad VPN.app"
U2_CLI="$U2_APP/Contents/Resources/mullvad"

# u2_run NAME SECONDS COMMAND...  One command of Mullvad's command line, bounded, output kept.
u2_run() {
  local name="$1" limit="$2"; shift 2
  local status=0
  r2_bounded "$limit" "$@" >"$data/u2-$name.out" 2>"$data/u2-$name.err" || status=$?
  echo "$status" >"$data/u2-$name.status"
  return 0
}

# u2_status_json NAME  `mullvad status -j`, kept only as ci/z3040.py mullvad-status leaves it
# (data/u2-NAME.json): while disconnected its location is this Mac's own public address and place,
# which never goes into a result. Its error output stays in the scratch folder.
u2_status_json() {
  local codes
  r2_bounded 20 "$U2_CLI" status -j 2>"$r2_dir/u2-$1.err" | python3 ci/z3040.py mullvad-status --out "$data/u2-$1.json" >/dev/null
  codes="${PIPESTATUS[*]}"
  # The command's exit, then the redactor's (0 only when it read a state).
  echo "$codes" >"$data/u2-$1.status"
  return 0
}

u2() {
  r2_prepare
  local pkg="$r2_dir/mullvad.pkg" url=""
  # The newest stable installer, from the project's own releases. The names of the assets are
  # kept: the first round found none it recognised.
  env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 3 --max-time 60 \
    "https://api.github.com/repos/mullvad/mullvadvpn-app/releases?per_page=40" >"$r2_dir/mullvad-release.json" 2>"$data/u2-release.err" || true
  # (Not inside $(...): bash 3.2 trips over an apostrophe in a here-document there.)
  python3 - "$r2_dir/mullvad-release.json" "$data/u2-assets.txt" >"$r2_dir/mullvad-url.txt" <<'PY'
import json, re, sys
# The project's "latest" release is whichever platform was released last (round 2 found an
# Android one): the newest releases are listed, and the first stable one with a Mac installer taken.
try:
    releases = json.load(open(sys.argv[1], encoding="utf-8"))
    releases = [r for r in releases if isinstance(r, dict) and not r.get("prerelease") and not r.get("draft")]
except Exception as error:
    releases = []
    open(sys.argv[2], "w").write("unreadable: %s\n" % type(error).__name__)
assets = []
with open(sys.argv[2], "a") as listing:
    for release in releases:
        named = [(a.get("name", ""), a.get("browser_download_url", "")) for a in release.get("assets", [])]
        listing.write("%s: %s\n" % (release.get("tag_name"), " ".join(name for name, _ in named if name.endswith(".pkg")) or "no .pkg"))
        if not assets and any(name.endswith(".pkg") for name, _ in named):
            assets = named
# The installer for every Mac first, then one for Apple silicon.
for pattern in (r"MullvadVPN-[0-9.]+\.pkg", r"MullvadVPN-[0-9.]+[_-](arm64|aarch64|universal)\.pkg"):
    for name, address in assets:
        if re.fullmatch(pattern, name) and address.startswith("https://github.com/mullvad/mullvadvpn-app/releases/download/"):
            print(address)
            sys.exit(0)
PY
  url="$(head -n 1 "$r2_dir/mullvad-url.txt")"
  if [ -z "$url" ]; then
    verdict U2 INCONCLUSIVE "the installer's address could not be found" data/u2-release.err data/u2-assets.txt
    return 0
  fi
  printf '%s\n' "${url##*/}" >"$data/u2-installer-name.txt"
  if ! env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 3 --max-time 300 -o "$pkg" "$url" 2>"$data/u2-download.err"; then
    verdict U2 INCONCLUSIVE "the installer could not be downloaded" data/u2-download.err
    return 0
  fi
  pkgutil --check-signature "$pkg" >"$data/u2-pkg-signature.txt" 2>&1 || true
  if ! grep -q "Developer ID Installer: Mullvad VPN AB" "$data/u2-pkg-signature.txt"; then
    verdict U2 INCONCLUSIVE "the installer is not signed by the vendor: not installed" data/u2-pkg-signature.txt
    return 0
  fi
  r2_bounded 300 sudo -n /usr/sbin/installer -pkg "$pkg" -target / >"$data/u2-install.txt" 2>&1 || true
  sleep 10

  {
    ls -lde "$U2_APP" "$U2_APP/Contents" "$U2_APP/Contents/Resources" "$U2_CLI" "$U2_APP/Contents/Resources/mullvad-daemon" \
      "$U2_APP/Contents/MacOS" /usr/local/bin/mullvad /Library/LaunchDaemons/net.mullvad.daemon.plist 2>&1
    echo "--- sockets"
    ls -le /var/run/mullvad-vpn 2>&1
  } >"$data/u2-files.txt"
  /usr/bin/codesign -dv --verbose=2 "$U2_APP" >"$data/u2-codesign.txt" 2>&1 || true
  /usr/bin/defaults read "$U2_APP/Contents/Info" CFBundleIdentifier >"$data/u2-bundle-id.txt" 2>&1 || true
  ps -axo user,pid,ppid,command | grep -i "[m]ullvad" >"$data/u2-processes.txt" 2>&1 || true
  sudo -n /bin/launchctl print system/net.mullvad.daemon 2>&1 | grep -E '^\s*(state|program|pid|path|type|domain) =' >"$data/u2-daemon.txt" || true
  sudo -n /bin/cat /Library/LaunchDaemons/net.mullvad.daemon.plist >"$data/u2-daemon-plist.txt" 2>&1 || true
  sudo -n /usr/sbin/lsof -nP -iUDP:53 -iTCP:53 >"$data/u2-port53.txt" 2>&1 || true
  /usr/sbin/scutil --dns >"$data/u2-scutil-dns.txt" 2>&1 || true

  u2_run version 20 "$U2_CLI" version
  u2_run status 20 "$U2_CLI" status
  u2_status_json status-json
  u2_run status-verbose 20 "$U2_CLI" status -v
  u2_run split-tunnel-help 20 "$U2_CLI" split-tunnel --help
  u2_run split-tunnel-list 20 "$U2_CLI" split-tunnel list
  u2_run split-tunnel-get 20 "$U2_CLI" split-tunnel get
  u2_run lockdown-get 20 "$U2_CLI" lockdown-mode get
  u2_run dns-get 20 "$U2_CLI" dns get
  u2_run help 20 "$U2_CLI" --help
  u2_run status-help 20 "$U2_CLI" status --help
  u2_run connect-help 20 "$U2_CLI" connect --help
  # Connecting with no account: what the states look like on the way to the error.
  u2_run connect 20 "$U2_CLI" connect
  sleep 4
  u2_status_json status-json-after-connect
  sudo -n /usr/sbin/lsof -nP -iUDP:53 -iTCP:53 >"$data/u2-port53-after-connect.txt" 2>&1 || true
  /usr/sbin/scutil --dns >"$data/u2-scutil-dns-after-connect.txt" 2>&1 || true
  r2_bounded 30 sudo -n "$app/Contents/MacOS/zonecloak" probe-listening >"$data/u2-zc-listening.txt" 2>&1 || true
  r2_bounded 30 "$app/Contents/MacOS/zonecloak" probe-resolver >"$data/u2-zc-resolver.txt" 2>&1 || true
  r2_bounded 30 "$app/Contents/MacOS/zonecloak" probe-client >"$data/u2-zc-client.txt" 2>&1 || true
  u2_run disconnect 20 "$U2_CLI" disconnect
  sleep 2
  u2_run lockdown-get-after 20 "$U2_CLI" lockdown-mode get

  # Take it away again (the vendor's own script; it asks before it acts).
  if [ -f "$U2_APP/Contents/Resources/uninstall.sh" ]; then
    yes | r2_bounded 120 sudo -n /bin/bash "$U2_APP/Contents/Resources/uninstall.sh" >"$data/u2-uninstall.txt" 2>&1 || true
  fi
  /usr/sbin/scutil --dns >"$data/u2-scutil-dns-after-uninstall.txt" 2>&1 || true

  # mullvad-status exits 0 only when it read a state (the second code in data/u2-status-json.status).
  if [ "$(awk '{ print $2 }' "$data/u2-status-json.status" 2>/dev/null)" = 0 ]; then
    verdict U2 PASS "Mullvad installed with no account: its files, daemon, port 53 and command-line output are recorded (never connected: that needs an account)" \
      data/u2-status-json.json data/u2-files.txt data/u2-processes.txt data/u2-port53.txt data/u2-split-tunnel-list.out
  else
    verdict U2 INCONCLUSIVE "Mullvad's command line gave no status as JSON (see the data)" data/u2-status-json.json data/u2-install.txt
  fi
}

# --- U3 ----------------------------------------------------------------------------------------

u3() {
  local base="https://github.com/${GITHUB_REPOSITORY:-}/releases/download/v0.3.1"
  if [ -z "${GITHUB_REPOSITORY:-}" ]; then
    verdict U3 INCONCLUSIVE "the repository is not known here"
    return 0
  fi
  : >"$data/u3-hosts.txt"
  local name
  for name in SHA256SUMS ZoneCloak-0.3.1-x27.zip; do
    env -u GH_TOKEN -u GITHUB_TOKEN curl -sIL --max-time 60 "$base/$name" 2>/dev/null \
      | awk 'tolower($1) == "location:" { print $2 }' | sed -E 's#^(https?://[^/]+)/.*#\1#' >>"$data/u3-hosts.txt" || true
  done
  env -u GH_TOKEN -u GITHUB_TOKEN curl -sIL --max-time 60 "https://raw.githubusercontent.com/${GITHUB_REPOSITORY}/main/VERSION" 2>/dev/null \
    | awk 'NR == 1 || tolower($1) == "location:"' >"$data/u3-raw.txt" || true
  sort -u "$data/u3-hosts.txt" -o "$data/u3-hosts.txt"
  if [ -s "$data/u3-hosts.txt" ]; then
    verdict U3 PASS "the hosts a release asset is redirected to are recorded" data/u3-hosts.txt data/u3-raw.txt
  else
    verdict U3 INCONCLUSIVE "no redirect was seen" data/u3-hosts.txt data/u3-raw.txt
  fi
}
