#!/usr/bin/env bash
# Assembles ZoneCloak.app from the release build, signs it ad hoc from the inside out and
# writes one zip into dist/out. Usage: ci/package.sh <builder id>
#
# For the update scenario of the end-to-end run only (ci/e2e-builds.sh), the same binaries can be
# packaged again under another version, without building again:
#   ZC_PACKAGE_VERSION  the version written into the bundle and the archive's name (default: VERSION)
#   ZC_PACKAGE_OUT      where the archive and its record go (default: dist/out; it is emptied first).
#                       With another version it must be given, and must not be dist/out: an archive
#                       of a made-up version never reaches the release's files.
#   ZC_PACKAGE_HELPER   a program to package in place of the system helper (signed as the helper):
#                       a build whose new helper cannot start, for the updater's roll-back
# Without them the call is exactly what it always was.
#
# The bundle is put together by hand instead of using SwiftPM resources or Xcode, so that
# its layout is exactly what gets signed and nothing else:
#   ZoneCloak.app/Contents/MacOS/zonecloak                     the app, which is also the agent
#   ZoneCloak.app/Contents/Library/Helpers/dev.lumen.helper    the system helper (zonecloakd): the
#                                                              installer copies it, as root, from its
#                                                              own checked copy of the archive into
#                                                              /Library/PrivilegedHelperTools; it is
#                                                              never run from the bundle
#   ZoneCloak.app/Contents/Resources/verify.html
#   ZoneCloak.app/Contents/Resources/LICENSE.txt               shown by About ZoneCloak
#   ZoneCloak.app/Contents/Resources/THIRD-PARTY-NOTICES.txt   the Unicode (CLDR) notice and the like
#   ZoneCloak.app/Contents/Resources/zh-Hans.lproj/InfoPlist.strings
#                                                              the permission texts in Chinese
#   ZoneCloak.app/Contents/Resources/ZoneCloak.icns            the icon for macOS 15 (CFBundleIconFile)
#   ZoneCloak.app/Contents/Resources/Assets.car                the layered icon for macOS 26 and later
#                                                              (CFBundleIconName), when actool made it
#   ZoneCloak.app/Contents/Resources/update-root.sh            root's part of the installer, for an
#                                                              update: the helper has launchd run the
#                                                              new build's own copy of it. Made here
#                                                              before anything is signed, so that the
#                                                              app's signature seals it
#   ZoneCloak.app/Contents/Library/Extensions/ZoneCloakRegion.kext
#                                                              the region kext (0.4.5), when the SDK
#                                                              could build it (kext/ZoneCloakRegion)
#   ZoneCloak.app/Contents/Helpers/ZCProbe.app            the canary and experiment driver
#   ZoneCloak.app/Contents/Helpers/ZCProbeSandboxed.app   the same binary under the App Sandbox
#
# The app's main executable and the helper are signed with the hardened runtime and no
# entitlements: the helper pins the app by its code hash, and the app pins the helper, and a
# code hash only stands for "this code and nothing else runs in there" when no exception lets
# other code in (spec-v2 section 0). The installer checks this again before it pins anything; a build
# that would fail there fails here. Both code hashes go into the build's record.

set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

builder="${1:-local}"
full_version="$(tr -d '[:space:]' <VERSION)"
out="dist/out"
if [ -n "${ZC_PACKAGE_VERSION:-}" ] || [ -n "${ZC_PACKAGE_OUT:-}" ] || [ -n "${ZC_PACKAGE_HELPER:-}" ]; then
  case "${ZC_PACKAGE_OUT:-}" in
    "" | dist/out | dist/out/ | ./dist/out | ./dist/out/ | "$root/dist/out" | "$root/dist/out/")
      echo "an archive made for the end-to-end run goes to a directory of its own (ZC_PACKAGE_OUT), never to dist/out" >&2
      exit 2 ;;
  esac
  out="$ZC_PACKAGE_OUT"
  full_version="${ZC_PACKAGE_VERSION:-$full_version}"
  if ! printf '%s\n' "$full_version" | grep -Eq '^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}(-[A-Za-z0-9.]{1,20})?$'; then
    echo "not a version: $full_version" >&2
    exit 2
  fi
  if [ -n "${ZC_PACKAGE_HELPER:-}" ] && [ ! -f "$ZC_PACKAGE_HELPER" ]; then
    echo "no program to package as the helper: $ZC_PACKAGE_HELPER" >&2
    exit 2
  fi
