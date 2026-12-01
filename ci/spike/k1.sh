# shellcheck shell=bash disable=SC2154,SC2024
# app and data come from ci/spike.sh, which sources this file (SC2154). Logs and outputs of commands
# run with sudo belong to the runner's user: the redirections are meant to stay outside sudo (SC2024).
# K1: finding the VPN client's control interface with nothing from the user (U9), against a real
# mihomo. Sourced by ci/spike.sh, which provides $app, $data, verdict and log.
#
# The cores run without TUN, without DNS and with proxies that point nowhere: nothing on the runner's
# network changes. Their answers are recorded whole (data/k1-answers/), which settles the shapes
# ClientAPI reads leniently. Each scenario then runs `zonecloak probe-client` and checks what it found:
#   none     nothing runs                                    -> status none, no candidates
#   socket   Clash Verge Rev's way: the user's core, socket in the user's temporary directory
#   command  a core started by hand: controller and secret from its command line and settings file
#   root     ClashX Meta's way: root's core, socket /tmp/clashx_meta_*.sock (its command line is hidden)
#   file     Clash Nyanpasu's way: root's core, controller and secret in the app's runtime settings,
#            with a stand-in app carrying Nyanpasu's bundle id
#   locked   the same, after the settings file's secret no longer matches the core's
#   resolver root's core answering DNS on a loopback port: root sees which program it is

k1_version="v1.19.34"
k1_asset="mihomo-darwin-arm64-${k1_version}.gz"
# Recorded when the asset was first fetched (2026-12-01); a different file is not run.
k1_sha256="1a7a20eca63fbbaec90137717465bfde488d0db2a3a79b8fadebf9b2545b6e4c"
k1_dir=""
k1_user_pids=""
k1_fake=""
k1_nyanpasu="$HOME/Library/Application Support/Clash Nyanpasu"

# k1_config FILE MODE [EXTRA LINE...]  A core that changes nothing on the machine.
k1_config() {
  local file="$1" mode="$2"; shift 2
  mkdir -p "$(dirname "$file")"
  {
    printf 'mode: %s\nlog-level: info\nipv6: false\nallow-lan: false\nfind-process-mode: off\n' "$mode"
    printf 'geodata-mode: false\ngeo-auto-update: false\nunified-delay: false\n'
    case " $* " in *" dns: "*) ;; *) printf 'dns:\n  enable: false\n' ;; esac
    printf 'tun:\n  enable: false\n'
    printf 'profile:\n  store-selected: false\n  store-fake-ip: false\n'
    printf 'proxies:\n'
    printf '  - {name: "K1 Node A", type: socks5, server: 127.0.0.1, port: 9}\n'
    printf '  - {name: "K1 Node B", type: http, server: 127.0.0.1, port: 9}\n'
    printf 'proxy-groups:\n'
    printf '  - {name: "K1 Select", type: select, proxies: ["K1 Node B", "K1 Node A"]}\n'
    printf 'rules:\n  - MATCH,K1 Select\n'
    local line
    for line in "$@"; do printf '%s\n' "$line"; done
  } >"$file"
}

# k1_api VIA PATH [curl options...]  One request to a core; VIA is unix:PATH or tcp:PORT:SECRET.
k1_api() {
  local via="$1" path="$2"; shift 2
  case "$via" in
    unix:*) curl -sS --max-time 5 --unix-socket "${via#unix:}" "$@" "http://localhost$path" ;;
    tcp:*)
      local rest="${via#tcp:}"
      local port="${rest%%:*}" secret="${rest#*:}"
      curl -sS --max-time 5 -H "Authorization: Bearer $secret" "$@" "http://127.0.0.1:$port$path" ;;
  esac
}

# k1_wait VIA  Waits up to 20 s for a core to answer /version.
k1_wait() {
  local tries=0
  while [ "$tries" -lt 100 ]; do
    if k1_api "$1" /version -o /dev/null -f 2>/dev/null; then return 0; fi
    sleep 0.2
    tries=$((tries + 1))
  done
  return 1
}

