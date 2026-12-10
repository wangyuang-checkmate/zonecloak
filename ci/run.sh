#!/usr/bin/env bash
# Entry point of every CI job: ci/run.sh <plan|linux|build|test|release-prepare|release|published>.
# The workflow file only wires jobs together; what each job does is decided here and in ci/plan.json.

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
cd "$ZC_ROOT" || exit 1

# --- plan -------------------------------------------------------------------------------------
# Decides the mode of this run and turns ci/plan.json into job matrices.
#   publish = release  VERSION has no -dev suffix and no release of that version exists yet:
#                      the run switches to the full mode, and publishes if everything passes.
#   publish = probe    ci/plan.json asks for the release path to be exercised with a throw-away release.
#   publish = no       otherwise.
cmd_plan() {
  python3 - <<'PY' >>"${GITHUB_OUTPUT:-/dev/stdout}"
import json, subprocess, sys

plan = json.load(open("ci/plan.json"))
version = open("VERSION").read().strip()
mode = plan.get("mode", "smoke")
publish = "no"

if "-dev" not in version:
    probe = subprocess.run(["gh", "release", "view", "v" + version, "--json", "tagName,isDraft"],
                           capture_output=True, text=True)
    if probe.returncode == 0:
        try:
            draft = json.loads(probe.stdout).get("isDraft")
        except ValueError:
            draft = False
        if draft:
            # A release job that was cut off while it uploaded leaves a draft. It is neither released nor absent.
            sys.stderr.write("v%s exists as a draft: delete the draft, then run again\n" % version)
            sys.exit(1)
        # already released: an ordinary run
    elif "not found" in (probe.stderr + probe.stdout).lower():
        mode, publish = "full", "release"
    else:
        sys.stderr.write("cannot tell whether v%s is released: %s\n" % (version, probe.stderr.strip()))
        sys.exit(1)
if publish == "no" and plan.get("release_probe"):
    publish = "probe"

builders = plan["builders"]
if publish == "release":
    builders = builders[:1]  # a release is built once, by the first builder listed
    # A release is made from a run of the whole matrix. A plan that an experiment left narrowed
    # must not pass for one.
    release_systems = ["mac15", "mac26", "mac27"]   # edit here when a hosted image comes or goes
    narrowed = []
    if "e2e" in plan:
        narrowed.append('"e2e" restricts the end-to-end run')
    if "ui" in plan:
        narrowed.append('"ui" restricts the checks of the window')
    missing = [name for name in release_systems if name not in [system.get("id") for system in plan["systems"]]]
    if missing:
        narrowed.append("no system " + ", ".join(missing))
    if any(system.get("selftest_fail") for system in plan["systems"]):
        narrowed.append("a system that fails on purpose")
    if not plan.get("update_from", {}).get("version"):
        narrowed.append('no "update_from": the update from a released version is not tested')
    if narrowed:
        sys.stderr.write("ci/plan.json is not the full matrix (%s): no release from this run\n" % "; ".join(narrowed))
        sys.exit(1)

print("mode=" + mode)
print("version=" + version)
print("publish=" + publish)
print("builders=" + json.dumps(builders, separators=(",", ":")))
print("systems=" + json.dumps(plan["systems"], separators=(",", ":")))
# Where a release is installed from its public address once it exists: the newest system listed.
print("published_on=" + plan["systems"][-1]["runner"])
sys.stderr.write("plan: mode=%s version=%s publish=%s builders=%d systems=%d\n"
                 % (mode, version, publish, len(builders), len(plan["systems"])))
PY
}

# --- linux ------------------------------------------------------------------------------------
cmd_linux() {
  record_host
  step "swift build" swift build
  step "swift test" swift test
  step "python syntax" python3 -m py_compile ci/beacon.py ci/z3lib.py
  step "beacon tests" python3 ci/tests/test_beacon.py
  step "installer tests" python3 ci/tests/test_scripts.py
  step "release path tests" python3 ci/tests/test_ci.py
  if command -v shellcheck >/dev/null 2>&1; then
    # Warnings and errors fail the job; informational notes differ between shellcheck versions.
    # The installer is a template, so its name does not end in .sh.
    step "shellcheck" sh -c 'find ci scripts \( -name "*.sh" -o -name "*.sh.in" \) -print0 2>/dev/null | xargs -0 shellcheck -x --severity=warning'
  else
    skip "shellcheck" "not installed on this runner"
  fi
  step "plan.json is valid" python3 -c 'import json; json.load(open("ci/plan.json"))'
}

