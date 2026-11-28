#!/usr/bin/env bash
# The smallest end-to-end check of a built app: start it through LaunchServices, with and
# without a time zone in the environment, and look at what it reports about itself.
#
# Needs ZC_APP (path of ZoneCloak.app). ZC_BUILD_ID names the outputs.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

app="${ZC_APP:?ZC_APP is not set}"
id="${ZC_BUILD_ID:-local}"
zone="${ZC_TEST_ZONE:-Asia/Tokyo}"

# hello NAME [open options...]  Starts the app and waits for the JSON it writes.
hello() {
  local name="$1"; shift
  local out="$ZC_RESULTS/data/hello-$id-$name.json"
  rm -f "$out"
  # -n: a new instance every time, -g: do not bring it to the foreground.
  open -n -g "$app" "$@" --args hello --out "$out" || return 1
  local waited=0
  while [ ! -s "$out" ] && [ "$waited" -lt 60 ]; do sleep 0.5; waited=$((waited + 1)); done
  [ -s "$out" ] || { echo "no output after 30 s: $out"; return 1; }
  cat "$out"
}

step "hello plain ($id)" hello plain || exit 1
step "hello with zone ($id)" hello zone --env "TZ=$zone" --env "__XPC_TZ=$zone" --env ZC_HELLO=1 || exit 1

python3 - "$ZC_RESULTS/data/hello-$id-plain.json" "$ZC_RESULTS/data/hello-$id-zone.json" "$zone" "$id" <<'PY' >"$ZC_RESULTS/data/smoke-$id.json"
import json, sys

plain, zoned = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
zone, build = sys.argv[3], sys.argv[4]
summary = {
    "build": build,
    "version": zoned.get("version"),
    "os": zoned.get("os"),
    # `open --env` delivered a variable to the launched app.
    "openEnvWorks": zoned["environment"].get("ZC_HELLO") == "1",
    # The zone passed in the environment is what Foundation and libc use.
    "foundationFollowsTZ": zoned.get("foundationZone") == zone,
    "libcFollowsTZ": zoned["libc"].get("gmtoffSeconds") == zoned.get("foundationOffsetSeconds")
                     and zoned.get("foundationZone") == zone,
    # Control: without the variable the app sees the system zone.
    "controlZone": plain.get("foundationZone"),
    "controlHasNoTZ": plain["environment"].get("TZ") is None,
    "launchedByLaunchd": zoned.get("parentPid") == 1,
}
json.dump(summary, sys.stdout, indent=1, sort_keys=True)
PY
cat "$ZC_RESULTS/data/smoke-$id.json" >&2

check() { python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get(sys.argv[2]) else 1)' "$ZC_RESULTS/data/smoke-$id.json" "$1"; }
step "open --env reaches the app ($id)" check openEnvWorks
step "Foundation follows TZ ($id)" check foundationFollowsTZ
step "libc follows TZ ($id)" check libcFollowsTZ
[ "$ZC_FAILED" -eq 0 ]
