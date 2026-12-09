# shellcheck shell=bash disable=SC2154
# Experiments for 0.4.4. Sourced by ci/spike.sh, which provides $app, $data, $ZC_RESULTS, verdict
# and log.
#
# L1  What an ordinary app can read that tells where the Mac really is, besides the time zone:
#     Location Services as it sees them, the Wi-Fi radio's country code, the region the Mac was
#     made for, the App Store storefront, the router's MAC in the ARP table, what DHCP said, saved
#     Wi-Fi networks. Read by ZCSignals (ci/spike/Signals.swift), plain and in the App Sandbox. The
#     runners have no Wi-Fi and no Apple Account signed in: those rows record what "nothing there"
#     looks like. Only counts, booleans and the runner's own two-letter codes are published.
# L2  System Settings itself, light and dark, as the reference the window is compared with
#     (its sidebar, title bar and grouped rows): shots/ref/.

l1_work=""

l1_cleanup() {
  [ -n "$l1_work" ] && rm -rf "$l1_work"
  /usr/bin/osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false' >/dev/null 2>&1 || true
  /usr/bin/osascript -e 'tell application "System Settings" to quit' >/dev/null 2>&1 || true
  return 0
}

# l1_bundle APP BUNDLE_ID [ENTITLEMENTS]
l1_bundle() {
  local bundle="$1" identifier="$2" entitlements="${3:-}"
  rm -rf "$bundle" && mkdir -p "$bundle/Contents/MacOS" || return 1
  cp "$l1_work/zcsignals" "$bundle/Contents/MacOS/zcsignals" || return 1
  python3 "$ZC_ROOT/ci/spike/zonelab.py" infoplist "$bundle/Contents/Info.plist" "$identifier" zcsignals || return 1
  if [ -n "$entitlements" ]; then
    codesign --force --sign - --timestamp=none --entitlements "$entitlements" "$bundle"
  else
    codesign --force --sign - --timestamp=none "$bundle"
  fi
}

# l1_read plain|sandboxed  Starts one copy through LaunchServices and waits for its report.
l1_read() {
  local which="$1" bundle identifier out name container waited=0
  case "$which" in
    plain) bundle="$l1_work/ZCSignals.app"; identifier=org.zcspike.signals ;;
    *) bundle="$l1_work/ZCSignalsSandboxed.app"; identifier=org.zcspike.signals.sandboxed ;;
  esac
  out="$data/l1-signals-$which.json"
  name="$(basename "$out")"
  container="$HOME/Library/Containers/$identifier/Data/tmp"
  rm -f "$out" "$container/$name"
  open -n -g "$bundle" --args --out "$out" || return 1
  while [ "$waited" -lt 120 ]; do
    [ -s "$out" ] && return 0
    if [ -s "$container/$name" ]; then cp "$container/$name" "$out"; return 0; fi
    sleep 0.5; waited=$(( waited + 1 ))
  done
  pkill -f "$bundle/Contents/MacOS/zcsignals" 2>/dev/null
  return 1
}

l1() {
  l1_work="$(mktemp -d /tmp/zc-l1.XXXXXX)"
  local target
  target="$(uname -m)-apple-macos15.0"
  if ! xcrun swiftc -O -swift-version 5 -target "$target" -o "$l1_work/zcsignals" "$ZC_ROOT/ci/spike/Signals.swift" >"$data/l1-build.txt" 2>&1; then
    verdict L1 INCONCLUSIVE "the signals app could not be built" data/l1-build.txt
    return 0
  fi
  l1_bundle "$l1_work/ZCSignals.app" org.zcspike.signals >>"$data/l1-build.txt" 2>&1
  l1_bundle "$l1_work/ZCSignalsSandboxed.app" org.zcspike.signals.sandboxed "$ZC_ROOT/packaging/ZCProbe-sandbox.entitlements" >>"$data/l1-build.txt" 2>&1
  local got=0
  l1_read plain && got=$(( got + 1 ))
  l1_read sandboxed && got=$(( got + 1 ))
  # What the command-line tools themselves print here, reduced to their shape.
  {
    echo "== networksetup -listallhardwareports (port names only)"
    /usr/sbin/networksetup -listallhardwareports 2>&1 | grep '^Hardware Port' || true
    echo "== ioreg region-info"
    /usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice 2>&1 | grep -E '"region-info"' || echo "(none)"
    echo "== sw_vers"; sw_vers
  } >"$data/l1-tools.txt" 2>&1
  if [ "$got" -eq 2 ]; then
    verdict L1 PASS "what an ordinary app and a sandboxed one can read of the Mac's location signals is recorded" \
      data/l1-signals-plain.json data/l1-signals-sandboxed.json data/l1-tools.txt
  else
    verdict L1 INCONCLUSIVE "a copy of the signals app did not report ($got of 2)" data/l1-build.txt data/l1-tools.txt
  fi
}

# l2_shot NAME  The System Settings window, cut out of the screen by its bounds.
l2_shot() {
  local bounds
  bounds="$(/usr/bin/osascript -e 'tell application "System Events" to tell process "System Settings" to get {position, size} of window 1' 2>/dev/null | tr -d ' ')"
  mkdir -p "$ZC_RESULTS/shots/ref"
  if [ -n "$bounds" ]; then
    screencapture -x -R"$bounds" "$ZC_RESULTS/shots/ref/$1.png"
  else
    screencapture -x "$ZC_RESULTS/shots/ref/$1.png"
  fi
}

l2() {
  local pane taken=0
  for pane in com.apple.systempreferences.GeneralSettings com.apple.Network-Settings.extension; do
    for mode in light dark; do
      if [ "$mode" = dark ]; then
        /usr/bin/osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true' >/dev/null 2>&1
      else
        /usr/bin/osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false' >/dev/null 2>&1
      fi
      open "x-apple.systempreferences:$pane" >/dev/null 2>&1
      sleep 6
      l2_shot "settings-${pane##*.}-$mode-$id" && taken=$(( taken + 1 ))
    done
  done
  /usr/bin/osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false' >/dev/null 2>&1
  /usr/bin/osascript -e 'tell application "System Settings" to quit' >/dev/null 2>&1
  if [ "$taken" -gt 0 ]; then
    verdict L2 PASS "System Settings photographed as the window's reference ($taken pictures in shots/ref)"
  else
    verdict L2 INCONCLUSIVE "no picture of System Settings could be taken"
  fi
}