fi
short_version="${full_version%%-*}"                 # CFBundleShortVersionString must be plain x.y.z
build_number="${GITHUB_RUN_NUMBER:-1}"

bin="$(swift build -c release --arch arm64 --show-bin-path)"
stage="dist/stage"
app="$stage/ZoneCloak.app"
rm -rf "$stage" "$out"
mkdir -p "$out" "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers" "$app/Contents/Library/Helpers"
helper="$app/Contents/Library/Helpers/dev.lumen.helper"

fill() { # fill TEMPLATE DESTINATION [extra sed expression]
  sed -e "s/@SHORT_VERSION@/$short_version/g" \
      -e "s/@BUILD_NUMBER@/$build_number/g" \
      -e "s/@FULL_VERSION@/$full_version/g" \
      -e "s|@REPOSITORY@|${GITHUB_REPOSITORY:-}|g" \
      ${3:+-e "$3"} "$1" >"$2"
  plutil -lint "$2"
}

# --- the updater's root part (also run by ci/tests/test_scripts.py) ----------------------------
# make_update_root TEMPLATE DESTINATION  Writes the script an update runs as root: the text of
# root_part cut out of the installer's template between its two marker lines, as it stands there,
# and one line that calls it. The installer and the updater are one text: a fix to one is a fix to
# the other, and nothing here can drift. It carries nothing of a particular build (no placeholder
# is inside root_part), so the same bytes go into every app made from this source.
make_update_root() {
  local body nl=$'\n'
  if [ "$(grep -c '^  # >>> root_part begins' "$1")" != 1 ] || [ "$(grep -c '^  # <<< root_part ends' "$1")" != 1 ]; then
    echo "$1: the two marker lines around root_part are not there exactly once each" >&2
    return 1
  fi
  body="$(sed -n '/^  # >>> root_part begins/,/^  # <<< root_part ends/p' "$1" | sed -e '1d' -e '$d')"
  case "$nl$body" in
    *"$nl  root_part() {$nl"*"$nl  }") ;;
    *) echo "$1: what is between the marker lines is not root_part" >&2; return 1 ;;
  esac
  {
    printf '%s\n' '#!/bin/bash' \
      '# ZoneCloak: what an update does as root. launchd runs it once, started by the system helper,' \
      '# with ZIP SHA256 VERSION OWNER_UID - current update. It is root_part of install.sh, cut out' \
      '# of scripts/install.sh.in by ci/package.sh as it stands there; see that file for what it does.'
    printf '%s\n' "$body"
    printf '%s\n' 'root_part "$@"'
  } >"$2"
  if grep -q '@[A-Z][A-Z0-9_]*@' "$2"; then
    echo "$2 has a placeholder: root_part must not depend on the build" >&2
    return 1
  fi
  chmod 755 "$2"
  # Parsed by the bash that will run it: /bin/bash on a Mac is bash 3.2.
  /bin/bash -n "$2"
}
# --- end of the updater's root part --------------------------------------------------------------