# --- build ------------------------------------------------------------------------------------
cmd_build() {
  if [ -n "${ZC_XCODE:-}" ]; then
    if [ -d "$ZC_XCODE" ]; then
      export DEVELOPER_DIR="$ZC_XCODE/Contents/Developer"
    else
      record_host
      step "select Xcode $ZC_XCODE" false
      ls -d /Applications/Xcode*.app >"$ZC_RESULTS/logs/xcode-installed.txt" 2>&1 || true
      return 1
    fi
  fi
  record_host   # after the Xcode choice, so that the recorded toolchain is the one that builds
  step "toolchain" sh -c 'xcodebuild -version && swift --version && xcrun --show-sdk-version' || return 1
  sdk_grep
  step "swift build" swift build -c release --arch arm64 || return 1
  step "package" ci/package.sh "${ZC_BUILDER:-local}" || return 1
  # The archives of the end-to-end update (ci/z3update.sh), for the modes that run z3: the same
  # binaries under other versions, into dist/e2e (never dist/out, which is the release's). One that
  # could not be made is a failed step of its own and z3 records the update as not run; it does not
  # fail the build, whose own archive is made and goes to the tests either way.
  case "${ZC_MODE:-smoke}" in
    full | z3)
      local failed_before="$ZC_FAILED"
      step "archives for the update scenario" ci/e2e-builds.sh "${ZC_BUILDER:-local}" || ZC_FAILED="$failed_before" ;;
  esac
}

# e2e_for ID  The folder of builder ID's e2e artifact, when this job has it: one directory per
# artifact when several were downloaded, the files directly in dist/e2e-in when there was one.
e2e_for() {
  local candidate
  for candidate in "dist/e2e-in/e2e-$1" dist/e2e-in; do
    [ -f "$candidate/e2e.json" ] || continue
    if [ "$(python3 ci/z3040.py fact --file "$candidate/e2e.json" --key builder 2>/dev/null)" = "$1" ]; then
      (cd "$candidate" && pwd)
      return 0
    fi
  done
  return 0
}

# Looks declarations up in the SDK the build uses, for a developer who has no Mac: every regular
# expression listed under "sdk_grep" in ci/plan.json is searched for in the interface files and
# headers of the frameworks named there (default: AppKit and SwiftUI). Recorded, never judged.
sdk_grep() {
  local wanted
  wanted="$(python3 -c 'import json; print(len(json.load(open("ci/plan.json")).get("sdk_grep", [])))')"
  [ "$wanted" -gt 0 ] || return 0
  local sdk
  sdk="$(xcrun --show-sdk-path 2>/dev/null)"
  [ -d "$sdk" ] || { skip "sdk grep" "no SDK found"; return 0; }
  step "sdk grep" python3 - "$sdk" "$ZC_RESULTS/data/sdk-grep.txt" <<'PY'
import glob, json, os, re, sys

sdk, out = sys.argv[1], sys.argv[2]
plan = json.load(open("ci/plan.json"))
frameworks = plan.get("sdk_grep_frameworks", ["AppKit", "SwiftUI"])
files = []
for name in frameworks:
    base = os.path.join(sdk, "System/Library/Frameworks", name + ".framework")
    files += glob.glob(os.path.join(base, "Modules", "*.swiftmodule", "arm64*-apple-macos.swiftinterface"))
    files += glob.glob(os.path.join(base, "Headers", "*.h"))
with open(out, "w", encoding="utf-8") as report:
    report.write("sdk: %s\nfiles: %d\n" % (sdk, len(files)))
    for pattern in plan.get("sdk_grep", []):
        report.write("\n=== %s\n" % pattern)
        try:
            wanted = re.compile(pattern)
        except re.error as error:
            report.write("not a regular expression: %s\n" % error)
            continue
        hits = 0
        for path in sorted(files):
            try:
                lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
            except OSError:
                continue
            for number, line in enumerate(lines, 1):
                if wanted.search(line):
                    hits += 1
                    if hits <= 40:
                        report.write("%s:%d: %s\n" % (os.path.relpath(path, sdk), number, line.strip()[:400]))
        report.write("%d line(s)\n" % hits)
print(open(out, encoding="utf-8").read()[:6000])
PY
}

