# shellcheck shell=bash disable=SC2154,SC2024
# Mullvad VPN, a VPN with its own root daemon, on the hosted Mac of ci/z3.sh (sourced after z3's
# helpers; each z3_mullvad_* is one of its checks). The run's own VPN (the mihomo client) is stopped
# first and started again at the end; Mullvad is installed from the vendor's own signed installer
# and taken away with the vendor's own uninstaller (also on any exit: mullvad_clean_up).
#
#   install       the release named by ZC_MULLVAD_VERSION (default 2026.6) from the project's GitHub
#                 releases (ci/mullvadpkg.py), signed "Developer ID Installer: Mullvad VPN AB";
#                 the daemon runs as root from the app, and the app is root's and not writable
#                 by anyone else (what lets the helper trust a daemon of this kind)
#   disconnected  no account, so never connected: the agent recognises Mullvad VPN, reads its
#                 state (disconnected), the apps are frozen, the window asks to connect it and
#                 says that it is not connected; the self-test's block names the daemon, says it
#                 runs and that the status is readable
#   dns           the system's DNS pointed at the address Mullvad's daemon answers on (it holds
#                 port 53 also while disconnected): the helper does not count DNS as going through
#                 the VPN (a DNS reason holds), and neither does the window
#   error         `mullvad connect` with no account: the error state, in which Mullvad blocks the
#                 network; the apps stay frozen with a DNS reason (the system resolver then points
#                 at the daemon), and the window says Mullvad is blocking the network
#   gone          the vendor's uninstaller; the run's own VPN back, the apps running once confirmed
#
# Mullvad's status as JSON names this Mac's own public address and place while disconnected: it is
# only ever stored through ci/z3040.py mullvad-status, which replaces them.

mv_version="${ZC_MULLVAD_VERSION:-2026.6}"
mv_app="/Applications/Mullvad VPN.app"
mv_cli="$mv_app/Contents/Resources/mullvad"
mv_daemon="$mv_app/Contents/Resources/mullvad-daemon"
mv_dir="$work/mullvad"
mv_installed=""
mv_client_stopped=""

# mv_state NAME  Mullvad's state ("disconnected", "error", ...), its status stored redacted as
# data/z3-mullvad-status-NAME.json.
mv_state() {
  bounded 20 "$mv_cli" status -j 2>&1 | python3 ci/z3040.py mullvad-status --out "$data/z3-mullvad-status-$1.json"
}

# mv_wait_state WANT SECONDS NAME  Until Mullvad says WANT.
mv_wait_state() {
  local deadline=$((SECONDS + $2)) found=""
  while [ "$SECONDS" -lt "$deadline" ]; do
    found="$(mv_state "$3")"
    [ "$found" = "$1" ] && return 0
    sleep 1
  done
  echo "Mullvad did not come to say $1 within $2 s (last: $found)"
  return 1
}

mv_daemon_pid() { pgrep -f "^$mv_daemon" | head -n 1; }

# mv_window NAME  The window's Overview and Self-check pages as text: data/z3-mullvad-NAME-*.txt.
mv_window() {
  "$zc" debug dump --page overview --lang en >"$data/z3-mullvad-$1-overview.txt" 2>&1
  "$zc" debug dump --page check --lang en >"$data/z3-mullvad-$1-check.txt" 2>&1
}

# mv_window_says NAME SECONDS PAGE TEXT  Waits until the page (overview or check) holds TEXT: the
# agent reads the client every few seconds.
mv_window_says() {
  local deadline=$((SECONDS + $2))
  while [ "$SECONDS" -lt "$deadline" ]; do
    mv_window "$1"
    grep -q -F "$4" "$data/z3-mullvad-$1-$3.txt" && return 0
    sleep 2
  done
  echo "the window's $3 page does not say: $4"
  return 1
}

# mv_dns_reason  The helper holds the apps and names a DNS reason.
mv_dns_reason() {
  wait_status "s.get('lock', {}).get('frozen') and bool({'dnsUnknown', 'dnsOutsideTunnel'} & set(s.get('lock', {}).get('reasons', [])))" "$1" "$2"
}

mv_uninstall() {
  [ -f "$mv_app/Contents/Resources/uninstall.sh" ] || return 0
  bounded 20 "$mv_cli" disconnect >/dev/null 2>&1
  yes | head -n 40 >"$mv_dir/yes.txt"
  bounded 180 sudo -n /bin/bash "$mv_app/Contents/Resources/uninstall.sh" <"$mv_dir/yes.txt" >"$data/z3-mullvad-uninstall.txt" 2>&1
}

