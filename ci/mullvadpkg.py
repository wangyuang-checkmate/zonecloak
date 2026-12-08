#!/usr/bin/env python3
"""Where Mullvad's own macOS installer is: the address of a release's .pkg on the project's GitHub
releases, as ci/spike/u1.sh (U2) found it, for ci/z3mullvad.sh.

  mullvadpkg.py direct --version V
      The address the project's releases have used for the installer of every Mac (printed; the
      shell tries it first, without asking GitHub's API).
  mullvadpkg.py pick --releases FILE [--version V] [--listing FILE]
      From GitHub's list of releases (the API's JSON in FILE): the installer of release V, or of the
      newest stable release with a Mac installer when no V is given. The installer for every Mac
      first, then one for Apple silicon. Only an address on the project's own releases is printed.
      --listing records which releases had which .pkg (for a run that found none).

Exit status 0 with an address printed, 1 when there is none, 2 on usage errors. The installer's
signature (Developer ID Installer: Mullvad VPN AB) is the caller's to check before it is run."""

import json
import re
import sys

BASE = "https://github.com/mullvad/mullvadvpn-app/releases/download/"
VERSION = re.compile(r"^[0-9]{4}\.[0-9]{1,2}$")


def direct(version):
    return "%s%s/MullvadVPN-%s.pkg" % (BASE, version, version)


def pick(releases, version=None, listing=None):
    releases = [r for r in releases if isinstance(r, dict) and not r.get("prerelease") and not r.get("draft")]
    assets = []
    lines = []
    for release in releases:
        named = [(a.get("name", ""), a.get("browser_download_url", "")) for a in release.get("assets", []) if isinstance(a, dict)]
        lines.append("%s: %s" % (release.get("tag_name"), " ".join(name for name, _ in named if name.endswith(".pkg")) or "no .pkg"))
        if assets:
            continue
        if version is not None and release.get("tag_name") != version:
            continue
        if any(name.endswith(".pkg") for name, _ in named):
            assets = named
    if listing:
        with open(listing, "w", encoding="utf-8") as handle:
            handle.write("\n".join(lines) + "\n")
    for pattern in (r"MullvadVPN-[0-9.]+\.pkg", r"MullvadVPN-[0-9.]+[_-](arm64|aarch64|universal)\.pkg"):
        for name, address in assets:
            if re.fullmatch(pattern, name) and address.startswith(BASE):
                return address
    return None


def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    options = {}
    rest = argv[2:]
    for index in range(0, len(rest) - 1, 2):
        if rest[index].startswith("--"):
            options[rest[index][2:]] = rest[index + 1]
    version = options.get("version")
    if version is not None and not VERSION.match(version):
        print("not a Mullvad version: %s" % version, file=sys.stderr)
        return 2
    if argv[1] == "direct" and version:
        print(direct(version))
        return 0
    if argv[1] == "pick" and "releases" in options:
        try:
            releases = json.load(open(options["releases"], encoding="utf-8"))
        except (OSError, ValueError) as error:
            print("the list of releases is unreadable: %s" % type(error).__name__, file=sys.stderr)
            return 1
        address = pick(releases if isinstance(releases, list) else [], version, options.get("listing"))
        if not address:
            return 1
        print(address)
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