# --- test -------------------------------------------------------------------------------------
cmd_test() {
  if [ "${ZC_SELFTEST_FAIL:-}" = "true" ]; then
    # A leg that fails on purpose: it must not cancel its siblings, and its report must still be published.
    step "deliberate failure" false
    return 1
  fi
  record_host
  local mode="${ZC_MODE:-smoke}"
  local found=0 zip id app e2e
  ls -laR dist/in >"$ZC_RESULTS/logs/artifacts.txt" 2>&1 || true
  # One directory per artifact when several were downloaded, files directly in dist/in when there
  # was only one. The builder id is the last part of the file name either way.
  for zip in dist/in/app-*/ZoneCloak-*.zip dist/in/ZoneCloak-*.zip; do
    [ -f "$zip" ] || continue
    found=1
    id="${zip##*-}"; id="${id%.zip}"
    app="$PWD/dist/apps/$id/ZoneCloak.app"
    rm -rf "dist/apps/$id" && mkdir -p "dist/apps/$id"
    step "unpack $id" ditto -x -k "$zip" "dist/apps/$id" || continue
    step "signature $id" codesign --verify --deep --strict --verbose=2 "$app" || continue
    step "executable bit $id" test -x "$app/Contents/MacOS/zonecloak" || continue
    e2e="$(e2e_for "$id")"
    case "$mode" in
      spike) ZC_APP="$app" ZC_BUILD_ID="$id" step "spike $id" ci/spike.sh ;;
      # The window only: what a change to the window needs, in a few minutes.
      ui)    ZC_APP="$app" ZC_BUILD_ID="$id" step "ui $id" ci/ui.sh ;;
      # 0.3 end to end only: the installer, the helper, a VPN, the lock, the uninstaller.
      z3)    ZC_APP="$app" ZC_BUILD_ID="$id" step "real chain $id" ci/realchain.sh
             ZC_APP="$app" ZC_DIST="$(cd "$(dirname "$zip")" && pwd)" ZC_E2E="$e2e" ZC_BUILD_ID="$id" step "z3 $id" ci/z3.sh ;;
      full)  ZC_APP="$app" ZC_BUILD_ID="$id" step "smoke $id" ci/smoke.sh
             # Measured: 133-145 s on the three systems. Here it is one part of a job that has
             # half an hour for everything and publishes nothing when it runs out of it.
             ZC_APP="$app" ZC_BUILD_ID="$id" ZC_UI_BUDGET="${ZC_UI_BUDGET:-360}" step "ui $id" ci/ui.sh
             # The installer and the uninstaller on a fake Mac, run by the bash a Mac has, in the
             # locale of its terminal and in the plain one: bash 3.2 reads scripts differently in the two.
             ZC_TEST_BASH=/bin/bash ZC_TEST_LOCALE=en_US.UTF-8 step "installer tests, system bash, UTF-8 ($id)" python3 ci/tests/test_scripts.py
             ZC_TEST_BASH=/bin/bash ZC_TEST_LOCALE=C step "installer tests, system bash, C locale ($id)" python3 ci/tests/test_scripts.py
             # The app's own Sigstore verifier on the published 0.3.1 archive and its attestation.
             ZC_APP="$app" ZC_BUILD_ID="$id" step "real chain $id" ci/realchain.sh
             # Last: it installs into /Applications, with the system helper, and takes it all away
             # again. It replaces 0.2's e2e.sh (the engine that gave apps a TZ is gone in 0.3) and
             # s11.sh (the installer of the app alone, which 0.3's installer replaced). With the
             # build's e2e artifact it also updates the installed copy (ci/z3update.sh).
             ZC_APP="$app" ZC_DIST="$(cd "$(dirname "$zip")" && pwd)" ZC_E2E="$e2e" ZC_BUILD_ID="$id" step "z3 $id" ci/z3.sh ;;
      *)     ZC_APP="$app" ZC_BUILD_ID="$id" step "smoke $id" ci/smoke.sh ;;
    esac
  done
  if [ "$found" -eq 0 ]; then
    step "find built apps" false
    return 1
  fi
  collect_diagnostics
}

# Unified log excerpt and crash reports of our own processes, for a developer who cannot see the machine.
collect_diagnostics() {
  # By its full path: "log" by itself is this library's own function (ci/lib.sh).
  if [ -x /usr/bin/log ]; then
    /usr/bin/log show --last 25m --style compact \
      --predicate 'process == "zonecloak" OR process == "zcprobe" OR subsystem == "app.zonecloak"' 2>&1 \
      | tail -c 600000 >"$ZC_RESULTS/logs/unified-log.txt" || true
  fi
  local report
  for report in "$HOME"/Library/Logs/DiagnosticReports/zonecloak*.ips "$HOME"/Library/Logs/DiagnosticReports/zcprobe*.ips; do
    [ -f "$report" ] && cp "$report" "$ZC_RESULTS/logs/" 2>/dev/null
  done
  return 0
}