# --- the layered icon (also run by ci/tests/test_ci.py, with a stub xcrun) -----------------------
# compile_layered_icon DOCUMENT OUT  Compiles the Icon Composer document (ZoneCloak.icon, written by
# make-icon) with actool into OUT. Succeeds only when actool says so and OUT/Assets.car is there.
# Prints everything actool says, and what it wrote, so the build's log shows it whichever way it
# goes; sets icon_note to what happened, in one line.
# [unverified] The command line: that actool takes an .icon document (Xcode 26 and later), compiles
# it for --app-icon NAME into OUT/Assets.car and, for a deployment target before 26, also writes
# OUT/NAME.icns; and these flag spellings. Nothing of it has been seen on this project's runner yet.
compile_layered_icon() {
  local document="$1" compiled="$2" result=0 said
  if [ ! -f "$document/icon.json" ]; then
    icon_note="no Icon Composer document at $document"
    echo "$icon_note"
    return 1
  fi
  rm -rf "$compiled"
  mkdir -p "$compiled"
  echo "--- xcrun actool, compiling $document (everything it says follows)"
  said="$(xcrun actool "$document" --compile "$compiled" --app-icon ZoneCloak --platform macosx \
    --minimum-deployment-target 15.0 --target-device mac --include-all-app-icons \
    --output-partial-info-plist "$compiled/partial-Info.plist" \
    --output-format human-readable-text --notices --warnings --errors </dev/null 2>&1)" || result=$?
  printf '%s\n' "$said"
  echo "--- actool exited with $result and wrote:"
  ls -la "$compiled"
  if [ -f "$compiled/partial-Info.plist" ]; then
    echo "--- its partial Info.plist:"
    cat "$compiled/partial-Info.plist"
  fi
  if [ "$result" -ne 0 ]; then
    icon_note="actool exited with $result"
    return 1
  fi
  if [ ! -s "$compiled/Assets.car" ]; then
    icon_note="actool exited with 0 but wrote no Assets.car"
    return 1
  fi
  icon_note="actool compiled $document"
}
# --- end of the layered icon -----------------------------------------------------------------------

cp "$bin/zonecloak" "$app/Contents/MacOS/zonecloak"
cp "$bin/zonecloakd" "$helper"
[ -z "${ZC_PACKAGE_HELPER:-}" ] || cp "$ZC_PACKAGE_HELPER" "$helper"
cp Resources/verify.html "$app/Contents/Resources/verify.html"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
cp THIRD-PARTY-NOTICES.txt "$app/Contents/Resources/THIRD-PARTY-NOTICES.txt"
mkdir -p "$app/Contents/Resources/zh-Hans.lproj"
cp packaging/zh-Hans.lproj/InfoPlist.strings "$app/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
make_update_root scripts/install.sh.in "$app/Contents/Resources/update-root.sh"

# The icon is drawn by the app's own code (no picture is kept in the repository) and put
# together by the system's tools, in two forms:
#   ZoneCloak.icns  iconutil, from the icon set drawn on the plate: what macOS 15 shows
#                   (CFBundleIconFile). Always there.
#   Assets.car      actool, from the Icon Composer document (the full-bleed layers, with the dark
#                   appearance's colours, or the plain document if actool refuses those): what macOS 26
#                   and later show (CFBundleIconName), masked and lit by the system instead of the
#                   legacy .icns shrunk inside a grey frame. Only when actool made it: otherwise
#                   Info.plist does not name it either, and every system shows the .icns.
# actool's own .icns, if it writes one, is not shipped: the plate drawings are the macOS 15 icon.
icons="$stage/icons"
"$bin/zonecloak" make-icon --out "$icons"
iconutil -c icns "$icons/ZoneCloak.iconset" -o "$app/Contents/Resources/ZoneCloak.icns"
test -s "$app/Contents/Resources/ZoneCloak.icns"
icon_format=icns
icon_note=""
# The document with the dark appearance first; if actool refuses it ([unverified] keys), the plain
# one make-icon writes beside it (plain/ZoneCloak.icon, the same layers without appearances).
if compile_layered_icon "$icons/ZoneCloak.icon" "$icons/compiled"; then
  cp "$icons/compiled/Assets.car" "$app/Contents/Resources/Assets.car"
  icon_format=assets-car
else
  # Kept, so that the results say why the first document was refused, whatever happens next.
  first_note="$icon_note"
  if [ -f "$icons/plain/ZoneCloak.icon/icon.json" ] && compile_layered_icon "$icons/plain/ZoneCloak.icon" "$icons/compiled"; then
    cp "$icons/compiled/Assets.car" "$app/Contents/Resources/Assets.car"
    icon_format=assets-car
    icon_note="$icon_note (plain, without appearances)"
  fi
  icon_note="$icon_note; the document with appearances: $first_note"
fi
actool_icns=no
[ ! -s "$icons/compiled/ZoneCloak.icns" ] || actool_icns=yes
echo "icon: $icon_format ($icon_note)"
if [ "$icon_format" = assets-car ]; then
  fill packaging/Info.plist.in "$app/Contents/Info.plist"
else
  fill packaging/Info.plist.in "$app/Contents/Info.plist" '/<key>CFBundleIconName<\/key>/,/<\/string>/d'
