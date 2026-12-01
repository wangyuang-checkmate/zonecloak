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
  local found=0 zip id app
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
    case "$mode" in
      spike) ZC_APP="$app" ZC_BUILD_ID="$id" step "spike $id" ci/spike.sh ;;
      # The window only: what a change to the window needs, in a few minutes.
      ui)    ZC_APP="$app" ZC_BUILD_ID="$id" step "ui $id" ci/ui.sh ;;
      # 0.3 end to end only: the installer, the helper, a VPN, the lock, the uninstaller.
      z3)    ZC_APP="$app" ZC_DIST="$(cd "$(dirname "$zip")" && pwd)" ZC_BUILD_ID="$id" step "z3 $id" ci/z3.sh ;;
      full)  ZC_APP="$app" ZC_BUILD_ID="$id" step "smoke $id" ci/smoke.sh
             # Measured: 133-145 s on the three systems. Here it is one part of a job that has
             # half an hour for everything and publishes nothing when it runs out of it.
             ZC_APP="$app" ZC_BUILD_ID="$id" ZC_UI_BUDGET="${ZC_UI_BUDGET:-360}" step "ui $id" ci/ui.sh
             # The installer and the uninstaller on a fake Mac, run by the bash a Mac has, in the
             # locale of its terminal and in the plain one: bash 3.2 reads scripts differently in the two.
             ZC_TEST_BASH=/bin/bash ZC_TEST_LOCALE=en_US.UTF-8 step "installer tests, system bash, UTF-8 ($id)" python3 ci/tests/test_scripts.py
             ZC_TEST_BASH=/bin/bash ZC_TEST_LOCALE=C step "installer tests, system bash, C locale ($id)" python3 ci/tests/test_scripts.py
             # Last: it installs into /Applications, with the system helper, and takes it all away
             # again. It replaces 0.2's e2e.sh (the engine that gave apps a TZ is gone in 0.3) and
             # s11.sh (the installer of the app alone, which 0.3's installer replaced).
             ZC_APP="$app" ZC_DIST="$(cd "$(dirname "$zip")" && pwd)" ZC_BUILD_ID="$id" step "z3 $id" ci/z3.sh ;;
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

cmd_published() {
  record_host
  local version base zc ok=1
  version="$(tr -d '[:space:]' <VERSION)"
  base="https://github.com/${GITHUB_REPOSITORY:?}/releases/download/v$version"
  zc="/Applications/ZoneCloak.app/Contents/MacOS/zonecloak"
  step "install from the public address" published_install "$base" || ok=0
  step "the installed version is $version" published_version_is "$zc" "$version" || ok=0
  step "the app answers" "$zc" status || ok=0
  step "the window is open after the installation" published_window "$zc" || ok=0
  step "the system helper answers" published_helper || ok=0
  step "uninstall with the released uninstaller" published_uninstall "$base" || ok=0
  step "nothing installed is left" published_nothing_left || ok=0
  if [ "$ok" -eq 1 ]; then
    verdict published PASS "v$version installs from its public address the way the README says, opens its window, its system helper answers, and it uninstalls without leftovers"
  else
    verdict published FAIL "see the steps"
  fi
  [ "$ok" -eq 1 ]
}

case "${1:-}" in
  plan) cmd_plan ;;
  linux) cmd_linux ;;
  build) cmd_build ;;
  test) cmd_test ;;
  release-prepare) cmd_release_prepare ;;
  release) cmd_release ;;
  published) cmd_published ;;
  *) echo "usage: ci/run.sh <plan|linux|build|test|release-prepare|release|published>" >&2; exit 2 ;;
esac
status=$?
[ "$ZC_FAILED" -ne 0 ] && status=1
exit "$status"