# --- release ----------------------------------------------------------------------------------
# Collects the release assets from the first builder's artifact into dist/release, and the text of
# the release into dist/release-notes.md.
cmd_release_prepare() {
  local first version dir="" candidate
  first="$(python3 -c 'import json; print(json.load(open("ci/plan.json"))["builders"][0]["id"])')"
  version="$(tr -d '[:space:]' <VERSION)"
  rm -rf dist/release && mkdir -p dist/release
  # One directory per artifact when several were downloaded, files directly in dist/in otherwise.
  for candidate in "dist/in/app-$first" dist/in; do
    if ls "$candidate"/ZoneCloak-*-"$first".zip >/dev/null 2>&1; then dir="$candidate"; break; fi
  done
  step "find the built app" test -n "$dir" || return 1
  step "collect assets" sh -c "cp '$dir'/ZoneCloak-*-'$first'.zip '$dir/install.sh' '$dir/uninstall.sh' dist/release/ && ls -la dist/release" || return 1
  # The installer downloads one archive and checks it against a checksum it carries: both must be this one.
  # shellcheck disable=SC2016  # the variables belong to the inner script
  step "installer names this archive" sh -c '
    cd dist/release || exit 1
    zip="$(ls ZoneCloak-*.zip)"
    sum="$(shasum -a 256 "$zip" | cut -d" " -f1)"
    grep -q "$zip" install.sh || { echo "install.sh does not name $zip"; exit 1; }
    grep -q "$sum" install.sh || { echo "install.sh does not carry the checksum of $zip"; exit 1; }
    echo "$zip $sum"' || return 1
  step "checksums" sh -c 'cd dist/release && shasum -a 256 -- * >SHA256SUMS && cat SHA256SUMS' || return 1
  if [ -f "docs/release-notes/$version.md" ]; then
    # The notes name the repository and the version through placeholders, so that notes copied
    # from an earlier release cannot tell people to install that one.
    sed -e "s|@REPO@|${GITHUB_REPOSITORY:-}|g" -e "s|@VERSION@|$version|g" "docs/release-notes/$version.md" >dist/release-notes.md
    if [ "${ZC_PUBLISH:-no}" = "release" ]; then
      step "the notes and the README give this release's install command" install_command_is_current "$version" || return 1
    fi
  elif [ "${ZC_PUBLISH:-no}" = "release" ]; then
    step "release notes for $version" false
    return 1
  else
    printf 'ZoneCloak %s\n' "$version" >dist/release-notes.md
  fi
}

# install_command_is_current VERSION  The commands people copy, in the release notes and in the
# README, are exactly the ones the "published" job runs after the release: the one that
# installs, and the one that uninstalls (the window sends people to the releases page for it).
# shellcheck disable=SC2329  # run by name, through step
install_command_is_current() {
  local command file script
  for file in dist/release-notes.md README.md; do
    for script in install uninstall; do
      command="curl -fsSL https://github.com/${GITHUB_REPOSITORY:?}/releases/download/v$1/$script.sh | bash"
      grep -q -F -- "$command" "$file" || { echo "$file does not give the command: $command"; return 1; }
    done
    if grep -E -o 'releases/download/v[^/]+/' "$file" | grep -v -F "releases/download/v$1/" | grep -q .; then
      echo "$file names another release as well:"
      grep -n -E 'releases/download/v[^/]+/' "$file" | grep -v -F "releases/download/v$1/"
      return 1
    fi
  done
}

# tag_is_free VERSION  A tag left behind by a deleted release would make the new release point
# at the old commit while its assets come from this one.
# shellcheck disable=SC2329  # run by name, through step
tag_is_free() {
  local answer
  if answer="$(gh api "repos/${GITHUB_REPOSITORY:?}/git/ref/tags/v$1" 2>&1)"; then
    echo "the tag v$1 exists already, without a release: delete the tag, then run again"
    return 1
  fi
  # Only "there is no such tag" lets the release go on. Any other answer (no network, no
  # permission) is not knowing, and not knowing is not a yes.
  case "$answer" in
    *"HTTP 404"*) return 0 ;;
  esac
  echo "cannot tell whether the tag v$1 exists:"
  echo "$answer"
  return 1
}

