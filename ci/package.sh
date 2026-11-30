#!/usr/bin/env bash
# Assembles ZoneCloak.app from the release build, signs it ad hoc from the inside out and
# writes one zip into dist/out. Usage: ci/package.sh <builder id>
#
# The bundle is put together by hand instead of using SwiftPM resources or Xcode, so that
# its layout is exactly what gets signed and nothing else:
#   ZoneCloak.app/Contents/MacOS/zonecloak
#   ZoneCloak.app/Contents/Resources/verify.html
#   ZoneCloak.app/Contents/Resources/ZoneCloak.icns
#   ZoneCloak.app/Contents/Helpers/ZCProbe.app            the canary and experiment driver
#   ZoneCloak.app/Contents/Helpers/ZCProbeSandboxed.app   the same binary under the App Sandbox

set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

builder="${1:-local}"
full_version="$(tr -d '[:space:]' <VERSION)"
short_version="${full_version%%-*}"                 # CFBundleShortVersionString must be plain x.y.z
build_number="${GITHUB_RUN_NUMBER:-1}"

bin="$(swift build -c release --arch arm64 --show-bin-path)"
stage="dist/stage"
out="dist/out"
app="$stage/ZoneCloak.app"
rm -rf "$stage" "$out"
mkdir -p "$out" "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"

fill() { # fill TEMPLATE DESTINATION [extra sed expression]
  sed -e "s/@SHORT_VERSION@/$short_version/g" \
      -e "s/@BUILD_NUMBER@/$build_number/g" \
      -e "s/@FULL_VERSION@/$full_version/g" \
      -e "s|@REPOSITORY@|${GITHUB_REPOSITORY:-}|g" \
      ${3:+-e "$3"} "$1" >"$2"
  plutil -lint "$2"
}

cp "$bin/zonecloak" "$app/Contents/MacOS/zonecloak"
cp Resources/verify.html "$app/Contents/Resources/verify.html"
fill packaging/Info.plist.in "$app/Contents/Info.plist"

# The icon is drawn by the app's own code (no picture is kept in the repository) and put
# together by the system's tool.
icons="$stage/icons"
"$bin/zonecloak" make-icon --out "$icons"
iconutil -c icns "$icons/ZoneCloak.iconset" -o "$app/Contents/Resources/ZoneCloak.icns"
test -s "$app/Contents/Resources/ZoneCloak.icns"
if [ -n "${ZC_RESULTS:-}" ] && [ -d "$ZC_RESULTS/shots" ]; then
  # For a look at what was drawn, at the sizes it was drawn in.
  mkdir -p "$ZC_RESULTS/shots/icon"
  for picture in icon_16x16.png icon_32x32.png icon_128x128.png icon_512x512.png; do
    cp "$icons/ZoneCloak.iconset/$picture" "$ZC_RESULTS/shots/icon/$picture"
  done
  cp "$icons"/preview/*.png "$ZC_RESULTS/shots/icon/" 2>/dev/null || true
fi

make_probe() { # make_probe NAME BUNDLE_ID
  local probe="$app/Contents/Helpers/$1.app"
  mkdir -p "$probe/Contents/MacOS"
  cp "$bin/zcprobe" "$probe/Contents/MacOS/zcprobe"
  fill packaging/ZCProbe-Info.plist.in "$probe/Contents/Info.plist" "s/@PROBE_BUNDLE_ID@/$2/g"
}
make_probe ZCProbe app.zonecloak.ZCProbe
make_probe ZCProbeSandboxed app.zonecloak.ZCProbeSandboxed

# Sign nested code first, then the app that contains it. Never --deep for signing:
# each piece gets exactly the options meant for it.
codesign --force --sign - --timestamp=none "$app/Contents/Helpers/ZCProbe.app"
codesign --force --sign - --timestamp=none --entitlements packaging/ZCProbe-sandbox.entitlements \
  "$app/Contents/Helpers/ZCProbeSandboxed.app"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"

zip="$out/ZoneCloak-$full_version-$builder.zip"
ditto -c -k --keepParent "$app" "$zip"

python3 - "$out/build-$builder.json" "$builder" "$full_version" "$zip" <<'PY'
import hashlib, json, subprocess, sys

def run(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=30).stdout.strip()
    except Exception as error:
        return "unavailable: %s" % type(error).__name__

path, builder, version, archive = sys.argv[1:5]
digest = hashlib.sha256(open(archive, "rb").read()).hexdigest()
info = {
    "builder": builder,
    "version": version,
    "zip": archive.split("/")[-1],
    "sha256": digest,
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
