#!/usr/bin/env bash
# Runs the experiments listed in ci/plan.json ("experiments") against one built app.
# Each experiment ends in a verdict (PASS, FAIL or INCONCLUSIVE) with the data it rests on.
#
# Needs ZC_APP (path of ZoneCloak.app). ZC_BUILD_ID names the outputs.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
cd "$ZC_ROOT" || exit 1

app="${ZC_APP:?ZC_APP is not set}"
id="${ZC_BUILD_ID:-local}"
experiments="$(python3 -c 'import json; print(" ".join(json.load(open("ci/plan.json")).get("experiments", [])))')"

flag() { python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get(sys.argv[2]) else 1)' "$1" "$2"; }

# S0: the delivery loop. The app built elsewhere starts here through LaunchServices,
# `open --env` and `-g` work, and a screenshot can be taken from the job shell.
s0() {
  if ZC_APP="$app" ZC_BUILD_ID="$id" bash ci/smoke.sh; then
    verdict "S0-run-$id" PASS "the $id build starts here and reports back" "data/smoke-$id.json"
  else
    verdict "S0-run-$id" FAIL "the $id build did not start or did not report" "data/smoke-$id.json"
  fi
  local summary="$ZC_RESULTS/data/smoke-$id.json"
  if [ -s "$summary" ]; then
    # An early look at the premise of the whole project, before the real experiment S1a.
    if flag "$summary" foundationFollowsTZ && flag "$summary" libcFollowsTZ; then
      verdict "S1a-preview-$id" PASS "TZ passed with open --env is used by Foundation and libc" "data/smoke-$id.json"
    else
      verdict "S1a-preview-$id" FAIL "TZ passed with open --env is not used by Foundation or libc" "data/smoke-$id.json"
    fi
  fi
  local shot="$ZC_RESULTS/shots/screen-$id.png"
  if screencapture -x "$shot" 2>"$ZC_RESULTS/logs/screencapture-$id.txt" && [ -s "$shot" ]; then
    verdict "S0-screenshot-$id" PASS "screencapture works from the job shell" "shots/screen-$id.png"
  else
    verdict "S0-screenshot-$id" INCONCLUSIVE "screencapture produced nothing" "logs/screencapture-$id.txt"
  fi
}

for experiment in $experiments; do
  case "$experiment" in
    S0) s0 ;;
    *) skip "experiment $experiment" "not implemented yet" ;;
  esac
done
exit 0