fi
if [ -n "${ZC_RESULTS:-}" ] && [ "$out" = dist/out ]; then
  # Which way the release's own build went (not the update scenario's copies of it).
  mkdir -p "$ZC_RESULTS/data"
  printf '%s\n' "format=$icon_format" "note=$icon_note" "actool_icns=$actool_icns" >"$ZC_RESULTS/data/icon-format.txt"
fi
if [ -n "${ZC_RESULTS:-}" ] && [ -d "$ZC_RESULTS/shots" ]; then
  # For a look at what was drawn, at the sizes it was drawn in.
  mkdir -p "$ZC_RESULTS/shots/icon"
  for picture in icon_16x16.png icon_32x32.png icon_128x128.png icon_512x512.png; do
    cp "$icons/ZoneCloak.iconset/$picture" "$ZC_RESULTS/shots/icon/$picture"
  done
  cp "$icons"/preview/*.png "$ZC_RESULTS/shots/icon/" 2>/dev/null || true
  for picture in "$icons"/ZoneCloak.icon/Assets/*.png; do
    [ ! -f "$picture" ] || cp "$picture" "$ZC_RESULTS/shots/icon/composer-$(basename "$picture")"
  done
  if [ "$actool_icns" = yes ] && command -v sips >/dev/null 2>&1; then
    sips -s format png "$icons/compiled/ZoneCloak.icns" --out "$ZC_RESULTS/shots/icon/actool-icns.png" >/dev/null 2>&1 || true
  fi
fi

make_probe() { # make_probe NAME BUNDLE_ID
  local probe="$app/Contents/Helpers/$1.app"
  mkdir -p "$probe/Contents/MacOS"
  cp "$bin/zcprobe" "$probe/Contents/MacOS/zcprobe"
  fill packaging/ZCProbe-Info.plist.in "$probe/Contents/Info.plist" "s/@PROBE_BUNDLE_ID@/$2/g"
}
make_probe ZCProbe app.zonecloak.ZCProbe
make_probe ZCProbeSandboxed app.zonecloak.ZCProbeSandboxed

# --- the region kext (also run by ci/tests/test_ci.py, with a stub xcrun) -------------------------
# build_region_kext SOURCES WORK KEXT  Builds kext/ZoneCloakRegion against the selected Xcode's
# macOS SDK into the bundle KEXT (Contents/Info.plist, Contents/MacOS/ZoneCloakRegion), for arm64e.
# Succeeds only when both files compiled, the link made the binary and the bundle is there. Prints
# what the compiler said; sets kext_note to what happened, in one line. Without an SDK that has
# Kernel.framework, or when a step fails, there is no kext and the app is built without it: the
# region fix then says "built without the kernel extension" (`KextState.notBundled`).
# [unverified] The command lines (from the established facts): that they link a kext that loads.
build_region_kext() {
  local sources="$1" work="$2" kext="$3" sdk said result
  kext_note=""
  if [ ! -f "$sources/ZoneCloakRegion.cpp" ] || [ ! -f "$sources/kmod_info.c" ] || [ ! -f "$sources/Info.plist" ]; then
    kext_note="no kext sources at $sources"
    echo "$kext_note"
    return 1
  fi
  if ! command -v xcrun >/dev/null 2>&1; then
    kext_note="no xcrun"
    echo "$kext_note"
    return 1
  fi
  sdk="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
  if [ -z "$sdk" ] || [ ! -d "$sdk/System/Library/Frameworks/Kernel.framework/Headers" ]; then
    kext_note="the SDK has no Kernel.framework (${sdk:-no SDK path})"
    echo "$kext_note"
    return 1
  fi
  rm -rf "$work" "$kext"
  mkdir -p "$work"
  local flags
  flags=(-arch arm64e -isysroot "$sdk" "-I$sdk/System/Library/Frameworks/Kernel.framework/Headers"
    -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT -fno-builtin -fno-common -fapple-kext -mkernel
    -fno-stack-protector -O2)
  echo "--- xcrun clang++, building the region kext (everything it says follows)"
  result=0
  said="$(xcrun clang++ "${flags[@]}" -std=c++17 -fno-rtti -fno-exceptions -c "$sources/ZoneCloakRegion.cpp" -o "$work/ZoneCloakRegion.o" 2>&1)" || result=$?
  [ -z "$said" ] || printf '%s\n' "$said"
  if [ "$result" -ne 0 ] || [ ! -s "$work/ZoneCloakRegion.o" ]; then
    kext_note="clang++ exited with $result compiling ZoneCloakRegion.cpp"
    return 1
  fi
  result=0
  said="$(xcrun clang "${flags[@]}" -c "$sources/kmod_info.c" -o "$work/kmod_info.o" 2>&1)" || result=$?
  [ -z "$said" ] || printf '%s\n' "$said"
  if [ "$result" -ne 0 ] || [ ! -s "$work/kmod_info.o" ]; then
    kext_note="clang exited with $result compiling kmod_info.c"
    return 1
  fi
  result=0
  said="$(xcrun clang++ -arch arm64e -isysroot "$sdk" -nostdlib -fapple-kext -Xlinker -kext -lkmod -lkmodc++ -lcc_kext \
    "$work/ZoneCloakRegion.o" "$work/kmod_info.o" -o "$work/ZoneCloakRegion" 2>&1)" || result=$?
  [ -z "$said" ] || printf '%s\n' "$said"
  if [ "$result" -ne 0 ] || [ ! -s "$work/ZoneCloakRegion" ]; then
    kext_note="the link exited with $result"
    return 1
  fi
  mkdir -p "$kext/Contents/MacOS"
  cp "$sources/Info.plist" "$kext/Contents/Info.plist"
  cp "$work/ZoneCloakRegion" "$kext/Contents/MacOS/ZoneCloakRegion"
  kext_note="built against $(basename "$sdk")"
}
# --- end of the region kext -----------------------------------------------------------------------

kext="$app/Contents/Library/Extensions/ZoneCloakRegion.kext"
kext_built=no
if build_region_kext kext/ZoneCloakRegion "$stage/kext" "$kext"; then
  kext_built=yes
else
  rm -rf "$kext"
fi
echo "region kext: $kext_built ($kext_note)"
if [ -n "${ZC_RESULTS:-}" ] && [ "$out" = dist/out ]; then
  # Which way the build went, as the icon's: the kext's facts never name a region.
  mkdir -p "$ZC_RESULTS/data"
  printf '%s\n' "built=$kext_built" "note=$kext_note" >"$ZC_RESULTS/data/kext-build.txt"
fi

# --- signing facts (also run by ci/tests/test_scripts.py, with a stub codesign) ---------------
# cdhash_of PATH  The code directory hash codesign reports: 40 lowercase hexadecimal digits.
cdhash_of() {
  local hash
  hash="$(codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p' | head -n 1)"
  case "$hash" in
    *[!0123456789abcdef]* | "") return 1 ;;
  esac
  [ "${#hash}" -eq 40 ] || return 1
  printf '%s\n' "$hash"
}
# hardened PATH [ENTITLEMENT...]  The code directory says "runtime" and the signature carries no
# entitlement but the ones named: a list of what is allowed, read the way the installer's root
# part reads it (r_hardened in scripts/install.sh.in says why, and a test keeps the two alike).
hardened() {
  local flags entitlements key path="$1"
  shift
  flags="$(codesign -dvvv "$path" 2>&1 | sed -n 's/^CodeDirectory .*flags=0x[0-9a-fA-F]*(\([^)]*\)).*/\1/p' | head -n 1)"
  case ",$flags," in
    *,runtime,*) ;;
    *) echo "$path: the code directory flags are ($flags), without runtime" >&2; return 1 ;;
  esac
  entitlements="$(codesign -d --entitlements - "$path" 2>&1)" || { echo "$path: its entitlements cannot be read" >&2; return 1; }
  key="$(printf '%s\n' "$entitlements" | LC_ALL=C awk -v allowed=" $* " '
    function seen(key) {
      if (extra == "" && key != "" && (index(key, " ") > 0 || index(allowed, " " key " ") == 0)) extra = key
    }
    /^Executable=/ { next }
    {
      rest = $0
      while (match(rest, /com\.apple\.[A-Za-z0-9._-]*/)) { seen(substr(rest, RSTART, RLENGTH)); rest = substr(rest, RSTART + RLENGTH) }
      rest = $0
      while (match(rest, /<key>[^<]*<\/key>/)) { seen(substr(rest, RSTART + 5, RLENGTH - 11)); rest = substr(rest, RSTART + RLENGTH) }
      if ($1 == "[Key]") { rest = $0; sub(/^[ \t]*\[Key\][ \t]*/, "", rest); seen(rest) }
    }
    END { if (extra != "") print extra }')" || { echo "$path: its entitlements cannot be read" >&2; return 1; }
  [ -z "$key" ] || { echo "$path: it carries the entitlement $key" >&2; return 1; }
}
# --- end of the signing facts ---------------------------------------------------------------