# mullvad_clean_up  Called by z3.sh's clean_up, on every exit.
mullvad_clean_up() {
  [ -n "$mv_installed" ] || return 0
  mv_uninstall
  mv_installed=""
  return 0
}

z3_mullvad_install() {
  local url="" found owner
  mkdir -p "$mv_dir" || return 1
  # The run's VPN goes first: one VPN at a time, as on a person's Mac. Its control socket goes
  # with it, so that nothing points the agent at a client that is not there.
  stop_client
  sudo -n rm -f "$client_sock"
  mv_client_stopped=1
  url="$(python3 ci/mullvadpkg.py direct --version "$mv_version")" || return 1
  if ! env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 3 --max-time 300 -o "$mv_dir/mullvad.pkg" "$url" 2>"$data/z3-mullvad-download.err"; then
    env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 3 --max-time 60 \
      "https://api.github.com/repos/mullvad/mullvadvpn-app/releases?per_page=40" >"$mv_dir/releases.json" 2>>"$data/z3-mullvad-download.err"
    url="$(python3 ci/mullvadpkg.py pick --releases "$mv_dir/releases.json" --version "$mv_version" --listing "$data/z3-mullvad-releases.txt")" \
      || { echo "not run: no installer of Mullvad $mv_version found (data/z3-mullvad-releases.txt)"; return 1; }
    env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 3 --max-time 300 -o "$mv_dir/mullvad.pkg" "$url" 2>>"$data/z3-mullvad-download.err" \
      || { echo "not run: Mullvad's installer could not be downloaded"; cat "$data/z3-mullvad-download.err"; return 1; }
  fi
  z3_fact mullvad "installer=${url##*/}"
  pkgutil --check-signature "$mv_dir/mullvad.pkg" >"$data/z3-mullvad-pkg-signature.txt" 2>&1
  grep -q "Developer ID Installer: Mullvad VPN AB" "$data/z3-mullvad-pkg-signature.txt" \
    || { echo "the installer is not signed by the vendor: not installed"; cat "$data/z3-mullvad-pkg-signature.txt"; return 1; }
  mv_installed=1
  bounded 300 sudo -n /usr/sbin/installer -pkg "$mv_dir/mullvad.pkg" -target / >"$data/z3-mullvad-install.txt" 2>&1 \
    || { echo "the installer failed:"; tail -n 20 "$data/z3-mullvad-install.txt"; return 1; }
  local tries=0
  until [ -n "$(mv_daemon_pid)" ]; do
    [ "$tries" -lt 60 ] || { echo "Mullvad's daemon did not start within 60 s"; return 1; }
    sleep 1
    tries=$((tries + 1))
  done
  found="$(bounded 20 "$mv_cli" version 2>&1 | head -n 5)"
  printf '%s\n' "$found" >"$data/z3-mullvad-version.txt"
  printf '%s\n' "$found" | grep -q -F "$mv_version" || { echo "the command line does not say $mv_version: $found"; return 1; }
  # The daemon is root's, run from the app; the app is root's and nobody else may change it.
  owner="$(ps -o user= -p "$(mv_daemon_pid)" | tr -d ' ')"
  z3_fact mullvad "daemonUser=$owner"
  [ "$owner" = root ] || { echo "the daemon runs as $owner"; return 1; }
  sudo -n launchctl print system/net.mullvad.daemon 2>&1 | grep -E '^\s*(state|program|pid) =' >"$data/z3-mullvad-daemon.txt"
  grep -q -F "$mv_daemon" "$data/z3-mullvad-daemon.txt" || { echo "launchd's job does not run the app's daemon:"; cat "$data/z3-mullvad-daemon.txt"; return 1; }
  for found in "$mv_app" "$mv_app/Contents" "$mv_app/Contents/Resources" "$mv_daemon" "$mv_cli"; do
    owner="$(stat -f '%Su %Sp' "$found")"
    z3_fact mullvadFile "path=$found" "found=$owner"
    case "$owner" in
      "root "?????w???* | "root "????????w?*) echo "$found is writable by others than root: $owner"; return 1 ;;
      "root "*) ;;
      *) echo "$found is not root's: $owner"; return 1 ;;
    esac
  done
}