# provenance_into_release  The attestation step's bundle becomes a release asset next to the
# archive it is about (<archive>.sigstore.json), and the checksums list it. An installed copy
# fetches the two together and installs nothing whose provenance it cannot check by itself, so a
# release without this file could never be installed by an update: no bundle, no release.
# shellcheck disable=SC2329  # run by name, through step
provenance_into_release() {
  local zip source="${ZC_PROVENANCE:-}"
  zip="$(cd dist/release && ls ZoneCloak-*.zip)" || return 1
  if [ -z "$source" ] || [ ! -f "$source" ]; then
    echo "the attestation step left no bundle (ZC_PROVENANCE is '${source}')"
    return 1
  fi
  python3 - "$source" "dist/release/$zip" "dist/release/$zip.sigstore.json" <<'PY' || return 1
import base64, hashlib, json, sys
source, archive, out = sys.argv[1:4]
text = open(source, encoding="utf-8").read()
# One bundle as a JSON document, or one per line: both are taken, and exactly one must be there.
try:
    found = [json.loads(text)]
except ValueError:
    found = [json.loads(line) for line in text.splitlines() if line.strip()]
bundles = [b for b in found if isinstance(b, dict)
           and str(b.get("mediaType", "")).startswith("application/vnd.dev.sigstore.bundle")
           and isinstance(b.get("dsseEnvelope"), dict)]
if len(bundles) != 1:
    sys.exit("expected one Sigstore bundle with a DSSE envelope, found %d" % len(bundles))
digest = hashlib.sha256(open(archive, "rb").read()).hexdigest()
statement = json.loads(base64.b64decode(bundles[0]["dsseEnvelope"]["payload"]))
subjects = [s.get("digest", {}).get("sha256") for s in statement.get("subject", [])]
if digest not in subjects:
    sys.exit("the bundle is not about this archive (%s)" % digest)
with open(out, "w", encoding="utf-8") as handle:
    json.dump(bundles[0], handle, separators=(",", ":"))
print("%s: provenance of %s" % (out, digest))
PY
  ( cd dist/release && rm -f SHA256SUMS && shasum -a 256 -- * >SHA256SUMS && cat SHA256SUMS )
}