# Sign nested code first, then the app that contains it. Never --deep for signing: each piece
# gets exactly the options meant for it. The helper sits where the bundle's rules seal it as a
# resource (Contents/Library/Helpers, like Contents/Library/LaunchServices), signed by itself first.
# The region kext first: it is the innermost code, and a kext is never hardened.
if [ "$kext_built" = yes ]; then
  codesign --force --sign - --timestamp=none "$kext"
  codesign --verify --strict --verbose=2 "$kext"
fi
codesign --force --sign - --timestamp=none --options runtime --identifier dev.lumen.helper "$helper"
codesign --force --sign - --timestamp=none "$app/Contents/Helpers/ZCProbe.app"
codesign --force --sign - --timestamp=none --entitlements packaging/ZCProbe-sandbox.entitlements \
  "$app/Contents/Helpers/ZCProbeSandboxed.app"
codesign --force --sign - --timestamp=none --options runtime --entitlements packaging/ZoneCloak.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
codesign --verify --strict --verbose=2 "$helper"
hardened "$app" com.apple.security.automation.apple-events
hardened "$helper"
app_cdhash="$(cdhash_of "$app")"
helper_cdhash="$(cdhash_of "$helper")"

zip="$out/ZoneCloak-$full_version-$builder.zip"
ditto -c -k --keepParent "$app" "$zip"