z3_mullvad_disconnected() {
  local bad=0
  [ -n "$mv_installed" ] || { not_run "Mullvad was not installed (see the step before)"; return 1; }
  mv_wait_state disconnected 30 disconnected || bad=1
  wait_status "s.get('lock', {}).get('frozen')" 60 mullvad-disconnected || bad=1
  wait_protected stopped 30 mullvad-disconnected || bad=1
  mv_window_says disconnected 90 overview "Connect Mullvad VPN" || bad=1
  grep -q -F "Mullvad VPN is not connected." "$data/z3-mullvad-disconnected-overview.txt" || { echo "the window does not say Mullvad is not connected"; bad=1; }
  if grep -q -i "fake-IP" "$data/z3-mullvad-disconnected-overview.txt"; then echo "the window gives fake-IP advice for Mullvad"; bad=1; fi
  "$zc" doctor >"$data/z3-mullvad-doctor.txt" 2>&1
  mv_window_says disconnected-check 60 check "VPN with its own daemon: Mullvad VPN" || bad=1
  for line in "Daemon running: yes" "Status readable: yes" "State: disconnected"; do
    grep -q -F "$line" "$data/z3-mullvad-disconnected-check-check.txt" || { echo "the self-test's block does not say: $line"; bad=1; }
  done
  if grep -q -F "DNS answered by the daemon: yes" "$data/z3-mullvad-disconnected-check-check.txt"; then
    echo "the self-test counts the daemon's DNS while it is disconnected"; bad=1
  fi
  [ "$bad" -eq 0 ]
}

z3_mullvad_dns() {
  local bad=0 address
  [ -n "$mv_installed" ] || { not_run "Mullvad was not installed"; return 1; }
  [ -n "$dns_service" ] || { echo "the DNS was not set by the VPN step"; return 1; }
  sudo -n lsof -nP -iUDP:53 >"$data/z3-mullvad-port53.txt" 2>&1
  address="$(awk '$1 ~ /^mullvad/ { print $9 }' "$data/z3-mullvad-port53.txt" | sed -n 's/^\(127\.[0-9.]*\):53$/\1/p' | head -n 1)"
  [ -n "$address" ] || { echo "Mullvad's daemon answers DNS on no loopback address:"; cat "$data/z3-mullvad-port53.txt"; return 1; }
  z3_fact mullvadDNS "address=$address"
  sudo -n networksetup -setdnsservers "$dns_service" "$address" || return 1
  mv_dns_reason 90 mullvad-dns || { echo "the helper counts the disconnected daemon's DNS as through the VPN"; bad=1; }
  mv_window dns
  if grep -q -F "Forwarded into the tunnel by Mullvad VPN" "$data/z3-mullvad-dns-overview.txt"; then
    echo "the window says DNS is forwarded into the tunnel while Mullvad is disconnected"; bad=1
  fi
  if grep -q -F "DNS answered by the daemon: yes" "$data/z3-mullvad-dns-check.txt"; then echo "the self-test says the daemon answers DNS"; bad=1; fi
  wait_protected stopped 10 mullvad-dns || bad=1
  sudo -n networksetup -setdnsservers "$dns_service" 198.18.0.2
  [ "$bad" -eq 0 ]
}

z3_mullvad_error() {
  local bad=0
  [ -n "$mv_installed" ] || { not_run "Mullvad was not installed"; return 1; }
  # With no account the daemon goes into its error state and blocks every connection of this Mac
  # (the runner's too): kept short, and disconnected whatever happens.
  # Its own words are not kept: they may name where this Mac is.
  bounded 20 "$mv_cli" connect >/dev/null 2>&1
  mv_wait_state error 30 error || bad=1
  if [ "$bad" -eq 0 ]; then
    mv_window_says error 30 overview "Mullvad VPN is blocking the network: open it" || bad=1
    mv_dns_reason 30 mullvad-error || { echo "in the error state the helper counts the daemon's DNS as through the VPN"; bad=1; }
    wait_protected stopped 10 mullvad-error || bad=1
  fi
  bounded 20 "$mv_cli" disconnect >/dev/null 2>&1
  mv_wait_state disconnected 30 after-error || bad=1
  [ "$bad" -eq 0 ]
}

z3_mullvad_gone() {
  local bad=0
  if [ -n "$mv_installed" ]; then
    mv_uninstall
    mv_installed=""
    [ ! -e "$mv_app" ] || { echo "Mullvad's uninstaller left the app"; bad=1; }
    [ -z "$(mv_daemon_pid)" ] || { echo "Mullvad's daemon still runs"; bad=1; }
  fi
  [ -n "$mv_client_stopped" ] || return "$bad"
  sudo -n networksetup -setdnsservers "$dns_service" 198.18.0.2
  start_client "Z3 Node A" || return 1
  mv_client_stopped=""
  wait_status "not s.get('lock', {}).get('frozen') and s.get('exit', {}).get('state') == 'confirmed'" 300 mullvad-gone || bad=1
  wait_protected running 60 mullvad-gone || bad=1
  [ "$bad" -eq 0 ]
}