# k1_record VIA NAME  Keeps every answer and its headers (chunked or not).
k1_record() {
  local via="$1" name="$2" path
  mkdir -p "$data/k1-answers"
  for path in version configs proxies connections; do
    k1_api "$via" "/$path" -D "$data/k1-answers/$name-$path.headers" -o "$data/k1-answers/$name-$path.json" 2>/dev/null || true
  done
}

# k1_probe NAME  What ZoneCloak finds now.
k1_probe() {
  "$app/Contents/MacOS/zonecloak" probe-client >"$data/k1-$1.json" 2>"$data/k1-$1.err" || true
}

k1_start_user() {   # k1_start_user LOG BINARY ARGS...
  local logfile="$1"; shift
  "$@" >"$logfile" 2>&1 &
  k1_user_pids="$k1_user_pids $!"
}

k1_start_root() {   # k1_start_root LOG ARGS...
  local logfile="$1"; shift
  sudo -n "$@" >"$logfile" 2>&1 &
}

k1_stop_cores() {
  local pid
  for pid in $k1_user_pids; do kill "$pid" 2>/dev/null || true; done
  k1_user_pids=""
  [ -n "$k1_dir" ] && sudo -n pkill -f "$k1_dir/bin/" 2>/dev/null
  sleep 1
  sudo -n rm -f /tmp/clashx_meta_k1*.sock 2>/dev/null
  return 0
}

k1_cleanup() {
  k1_stop_cores
  [ -n "$k1_fake" ] && pkill -f "$k1_fake/Contents/MacOS/" 2>/dev/null
  rm -rf "$k1_nyanpasu"
  return 0
}