python3 - "$out/build-$builder.json" "$builder" "$full_version" "$zip" "$app_cdhash" "$helper_cdhash" <<'PY'
import hashlib, json, subprocess, sys

def run(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=30).stdout.strip()
    except Exception as error:
        return "unavailable: %s" % type(error).__name__

path, builder, version, archive, app_cdhash, helper_cdhash = sys.argv[1:7]
digest = hashlib.sha256(open(archive, "rb").read()).hexdigest()
info = {
    "builder": builder,
    "version": version,
    "zip": archive.split("/")[-1],
    "sha256": digest,
    # What the installer pins: the app's main executable (in the helper's "pin") and the helper
    # (in "helper.pin", for the app). Recorded so that a run can be matched to its build.
    "cdhash": {"app": app_cdhash, "helper": helper_cdhash},
    "swift": run("swift", "--version").split("\n")[0],
    "xcode": run("xcodebuild", "-version").replace("\n", " "),
    "sdk": run("xcrun", "--show-sdk-version"),
}
json.dump(info, open(path, "w"), indent=1, sort_keys=True)
print(json.dumps(info, indent=1, sort_keys=True))
PY

# The installer carries the version, the name of this zip and its checksum, so it can only ever
# install exactly this build. The uninstaller is the same for every build.
zip_name="$(basename "$zip")"
zip_sha="$(shasum -a 256 "$zip" | cut -d' ' -f1)"
sed -e "s/@VERSION@/$full_version/g" \
    -e "s/@ZIP_NAME@/$zip_name/g" \
    -e "s/@ZIP_SHA256@/$zip_sha/g" \
    -e "s|@REPO@|${GITHUB_REPOSITORY:-}|g" scripts/install.sh.in >"$out/install.sh"
if grep -q '@[A-Z][A-Z0-9_]*@' "$out/install.sh"; then
  echo "install.sh still has a placeholder" >&2
  exit 1
fi
cp scripts/uninstall.sh "$out/uninstall.sh"
# Parsed here by the bash that will run them: /bin/bash on a Mac is bash 3.2.
/bin/bash -n "$out/install.sh"
/bin/bash -n "$out/uninstall.sh"
ls -la "$out"