cmd_release() {
  local version publish tag
  version="$(tr -d '[:space:]' <VERSION)"
  publish="${ZC_PUBLISH:-no}"
  case "$publish" in
    probe)
      # Exercise the whole release path with a throw-away prerelease, then remove it, tag included.
      tag="ci-probe-${GITHUB_RUN_ID:-0}"
      step "create probe release" gh release create "$tag" --prerelease --target "$GITHUB_SHA" \
        --title "CI probe $tag" \
        --notes "Temporary release created by CI to test the release path. It is deleted right away." \
        dist/release/* || { verdict S0-release FAIL "could not create a release"; return 1; }
      if step "anonymous download" ci/check-download.sh "$tag"; then
        verdict S0-release PASS "release created, asset downloaded anonymously with matching checksum"
      else
        verdict S0-release FAIL "release created but the anonymous download did not match"
      fi
      step "delete probe release" gh release delete "$tag" --cleanup-tag --yes
      ;;
    release)
      local flags=()
      case "$version" in 0.*) flags+=(--prerelease) ;; esac
      step "the tag v$version does not exist yet" tag_is_free "$version" || return 1
      step "the provenance of the archive goes out with it" provenance_into_release || return 1
      step "create release v$version" gh release create "v$version" ${flags[@]+"${flags[@]}"} --target "$GITHUB_SHA" \
        --title "ZoneCloak $version" --notes-file dist/release-notes.md dist/release/* || return 1
      # For the job that installs the release from its public address: it depends on this, and
      # not on whether the steps after it (publishing the results) went well.
      [ -z "${GITHUB_OUTPUT:-}" ] || echo "created=true" >>"$GITHUB_OUTPUT"
      ;;
    *)
      skip "release" "publish=$publish"
      ;;
  esac
}

# --- published --------------------------------------------------------------------------------
# After a release exists: install it the way the README says (the installer piped in from the
# public address, without credentials; sudo needs no password on a runner), ask the app and the
# system helper a question, and take it all away again with the uninstaller of the same release.
# If the download fails the shell gets nothing to run and says nothing, which is why the steps
# after the first check what is really there.
# shellcheck disable=SC2329  # these four are run by name, through step
published_install() {
  # No --retry here: a retried download writes into the pipe again after what its first attempt
  # already wrote, and the README's command has none either.
  # What the installer says is kept: the step after this one reads it.
  env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL "$1/install.sh" | /bin/bash 2>&1 | tee "$ZC_RESULTS/data/published-install.txt"
  local codes=("${PIPESTATUS[@]}")
  [ "${codes[0]}" -eq 0 ] && [ "${codes[1]}" -eq 0 ]
}

# The installation ends with the app's window, as the README says: the installer says so, and
# the app agrees (a control that does not exist is refused for one reason while the window is
# open and for another while it is not).
# shellcheck disable=SC2329
published_window() {
  local said
  grep -q "window is open" "$ZC_RESULTS/data/published-install.txt" || { echo "the installer did not say that the window is open"; return 1; }
  said="$("$1" debug press probe.none 2>&1)"
  case "$said" in
    *"no control"*) return 0 ;;
  esac
  echo "the app does not have its window open: $said"
  return 1
}

# shellcheck disable=SC2329
published_uninstall() {
  env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL "$1/uninstall.sh" | /bin/bash
}

# The system helper answers: launchd runs it and it says how it stands (as root).
# shellcheck disable=SC2329
published_helper() {
  sudo -n /Library/PrivilegedHelperTools/dev.lumen.helper admin status --json
}

# A fresh install turns on the fixes on by default (0.4.5: the router block and the neutral time
# server). z3 updates from the last release, which keeps that release's choice, so this is the one
# fresh install CI measures them on: the block applied (pf on a real Mac), the time server wanted.
# Only labels are kept, never the time server's name.
# shellcheck disable=SC2329
published_fresh_fixes() {
  local deadline=$((SECONDS + 120))
  [ -x /Library/PrivilegedHelperTools/dev.lumen.helper ] || { echo "no system helper is installed"; return 1; }
  while [ "$SECONDS" -lt "$deadline" ]; do
    if sudo -n /Library/PrivilegedHelperTools/dev.lumen.helper admin status --json 2>/dev/null | python3 -c 'import json, sys
s = json.load(sys.stdin)
if isinstance(s, dict) and isinstance(s.get("status"), dict):
    s = s["status"]
fixes = s.get("fixes") or {}
ok = fixes.get("routerAddressQueriesBlocked") == '"'applied'"' and fixes.get("neutralTimeServer", "notWanted") != "notWanted"
print("router block: %s, time server: %s" % (fixes.get("routerAddressQueriesBlocked"), fixes.get("neutralTimeServer")))
sys.exit(0 if ok else 1)' >"$ZC_RESULTS/data/published-fresh-fixes.txt" 2>&1; then
      return 0
    fi
    sleep 2
  done
  cat "$ZC_RESULTS/data/published-fresh-fixes.txt"
  return 1
}

# shellcheck disable=SC2329
published_proof() {
  local zip
  zip="$(cat dist/channel/archive-name)" || return 1
  "$1" verify-update "dist/channel/$zip" "dist/channel/$zip.sigstore.json"
}

# shellcheck disable=SC2329
published_version_is() { [ "$("$1" version)" = "$2" ]; }

# Nothing of ZoneCloak: the app, its state, its agent, and every part of the system helper.
# shellcheck disable=SC2329
published_nothing_left() {
  local path left=0
  for path in /Applications/ZoneCloak.app "$HOME/Library/Application Support/ZoneCloak" "$HOME/Library/LaunchAgents/dev.lumen.agent.plist" \
              /Library/PrivilegedHelperTools/dev.lumen.helper /Library/LaunchDaemons/dev.lumen.helper.plist \
              "/Library/Application Support/dev.lumen.helper" "/Library/Application Support/dev.lumen.helper.pub"; do
    if [ -e "$path" ]; then echo "left: $path"; left=1; fi
  done
  if security authorizationdb read dev.lumen.helper.manage >/dev/null 2>&1; then echo "left: the right dev.lumen.helper.manage"; left=1; fi
  [ "$left" -eq 0 ]
}

# published_fetch BASE VERSION  The released archive and its provenance, as an installed copy
# would fetch them: without credentials, the archive checked against the release's own checksums.
# shellcheck disable=SC2329
published_fetch() {
  local zip
  rm -rf dist/channel && mkdir -p dist/channel
  env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 3 -o dist/channel/SHA256SUMS "$1/SHA256SUMS" || return 1
  zip="$(awk -v version="$2" '$2 ~ ("^ZoneCloak-" version "-[a-z0-9]+\\.zip$") { print $2 }' dist/channel/SHA256SUMS)"
  case "$zip" in
    ''|*[!A-Za-z0-9._-]*) echo "the checksums name no archive of $2"; return 1 ;;
  esac
  env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 3 -o "dist/channel/$zip" "$1/$zip" || return 1
  env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL --retry 3 -o "dist/channel/$zip.sigstore.json" "$1/$zip.sigstore.json" || return 1
  # Both lines: the archive's and its provenance's.
  ( cd dist/channel && grep -F -- " $zip" SHA256SUMS | shasum -a 256 -c - ) || return 1
  printf '%s\n' "$zip" >dist/channel/archive-name
}

# published_manifest APP VERSION  What installed copies will be told: written by the released
# app itself (one definition of the format), and checked here to be about this archive.
# shellcheck disable=SC2329
published_manifest() {
  local zip
  zip="$(cat dist/channel/archive-name)" || return 1
  "$1" release-manifest "dist/channel/$zip" >dist/channel/stable.json || return 1
  python3 - dist/channel/stable.json "dist/channel/$zip" "$2" <<'PY'
import hashlib, json, os, sys
manifest, archive, version = sys.argv[1:4]
text = open(manifest, encoding="utf-8").read()
entry = json.loads(text)
digest = hashlib.sha256(open(archive, "rb").read()).hexdigest()
# The format is the app's; whatever it calls them, these four values must be in it, as values.
def values(node):
    if isinstance(node, dict):
        for child in node.values(): yield from values(child)
    elif isinstance(node, list):
        for child in node: yield from values(child)
    elif not isinstance(node, bool):
        yield node
found = list(values(entry)) if isinstance(entry, dict) else []
problems = []
if not isinstance(entry, dict) or entry.get("version") != version:
    problems.append("version is not %s" % version)
if digest not in found: problems.append("the archive's SHA-256 is not in it")
if os.path.basename(archive) not in found: problems.append("the archive's name is not in it")
if os.path.getsize(archive) not in found: problems.append("the archive's size is not in it")
if len(text) > 16384: problems.append("larger than an installed copy reads")
print(text)
sys.exit("; ".join(problems) if problems else 0)
PY
}

cmd_published() {
  record_host
  local version base zc ok=1
  version="$(tr -d '[:space:]' <VERSION)"
  base="https://github.com/${GITHUB_REPOSITORY:?}/releases/download/v$version"
  # (ZC_PUBLISHED_CLI: for the tests of this script, which have no /Applications to install into.)
  zc="${ZC_PUBLISHED_CLI:-/Applications/ZoneCloak.app/Contents/MacOS/zonecloak}"
  step "install from the public address" published_install "$base" || ok=0
  step "the installed version is $version" published_version_is "$zc" "$version" || ok=0
  step "the app answers" "$zc" status || ok=0
  step "the window is open after the installation" published_window "$zc" || ok=0
  step "the system helper answers" published_helper || ok=0
  step "a fresh install turns its default fixes on" published_fresh_fixes || ok=0
  # What an update rests on, with the real thing: the archive and its provenance from the public
  # address, proven by the installed app with the trust it carries (no network, no other tool).
  step "the released archive and its provenance, from the public address" published_fetch "$base" "$version" || ok=0
  step "the installed app proves the archive's provenance by itself" published_proof "$zc" || ok=0
  step "the update channel's entry for v$version" published_manifest "$zc" "$version" || ok=0
  step "uninstall with the released uninstaller" published_uninstall "$base" || ok=0
  step "nothing installed is left" published_nothing_left || ok=0
  # The channel is written by the next step, and only from what passed here.
  [ "$ok" -eq 1 ] || rm -f dist/channel/stable.json
  if [ "$ok" -eq 1 ]; then
    verdict published PASS "v$version installs from its public address the way the README says, opens its window, its system helper answers and turns its default fixes on, its provenance is proven by the installed app, and it uninstalls without leftovers"
  else
    verdict published FAIL "see the steps"
  fi
  [ "$ok" -eq 1 ]
}

# --- channel ----------------------------------------------------------------------------------
# The update channel: one file, stable.json, on the branch "updates". Installed copies read it
# to learn that a release exists; they trust nothing in it (what they install is decided by the
# archive's provenance), so the worst a wrong entry does is a download that is then refused.
# Written after the "published" check passed, from the entry the released app wrote there.

# channel_version FILE  The version an entry names, or nothing.
# shellcheck disable=SC2329  # called from channel_push, which runs by name
channel_version() {
  python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1], encoding="utf-8")).get("version", ""))
except Exception: pass' "$1"
}

# version_not_older NEW OLD  x.y.z by numbers. The channel never moves back.
# shellcheck disable=SC2329  # called from channel_push, which runs by name
version_not_older() {
  python3 -c 'import re,sys
def key(v):
    m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", v)
    return tuple(int(p) for p in m.groups()) if m else None
new, old = key(sys.argv[1]), key(sys.argv[2])
sys.exit(0 if new is not None and (old is None or new >= old) else 1)' "$1" "$2"
}

# shellcheck disable=SC2329  # run by name, through step
channel_push() {
  local version="$1" branch="${ZC_CHANNEL_BRANCH:-updates}"
  local remote="${ZC_CHANNEL_REMOTE:-https://github.com/${GITHUB_REPOSITORY:-}.git}"
  local auth=() basic work attempt=0 was
  case "$remote" in
    https://*)
      [ -n "${GH_TOKEN:-}" ] || { echo "no GH_TOKEN: the channel cannot be written"; return 1; }
      # In a request header, not in the remote's URL: it cannot end up in git's output.
      basic=$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')
      auth=(-c "http.extraheader=AUTHORIZATION: basic $basic")
      ;;
  esac
  work="$(mktemp -d)" || return 1
  while [ "$attempt" -lt 6 ]; do
    attempt=$((attempt + 1))
    rm -rf "$work/repo"
    git init -q "$work/repo"
    if (
      cd "$work/repo" || exit 1
      git remote add origin "$remote"
      if git ${auth[@]+"${auth[@]}"} fetch -q --depth 1 origin "$branch" 2>/dev/null; then
        git checkout -q -B "$branch" FETCH_HEAD
      else
        git checkout -q --orphan "$branch"
      fi
      was="$(channel_version stable.json)"
      if ! version_not_older "$version" "$was"; then
        echo "the channel names $was already: it does not move back to $version"
        exit 3
      fi
      cp "$ZC_ROOT/dist/channel/stable.json" stable.json
      git add stable.json
      # Already what the channel says (a job run again): nothing to write.
      [ -z "$was" ] || ! git diff --cached --quiet || exit 0
      git -c user.name="zonecloak-ci" -c user.email="zonecloak-ci@users.noreply.github.com" \
        commit -q -m "stable: $version" || exit 1
      git ${auth[@]+"${auth[@]}"} push -q origin "HEAD:refs/heads/$branch"
    ); then
      rm -rf "$work"
      return 0
    elif [ "$?" -eq 3 ]; then
      rm -rf "$work"
      return 1
    fi
    sleep $((1 + RANDOM % 8))
  done
  rm -rf "$work"
  echo "the channel could not be written after $attempt attempts"
  return 1
}

# channel_read_back VERSION  As an installed copy reads it: without credentials. The raw address
# is served from a cache that may lag a few minutes behind, so it is asked for a while.
# shellcheck disable=SC2329
channel_read_back() {
  local url="${ZC_CHANNEL_URL:-https://raw.githubusercontent.com/${GITHUB_REPOSITORY:?}/updates/stable.json}" tries=0
  while [ "$tries" -lt 30 ]; do
    if env -u GH_TOKEN -u GITHUB_TOKEN curl -fsSL -o dist/channel/read-back.json "$url" 2>/dev/null \
      && [ "$(channel_version dist/channel/read-back.json)" = "$1" ]; then
      cmp dist/channel/stable.json dist/channel/read-back.json
      return
    fi
    tries=$((tries + 1))
    sleep 20
  done
  echo "the channel did not show $1 at $url within ten minutes"
  return 1
}

cmd_channel() {
  local version
  version="$(tr -d '[:space:]' <VERSION)"
  step "the published check left the channel's entry" test -s dist/channel/stable.json || return 1
  step "installed copies hear of v$version" channel_push "$version" || return 1
  if step "the channel can be read without credentials" channel_read_back "$version"; then
    verdict channel PASS "installed copies are told of v$version"
  else
    verdict channel FAIL "the channel was written, but could not be read back"
    return 1
  fi
}

case "${1:-}" in
  plan) cmd_plan ;;
  linux) cmd_linux ;;
  build) cmd_build ;;
  test) cmd_test ;;
  release-prepare) cmd_release_prepare ;;
  release) cmd_release ;;
  published) cmd_published ;;
  channel) cmd_channel ;;
  *) echo "usage: ci/run.sh <plan|linux|build|test|release-prepare|release|published|channel>" >&2; exit 2 ;;
esac
exit_status=$?
[ "$ZC_FAILED" -ne 0 ] && exit_status=1
exit "$exit_status"