k1() {
  k1_dir="$(mktemp -d /tmp/zc-k1.XXXXXX)"
  mkdir -p "$k1_dir/bin" "$data/k1-answers"
  local url="https://github.com/MetaCubeX/mihomo/releases/download/$k1_version/$k1_asset"
  if ! curl -fsSL --retry 3 --retry-all-errors -o "$k1_dir/$k1_asset" "$url"; then
    verdict K1 INCONCLUSIVE "mihomo $k1_version could not be downloaded"
    return 0
  fi
  local got
  got="$(shasum -a 256 "$k1_dir/$k1_asset" | cut -d' ' -f1)"
  if [ "$got" != "$k1_sha256" ]; then
    printf 'expected %s\ngot %s\n' "$k1_sha256" "$got" >"$data/k1-download.txt"
    verdict K1 INCONCLUSIVE "the downloaded mihomo is not the file recorded: not run" data/k1-download.txt
    return 0
  fi
  gunzip -c "$k1_dir/$k1_asset" >"$k1_dir/bin/mihomo" && chmod 755 "$k1_dir/bin/mihomo"
  cp "$k1_dir/bin/mihomo" "$k1_dir/bin/verge-mihomo"
  "$k1_dir/bin/mihomo" -v >"$data/k1-mihomo-version.txt" 2>&1 || true

  # none: before anything runs.
  k1_probe none

  # socket: the user's core, socket where Clash Verge Rev 2.5.4+ puts it.
  local temp sock
  temp="$(getconf DARWIN_USER_TEMP_DIR)"
  sock="${temp%/}/verge-mihomo.sock"
  rm -f "$sock"
  k1_config "$k1_dir/a/clash-verge.yaml" global
  k1_start_user "$data/k1-core-socket.log" "$k1_dir/bin/verge-mihomo" -d "$k1_dir/a" -f "$k1_dir/a/clash-verge.yaml" -ext-ctl-unix "$sock"
  if k1_wait "unix:$sock"; then
    # Global mode through the group: what a user picks in the client's window.
    k1_api "unix:$sock" /proxies/GLOBAL -X PUT -H 'Content-Type: application/json' -d '{"name":"K1 Select"}' \
      -o /dev/null -w '%{http_code}\n' >"$data/k1-select.txt" 2>&1 || true
    k1_record "unix:$sock" socket
    k1_probe socket
  fi
  k1_stop_cores
  rm -f "$sock"

  # command: a core started by hand, its secret only in its settings file.
  local secret_b="k1-b-$RANDOM$RANDOM"
  k1_config "$k1_dir/b/config.yaml" rule "external-controller: 127.0.0.1:17653" "secret: \"$secret_b\""
  k1_start_user "$data/k1-core-command.log" "$k1_dir/bin/mihomo" -d "$k1_dir/b"
  if k1_wait "tcp:17653:$secret_b"; then
    k1_record "tcp:17653:$secret_b" command
    k1_probe command
  fi
  k1_stop_cores

  # root: root's core with a ClashX Meta socket; the user cannot read its command line.
  local root_sock="/tmp/clashx_meta_k1$RANDOM.sock"
  k1_config "$k1_dir/c/init.yaml" direct "external-controller-unix: $root_sock"
  k1_start_root "$data/k1-core-root.log" "$k1_dir/bin/mihomo" -d "$k1_dir/c" -f "$k1_dir/c/init.yaml"
  if k1_wait "unix:$root_sock"; then
    ls -l "$root_sock" >"$data/k1-root-socket.txt" 2>&1
    k1_probe root
  fi
  k1_stop_cores

  # file and locked: a stand-in app with Clash Nyanpasu's bundle id, root's core reading the runtime
  # settings ZoneCloak reads too.
  k1_fake="$k1_dir/fake/Clash Nyanpasu.app"
  mkdir -p "$k1_dir/fake"
  if cp -R "$app/Contents/Helpers/ZCProbe.app" "$k1_fake" \
     && plutil -replace CFBundleIdentifier -string moe.elaina.clash.nyanpasu "$k1_fake/Contents/Info.plist" \
     && codesign --force --sign - "$k1_fake" >"$data/k1-fake-sign.txt" 2>&1; then
    open -n -g "$k1_fake" --args stay --seconds 120 --out "$data/k1-fake.json" || true
    local runtime="$k1_nyanpasu/config/runtime/clash-config.yaml" secret_d="k1-d-$RANDOM$RANDOM"
    k1_config "$runtime" global "external-controller: 127.0.0.1:17654" "secret: '$secret_d'"
    k1_start_root "$data/k1-core-file.log" "$k1_dir/bin/mihomo" -d "$k1_dir/d" -f "$runtime"
    if k1_wait "tcp:17654:$secret_d"; then
      sleep 2   # let LaunchServices list the stand-in
      k1_probe file
      # The core keeps the secret it started with; the file now says another.
      k1_config "$runtime" global "external-controller: 127.0.0.1:17654" "secret: 'not-the-secret'"
      k1_probe locked
    fi
    k1_stop_cores
    pkill -f "$k1_fake/Contents/MacOS/" 2>/dev/null
    rm -rf "$k1_nyanpasu"
  else
    printf 'the stand-in app could not be made\n' >>"$data/k1-fake-sign.txt"
  fi

  # resolver: root's core answers DNS on 127.0.0.1; the helper (root) must see it is the client.
  local resolver_sock="/tmp/k1-resolver.sock"
  k1_config "$k1_dir/e/config.yaml" rule "external-controller-unix: $resolver_sock" "dns:" "  enable: true" \
    "  listen: 127.0.0.1:1053" "  ipv6: false" "  enhanced-mode: fake-ip" "  nameserver:" "    - 1.1.1.1"
  k1_start_root "$data/k1-core-resolver.log" "$k1_dir/bin/mihomo" -d "$k1_dir/e" -f "$k1_dir/e/config.yaml"
  if k1_wait "unix:$resolver_sock"; then
    sleep 1
    sudo -n "$app/Contents/MacOS/zonecloak" probe-resolver 1053 >"$data/k1-resolver-root.jsonl" 2>"$data/k1-resolver-root.err" || true
    "$app/Contents/MacOS/zonecloak" probe-resolver 1053 >"$data/k1-resolver-user.jsonl" 2>"$data/k1-resolver-user.err" || true
  fi
  k1_stop_cores
  sudo -n rm -f "$resolver_sock"

  python3 - "$data" <<'PY'
import json, os, sys
data = sys.argv[1]

def load(name):
    try:
        with open(os.path.join(data, "k1-%s.json" % name)) as handle:
            return json.load(handle)
    except Exception:
        return None

def kinds(found, source):
    return [c for c in (found or {}).get("candidates", []) if c.get("source") == source]

expect = {
    "none": lambda f: f.get("status") == "none" and not f.get("candidates"),
    "socket": lambda f: f.get("status") == "read" and f.get("core") == "mihomo" and f.get("source") == "socket"
        and f.get("client") == "clash-verge-rev" and f.get("mode") == "global" and f.get("node") == "resolved",
    "command": lambda f: f.get("status") == "read" and f.get("source") == "commandLine" and f.get("mode") == "rule"
        and any(c.get("kind") == "tcp" and c.get("secret") for c in kinds(f, "commandLine")),
    "root": lambda f: f.get("status") == "read" and f.get("source") == "socket" and f.get("client") == "clashx-meta"
        and f.get("mode") == "direct" and not kinds(f, "commandLine"),
    "file": lambda f: f.get("status") == "read" and f.get("source") == "settingsFile" and f.get("client") == "clash-nyanpasu"
        and "clash-nyanpasu" in f.get("running", []) and f.get("mode") == "global" and f.get("node") in ("direct", "resolved"),
    "locked": lambda f: f.get("status") == "locked" and "clash-nyanpasu" in f.get("running", []),
    "resolver-root": lambda f: any(line.get("name") == "mihomo" and line.get("clientCore") and line.get("udp")
                                   and line.get("address") == "127.0.0.1" for line in f.get("lines", [])),
}

def lines(name):
    try:
        with open(os.path.join(data, "k1-%s.jsonl" % name)) as handle:
            return {"lines": [json.loads(line) for line in handle if line.strip()]}
    except Exception:
        return None
results, missing = {}, []
for name, check in expect.items():
    found = lines(name) if name.startswith("resolver") else load(name)
    if found is None:
        missing.append(name)
        results[name] = "not run"
    else:
        results[name] = "as expected" if check(found) else "unexpected"

def answer(name):
    try:
        with open(os.path.join(data, "k1-answers", name)) as handle:
            return handle.read()
    except Exception:
        return ""

shapes = {}
version = answer("socket-version.json")
configs = answer("socket-configs.json")
try:
    shapes["versionHasMeta"] = json.loads(version).get("meta") is True
except Exception:
    shapes["versionHasMeta"] = None
try:
    tun = json.loads(configs).get("tun")
    shapes["configsTunKeys"] = sorted(tun.keys()) if isinstance(tun, dict) else repr(tun)
except Exception:
    shapes["configsTunKeys"] = None
shapes["proxiesChunked"] = "chunked" in answer("socket-proxies.headers").lower()
user_view = lines("resolver-user")
shapes["userSeesRootsResolver"] = None if user_view is None else any(
    line.get("name") == "mihomo" for line in user_view["lines"])
summary = {"results": results, "shapes": shapes}
with open(os.path.join(data, "k1-summary.json"), "w") as handle:
    json.dump(summary, handle, indent=2, sort_keys=True)
unexpected = [name for name, value in results.items() if value == "unexpected"]
if unexpected:
    print("FAIL\t" + "found something other than expected in: " + ", ".join(unexpected))
elif missing == list(expect):
    print("INCONCLUSIVE\tno scenario ran: the cores did not start")
elif missing:
    print("INCONCLUSIVE\tas expected where they ran; not run: " + ", ".join(missing))
else:
    print("PASS\tevery way a client puts its interface was found, and a wrong secret reads as locked")
PY
  local outcome
  outcome="$(python3 -c 'import json,sys; r=json.load(open(sys.argv[1]))["results"]; u=[k for k,v in r.items() if v=="unexpected"]; m=[k for k,v in r.items() if v=="not run"]; print("FAIL" if u else ("INCONCLUSIVE" if m else "PASS"))' "$data/k1-summary.json" 2>/dev/null || echo INCONCLUSIVE)"
  case "$outcome" in
    PASS) verdict K1 PASS "every way a client puts its interface was found, and a wrong secret reads as locked" data/k1-summary.json ;;
    FAIL) verdict K1 FAIL "probe-client found something other than expected (see k1-summary.json)" data/k1-summary.json ;;
    *) verdict K1 INCONCLUSIVE "some scenarios did not run (see k1-summary.json and the core logs)" data/k1-summary.json ;;
  esac
  k1_cleanup
}
