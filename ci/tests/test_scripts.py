#!/usr/bin/env python3
"""Runs scripts/install.sh.in and scripts/uninstall.sh on a fake Mac: a throw-away directory with
stub commands (ci/tests/fixtures/fakemac), a fake /Applications, a fake home, and a fake
ZoneCloak.app whose command line records its calls and answers as each test asks.
Run with: python3 ci/tests/test_scripts.py

ZC_TEST_BASH names the bash that runs the scripts (default /bin/bash, which is bash 3.2 on a Mac).
ZC_TEST_LOCALE names the locale they run in (default en_US.UTF-8 on a Mac, as in its terminal;
none elsewhere). bash 3.2 behaves differently in the two, so a Mac runs the suite in both."""

import collections
import hashlib
import json
import base64
import os
import plistlib
import re
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))
TEMPLATE = os.path.join(ROOT, "scripts", "install.sh.in")
UNINSTALL = os.path.join(ROOT, "scripts", "uninstall.sh")
PACKAGE = os.path.join(ROOT, "ci", "package.sh")
FAKE_MAC = os.path.join(HERE, "fixtures", "fakemac")
# The agent's job file as the app writes it when it puts the job back (AgentJobFile.render, 0.4.2):
# the Swift tests hold the app's rendering against the same files.
JOB_FIXTURES = os.path.join(ROOT, "Tests", "ZCCoreTests", "Fixtures")
BASH = os.environ.get("ZC_TEST_BASH", "/bin/bash")

BUNDLE_ID = "app.zonecloak.ZoneCloak"
HELPER = "dev.lumen.helper"
AGENT = "dev.lumen.agent"
RIGHT = "dev.lumen.helper.manage"
UPDATE_JOB = "dev.lumen.helper.update"
OLD = "0.0.9"
NEW = "0.1.0"
REPO = "example/zonecloak"
ZIP_NAME = "ZoneCloak-%s-test.zip" % NEW
URL = "https://github.com/%s/releases/download/v%s/%s" % (REPO, NEW, ZIP_NAME)
SYSTEM_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"

INFO_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
\t<key>CFBundleIdentifier</key>
\t<string>{identifier}</string>
\t<key>ZCVersion</key>
\t<string>{version}</string>
</dict>
</plist>
"""

# In front of the fake machine's pgrep, see FakeMac.add_foreign_process.
FOREIGN_PROCESS = """#!/bin/bash
if [ -f "$ZC_FAKE/foreign" ]; then
  printf 'pgrep %s\\n' "$*" >>"$ZC_FAKE/calls.log"
  if [ -n "${FAKE_FOREIGN_BLOCKS:-}" ]; then
    : >"$ZC_FAKE/looked"
    while [ ! -e "$ZC_FAKE/release" ]; do /bin/sleep 0.05; done
  fi
  echo 777
  exit 0
fi
exec "$(dirname "$0")/pgrep.one-process" "$@"
"""

Run = collections.namedtuple("Run", "code out err")


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def sha256_of(path):
    with open(path, "rb") as handle:
        return hashlib.sha256(handle.read()).hexdigest()


def code_hash(path):
    """What the codesign stub reports as the code hash of a file, or of a bundle's executable."""
    if os.path.isdir(path):
        path = os.path.join(path, "Contents", "MacOS", "zonecloak")
    with open(path, "rb") as handle:
        return hashlib.sha1(handle.read()).hexdigest()


def plist_of(path):
    with open(path, "rb") as handle:
        return plistlib.load(handle)


def mode_of(path):
    return stat.S_IMODE(os.lstat(path).st_mode)


def snapshot(top):
    """Everything below a directory: kind, permissions and content of each entry."""
    seen = {}
    for folder, folders, files in os.walk(top):
        for name in folders + files:
            path = os.path.join(folder, name)
            info = os.lstat(path)
            if stat.S_ISLNK(info.st_mode):
                entry = ("link", os.readlink(path))
            elif stat.S_ISDIR(info.st_mode):
                entry = ("directory", stat.S_IMODE(info.st_mode))
            else:
                entry = ("file", stat.S_IMODE(info.st_mode), sha256_of(path))
            seen[os.path.relpath(path, top)] = entry
    return seen


def shell_quoted(text):
    """A path the way the scripts print it inside a command line (bash's printf %q)."""
    return subprocess.run([BASH, "-c", 'printf %q "$1"', "-", text], capture_output=True, text=True).stdout


def version_of(app):
    """The version a fake bundle says it is."""
    return re.search(r"<key>ZCVersion</key>\s*<string>(.*?)</string>", read(os.path.join(app, "Contents", "Info.plist"))).group(1)


def read_only_directories_stop_this_user():
    """False for root, who writes where the permissions say nobody may."""
    probe = tempfile.mkdtemp(prefix="zc-probe-")
    try:
        os.chmod(probe, 0o555)
        try:
            os.mkdir(os.path.join(probe, "x"))
        except OSError:
            return True
        return False
    finally:
        os.chmod(probe, 0o755)
        shutil.rmtree(probe)


def code_lines(path):
    """The lines of a shell script that are not comments, with their numbers."""
    with open(path, encoding="utf-8") as handle:
        return [(number, line.rstrip("\n")) for number, line in enumerate(handle, 1) if not line.lstrip().startswith("#")]


def make_update_root(destination, template=TEMPLATE):
    """The lines of ci/package.sh that cut root's part out of the installer's template for the
    app's Contents/Resources/update-root.sh, run as they are. The rest of package.sh needs a Mac."""
    package = read(PACKAGE)
    start = package.index("# --- the updater's root part")
    end = package.index("# --- end of the updater's root part", start)
    script = "set -euo pipefail\n" + package[start:end] + '\nmake_update_root "$1" "$2"\n'
    return subprocess.run([BASH, "-c", script, "bash", template, destination], capture_output=True, text=True, timeout=60)


_UPDATE_ROOT = []


def update_root_text():
    """What package.sh puts into every app as update-root.sh (made once for the whole run)."""
    if not _UPDATE_ROOT:
        work = tempfile.mkdtemp(prefix="zc-update-root-")
        try:
            done = make_update_root(os.path.join(work, "update-root.sh"))
            assert done.returncode == 0, done.stderr
            _UPDATE_ROOT.append(read(os.path.join(work, "update-root.sh")))
        finally:
            shutil.rmtree(work)
    return _UPDATE_ROOT[0]


class FakeMac:
    """One throw-away machine.

    root/                   stands for /: bin/ (the stubs), usr/libexec/PlistBuddy, Applications/,
                            Library/{LaunchDaemons,Application Support}, private/var/tmp
    home/                   the home directory, with a profile for each shell
    fake/                   what the stubs record (calls.log) and read (served/, running, defaults/,
                            launchctl/, launchd/ for the jobs, authdb/ for the authorization rights)
    tmp/                    TMPDIR

    Nobody is root here: the test directory's sudo runs what it is given as the same user, and
    chown only records what it was asked.
    """

    def __init__(self):
        self.base = os.path.realpath(tempfile.mkdtemp(prefix="zc-scripts-"))
        self.root = os.path.join(self.base, "root")
        self.home = os.path.join(self.base, "home")
        self.fake = os.path.join(self.base, "fake")
        self.tmp = os.path.join(self.base, "tmp")
        self.applications = os.path.join(self.root, "Applications")
        self.home_applications = os.path.join(self.home, "Applications")
        self.state_dir = os.path.join(self.home, "Library", "Application Support", "ZoneCloak")
        self.user_cache = os.path.join(self.base, "folders", "C")
        self.user_temp = os.path.join(self.base, "folders", "T")
        shutil.copytree(os.path.join(FAKE_MAC, "bin"), os.path.join(self.root, "bin"))
        os.makedirs(os.path.join(self.root, "usr", "libexec"))
        shutil.copy(os.path.join(FAKE_MAC, "libexec", "PlistBuddy"), os.path.join(self.root, "usr", "libexec", "PlistBuddy"))
        for folder, _, names in os.walk(self.root):
            for name in names:
                os.chmod(os.path.join(folder, name), 0o755)
        write(os.path.join(self.root, ".zonecloak-test-root"), "")
        self.library = os.path.join(self.root, "Library")
        self.helper = os.path.join(self.library, "PrivilegedHelperTools", HELPER)
        self.daemon_plist = os.path.join(self.library, "LaunchDaemons", HELPER + ".plist")
        self.helper_data = os.path.join(self.library, "Application Support", HELPER)
        self.helper_pub = os.path.join(self.library, "Application Support", HELPER + ".pub")
        self.agent_plist = os.path.join(self.home, "Library", "LaunchAgents", AGENT + ".plist")
        self.root_tmp = os.path.join(self.root, "private", "var", "tmp")
        for directory in (self.applications, os.path.join(self.fake, "served"), self.tmp, self.user_cache, self.user_temp,
                          os.path.join(self.home, "Library", "Application Support"), os.path.join(self.library, "LaunchDaemons"),
                          os.path.join(self.library, "Application Support"), self.root_tmp):
            os.makedirs(directory)
        for profile in (".zshrc", ".bash_profile", ".profile"):
            write(os.path.join(self.home, profile), "export PATH=/usr/bin:/bin\n")
        # PATH is useless on purpose: the scripts have to find everything by themselves.
        self.env = {"HOME": self.home, "ZC_TEST_ROOT": self.root, "ZC_FAKE": self.fake,
                    "TMPDIR": self.tmp, "PATH": "/nonexistent",
                    "FAKE_USER_CACHE_DIR": self.user_cache, "FAKE_USER_TEMP_DIR": self.user_temp}
        # bash 3.2 reads a variable's name byte by byte and asks the C library whether a byte is
        # a letter; the answer for bytes above 127 depends on the locale.
        locale = os.environ.get("ZC_TEST_LOCALE", "en_US.UTF-8" if sys.platform == "darwin" else "")
        if locale:
            self.env["LC_ALL"] = locale

    def destroy(self):
        for folder, folders, _ in os.walk(self.base):
            for name in folders:
                path = os.path.join(folder, name)
                if not os.path.islink(path):
                    os.chmod(path, 0o755)
        shutil.rmtree(self.base)

    # -- building things -----------------------------------------------------------------------

    def make_app(self, directory, version, identifier=BUNDLE_ID, with_helper=True):
        """A bundle as the build makes it. A 0.3 build carries the system helper; WITH_HELPER=False
        makes one of the versions before it."""
        app = os.path.join(directory, "ZoneCloak.app")
        write(os.path.join(app, "Contents", "Info.plist"), INFO_PLIST.format(identifier=identifier, version=version))
        write(os.path.join(app, "Contents", "Resources", "verify.html"), "<!doctype html>\n")
        write(os.path.join(app, "Contents", "_CodeSignature", "CodeResources"), "sealed\n")
        cli = os.path.join(app, "Contents", "MacOS", "zonecloak")
        os.makedirs(os.path.dirname(cli))
        shutil.copy(os.path.join(FAKE_MAC, "app", "zonecloak"), cli)
        os.chmod(cli, 0o755)
        if with_helper:
            helper = os.path.join(app, "Contents", "Library", "Helpers", HELPER)
            write(helper, read(os.path.join(FAKE_MAC, "app", HELPER)).replace("@VERSION@", version))
            os.chmod(helper, 0o755)
            # What an update runs as root, made the way ci/package.sh makes it.
            script = os.path.join(app, "Contents", "Resources", "update-root.sh")
            write(script, update_root_text())
            os.chmod(script, 0o755)
        return app

    def make_release(self, version=NEW, identifier=BUNDLE_ID, name=ZIP_NAME, with_app=True, with_helper=True):
        """Puts the archive of a build where the curl stub serves it. Returns its path and SHA-256."""
        build = tempfile.mkdtemp(prefix="build-", dir=self.base)
        if with_app:
            self.make_app(build, version, identifier, with_helper=with_helper)
        else:
            write(os.path.join(build, "README"), "no app in here\n")
        archive = os.path.join(self.fake, "served", name)
        with tarfile.open(archive, "w") as tar:
            for entry in sorted(os.listdir(build)):
                tar.add(os.path.join(build, entry), arcname=entry)
        shutil.rmtree(build)
        return archive, sha256_of(archive)

    def make_installer(self, sha, version=NEW, name=ZIP_NAME, repo=REPO, file_name="install.sh"):
        """The template filled in the way ci/package.sh does it."""
        text = read(TEMPLATE)
        for placeholder, value in (("@VERSION@", version), ("@ZIP_NAME@", name), ("@ZIP_SHA256@", sha), ("@REPO@", repo)):
            text = text.replace(placeholder, value)
        path = os.path.join(self.base, file_name)
        write(path, text)
        return path

    def make_state(self, directory=None):
        """A state directory as the app leaves it."""
        directory = directory or self.state_dir
        for name in ("inbox", "outbox", "canary", "logs"):
            os.makedirs(os.path.join(directory, name))
        for name in ("config.json", "state.json", "manifest.json"):
            write(os.path.join(directory, name), "{}\n")
        write(os.path.join(directory, "state.lock"), "app 4242\n")
        return directory

    def record(self, *targets, login_item=False, compact=False, session=None, plain_slashes=False):
        """The app's own record of what it wrote outside its files (manifest.json), laid out as the
        app writes it: keys sorted, one per line. TARGETS are (domain, key) pairs; SESSION maps the
        names of variables in the login session to the values the tool put there. The app writes
        a slash with a backslash before it; PLAIN_SLASHES writes it bare, which is as valid."""
        entries = [{"ours": {"string": {"_0": "x"}}, "target": {"preference": {"domain": domain, "key": key}},
                    "writtenAt": 1795000000} for domain, key in targets]
        if login_item:
            entries.append({"ours": {"bool": {"_0": True}}, "target": {"loginItem": {}}, "writtenAt": 1795000000})
        for name, value in sorted((session or {}).items()):
            entries.append({"ours": {"string": {"_0": value}}, "target": {"sessionEnv": {"name": name}}, "writtenAt": 1795000000})
        layout = {"separators": (",", ":")} if compact else {"indent": 2, "separators": (",", " : ")}
        text = json.dumps({"entries": entries}, sort_keys=True, **layout) + "\n"
        if not plain_slashes:
            text = text.replace("/", "\\/")
        write(os.path.join(self.state_dir, "manifest.json"), text)

    def set_default(self, domain, key, kind, value):
        write(os.path.join(self.fake, "defaults", domain, key), "%s\n%s\n" % (kind, value))

    def has_default(self, domain, key):
        return os.path.exists(os.path.join(self.fake, "defaults", domain, key))

    def set_session_variable(self, name, value):
        write(os.path.join(self.fake, "launchctl", name), value + "\n")

    def has_session_variable(self, name):
        return os.path.exists(os.path.join(self.fake, "launchctl", name))

    def set_running(self, app):
        write(os.path.join(self.fake, "running"), app + "\n")

    def set_spotlight(self, *paths):
        """What a search for the tool's bundle identifier finds on this machine."""
        write(os.path.join(self.fake, "mdfind"), "".join(path + "\n" for path in paths))

    def add_foreign_process(self, blocks=False):
        """One more process from the installed bundle that this user's "quit" cannot reach: a
        command of the tool in another window, or another person's instance. The process list
        keeps showing it. With `blocks`, a look at the list hangs until $ZC_FAKE/release exists
        (and leaves $ZC_FAKE/looked), so that a test can catch the script in that wait."""
        stub = os.path.join(self.root, "bin", "pgrep")
        os.rename(stub, stub + ".one-process")
        write(stub, FOREIGN_PROCESS)
        os.chmod(stub, 0o755)
        write(os.path.join(self.fake, "foreign"), "")
        if blocks:
            self.env["FAKE_FOREIGN_BLOCKS"] = "1"

    def running(self):
        path = os.path.join(self.fake, "running")
        return read(path).strip() if os.path.exists(path) else None

    def job(self, domain, label):
        """The plist launchd has a job from, or None when it has no such job."""
        path = os.path.join(self.fake, "launchd", domain, label)
        return read(path).strip() if os.path.exists(path) else None

    def override(self, domain, label):
        """What launchd's override database says of a job ("enabled" or "disabled"), or None when
        it says nothing. DOMAIN is "system" or "gui"."""
        path = os.path.join(self.fake, "launchd", "overrides", domain, label)
        return read(path).strip() if os.path.exists(path) else None

    def set_override(self, domain, label, value):
        """An override as "launchctl disable" (or "enable") leaves it."""
        write(os.path.join(self.fake, "launchd", "overrides", domain, label), value + "\n")

    def right(self):
        """The authorization right as the database keeps it, or None."""
        path = os.path.join(self.fake, "authdb", RIGHT)
        return read(path) if os.path.exists(path) else None

    def protected(self):
        """What the helper was last told to protect, or None."""
        path = os.path.join(self.fake, "helper-protected")
        return read(path).splitlines() if os.path.exists(path) else None

    def system_parts(self):
        """Everything of the helper that is on disk, below the fake /Library."""
        found = []
        for folder in ("PrivilegedHelperTools", "LaunchDaemons", "Application Support"):
            top = os.path.join(self.library, folder)
            if os.path.isdir(top):
                found += [os.path.join(folder, name) for name in sorted(os.listdir(top))]
        return found

    def install_current(self, version):
        """A 0.3 installation of VERSION, made by its own installer: what an update starts from."""
        _, sha = self.make_release(version=version, name="ZoneCloak-%s-test.zip" % version)
        installer = self.make_installer(sha, version=version, name="ZoneCloak-%s-test.zip" % version, file_name="install-%s.sh" % version)
        run = self.run(installer, piped=True)
        assert run.code == 0, run.err
        os.remove(installer)
        os.remove(os.path.join(self.fake, "calls.log"))
        return os.path.join(self.applications, "ZoneCloak.app")

    def stage_update(self, version=NEW):
        """What the system helper has done by the time it starts an update: the archive it checked
        is in a directory of its own (below its data, root's alone), unpacked next to it, and the
        marker of a running update is written. Returns the new build's update-root.sh in there,
        the archive and its SHA-256."""
        archive, sha = self.make_release(version=version, name="ZoneCloak-%s-test.zip" % version)
        stage = os.path.join(self.helper_data, "update")
        os.makedirs(os.path.join(stage, "unpacked"))
        payload = os.path.join(stage, "payload.zip")
        shutil.copy(archive, payload)
        subprocess.run(["tar", "-xf", payload, "-C", os.path.join(stage, "unpacked")], check=True)
        write(os.path.join(self.helper_data, "update.marker"), "%s %s\n" % (version, sha))
        return os.path.join(stage, "unpacked", "ZoneCloak.app", "Contents", "Resources", "update-root.sh"), payload, sha

    def start_update(self, script, *arguments, job=True, **changes):
        """Starts update-root.sh the way launchd does for the helper: with /bin/bash, as a process
        of its own that has nothing of a person's environment, and (JOB) as the job
        system/dev.lumen.helper.update, whose process the launchctl stub ends when the job is
        taken out of launchd. Returns the process."""
        env = {"HOME": self.home, "ZC_FAKE": self.fake, "PATH": "/nonexistent"}
        if "LC_ALL" in self.env:
            env["LC_ALL"] = self.env["LC_ALL"]
        env.update(changes)
        if job:
            write(os.path.join(self.fake, "launchd", "system", UPDATE_JOB), os.path.join(self.helper_data, "update", "job.plist") + "\n")
        os.makedirs(self.fake, exist_ok=True)
        wrapper = 'echo $$ >"$ZC_FAKE/update-job.pid"; exec "$0" "$@"' if job else 'exec "$0" "$@"'
        return subprocess.Popen([BASH, "-c", wrapper, BASH, script] + list(arguments), stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, start_new_session=True)

    def run_update(self, script, *arguments, job=True, **changes):
        process = self.start_update(script, *arguments, job=job, **changes)
        out, err = process.communicate(timeout=120)
        return Run(process.returncode, out.decode("utf-8"), err.decode("utf-8"))

    # -- running and looking -------------------------------------------------------------------

    def environment(self, changes):
        # Variables are only ever added or replaced. Taking HOME away would make bash look the
        # real one up, and a script under test must never get to see that.
        env = dict(self.env)
        env.update(changes)
        return env

    def run(self, script, *arguments, piped=False, cwd=None, **changes):
        env = self.environment(changes)
        if piped:  # the way "curl ... | bash" runs it
            with open(script, "rb") as handle:
                done = subprocess.run([BASH, "-s", "--"] + list(arguments), stdin=handle,
                                      capture_output=True, env=env, cwd=cwd, timeout=120)
        else:
            done = subprocess.run([BASH, script] + list(arguments), stdin=subprocess.DEVNULL,
                                  capture_output=True, env=env, cwd=cwd, timeout=120)
        return Run(done.returncode, done.stdout.decode("utf-8"), done.stderr.decode("utf-8"))

    def calls(self, prefix=""):
        """What the stubs were asked to do, in order."""
        path = os.path.join(self.fake, "calls.log")
        if not os.path.exists(path):
            return []
        return [line for line in read(path).splitlines() if line.startswith(prefix)]


class ScriptTestCase(unittest.TestCase):
    def setUp(self):
        self.mac = FakeMac()
        self.addCleanup(self.mac.destroy)

    def index_of(self, calls, prefix):
        """Position of the first recorded call that starts with `prefix`."""
        for position, call in enumerate(calls):
            if call.startswith(prefix):
                return position
        self.fail("no call starting with %r in:\n%s" % (prefix, "\n".join(calls)))


class InstallTestCase(ScriptTestCase):
    def setUp(self):
        super().setUp()
        self.archive, self.sha = self.mac.make_release()
        self.installer = self.mac.make_installer(self.sha)
        self.app = os.path.join(self.mac.applications, "ZoneCloak.app")

    def install(self, *arguments, **changes):
        changes.setdefault("piped", True)
        run = self.mac.run(self.installer, *arguments, **changes)
        self.assertNotIn("\x1b", run.out + run.err, "colour codes although nothing is a terminal")
        self.assertEqual(os.listdir(self.mac.tmp), [], "the temporary directory was not removed")
        self.assertEqual(os.listdir(self.mac.root_tmp), [], "root's temporary directory was not removed")
        return run

    def assertNoSystemPart(self):
        """Nothing of the helper anywhere: no file, no job, no right, no override in launchd."""
        self.assertEqual(self.mac.system_parts(), [], "the system helper was left (in part)")
        self.assertIsNone(self.mac.job("system", HELPER))
        self.assertIsNone(self.mac.right())
        self.assertIsNone(self.mac.override("system", HELPER))

    def assertNothingInstalled(self):
        self.assertEqual(os.listdir(self.mac.applications), [])
        self.assertFalse(os.path.exists(self.mac.home_applications))
        self.assertEqual(self.mac.calls("open "), [])
        self.assertNoSystemPart()
        self.assertFalse(os.path.lexists(self.mac.agent_plist))
        self.assertIsNone(self.mac.job("gui", AGENT))
        self.assertIsNone(self.mac.override("gui", AGENT))

    def first_change(self, calls):
        """Position of the first recorded call that changes anything outside a temporary directory."""
        for position, call in enumerate(calls):
            if call.startswith(("chown root:wheel " + self.mac.library, "chown -R ", "security authorizationdb write",
                                "launchctl bootstrap", "launchctl bootout", "mv " + self.mac.library, "mv " + self.app)):
                return position
            if call.startswith("mv ") and " -> " + self.mac.root + "/" in call and "/private/var/tmp/" not in call.split(" -> ")[1]:
                return position
        self.fail("nothing was changed:\n" + "\n".join(calls))


# ---------------------------------------------------------------------------------------------
# install.sh: a Mac without ZoneCloak
# ---------------------------------------------------------------------------------------------

class FreshInstallTests(InstallTestCase):
    def test_fresh_install_puts_every_part_in_place(self):
        home_before = snapshot(self.mac.home)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        # The app: in /Applications, given to root.
        self.assertEqual(os.listdir(self.mac.applications), ["ZoneCloak.app"])
        self.assertEqual(version_of(self.app), NEW)
        self.assertEqual(len(self.mac.calls("chown -R ")), 1)
        self.assertEqual(len(self.mac.calls("chown -R root:wheel %s.new-" % self.app)), 1)
        # The helper: its program, its launchd job, its data and the code hashes it pins.
        staged_helper = os.path.join(self.app, "Contents", "Library", "Helpers", HELPER)
        self.assertEqual(read(self.mac.helper), read(staged_helper))
        self.assertEqual(mode_of(self.mac.helper), 0o755)
        self.assertEqual(mode_of(self.mac.daemon_plist), 0o644)
        self.assertEqual(mode_of(self.mac.helper_data), 0o700)
        self.assertEqual(mode_of(os.path.join(self.mac.helper_data, "log")), 0o700)
        self.assertEqual(mode_of(self.mac.helper_pub), 0o755)
        self.assertEqual(read(os.path.join(self.mac.helper_data, "pin")), code_hash(self.app) + "\n")
        self.assertEqual(mode_of(os.path.join(self.mac.helper_data, "pin")), 0o600)
        self.assertEqual(read(os.path.join(self.mac.helper_data, "owner")), "501\n")
        self.assertEqual(mode_of(os.path.join(self.mac.helper_data, "owner")), 0o600)
        self.assertEqual(read(os.path.join(self.mac.helper_pub, "helper.pin")), code_hash(staged_helper) + "\n")
        self.assertEqual(mode_of(os.path.join(self.mac.helper_pub, "helper.pin")), 0o644)
        self.assertEqual(sorted(self.mac.system_parts()), sorted([
            os.path.join("PrivilegedHelperTools", HELPER), os.path.join("LaunchDaemons", HELPER + ".plist"),
            os.path.join("Application Support", HELPER), os.path.join("Application Support", HELPER + ".pub")]))
        self.assertEqual(sorted(os.listdir(self.mac.helper_data)), ["log", "owner", "pin"])
        self.assertEqual(os.listdir(self.mac.helper_pub), ["helper.pin"])
        # Each of them was given to root before it was put in place.
        chowned = self.mac.calls("chown root:wheel ")
        for prefix in (os.path.join(self.mac.library, "PrivilegedHelperTools", "." + HELPER + ".new-"),
                       os.path.join(self.mac.library, "LaunchDaemons", "." + HELPER + ".plist.new-"),
                       os.path.join(self.mac.helper_data, ".pin.new-"), os.path.join(self.mac.helper_data, ".owner.new-"),
                       os.path.join(self.mac.helper_pub, ".helper.pin.new-")):
            self.assertEqual(len([call for call in chowned if call.startswith("chown root:wheel " + prefix)]), 1, prefix)
        for directory in (self.mac.helper_data, os.path.join(self.mac.helper_data, "log"), self.mac.helper_pub):
            self.assertIn("chown root:wheel " + directory, chowned)
        job = plist_of(self.mac.daemon_plist)
        self.assertEqual(job, {"Label": HELPER, "ProgramArguments": [self.mac.helper], "MachServices": {HELPER: True},
                               "RunAtLoad": True, "KeepAlive": True, "ProcessType": "Interactive"})
        self.assertEqual(self.mac.job("system", HELPER), self.mac.daemon_plist)
        # The right: an administrator, every time, kept nowhere.
        right = plistlib.loads(self.mac.right().encode())
        self.assertEqual(right["class"], "user")
        self.assertEqual(right["group"], "admin")
        self.assertEqual(right["timeout"], 0)
        self.assertIs(right["shared"], False)
        self.assertIs(right["allow-root"], False)
        self.assertNotIn("rule", right, "a rule that delegates to authenticate-admin would be shared")
        self.assertNotIn("ZoneCloak", self.mac.right(), "the right's text names no product")
        # The agent: this person's, run by launchd at every login and kept running.
        agent = plist_of(self.mac.agent_plist)
        self.assertEqual(agent, {"Label": AGENT, "ProgramArguments": [os.path.join(self.app, "Contents", "MacOS", "zonecloak")],
                                 "EnvironmentVariables": {"ZC_STARTED_BY": "launchd"}, "RunAtLoad": True, "KeepAlive": True,
                                 "LimitLoadToSessionType": "Aqua", "ProcessType": "Interactive"})
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        self.assertEqual(self.mac.running(), self.app)
        # Exactly the zip of this version was downloaded, and nothing else.
        downloads = self.mac.calls("curl ")
        self.assertEqual(len(downloads), 1)
        self.assertTrue(downloads[0].endswith(" " + URL), downloads[0])
        self.assertRegex(downloads[0], r" -o %s/zonecloak-install\.\w+/%s " % (re.escape(self.mac.tmp), re.escape(ZIP_NAME)))
        calls = self.mac.calls()
        # Every check, as this person and again as root on root's own copy, came before the first change.
        change = self.first_change(calls)
        stage = r"%s/zonecloak-install\.\w+/unpacked/ZoneCloak\.app" % re.escape(self.mac.root_tmp)
        for wanted in (r"codesign --verify --deep --strict %s/zonecloak-install\.\w+/unpacked/ZoneCloak\.app$" % re.escape(self.mac.tmp),
                       r"zonecloak %s version$" % re.escape(NEW), r"sudo \S+ -c <script> zonecloak-root ",
                       r"codesign --verify --strict --deep %s$" % stage,
                       r"codesign --verify --strict %s/Contents/Library/Helpers/%s$" % (stage, re.escape(HELPER)),
                       r"codesign -dvvv %s$" % stage, r"codesign -d --entitlements - %s$" % stage,
                       r"codesign -dvvv %s/Contents/Library/Helpers/%s$" % (stage, re.escape(HELPER)),
                       r"codesign -d --entitlements - %s/Contents/Library/Helpers/%s$" % (stage, re.escape(HELPER))):
            found = [position for position, call in enumerate(calls) if re.match(wanted, call)]
            self.assertTrue(found, wanted)
            self.assertLess(found[0], change, wanted)
        # Root runs the system's bash through the system's sudo, once, and gives it what it needs as
        # arguments: the download, its checksum, the version, the person, and what was installed
        # before (nothing here), which chooses the words of one message.
        sudo = self.mac.calls("sudo ")
        self.assertEqual(len(sudo), 1)
        self.assertRegex(sudo[0], r"^sudo \S*bash -c <script> zonecloak-root ")
        self.assertTrue(sudo[0].endswith(" zonecloak-root %s %s %s 501 %s none" % (
            downloads[0].split(" -o ")[1].split(" ")[0], self.sha, NEW, self.mac.root)), sudo[0])
        # The helper answered before the agent was started; the agent answered before the window was asked for.
        self.assertLess(self.index_of(calls, "helper %s admin status --json" % NEW), self.index_of(calls, "launchctl bootstrap gui/501 "))
        self.assertLess(self.index_of(calls, "launchctl bootstrap gui/501 "), self.index_of(calls, "zonecloak %s status" % NEW))
        self.assertEqual([call for call in calls if call.endswith(" show")], ["zonecloak %s show" % NEW])
        self.assertLess(self.index_of(calls, "zonecloak %s status" % NEW), self.index_of(calls, "zonecloak %s show" % NEW))
        # launchd starts the app: the installer never opens it.
        self.assertEqual(self.mac.calls("open "), [])
        # In the home directory there is the agent's job and nothing else.
        after = snapshot(self.mac.home)
        added = sorted(set(after) - set(home_before))
        self.assertEqual(added, ["Library/LaunchAgents", "Library/LaunchAgents/%s.plist" % AGENT])
        self.assertEqual({name: entry for name, entry in after.items() if name in home_before}, home_before)
        # What is on the screen now, how to get back to it, and where the command line is.
        self.assertIn("Installed ZoneCloak %s: %s" % (NEW, self.app), run.out)
        self.assertIn("已安装 ZoneCloak %s" % NEW, run.out)
        self.assertIn("The ZoneCloak window is open.", run.out)
        self.assertIn("open it from the Applications folder (or find it with Spotlight)", run.out)
        self.assertLess(run.out.index("Installed ZoneCloak"), run.out.index("Opening its window"))
        self.assertIn("  " + os.path.join(self.app, "Contents", "MacOS", "zonecloak") + "\n", run.out)
        self.assertIn("PATH was not changed", run.out)
        # What the part that needs an administrator does is said before sudo asks for the password.
        self.assertLess(run.out.index("The part that needs an administrator"), run.out.index("Checking the download again"))
        for said in ("install the system helper: " + self.mac.helper, "the authorization right dev.lumen.helper.manage",
                     "put the app into /Applications, owned by root: " + self.app):
            self.assertIn(said, run.out)

    def test_pin_is_the_code_hash_root_computes_on_its_own_copy(self):
        # A copy planted at the app's place before the installation (same identifier, other code)
        # is treated as an old copy: moved aside and removed. It is never what the helper pins.
        planted = self.mac.make_app(self.mac.applications, "6.6.6", with_helper=False)
        with open(os.path.join(planted, "Contents", "MacOS", "zonecloak"), "a", encoding="utf-8") as handle:
            handle.write("# planted\n")
        planted_hash = code_hash(planted)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        pin = read(os.path.join(self.mac.helper_data, "pin")).strip()
        self.assertNotEqual(pin, planted_hash)
        self.assertEqual(pin, code_hash(self.app))
        self.assertEqual(version_of(self.app), NEW)
        # The code hashes that went into the pins were read from root's copy, before /Applications
        # was touched; the app in /Applications was only checked against them afterwards.
        calls = self.mac.calls()
        reads = [position for position, call in enumerate(calls) if call.startswith("codesign -dvvv ") and call.endswith("ZoneCloak.app")]
        placed = self.index_of(calls, "mv %s.new-" % self.app)
        self.assertTrue([position for position in reads if position < placed])
        for position in reads:
            if position < placed:
                self.assertIn("/private/var/tmp/", calls[position])
        self.assertEqual([call for call in calls[placed:] if call.startswith("codesign -dvvv ")], ["codesign -dvvv " + self.app])

    def test_window_that_does_not_come_up_is_not_claimed_and_does_not_fail_the_install(self):
        run = self.install(FAKE_SHOW_FAILS=NEW)
        self.assertEqual(run.code, 0, run.err)
        self.assertIn("zonecloak %s show" % NEW, self.mac.calls())
        self.assertNotIn("window is open", run.out)
        self.assertIn("Open ZoneCloak from the Applications folder (or find it with Spotlight), or click its icon in the menu bar.", run.out)

    def test_fresh_install_runs_from_a_file_as_well(self):
        run = self.install(piped=False)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)

    def test_agent_that_does_not_answer_leaves_an_installation_that_says_so(self):
        # Everything is in place; whatever keeps the agent from answering (a question macOS is
        # asking, a slow first start) is not cured by taking the system helper away again.
        run = self.install(FAKE_NO_ANSWER=NEW, FAKE_WONT_START=NEW)
        self.assertEqual(run.code, 3)
        self.assertEqual(version_of(self.app), NEW)
        self.assertEqual(self.mac.job("system", HELPER), self.mac.daemon_plist)
        self.assertIn("did not answer within 30 seconds", run.err)
        self.assertNotIn("window is open", run.out)

    def test_agent_that_launchd_refuses_is_reported(self):
        run = self.install(FAKE_AGENT_BOOTSTRAP_EXIT="5", FAKE_WONT_START=NEW, FAKE_NO_ANSWER=NEW)
        self.assertEqual(run.code, 3)
        self.assertEqual(len(self.mac.calls("launchctl bootstrap gui/501 ")), 5, "tried again: launchd may still be busy")
        self.assertIn("launchd did not take ZoneCloak's agent", run.err)
        self.assertTrue(os.path.exists(self.mac.agent_plist), "the job is there for the next login")

    def test_no_applications_folder_installs_nothing(self):
        shutil.rmtree(self.mac.applications)
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertIn("Could not write to /Applications", run.err)
        self.assertNoSystemPart()
        self.assertFalse(os.path.lexists(self.mac.agent_plist))

    def test_copies_left_by_an_interrupted_run_are_removed(self):
        for name in (".old-999", ".new-999", ".old-12-", ".new-12--"):
            os.makedirs(os.path.join(self.app + name, "Contents"))
        kept = self.app + ".old-keep-0.0.8"                   # somebody's own copy under a name of their choosing
        write(os.path.join(kept, "Contents", "note.txt"), "kept on purpose\n")
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(sorted(os.listdir(self.mac.applications)), ["ZoneCloak.app", "ZoneCloak.app.old-keep-0.0.8"])

    def test_install_writes_no_override_into_launchd(self):
        # "launchctl enable" writes an override that no command takes away again (H1): it would
        # outlast an uninstallation, naming both jobs. Neither job was switched off here.
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.calls("launchctl enable"), [])
        self.assertIsNone(self.mac.override("system", HELPER))
        self.assertIsNone(self.mac.override("gui", AGENT))

    def test_jobs_that_were_switched_off_are_switched_on_before_they_are_loaded(self):
        # A "disabled" override outlasts the job; launchd loads nothing while it holds.
        self.mac.set_override("system", HELPER, "disabled")
        self.mac.set_override("gui", AGENT, "disabled")
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        calls = self.mac.calls()
        self.assertLess(calls.index("launchctl enable system/" + HELPER), self.index_of(calls, "launchctl bootstrap system "))
        self.assertLess(calls.index("launchctl enable gui/501/" + AGENT), self.index_of(calls, "launchctl bootstrap gui/501 "))
        self.assertEqual(self.mac.job("system", HELPER), self.mac.daemon_plist)
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        self.assertEqual(self.mac.override("system", HELPER), "enabled")

    def test_messages_are_chinese_first_then_english(self):
        run = self.install()
        steps = [line for line in run.out.splitlines() if line.startswith("==> ")]
        self.assertGreaterEqual(len(steps), 9)
        for line in steps:
            self.assertRegex(line, r"^==> [^ -~]", line)      # starts with Chinese
            self.assertRegex(line, r" / [A-Z]", line)         # English after the slash


# ---------------------------------------------------------------------------------------------
# install.sh: reasons to stop before anything is installed
# ---------------------------------------------------------------------------------------------

class RefusalTests(InstallTestCase):
    def test_wrong_architecture_is_refused(self):
        run = self.install(FAKE_UNAME_M="x86_64")
        self.assertEqual(run.code, 1)
        self.assertIn("arm64", run.err)
        self.assertIn("x86_64", run.err)
        self.assertEqual(self.mac.calls("curl "), [])
        self.assertNothingInstalled()

    def test_shell_under_rosetta_on_apple_silicon_is_accepted(self):
        run = self.install(FAKE_UNAME_M="x86_64", FAKE_HW_ARM64="1")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)

    def test_old_macos_is_refused(self):
        run = self.install(FAKE_MACOS_VERSION="14.7.1")
        self.assertEqual(run.code, 1)
        self.assertIn("macOS 15 or later is required; this Mac runs 14.7.1", run.err)
        self.assertEqual(self.mac.calls("curl "), [])
        self.assertNothingInstalled()

    def test_newer_macos_is_accepted(self):
        # The major version is compared as a number: "26" and "27" come after "15".
        for product in ("15.0", "26.7.2", "27.0.1"):
            with self.subTest(product=product):
                run = self.install(FAKE_MACOS_VERSION=product)
                self.assertEqual(run.code, 0, run.err)
                self.assertEqual(version_of(self.app), NEW)

    def test_unreadable_macos_version_is_refused(self):
        for changes in ({"FAKE_SW_VERS_EXIT": "1"}, {"FAKE_MACOS_VERSION": "banana"}):
            with self.subTest(changes=changes):
                run = self.install(**changes)
                self.assertEqual(run.code, 1)
                self.assertIn("Cannot read the macOS version", run.err)
                self.assertNothingInstalled()

    def test_other_systems_are_refused(self):
        run = self.install(FAKE_UNAME_S="Linux")
        self.assertEqual(run.code, 1)
        self.assertIn("macOS only", run.err)
        self.assertNothingInstalled()

    def test_root_is_refused(self):
        # The person runs it; only the part that needs an administrator goes through sudo.
        run = self.install(FAKE_UID="0")
        self.assertEqual(run.code, 1)
        self.assertIn("Do not run this with sudo or as root", run.err)
        self.assertEqual(self.mac.calls(), [])
        self.assertNothingInstalled()

    def test_missing_tools_are_named(self):
        for tool in ("ditto", "codesign"):
            if shutil.which(tool, path=SYSTEM_PATH):
                self.skipTest("this machine has a real %s" % tool)
            os.remove(os.path.join(self.mac.root, "bin", tool))
        os.remove(os.path.join(self.mac.root, "usr", "libexec", "PlistBuddy"))
        os.remove(os.path.join(self.mac.root, "bin", "sudo"))
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertIn("Missing commands: ditto codesign PlistBuddy sudo", run.err)
        self.assertEqual(self.mac.calls(), [])
        self.assertNothingInstalled()

    def test_checksum_mismatch_installs_nothing(self):
        run = self.install(FAKE_CURL_TRUNCATE="64")
        self.assertEqual(run.code, 1)
        self.assertIn("checksum does not match", run.err)
        self.assertIn("expected " + self.sha, run.err)
        self.assertEqual(self.mac.calls("ditto "), [])     # a file that is not the build is never unpacked
        self.assertEqual(self.mac.calls("zonecloak "), [])
        self.assertEqual(self.mac.calls("sudo "), [])
        self.assertNothingInstalled()

    def test_failed_download_installs_nothing(self):
        run = self.install(FAKE_CURL_EXIT="22")
        self.assertEqual(run.code, 1)
        self.assertIn("download failed: " + URL, run.err)
        self.assertIn("404", run.err)
        self.assertNothingInstalled()

    def test_archive_that_cannot_be_unpacked_installs_nothing(self):
        run = self.install(FAKE_DITTO_EXIT="1")
        self.assertEqual(run.code, 1)
        self.assertIn("Could not unpack", run.err)
        self.assertNothingInstalled()

    def test_archive_without_the_app_installs_nothing(self):
        _, sha = self.mac.make_release(with_app=False)
        self.installer = self.mac.make_installer(sha)
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertIn("does not hold a complete ZoneCloak.app", run.err)
        self.assertNothingInstalled()

    def test_bad_signature_installs_nothing(self):
        run = self.install(FAKE_CODESIGN_EXIT="3")
        self.assertEqual(run.code, 1)
        self.assertIn("code signature did not verify", run.err)
        self.assertIn("invalid signature", run.err)
        self.assertEqual(self.mac.calls("zonecloak "), [])   # an unverified binary is never run
        self.assertEqual(self.mac.calls("sudo "), [])
        self.assertNothingInstalled()

    def test_wrong_bundle_identifier_installs_nothing(self):
        _, sha = self.mac.make_release(identifier="com.example.Other")
        self.installer = self.mac.make_installer(sha)
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertIn("Unexpected bundle identifier (com.example.Other, expected %s)" % BUNDLE_ID, run.err)
        self.assertNothingInstalled()

    def test_binary_that_does_not_run_installs_nothing(self):
        run = self.install(FAKE_BROKEN=NEW)
        self.assertEqual(run.code, 1)
        self.assertIn("does not run on this Mac", run.err)
        self.assertIn("bad CPU type", run.err)
        self.assertEqual(self.mac.calls("sudo "), [])
        self.assertNothingInstalled()

    def test_template_that_was_not_filled_in_refuses_to_run(self):
        run = self.mac.run(TEMPLATE, piped=True)
        self.assertEqual(run.code, 1)
        self.assertIn("template", run.err)
        self.assertEqual(self.mac.calls(), [])
        self.assertNothingInstalled()

    def test_partly_filled_in_template_refuses_to_run(self):
        good = {"sha": self.sha, "version": NEW, "name": ZIP_NAME, "repo": REPO}
        for bad in ({"sha": self.sha[:-1]}, {"sha": self.sha[:-1] + "G"}, {"version": ""}, {"version": "1.0 beta"},
                    {"name": "ZoneCloak.tar"}, {"name": "../ZoneCloak.zip"}, {"repo": ""}, {"repo": "zonecloak"},
                    {"repo": "a/b/c"}, {"repo": "a b/c"}):
            with self.subTest(bad=bad):
                self.installer = self.mac.make_installer(**dict(good, **bad))
                run = self.install()
                self.assertEqual(run.code, 1)
                self.assertIn("template", run.err)
                self.assertEqual(self.mac.calls(), [])

    def test_unknown_option_is_a_usage_error(self):
        run = self.install("--frobnicate")
        self.assertEqual(run.code, 2)
        self.assertIn("Usage: bash install.sh [--dry-run]", run.err)
        self.assertNothingInstalled()

    def test_help(self):
        run = self.install("--help")
        self.assertEqual(run.code, 0)
        self.assertIn("Usage: bash install.sh [--dry-run]", run.out)
        self.assertNothingInstalled()

    # -- what root checks on its own copy -----------------------------------------------------

    def test_sudo_that_refuses_installs_nothing(self):
        run = self.install(FAKE_SUDO_EXIT="1")
        self.assertEqual(run.code, 1)
        self.assertIn("The part that needs an administrator did not complete (exit status 1)", run.err)
        self.assertNothingInstalled()

    def test_download_replaced_while_sudo_asks_installs_nothing_and_pins_nothing(self):
        # Another program of the person swaps the download for an archive of its own while the
        # password is being typed. Root checks its own copy against the checksum this script
        # carries: the swapped archive is never unpacked as root, nothing is pinned.
        other, _ = self.mac.make_release(version="6.6.6", name="planted.zip")
        run = self.install(ZC_INSTALL_ZIP=self.archive,
                           FAKE_SUDO_BEFORE="cp '%s' '%s'" % (other, self.archive))
        self.assertEqual(run.code, 1)
        self.assertIn("The checksum of root's copy does not match; nothing was installed", run.err)
        self.assertEqual([call for call in self.mac.calls("ditto ") if "/private/var/tmp/" in call], [])
        self.assertNothingInstalled()

    def test_staged_copy_that_does_not_verify_installs_nothing(self):
        run = self.install(FAKE_CODESIGN_FAIL_MATCH="/private/var/tmp/")
        self.assertEqual(run.code, 1)
        self.assertIn("The code signature did not verify; nothing was installed", run.err)
        self.assertNothingInstalled()

    def test_app_without_the_hardened_runtime_installs_nothing(self):
        run = self.install(FAKE_CODESIGN_PLAIN_MATCH="unpacked/ZoneCloak.app")
        self.assertEqual(run.code, 1)
        self.assertIn("The app is not signed with the hardened runtime and nothing else; nothing was installed", run.err)
        self.assertIn("the code directory flags are (adhoc), without runtime", run.err)
        self.assertNothingInstalled()

    def test_app_with_an_exception_entitlement_installs_nothing(self):
        for entitlement in ("com.apple.security.cs.allow-dyld-environment-variables", "com.apple.security.cs.disable-library-validation",
                            "com.apple.security.get-task-allow", "com.apple.security.cs.allow-unsigned-executable-memory"):
            with self.subTest(entitlement=entitlement):
                run = self.install(FAKE_ENTITLEMENT=entitlement, FAKE_ENTITLEMENT_MATCH="/private/var/tmp/")
                self.assertEqual(run.code, 1)
                self.assertIn("it carries the entitlement " + entitlement, run.err)
                self.assertNothingInstalled()

    def test_app_with_an_entitlement_that_is_not_on_the_list_installs_nothing(self):
        # A list of what is allowed: one this script has never heard of is refused like the rest.
        for entitlement in ("com.apple.security.network.client", "keychain-access-groups"):
            with self.subTest(entitlement=entitlement):
                run = self.install(FAKE_ENTITLEMENT=entitlement, FAKE_ENTITLEMENT_MATCH="unpacked/ZoneCloak.app")
                self.assertEqual(run.code, 1)
                self.assertIn("The app is not signed with the hardened runtime and nothing else; nothing was installed", run.err)
                self.assertIn("it carries the entitlement " + entitlement, run.err)
                self.assertNothingInstalled()

    def test_helper_with_any_entitlement_installs_nothing(self):
        # Not even the one the app may carry.
        run = self.install(FAKE_ENTITLEMENT="com.apple.security.automation.apple-events", FAKE_ENTITLEMENT_MATCH="Helpers/" + HELPER)
        self.assertEqual(run.code, 1)
        self.assertIn("The system helper is not signed with the hardened runtime and nothing else", run.err)
        self.assertIn("it carries the entitlement com.apple.security.automation.apple-events", run.err)
        self.assertNothingInstalled()

    def test_entitlements_that_cannot_be_read_install_nothing(self):
        run = self.install(FAKE_ENTITLEMENTS_UNREADABLE="1")
        self.assertEqual(run.code, 1)
        self.assertIn("its entitlements cannot be read", run.err)
        self.assertNothingInstalled()

    def test_app_installs_however_codesign_prints_its_entitlement_and_without_any(self):
        for changes in ({"FAKE_ENTITLEMENT_FORMAT": "xml"}, {"FAKE_ENTITLEMENT_FORMAT": "xml-line"},
                        {"FAKE_ENTITLEMENT_FORMAT": "blob"}, {"FAKE_NO_ENTITLEMENTS": "1"}):
            with self.subTest(changes=changes):
                mac = FakeMac()
                self.addCleanup(mac.destroy)
                _, sha = mac.make_release()
                run = mac.run(mac.make_installer(sha), piped=True, **changes)
                self.assertEqual(run.code, 0, run.err)
                self.assertEqual(version_of(os.path.join(mac.applications, "ZoneCloak.app")), NEW)

    def test_helper_without_the_hardened_runtime_installs_nothing(self):
        run = self.install(FAKE_CODESIGN_PLAIN_MATCH="Helpers/" + HELPER)
        self.assertEqual(run.code, 1)
        self.assertIn("The system helper is not signed with the hardened runtime and nothing else", run.err)
        self.assertNothingInstalled()

    def test_app_without_the_helper_installs_nothing(self):
        _, sha = self.mac.make_release(with_helper=False)
        self.installer = self.mac.make_installer(sha)
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertIn("The app carries no system helper (Contents/Library/Helpers/%s)" % HELPER, run.err)
        self.assertNothingInstalled()

    def test_unreadable_code_hash_installs_nothing(self):
        run = self.install(FAKE_CODESIGN_UNREADABLE="1")
        self.assertEqual(run.code, 1)
        self.assertNothingInstalled()

    def test_placed_app_that_is_not_what_was_checked_is_taken_away(self):
        # Between the rename into place and the check after it, the app in /Applications is not
        # the one root checked (its code hash differs): what was put in place goes again.
        run = self.install(FAKE_CDHASH_OTHER_MATCH="/Applications/ZoneCloak.app")
        self.assertEqual(run.code, 1)
        self.assertIn("The app in place is not the one that was checked", run.err)
        self.assertIn("putting things back", run.err)
        self.assertNothingInstalled()

    def test_helper_of_another_account_is_left_alone(self):
        os.makedirs(self.mac.helper_data)
        write(os.path.join(self.mac.helper_data, "owner"), "502\n")
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertIn("belongs to another account (user id 502); nothing was changed", run.err)
        self.assertEqual(read(os.path.join(self.mac.helper_data, "owner")), "502\n")
        self.assertEqual(self.mac.system_parts(), [os.path.join("Application Support", HELPER)])
        self.assertEqual(os.listdir(self.mac.applications), [])

    def test_sudo_that_reports_another_user_installs_nothing(self):
        run = self.install(FAKE_SUDO_UID="502")
        self.assertEqual(run.code, 1)
        self.assertIn("sudo reports another user (502) than the one running the installer (501)", run.err)
        self.assertNothingInstalled()

    def test_right_that_cannot_be_written_puts_everything_back(self):
        run = self.install(FAKE_SECURITY_WRITE_EXIT="1")
        self.assertEqual(run.code, 1)
        self.assertIn("Could not write the authorization right dev.lumen.helper.manage", run.err)
        self.assertNothingInstalled()

    def test_right_that_is_stored_otherwise_puts_everything_back(self):
        # authenticate-admin would be shared, and a timeout other than 0 would keep the approval.
        run = self.install(FAKE_SECURITY_STORES="<dict><key>rule</key><string>authenticate-admin</string></dict>")
        self.assertEqual(run.code, 1)
        self.assertIn("The authorization right was not stored as written", run.err)
        self.assertNothingInstalled()

    def test_launchd_that_refuses_the_helper_puts_everything_back(self):
        run = self.install(FAKE_BOOTSTRAP_EXIT="5")
        self.assertEqual(run.code, 1)
        self.assertEqual(len(self.mac.calls("launchctl bootstrap system ")), 5, "tried again: launchd may still be busy")
        self.assertIn("launchd did not take the system helper", run.err)
        self.assertNothingInstalled()

    def test_helper_that_never_answers_puts_everything_back(self):
        run = self.install(FAKE_HELPER_SILENT=NEW)
        self.assertEqual(run.code, 1)
        self.assertIn("The system helper did not answer within 30 seconds", run.err)
        self.assertEqual(len(self.mac.calls("helper %s admin status --json" % NEW)), 30)
        self.assertNothingInstalled()

    def test_helper_whose_process_does_not_run_is_not_taken_for_an_answer(self):
        run = self.install(FAKE_HELPER_DIES="1")
        self.assertEqual(run.code, 1)
        self.assertEqual(self.mac.calls("helper %s admin status" % NEW), [], "no process, no answer to ask for")
        self.assertNothingInstalled()

    def test_answer_that_admin_gave_itself_is_not_the_helpers(self):
        # The helper died at its start: "admin" finds the record free and answers offline
        # ("running":false, exit 0). That is no running helper (review INST-2).
        run = self.install(FAKE_HELPER_OFFLINE=NEW)
        self.assertEqual(run.code, 1)
        self.assertIn("The system helper did not answer within 30 seconds", run.err)
        self.assertEqual(len(self.mac.calls("helper %s admin status --json" % NEW)), 30)
        self.assertNothingInstalled()

    def test_new_helper_puts_back_what_it_changed_before_its_record_goes(self):
        # A new helper applies its fixes within a second of starting, and their originals are only
        # in its record: a rollback has it put them back first (review INST-1).
        run = self.install(FAKE_HELPER_SILENT=NEW)
        self.assertEqual(run.code, 1)
        calls = self.mac.calls()
        self.assertLess(self.index_of(calls, "helper %s admin restore-all" % NEW), self.index_of(calls, "launchctl bootout system/" + HELPER))
        self.assertEqual(len(self.mac.calls("helper %s admin restore-all" % NEW)), 1)
        self.assertTrue(os.path.exists(os.path.join(self.mac.fake, "helper-restored")))
        self.assertNothingInstalled()

    def test_helper_that_cannot_put_back_what_it_changed_keeps_its_program_and_record(self):
        run = self.install(FAKE_HELPER_SILENT=NEW, FAKE_RESTORE_ALL_EXIT="1")
        self.assertEqual(run.code, 1)
        # Asked while it ran, and again by "admin" itself once it was out of launchd.
        self.assertEqual(len(self.mac.calls("helper %s admin restore-all" % NEW)), 2)
        self.assertIsNone(self.mac.job("system", HELPER))
        self.assertTrue(os.path.isfile(self.mac.helper), "the uninstaller needs it to put things back")
        self.assertTrue(os.path.isdir(self.mac.helper_data))
        self.assertFalse(os.path.lexists(self.mac.daemon_plist), "it does not start again on its own")
        self.assertIn("could not put back the fixes it had made", run.err)
        self.assertIn("releases/download/v%s/uninstall.sh | bash" % NEW, run.err)
        self.assertEqual(os.listdir(self.mac.applications), [])
        self.assertFalse(os.path.lexists(self.mac.agent_plist))


class TestHookTests(InstallTestCase):
    def test_hook_says_that_it_is_active(self):
        run = self.install("--dry-run")
        self.assertIn("TEST MODE", run.err)
        self.assertIn(self.mac.root, run.err)

    def test_hook_without_its_marker_stops_the_script(self):
        # Dry runs, so that a script that got this wrong would still change nothing anywhere.
        os.remove(os.path.join(self.mac.root, ".zonecloak-test-root"))
        for script in (self.installer, UNINSTALL):
            with self.subTest(script=os.path.basename(script)):
                run = self.mac.run(script, "--dry-run")
                self.assertEqual(run.code, 1)
                self.assertIn("is not a test root", run.err)
                self.assertNotIn("TEST MODE", run.err)
                self.assertEqual(run.out, "")

    def test_hook_needs_an_absolute_path(self):
        for script in (self.installer, UNINSTALL):
            with self.subTest(script=os.path.basename(script)):
                run = self.mac.run(script, "--dry-run", ZC_TEST_ROOT="root")
                self.assertEqual(run.code, 1)
                self.assertIn("not an absolute path", run.err)
                self.assertEqual(run.out, "")

    def test_hook_reaches_root_only_through_the_test_directorys_sudo(self):
        # The test directory's sudo runs as the same user: whatever the hook points at, it never
        # becomes root's. And root's part checks the marker again itself.
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(len(self.mac.calls("sudo ")), 1)
        text = read(self.installer)
        body = text[text.index("  root_part() {"):text.index("\n  }\n", text.index("  root_part() {"))]
        self.assertIn('[ -f "$r_root/.zonecloak-test-root" ] || r_fail', body)


# ---------------------------------------------------------------------------------------------
# install.sh: a Mac that has ZoneCloak 0.1 or 0.2 (the app alone)
# ---------------------------------------------------------------------------------------------

class LegacyUpdateTestCase(InstallTestCase):
    def setUp(self):
        super().setUp()
        self.mac.make_app(self.mac.applications, OLD, with_helper=False)
        self.mac.set_running(self.app)
        self.mac.make_state()
        self.before = snapshot(self.mac.applications)
        self.state_before = snapshot(self.mac.state_dir)

    def install(self, *arguments, **changes):
        # The new agent lists what 0.2 protected at its first start, as the real one does.
        changes.setdefault("FAKE_MIGRATES", NEW)
        return super().install(*arguments, **changes)

    def assertOldVersionUntouched(self):
        self.assertEqual(snapshot(self.mac.applications), self.before)
        self.assertEqual(snapshot(self.mac.state_dir), self.state_before)
        self.assertFalse(os.path.exists(self.mac.home_applications))
        self.assertNoSystemPart()
        self.assertFalse(os.path.lexists(self.mac.agent_plist))

    def config(self, start_at_login):
        write(os.path.join(self.mac.state_dir, "config.json"), '{\n  "startAtLogin" : %s\n}\n' % ("true" if start_at_login else "false"))
        self.state_before = snapshot(self.mac.state_dir)


class LegacyUpdateTests(LegacyUpdateTestCase):
    def test_update_from_a_legacy_version(self):
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)
        self.assertEqual(os.listdir(self.mac.applications), ["ZoneCloak.app"])   # one copy, where the old one was
        self.assertEqual(self.mac.running(), self.app)
        calls = self.mac.calls()
        asked_to_quit = self.index_of(calls, "zonecloak %s quit --handover" % OLD)
        root = self.index_of(calls, "sudo ")
        parked = self.index_of(calls, "mv %s -> %s.old-" % (self.app, self.app))
        placed = self.index_of(calls, "mv %s.new-" % self.app)
        self.assertLess(asked_to_quit, root)
        self.assertLess(root, parked)
        self.assertLess(parked, placed)
        self.assertLess(placed, self.index_of(calls, "launchctl bootstrap system "))
        self.assertLess(self.index_of(calls, "launchctl bootstrap system "), self.index_of(calls, "launchctl bootstrap gui/501 "))
        # Handover only: a plain quit would make the old version undo its changes.
        self.assertEqual([call for call in calls if call.startswith("zonecloak") and " quit" in call],
                         ["zonecloak %s quit --handover" % OLD])
        # Its login item was off already (the old version's settings say so): left alone.
        self.assertEqual([call for call in calls if "autostart" in call], [])
        # The old version is never asked for a window, and the new one is.
        self.assertEqual([call for call in calls if call.endswith(" show")], ["zonecloak %s show" % NEW])
        # The state directory is the new version's to take over, not the installer's to touch (the
        # new agent listed what 0.2 protected there, an empty list here).
        after = snapshot(self.mac.state_dir)
        self.assertIn("migrated-protected.json", after)
        del after["migrated-protected.json"]
        self.assertEqual(after, self.state_before)

    def test_login_item_of_the_old_bundle_is_switched_off_before_it_quits(self):
        self.config(start_at_login=True)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        calls = self.mac.calls()
        self.assertLess(self.index_of(calls, "zonecloak %s autostart off" % OLD), self.index_of(calls, "zonecloak %s quit --handover" % OLD))

    def test_login_item_that_cannot_be_switched_off_changes_nothing(self):
        self.config(start_at_login=True)
        run = self.install(FAKE_AUTOSTART_FAILS=OLD)
        self.assertEqual(run.code, 1)
        self.assertIn("The old version could not switch its login item off; nothing was changed", run.err)
        self.assertOldVersionUntouched()
        self.assertEqual(self.mac.calls("sudo "), [])
        self.assertEqual(self.mac.calls("zonecloak %s quit" % OLD), [])

    def test_update_waits_for_the_old_process_to_go(self):
        run = self.install(FAKE_QUIT_LINGER="5")
        self.assertEqual(run.code, 0, run.err)
        calls = self.mac.calls()
        naps = [position for position, call in enumerate(calls) if call == "sleep 0.5"]
        self.assertEqual(len(naps), 5)
        self.assertLess(naps[-1], self.index_of(calls, "sudo "))

    def test_update_of_a_copy_that_was_not_running(self):
        os.remove(os.path.join(self.mac.fake, "running"))
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)
        self.assertEqual(self.mac.running(), self.app)

    def test_old_version_that_refuses_to_quit_changes_nothing(self):
        run = self.install(FAKE_WONT_QUIT=OLD)
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertEqual(self.mac.running(), self.app)
        self.assertIn("did not quit (exit status 3); nothing was changed", run.err)
        self.assertIn("Quit ZoneCloak from its menu-bar icon, then run this command again.", run.err)
        self.assertEqual(self.mac.calls("sudo "), [])

    def test_refusal_to_quit_counts_even_when_no_process_is_seen(self):
        # The copy that is running is not the one the process list is searched for. Its answer
        # alone says that it stays.
        self.mac.set_running("/Volumes/Elsewhere/ZoneCloak.app")
        run = self.install(FAKE_WONT_QUIT=OLD)
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertIn("did not quit (exit status 3); nothing was changed", run.err)
        self.assertEqual(self.mac.calls("sudo "), [])
        self.assertEqual(self.mac.calls("open "), [])

    def test_old_version_that_keeps_running_changes_nothing(self):
        run = self.install(FAKE_QUIT_LIES=OLD)
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertIn("still running after 30 seconds; nothing was changed", run.err)
        self.assertEqual(len(self.mac.calls("sleep 0.5")), 60)
        self.assertEqual(self.mac.calls("sudo "), [])

    def test_process_is_recognised_under_a_longer_path(self):
        # The process list of a Mac shows /private/tmp for what the script knows as /tmp.
        run = self.install(FAKE_QUIT_LIES=OLD, FAKE_PS_PREFIX="/private")
        self.assertEqual(run.code, 1)
        self.assertIn("still running after 30 seconds", run.err)
        self.assertOldVersionUntouched()

    def test_update_stops_when_processes_cannot_be_listed(self):
        run = self.install(FAKE_PGREP_EXIT="3")
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertIn("Cannot tell whether ZoneCloak is running; nothing was changed", run.err)
        self.assertEqual(self.mac.calls("zonecloak %s quit" % OLD), [])

    def test_bad_download_never_stops_the_old_version(self):
        for changes in ({"FAKE_CURL_TRUNCATE": "64"}, {"FAKE_CODESIGN_EXIT": "1"}, {"FAKE_CURL_EXIT": "22"}, {"FAKE_BROKEN": NEW}):
            with self.subTest(changes=changes):
                run = self.install(**changes)
                self.assertEqual(run.code, 1)
                self.assertOldVersionUntouched()
                self.assertEqual(self.mac.running(), self.app)
                self.assertEqual(self.mac.calls("zonecloak %s" % OLD), [])

    def test_copy_at_home_is_replaced_by_one_in_applications(self):
        # 0.2 went to ~/Applications when /Applications was not writable; 0.3 is root's, in
        # /Applications, and the copy it replaces goes once the new one answers.
        shutil.rmtree(self.app)
        old = self.mac.make_app(self.mac.home_applications, OLD, with_helper=False)
        self.mac.set_running(old)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)
        self.assertEqual(os.listdir(self.mac.home_applications), [])
        self.assertIn("removed the old version: " + old, run.out)
        self.assertEqual(self.mac.running(), self.app)
        self.assertIn("zonecloak %s quit --handover" % OLD, self.mac.calls())

    def test_second_copy_is_left_alone_and_mentioned(self):
        other = self.mac.make_app(self.mac.home_applications, OLD, with_helper=False)
        other_before = snapshot(other)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(snapshot(other), other_before)
        self.assertIn(other, run.err)

    def test_another_app_of_the_same_name_is_not_replaced(self):
        shutil.rmtree(self.app)
        self.mac.make_app(self.mac.applications, "7.0", identifier="com.example.Other")
        before = snapshot(self.mac.applications)
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertIn("is not ZoneCloak (its identifier is com.example.Other)", run.err)
        self.assertEqual(snapshot(self.mac.applications), before)
        self.assertEqual(self.mac.calls(), [])

    def test_file_in_the_way_is_not_replaced(self):
        shutil.rmtree(self.app)
        write(self.app, "not a bundle\n")
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertIn("is not an app bundle", run.err)
        self.assertEqual(read(self.app), "not a bundle\n")
        self.assertEqual(self.mac.calls(), [])

    def test_dangling_link_in_the_way_is_not_replaced(self):
        shutil.rmtree(self.app)
        os.symlink(os.path.join(self.mac.base, "gone"), self.app)
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertIn("is not an app bundle", run.err)
        self.assertTrue(os.path.islink(self.app))
        self.assertEqual(self.mac.calls(), [])

    def test_old_copy_that_cannot_be_deleted_is_reported(self):
        run = self.install(FAKE_RM_FAIL=".old-")
        self.assertEqual(run.code, 3)
        self.assertEqual(version_of(self.app), NEW)
        left = [name for name in os.listdir(self.mac.applications) if name != "ZoneCloak.app"]
        self.assertEqual(len(left), 1)
        self.assertEqual(version_of(os.path.join(self.mac.applications, left[0])), OLD)
        self.assertIn("drag it to the Trash: " + os.path.join(self.mac.applications, left[0]), run.err)
        self.assertIn("Installed ZoneCloak", run.out)

    # -- what 0.2 protected, and what it left -----------------------------------------------

    def migrated(self, *paths, identifiers=None):
        """The list the new agent makes of 0.2's rules. IDENTIFIERS maps a path to its bundle identifier."""
        apps = [{"bundleID": (identifiers or {}).get(path, "app.example.n%d" % number), "bundlePath": path}
                for number, path in enumerate(paths)]
        write(os.path.join(self.mac.state_dir, "migrated-protected.json"),
              json.dumps({"schemaVersion": 1, "protectedApps": apps}).replace("/", "\\/") + "\n")
        self.state_before = snapshot(self.mac.state_dir)

    def test_apps_the_old_rules_protected_are_handed_to_the_helper(self):
        mine = os.path.join(self.mac.home, "Applications", "Editor.app")
        self.migrated("/Applications/Safari.app", mine, "/opt/Elsewhere.app", "/Applications/../etc/x.app")
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        calls = self.mac.calls()
        handed = "sudo %s admin set-protected /Applications/Safari.app %s" % (self.mac.helper, mine)
        self.assertIn(handed, calls)
        self.assertLess(self.index_of(calls, "zonecloak %s status" % NEW), calls.index(handed))
        self.assertEqual(self.mac.protected(), ["/Applications/Safari.app", mine])
        self.assertIn("skipped an app outside the Applications folders: /opt/Elsewhere.app", run.err)
        # Handed over once: no later run hands the list over again.
        self.assertFalse(os.path.exists(os.path.join(self.mac.state_dir, "migrated-protected.json")))

    def test_apple_apps_in_their_own_folders_are_handed_to_the_helper_too(self):
        # The helper protects apps in Apple's own folders as well (HelperPolicy.isApplicationPath):
        # /System/Applications, and the cryptex that /Applications/Safari.app resolves into.
        safari = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
        self.migrated(safari, "/System/Applications/Mail.app", "/System/Volumes/Preboot/Elsewhere.app")
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.protected(), [safari, "/System/Applications/Mail.app"])
        self.assertIn("skipped an app outside the Applications folders: /System/Volumes/Preboot/Elsewhere.app", run.err)

    def test_list_not_handed_over_because_of_an_interruption_is_said(self):
        # Ctrl-C at sudo's prompt for the hand-over: the new version is in place, and no later run
        # hands the list over (review INST-4).
        self.migrated("/Applications/Safari.app")
        env = self.mac.environment({"FAKE_MIGRATES": NEW, "FAKE_SUDO_INTERRUPT": "prompt", "FAKE_SUDO_INTERRUPT_CALL": "2"})
        with open(self.installer, "rb") as handle:
            process = subprocess.Popen([BASH, "-s"], stdin=handle, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       env=env, start_new_session=True)
            out, err = process.communicate(timeout=120)
        self.assertEqual(process.returncode, 130, err.decode("utf-8"))
        self.assertIn("The apps of the 0.2 rules could not be handed to the system helper", err.decode("utf-8"))
        self.assertIsNone(self.mac.protected())
        self.assertEqual(version_of(self.app), NEW)

    def test_list_the_helper_does_not_take_is_kept_and_said(self):
        self.migrated("/Applications/Safari.app")
        run = self.install(FAKE_SET_PROTECTED_EXIT="1")
        self.assertEqual(run.code, 3)
        self.assertIn("add them on the Apps page", run.err)
        self.assertTrue(os.path.exists(os.path.join(self.mac.state_dir, "migrated-protected.json")))
        self.assertEqual(version_of(self.app), NEW)

    def test_without_a_list_nothing_is_handed_over(self):
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(len(self.mac.calls("sudo ")), 1)
        self.assertIsNone(self.mac.protected())
        self.assertNotIn("0.2 rules", run.err)

    def test_list_is_handed_over_after_the_old_app_was_dragged_to_the_trash(self):
        # macOS's App Management would not let the old app be moved aside, the person dragged it to
        # the Trash and ran the command again: 0.2's configuration is still there, and so is its
        # list once the new agent has made it (review M03).
        shutil.rmtree(self.app)
        os.remove(os.path.join(self.mac.fake, "running"))
        self.migrated("/Applications/Safari.app")
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.protected(), ["/Applications/Safari.app"])
        self.assertFalse(os.path.exists(os.path.join(self.mac.state_dir, "migrated-protected.json")))

    def test_list_a_copy_opened_before_the_installer_made_is_handed_over(self):
        # The release zip was opened before any installer ran: that copy of 0.3.0 made the list,
        # took 0.2's configuration away and switched its login item off. The list is all that is
        # left of 0.2's rules, and only this run hands it over (field review INST-1).
        for name in ("config.json", "state.json", "manifest.json"):
            os.remove(os.path.join(self.mac.state_dir, name))
        self.migrated("/Applications/Safari.app")
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.protected(), ["/Applications/Safari.app"])
        self.assertFalse(os.path.exists(os.path.join(self.mac.state_dir, "migrated-protected.json")))
        self.assertNotIn("0.2 rules", run.err)

    def test_list_is_handed_over_last_after_the_window_and_the_final_messages(self):
        # The helper freezes the apps on the list from the moment it has them until the VPN exit
        # is verified: everything else is done and said by then (field review INST-4).
        self.migrated("/Applications/Safari.app")
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        calls = self.mac.calls()
        handed = calls.index("sudo %s admin set-protected /Applications/Safari.app" % self.mac.helper)
        self.assertLess(self.index_of(calls, "zonecloak %s show" % NEW), handed)
        for said in ("Installed ZoneCloak %s" % NEW, "Opening its window", "The ZoneCloak window is open.", "Command-line tool"):
            self.assertLess(run.out.index(said), run.out.index("Handing the apps of the 0.2 rules to the system helper"), said)
        self.assertNotIn("terminal app", run.out)
        self.assertNotIn("this installer runs in", run.out)

    ONE_MORE_STEP = ("还有一步：请先不要关闭这个终端窗口；sudo 可能会再问一次你的密码。\n"
                     "One more step follows: keep this terminal window open. sudo may ask for your password again.\n")

    def test_one_more_step_is_announced_before_the_list_is_handed_over(self):
        # The window has just opened in front of the terminal, and what was said so far reads like
        # the end. sudo may ask for the password again (its credentials may have expired): closed
        # here, the list is never handed over (review INSTALL-4).
        self.migrated("/Applications/Safari.app")
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(run.out.count(self.ONE_MORE_STEP), 1, run.out)
        said = run.out.index(self.ONE_MORE_STEP)
        self.assertLess(run.out.index("Command-line tool"), said, "after what reads like the end")
        self.assertLess(said, run.out.index("Handing the apps of the 0.2 rules to the system helper"))
        # Asked of nobody: sudo is run for the two things it is needed for, and no third time.
        self.assertEqual(len(self.mac.calls("sudo ")), 2)

    def test_one_more_step_is_out_before_sudo_asks(self):
        self.migrated("/Applications/Safari.app")
        env = self.mac.environment({"FAKE_MIGRATES": NEW, "FAKE_SUDO_INTERRUPT": "prompt", "FAKE_SUDO_INTERRUPT_CALL": "2"})
        with open(self.installer, "rb") as handle:
            process = subprocess.Popen([BASH, "-s"], stdin=handle, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       env=env, start_new_session=True)
            out, err = process.communicate(timeout=120)
        self.assertEqual(process.returncode, 130, err.decode("utf-8"))
        self.assertIn(self.ONE_MORE_STEP, out.decode("utf-8"))

    def test_no_further_step_is_announced_when_nothing_is_handed_over(self):
        # 0.2 had no rules (the list is empty), or every app on it is outside the Applications folders.
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertNotIn("One more step", run.out)
        self.assertNotIn("还有一步", run.out)
        self.assertEqual(len(self.mac.calls("sudo ")), 1, "the root part, and no hand-over")

    def test_no_further_step_is_announced_when_every_app_on_the_list_is_skipped(self):
        self.migrated("/opt/Elsewhere.app")
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertNotIn("One more step", run.out)
        self.assertEqual(len(self.mac.calls("sudo ")), 1)

    TERMINAL = "/System/Applications/Utilities/Terminal.app"
    ITERM = "/Applications/iTerm.app"
    IDENTIFIERS = {TERMINAL: "com.apple.Terminal", ITERM: "com.googlecode.iterm2",
                   "/Applications/Visual Studio Code.app": "com.microsoft.VSCode", "/opt/Elsewhere.app": "com.example.elsewhere"}

    def terminal_apps(self):
        self.migrated(self.TERMINAL, "/Applications/Safari.app", self.ITERM, identifiers=self.IDENTIFIERS)
        return [self.TERMINAL, "/Applications/Safari.app", self.ITERM]

    def hosted_notice(self, name):
        return ("  其中有运行本安装器的 App（%s）：系统助手保护它之后，VPN 出口核实之前这个窗口可能会停住。"
                "不想保护它，就在 ZoneCloak 窗口的「App」页把它移除。\n"
                "  Among them is the app this installer runs in (%s): once the system helper protects it, this window may pause "
                "until the VPN exit is verified. To stop protecting it, remove it on the Apps page of ZoneCloak's window.\n" % (name, name))

    def test_the_app_the_installer_runs_in_is_known_by_its_identifier(self):
        # An app sets __CFBundleIdentifier on the processes it starts: the one that hosts this
        # installer is the one whose window stops (review INSTALL-6).
        paths = self.terminal_apps()
        run = self.install(__CFBundleIdentifier="com.googlecode.iterm2")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.protected(), paths)
        self.assertIn(self.hosted_notice("iTerm.app"), run.out)
        self.assertNotIn("Terminal window", run.out, "it does not run in Terminal")
        self.assertEqual(run.out.count("Among them"), 1, "one notice: the one about this window")
        self.assertLess(run.out.index("  /Applications/iTerm.app\n"), run.out.index("其中有运行本安装器的 App"), "after the list it is about")
        self.assertLess(run.out.index("其中有运行本安装器的 App"), run.out.index("Among them is the app"), "Chinese first")

    def test_an_app_that_hosts_the_installer_need_not_be_a_terminal(self):
        # An editor's built-in terminal: no name on any list of terminal apps says so.
        editor = "/Applications/Visual Studio Code.app"
        self.migrated("/Applications/Safari.app", editor, identifiers=self.IDENTIFIERS)
        run = self.install(__CFBundleIdentifier="com.microsoft.VSCode")
        self.assertEqual(run.code, 0, run.err)
        self.assertIn(self.hosted_notice("Visual Studio Code.app"), run.out)
        self.assertNotIn("terminal app", run.out)

    def test_the_hosting_app_counts_only_when_it_is_handed_over(self):
        # On the list, but outside the Applications folders: it is skipped, and nothing stops it.
        self.migrated("/Applications/Safari.app", "/opt/Elsewhere.app", identifiers=self.IDENTIFIERS)
        run = self.install(__CFBundleIdentifier="com.example.elsewhere")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.protected(), ["/Applications/Safari.app"])
        self.assertNotIn("this installer runs in", run.out)
        self.assertNotIn("Among them", run.out)

    def test_a_terminal_app_the_installer_does_not_run_in_is_not_called_this_window(self):
        # Run from Terminal, with another terminal app on the list: its windows may stop, not this one.
        self.migrated(self.ITERM, identifiers=self.IDENTIFIERS)
        run = self.install(__CFBundleIdentifier="com.apple.Terminal")
        self.assertEqual(run.code, 0, run.err)
        self.assertIn("Among them is a terminal app (iTerm.app): once the system helper protects it, its windows may pause", run.out)
        self.assertNotIn("this Terminal window", run.out)
        self.assertNotIn("this installer runs in (", run.out)

    def test_a_terminal_app_on_the_list_is_announced_before_it_is_handed_over(self):
        # Once the helper protects Terminal, the window this installer runs in may stop until the
        # VPN exit is verified. Stopped at sudo's prompt for the hand-over, the notice is out already.
        self.terminal_apps()
        env = self.mac.environment({"FAKE_MIGRATES": NEW, "FAKE_SUDO_INTERRUPT": "prompt", "FAKE_SUDO_INTERRUPT_CALL": "2"})
        with open(self.installer, "rb") as handle:
            process = subprocess.Popen([BASH, "-s"], stdin=handle, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       env=env, start_new_session=True)
            out, err = process.communicate(timeout=120)
        out = out.decode("utf-8")
        self.assertEqual(process.returncode, 130, err.decode("utf-8"))
        self.assertIsNone(self.mac.protected())
        # Which app this installer runs in is not known here (nothing set __CFBundleIdentifier): the
        # names tell, and the notice does not claim that this window is one of Terminal's.
        notice = ("  Among them is a terminal app (Terminal.app, iTerm.app): once the system helper protects it, its windows may "
                  "pause until the VPN exit is verified, this one too if the installer runs in it. To stop protecting it, remove "
                  "it on the Apps page of ZoneCloak's window.")
        self.assertIn(notice + "\n", out)
        self.assertIn("  其中有终端程序（Terminal.app, iTerm.app）：系统助手保护它之后，VPN 出口核实之前它的窗口可能会停住；"
                      "本安装器要是在它里面运行，这个窗口也会停住。不想保护它，就在 ZoneCloak 窗口的「App」页把它移除。\n", out)
        self.assertNotIn("this Terminal window", out)
        self.assertLess(out.index("其中有终端程序"), out.index("Among them is a terminal app"), "Chinese first")
        self.assertLess(out.index("Installed ZoneCloak %s" % NEW), out.index("其中有终端程序"))
        self.assertLess(out.index("  /Applications/iTerm.app\n"), out.index("其中有终端程序"), "after the list it is about")

    def test_a_terminal_app_on_the_list_is_handed_over_all_the_same(self):
        paths = self.terminal_apps()
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.protected(), paths)
        self.assertEqual(run.out.count("Among them is a terminal app (Terminal.app, iTerm.app)"), 1)

    def test_list_the_new_agent_never_wrote_is_said(self):
        # 0.2's configuration was there, and the new agent did not list it within its time: the
        # apps 0.2 protected are not protected now, and the person is told (review INST-4).
        run = self.install(FAKE_MIGRATES="")
        self.assertEqual(run.code, 3, run.err)
        self.assertIn("The apps of the 0.2 rules could not be handed to the system helper", run.err)
        self.assertIn("0.2 规则里的 App 没能交给系统助手保护", run.err)
        self.assertIsNone(self.mac.protected())
        self.assertEqual(version_of(self.app), NEW)

    def test_session_variable_the_old_version_recorded_is_taken_back(self):
        self.mac.set_session_variable("TZ", "Asia/Tokyo")
        self.mac.record(session={"TZ": "Asia/Tokyo"})
        self.state_before = snapshot(self.mac.state_dir)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.calls("launchctl unsetenv"), ["launchctl unsetenv TZ"])
        self.assertFalse(self.mac.has_session_variable("TZ"))

    def test_session_variable_is_taken_back_although_the_new_version_scrubbed_the_old_record(self):
        # At its first start the new version takes the zone names out of 0.2's files, the record
        # among them. What the record said was read before that, once the old version had quit.
        self.mac.set_session_variable("TZ", "Asia/Tokyo")
        self.mac.set_session_variable("__XPC_TZ", "Europe/Paris")
        self.mac.record(session={"TZ": "Asia/Tokyo"})
        run = self.install(FAKE_SCRUBS=NEW)
        self.assertNotIn("Asia", read(os.path.join(self.mac.state_dir, "manifest.json")), "the stand-in did not scrub")
        self.assertEqual(self.mac.calls("launchctl unsetenv"), ["launchctl unsetenv TZ"])
        self.assertFalse(self.mac.has_session_variable("TZ"))
        # A variable the record never named is somebody else's: only pointed out.
        self.assertTrue(self.mac.has_session_variable("__XPC_TZ"))
        self.assertIn("launchctl unsetenv __XPC_TZ", run.err)
        self.assertEqual(run.code, 3)

    def test_session_variable_set_again_with_another_value_is_not_taken_back(self):
        # Recorded with one value when the old version had quit, and another one by the end: not
        # what the old version put there.
        self.mac.set_session_variable("TZ", "Asia/Tokyo")
        self.mac.record(session={"TZ": "Asia/Tokyo"})
        run = self.install(FAKE_SUDO_BEFORE='printf "Europe/Paris\\n" >"$ZC_FAKE/launchctl/TZ"')
        self.assertEqual(run.code, 3)
        self.assertEqual(self.mac.calls("launchctl unsetenv"), [])
        self.assertTrue(self.mac.has_session_variable("TZ"))

    def test_session_variable_nobody_recorded_is_only_pointed_out(self):
        self.mac.set_session_variable("__XPC_TZ", "Asia/Tokyo")
        run = self.install()
        self.assertEqual(run.code, 3)
        self.assertEqual(self.mac.calls("launchctl unsetenv"), [])
        self.assertTrue(self.mac.has_session_variable("__XPC_TZ"))
        self.assertIn("launchctl unsetenv __XPC_TZ", run.err)


class LegacyRollbackTests(LegacyUpdateTestCase):
    def assertOldVersionBackAndRunning(self, run):
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertEqual(version_of(self.app), OLD)
        self.assertEqual(self.mac.running(), self.app)
        # Started again the way every version is started: by asking it. Nothing is opened.
        self.assertEqual(self.mac.calls("zonecloak %s status" % OLD), ["zonecloak %s status" % OLD])
        self.assertEqual(self.mac.calls("open "), [])
        self.assertIn("The installed version is running again: " + self.app, run.err)
        self.assertNotIn("Installed ZoneCloak", run.out)

    def test_helper_that_never_answers_brings_the_old_version_back(self):
        run = self.install(FAKE_HELPER_SILENT=NEW)
        self.assertOldVersionBackAndRunning(run)
        self.assertIn("The system helper did not answer within 30 seconds", run.err)
        calls = self.mac.calls()
        # The old version is asked only after root has put everything back.
        self.assertLess(self.index_of(calls, "launchctl bootout system/" + HELPER), calls.index("zonecloak %s status" % OLD))

    def test_login_item_is_switched_on_again(self):
        self.config(start_at_login=True)
        run = self.install(FAKE_HELPER_SILENT=NEW)
        self.assertOldVersionBackAndRunning(run)
        calls = self.mac.calls()
        self.assertLess(self.index_of(calls, "zonecloak %s autostart off" % OLD), self.index_of(calls, "zonecloak %s autostart on" % OLD))
        self.assertIn("The old version opens at login again.", run.err)

    def test_operation_not_permitted_when_moving_the_old_copy(self):
        run = self.install(FAKE_MV_FAIL_TO=".old-")
        self.assertOldVersionBackAndRunning(run)
        self.assertIn("Operation not permitted", run.err)
        self.assertIn("App Management", run.err)
        self.assertIn("「App 管理」", run.err)
        # The old version runs again by the time the message is read: it is quit before it goes
        # to the Trash, or it runs on from there (field review INST-5).
        self.assertIn("Quit ZoneCloak from its menu-bar icon first, then drag %s to the Trash and run this command again" % self.app,
                      run.err)
        self.assertIn("请先从菜单栏图标退出 ZoneCloak，再把 %s 拖进废纸篓，然后重新运行本命令" % self.app, run.err)
        self.assertIn("there is no need to give the terminal that permission", run.err)
        self.assertIn("不必为此给终端程序授权", run.err)
        self.assertNotRegex(run.err, r"(?i)\b(grant|allow|enable|turn on)\b[^.]*\bterminal\b")

    def test_other_failure_of_the_swap_is_rolled_back_too(self):
        run = self.install(FAKE_MV_FAIL_FROM=".new-", FAKE_MV_FAIL_TO=self.app, FAKE_MV_FAIL_TEXT="Read-only file system")
        self.assertOldVersionBackAndRunning(run)
        self.assertIn("Read-only file system", run.err)
        self.assertNotIn("App Management", run.err)

    def test_state_directory_reaches_an_old_version_that_is_started_again(self):
        # The command line that starts it hands ZC_HOME on, as it does for a new version.
        state = os.path.join(self.mac.base, "zc home")
        run = self.install(FAKE_HELPER_SILENT=NEW, ZC_HOME=state)
        self.assertEqual(run.code, 1)
        calls = self.mac.calls()
        asked = calls.index("zonecloak %s status" % OLD)
        self.assertIn("note status-home " + state, calls[asked:asked + 3])
        self.assertEqual(self.mac.calls("open "), [])

    def test_old_version_that_was_not_running_is_not_started_after_a_rollback(self):
        os.remove(os.path.join(self.mac.fake, "running"))
        run = self.install(FAKE_HELPER_SILENT=NEW)
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertIsNone(self.mac.running())
        self.assertEqual(self.mac.calls("zonecloak %s status" % OLD), [])

    def test_old_copy_that_cannot_be_moved_back_is_pointed_to(self):
        run = self.install(FAKE_HELPER_SILENT=NEW, FAKE_MV_FAIL_FROM=".old-")
        self.assertEqual(run.code, 1)
        names = os.listdir(self.mac.applications)
        self.assertEqual(len(names), 1, names)
        self.assertTrue(names[0].startswith("ZoneCloak.app.old-"), names)
        old = os.path.join(self.mac.applications, names[0])
        self.assertEqual(version_of(old), OLD)
        self.assertIn("the old version could not be moved back; it is at: " + old, run.err)
        self.assertNoSystemPart()

    def test_swap_never_moves_into_something_that_appeared(self):
        # Between the two renames a directory turns up where the app belongs.
        run = self.install(FAKE_MV_REAPPEARS="/Applications/ZoneCloak.app")
        self.assertEqual(run.code, 1)
        names = sorted(os.listdir(self.mac.applications))
        self.assertEqual(len(names), 2, names)
        self.assertEqual(names[0], "ZoneCloak.app")
        self.assertTrue(names[1].startswith("ZoneCloak.app.old-"))
        self.assertEqual(os.listdir(self.app), [])                     # left alone, and nothing moved into it
        old = os.path.join(self.mac.applications, names[1])
        self.assertEqual(snapshot(old), {name[len("ZoneCloak.app/"):]: entry for name, entry in self.before.items()
                                         if name.startswith("ZoneCloak.app/")})
        self.assertIn("Something appeared at %s while the app was being placed" % self.app, run.err)
        self.assertIn("the old version is at: " + old, run.err)
        self.assertNoSystemPart()

    def interrupt(self, signal_number):
        env = self.mac.environment({"FAKE_HELPER_BLOCK": "1"})
        with open(self.installer, "rb") as handle:
            process = subprocess.Popen([BASH, "-s"], stdin=handle, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       env=env, start_new_session=True)
        blocked = os.path.join(self.mac.fake, "blocked")
        deadline = time.time() + 60
        while not os.path.exists(blocked) and process.poll() is None and time.time() < deadline:
            time.sleep(0.02)
        self.assertTrue(os.path.exists(blocked), "the installer never got to waiting for the helper")
        self.assertEqual(version_of(self.app), NEW)               # the swap has happened
        os.killpg(process.pid, signal_number)                     # as Ctrl-C does: the whole group gets it
        out, err = process.communicate(timeout=120)
        return Run(process.returncode, out.decode("utf-8"), err.decode("utf-8"))

    def test_interrupted_while_root_waits_for_the_helper_puts_everything_back(self):
        run = self.interrupt(signal.SIGINT)
        self.assertEqual(run.code, 130)
        self.assertOldVersionUntouched()
        self.assertEqual(self.mac.running(), self.app)
        self.assertEqual(os.listdir(self.mac.tmp), [])
        self.assertEqual(os.listdir(self.mac.root_tmp), [])
        self.assertIn("The installed version is running again", run.err)

    def test_terminated_while_root_waits_for_the_helper_puts_everything_back(self):
        run = self.interrupt(signal.SIGTERM)
        self.assertEqual(run.code, 143)
        self.assertOldVersionUntouched()
        self.assertEqual(self.mac.running(), self.app)
        self.assertEqual(os.listdir(self.mac.root_tmp), [])


class StoppedUpdateTests(LegacyUpdateTestCase):
    """An update that ends after the old version was asked to quit and before root changed
    anything: nothing is changed, but the app the person was using has to be running again."""

    def test_update_that_cannot_go_on_starts_the_old_version_again(self):
        self.mac.add_foreign_process()
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertIn("still running after 30 seconds; nothing was changed", run.err)
        self.assertIn("zonecloak %s quit --handover" % OLD, self.mac.calls())
        self.assertEqual(self.mac.running(), self.app)
        self.assertEqual(self.mac.calls("zonecloak %s status" % OLD), ["zonecloak %s status" % OLD])
        self.assertIn("The installed version is running again: " + self.app, run.err)
        self.assertEqual(self.mac.calls("sudo "), [])

    def test_old_version_that_cannot_be_started_again_is_pointed_to(self):
        self.mac.add_foreign_process()
        run = self.install(FAKE_NO_ANSWER=OLD, FAKE_WONT_START=OLD)
        self.assertEqual(run.code, 1)
        self.assertIn("could not be started again. Open it yourself: " + self.app, run.err)

    def test_interrupt_after_the_old_version_quit_starts_it_again(self):
        self.mac.add_foreign_process(blocks=True)
        release = os.path.join(self.mac.fake, "release")
        looked = os.path.join(self.mac.fake, "looked")
        write(release, "")
        with open(self.installer, "rb") as handle:
            process = subprocess.Popen([BASH, "-s"], stdin=handle, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       env=self.mac.environment({}), start_new_session=True)
        deadline = time.time() + 60
        while time.time() < deadline and process.poll() is None:
            if any(call.endswith("quit --handover") for call in self.mac.calls("zonecloak ")):
                break
            time.sleep(0.01)
        os.remove(release)
        if os.path.exists(looked):
            os.remove(looked)
        while time.time() < deadline and process.poll() is None and not os.path.exists(looked):
            time.sleep(0.01)
        self.assertIsNone(process.poll(), "the installer ended before it could be interrupted")
        os.killpg(process.pid, signal.SIGINT)
        write(release, "")
        _, err = process.communicate(timeout=120)
        self.assertEqual(process.returncode, 130)
        self.assertOldVersionUntouched()
        self.assertEqual(self.mac.running(), self.app)
        self.assertIn(b"The installed version is running again", err)
        self.assertEqual(os.listdir(self.mac.tmp), [])


class DoubtfulCopyTests(InstallTestCase):
    """What is at the place of the installed copy is only run when it says that it is ZoneCloak."""

    def test_copy_that_cannot_say_what_it_is_is_replaced_without_being_run(self):
        app = self.mac.make_app(self.mac.applications, OLD, with_helper=False)
        os.remove(os.path.join(app, "Contents", "Info.plist"))
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(app), NEW)
        self.assertEqual([call for call in self.mac.calls("zonecloak ") if not call.startswith("zonecloak %s " % NEW)], [])

    def test_running_copy_that_cannot_say_what_it_is_stops_the_update(self):
        app = self.mac.make_app(self.mac.applications, OLD, with_helper=False)
        os.remove(os.path.join(app, "Contents", "Info.plist"))
        self.mac.set_running(app)
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertEqual(self.mac.calls("zonecloak  "), [])
        self.assertTrue(os.path.isdir(app))
        self.assertIn("cannot be asked to quit", run.err)
        self.assertEqual(self.mac.calls("sudo "), [])

    def test_installation_that_another_copy_answers_for_says_so(self):
        # Somebody unpacked the archive by hand and runs the app from where it landed. That copy
        # holds the state directory, and it is that copy that answers.
        stray = self.mac.make_app(os.path.join(self.mac.home, "Downloads"), OLD, with_helper=False)
        self.mac.set_running(stray)
        self.mac.make_state()
        run = self.install(FAKE_WONT_START=NEW)
        self.assertEqual(run.code, 3)
        self.assertEqual(version_of(self.app), NEW)
        self.assertEqual(self.mac.running(), stray)
        self.assertNotIn("window is open", run.out)
        self.assertEqual([call for call in self.mac.calls() if call.endswith(" show")], [])
        self.assertIn("another copy of ZoneCloak is running", run.err)
        self.assertEqual(len(self.mac.calls("pgrep -f")), 21, "the agent in place was given some twenty seconds to take over")

    def test_copy_from_the_download_that_hands_over_is_waited_for(self):
        # The archive was opened before the installer ran, and that copy (0.3.1 or later) still
        # runs: it answers the first "status", and leaves the agent to launchd's job by itself a
        # few seconds after the job is loaded (review WINDOW-4). The installer waits for that, and
        # then the window it asks for is the installed agent's.
        stray = self.mac.make_app(os.path.join(self.mac.home, "Downloads"), NEW)
        self.mac.set_running(stray)
        self.mac.make_state()
        # Three more looks find the copy from the download; then the agent in place has taken over.
        write(os.path.join(self.mac.fake, "running.ttl"), "3\n")
        write(os.path.join(self.mac.fake, "running.next"), self.app + "\n")
        run = self.install(FAKE_WONT_START=NEW, FAKE_MIGRATES=NEW)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.running(), self.app)
        self.assertNotIn("another copy of ZoneCloak is running", run.err)
        self.assertIn("The ZoneCloak window is open.", run.out)
        calls = self.mac.calls()
        self.assertEqual([call for call in calls if call.endswith(" show")], ["zonecloak %s show" % NEW])
        # Seen running from its place at two looks in a row, a second apart: launchd's agent that
        # only came up to find the state directory held is gone again within a moment.
        asked = calls[self.index_of(calls, "zonecloak %s status" % NEW):calls.index("zonecloak %s show" % NEW)]
        looks = [call for call in asked if call.startswith(("pgrep -f", "sleep 1"))]
        self.assertEqual([call.split(" ")[0] for call in looks], ["pgrep"] + ["pgrep", "sleep"] * 3 + ["pgrep"])

    def test_agent_in_place_seen_only_for_a_moment_has_not_taken_over(self):
        # launchd starts the agent in place every ten seconds while another copy holds the state
        # directory; it leaves again at once. One look that happens to find it proves nothing.
        stray = self.mac.make_app(os.path.join(self.mac.home, "Downloads"), OLD, with_helper=False)
        self.mac.set_running(stray)
        self.mac.make_state()
        flicker = os.path.join(self.mac.root, "bin", "pgrep")
        os.rename(flicker, flicker + ".steady")
        write(flicker, '#!/bin/bash\n# The agent in place is there at every fifth look, and only then.\n'
                       'count="$(cat "$ZC_FAKE/looks" 2>/dev/null || echo 0)"\necho $((count + 1)) >"$ZC_FAKE/looks"\n'
                       'printf \'pgrep %s\\n\' "$*" >>"$ZC_FAKE/calls.log"\n'
                       'if [ $((count % 5)) -eq 4 ]; then echo 4243; exit 0; fi\nexit 1\n')
        os.chmod(flicker, 0o755)
        run = self.install(FAKE_WONT_START=NEW)
        self.assertEqual(run.code, 3)
        self.assertIn("another copy of ZoneCloak is running", run.err)
        self.assertEqual([call for call in self.mac.calls() if call.endswith(" show")], [])

    def test_copy_that_is_not_running_and_cannot_be_run_is_replaced(self):
        app = self.mac.make_app(self.mac.applications, OLD, with_helper=False)
        run = self.install(FAKE_BROKEN=OLD)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(app), NEW)
        self.assertIn("cannot be run (exit status 126) and nothing runs from it", run.err)

    def test_copy_that_the_system_ends_at_once_is_replaced(self):
        app = self.mac.make_app(self.mac.applications, OLD, with_helper=False)
        run = self.install(FAKE_KILLED=OLD)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(app), NEW)
        self.assertIn("cannot be run (exit status 137) and nothing runs from it", run.err)

    def test_running_copy_whose_program_cannot_be_run_still_stops_the_update(self):
        app = self.mac.make_app(self.mac.applications, OLD, with_helper=False)
        self.mac.set_running(app)
        run = self.install(FAKE_BROKEN=OLD)
        self.assertEqual(run.code, 1)
        self.assertEqual(version_of(app), OLD)
        self.assertIn("did not quit (exit status 126); nothing was changed", run.err)


# ---------------------------------------------------------------------------------------------
# install.sh: a Mac that has ZoneCloak 0.3
# ---------------------------------------------------------------------------------------------

class CurrentUpdateTests(InstallTestCase):
    def setUp(self):
        super().setUp()
        self.mac.install_current(OLD)
        self.mac.make_state()
        self.old_helper = read(self.mac.helper)
        self.old_pin = read(os.path.join(self.mac.helper_data, "pin"))
        self.old_helper_pin = read(os.path.join(self.mac.helper_pub, "helper.pin"))
        self.before = snapshot(self.mac.applications)
        self.system_before = snapshot(self.mac.library)

    def test_update_replaces_the_app_and_the_helper_and_keeps_the_helpers_record(self):
        record = os.path.join(self.mac.helper_data, "record.json")
        write(record, '{"schemaVersion":2}\n')
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)
        self.assertEqual(read(self.mac.helper), read(os.path.join(self.app, "Contents", "Library", "Helpers", HELPER)))
        self.assertNotEqual(read(self.mac.helper), self.old_helper)
        self.assertEqual(read(os.path.join(self.mac.helper_pub, "helper.pin")), code_hash(self.mac.helper) + "\n")
        self.assertEqual(read(record), '{"schemaVersion":2}\n', "what the helper recorded is the helper's")
        calls = self.mac.calls()
        # The agent leaves launchd before root starts, and comes back after the new helper answers.
        out = self.index_of(calls, "launchctl bootout gui/501/" + AGENT)
        self.assertLess(out, self.index_of(calls, "sudo "))
        self.assertLess(self.index_of(calls, "launchctl bootout system/" + HELPER), self.index_of(calls, "launchctl bootstrap system "))
        self.assertLess(self.index_of(calls, "helper %s admin status --json" % NEW), self.index_of(calls, "launchctl bootstrap gui/501 "))
        self.assertEqual(self.mac.job("system", HELPER), self.mac.daemon_plist)
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        self.assertEqual(self.mac.running(), self.app)
        # Nothing parked is left next to what replaced it.
        self.assertEqual(sorted(self.mac.system_parts()), sorted([
            os.path.join("PrivilegedHelperTools", HELPER), os.path.join("LaunchDaemons", HELPER + ".plist"),
            os.path.join("Application Support", HELPER), os.path.join("Application Support", HELPER + ".pub")]))
        self.assertEqual(os.listdir(self.mac.applications), ["ZoneCloak.app"])
        # A 0.3 version is not asked anything a 0.2 version would be.
        self.assertEqual([call for call in calls if call.startswith("zonecloak %s " % OLD)], [])

    def test_helper_that_never_answers_brings_the_earlier_installation_back(self):
        run = self.install(FAKE_HELPER_SILENT=NEW)
        self.assertEqual(run.code, 1)
        self.assertEqual(snapshot(self.mac.applications), self.before)
        self.assertEqual(snapshot(self.mac.library), self.system_before)
        self.assertEqual(read(self.mac.helper), self.old_helper)
        self.assertEqual(read(os.path.join(self.mac.helper_data, "pin")), self.old_pin)
        self.assertEqual(read(os.path.join(self.mac.helper_pub, "helper.pin")), self.old_helper_pin)
        # The helper and the agent that ran before run again.
        self.assertEqual(self.mac.job("system", HELPER), self.mac.daemon_plist)
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        self.assertEqual(self.mac.running(), self.app)
        self.assertIn("The system helper that ran before is running again.", run.err)
        self.assertIn("ZoneCloak is running again.", run.err)
        self.assertIsNotNone(self.mac.right(), "the right of the earlier installation stays")
        # The earlier helper's record is its own, and it goes on with it: nothing is restored.
        self.assertEqual(self.mac.calls("helper %s admin restore-all" % NEW), [])

    def test_app_opened_by_hand_that_does_not_quit_changes_nothing(self):
        run = self.install(FAKE_AGENT_LINGERS="1", FAKE_QUIT_LIES=OLD)
        self.assertEqual(run.code, 1)
        self.assertIn("ZoneCloak was still running after 30 seconds; nothing was changed", run.err)
        self.assertEqual(self.mac.calls("sudo "), [])
        self.assertEqual(snapshot(self.mac.applications), self.before)
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist, "the agent this script took out is back")

    def test_migration_file_is_not_handed_over_for_a_current_installation(self):
        # Left by an earlier run that stopped at sudo's prompt: only the run that saw 0.2 hands
        # its list over. It is said once, and the file goes (review INST-4).
        migration = os.path.join(self.mac.state_dir, "migrated-protected.json")
        write(migration, '{"protectedApps":[{"bundleID":"a.b","bundlePath":"/Applications/Old.app"}]}\n')
        run = self.install()
        self.assertEqual(run.code, 3, run.err)
        self.assertIsNone(self.mac.protected())
        self.assertEqual(self.mac.calls("helper %s admin set-protected" % NEW), [])
        self.assertIn("An earlier installation did not hand the apps of the 0.2 rules to the system helper", run.err)
        self.assertFalse(os.path.lexists(migration))
        again = self.install()
        self.assertEqual(again.code, 0, again.err)

    def test_empty_migration_file_of_an_earlier_run_goes_without_a_word(self):
        migration = os.path.join(self.mac.state_dir, "migrated-protected.json")
        write(migration, '{"protectedApps":[]}\n')
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertNotIn("0.2 rules", run.err)
        self.assertFalse(os.path.lexists(migration))

    def test_operation_not_permitted_does_not_ask_for_a_quit_that_launchd_undoes(self):
        # launchd runs the earlier version again once everything is put back, and starts it again
        # right after a quit from the menu bar (KeepAlive): "quit it first" would promise what does
        # not hold. It runs on from the Trash, and the next run takes its job out of launchd, which
        # stops it (review INSTALL-5; field review INST-5). (The helper's own parked copy is moved
        # aside first, under another name.)
        run = self.install(FAKE_MV_FAIL_TO="ZoneCloak.app.old-")
        self.assertEqual(run.code, 1)
        self.assertEqual(snapshot(self.mac.applications), self.before)
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        self.assertIn("ZoneCloak is running again.", run.err)
        self.assertIn("App Management", run.err)
        self.assertIn("「App 管理」", run.err)
        self.assertIn("Drag %s to the Trash and run this command again; this installer stops the copy that is still running" % self.app,
                      run.err)
        self.assertIn("请把 %s 拖进废纸篓，然后重新运行本命令；还在运行的那一份由本安装器停下" % self.app, run.err)
        self.assertNotIn("menu-bar", run.err)
        self.assertNotIn("菜单栏", run.err)
        self.assertIn("there is no need to give the terminal that permission", run.err)
        self.assertNotRegex(run.err, r"(?i)\b(grant|allow|enable|turn on)\b[^.]*\bterminal\b")

    def test_the_run_after_the_app_went_to_the_trash_stops_the_copy_that_still_runs(self):
        # What the message above promises: the app was dragged to the Trash while launchd's agent
        # ran from it; this run takes the agent's job out of launchd before anything else.
        shutil.rmtree(self.app)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        calls = self.mac.calls()
        self.assertLess(self.index_of(calls, "launchctl bootout gui/501/" + AGENT), self.index_of(calls, "sudo "))
        self.assertEqual(self.mac.running(), self.app, "the new version's agent, started by launchd")
        self.assertEqual(version_of(self.app), NEW)


# ---------------------------------------------------------------------------------------------
# install.sh: a copy of the app that was opened before any installer ran (field review INST-1)
# ---------------------------------------------------------------------------------------------

# ---------------------------------------------------------------------------------------------
# update-root.sh: the same root part, started by the helper through launchd, with nobody there
# ---------------------------------------------------------------------------------------------

UPDATE_RESULT = re.compile(
    r"\Azonecloak-update 1\n"
    r"version=([0-9]+(?:\.[0-9]+)*(?:-[A-Za-z0-9.]+)?|)\n"
    r"sha256=([0-9a-f]{64}|)\n"
    r"outcome=(installed|rolled-back|failed)\n"
    r"reason=(none|check|helper-files|app-management|app-swap|helper-start|agent-restart|interrupted)\n"
    r"time=([0-9]+)\n\Z")
# What the app's own reader (UpdateResult.parse in Sources/ZCCore/HelperUpdate.swift) accepts, matched
# in full: character for character the pattern UpdateResultScriptTests.swiftAccepts holds the Swift
# parser to. A result the script writes for a release (the only kind the helper hands it) with a
# checksum must be one of these, or the agent would never read it. (Without either the app reads
# no result, by design.)
SWIFT_UPDATE_RESULT = re.compile(
    r"zonecloak-update 1\nversion=(?:0|[1-9][0-9]{0,3})\.(?:0|[1-9][0-9]{0,3})\.(?:0|[1-9][0-9]{0,3})\nsha256=[0-9a-f]{64}\n(?:outcome=installed\nreason=none|outcome=(?:rolled-back|failed)\nreason=(?!none\n)[a-z][a-z-]{0,39})\ntime=(?:0|[1-9][0-9]{0,11})\n")
UPDATE_LEAVES = tuple(os.path.join("Application Support", name) for name in (
    os.path.join(HELPER, "update"), os.path.join(HELPER + ".pub", "update.result")))


class UpdateModeTestCase(ScriptTestCase):
    """A 0.3 installation of OLD with its agent running, and an update to NEW prepared the way the
    helper prepares one. update() runs the new build's update-root.sh as launchd would."""

    def setUp(self):
        super().setUp()
        self.app = self.mac.install_current(OLD)
        self.mac.make_state()
        self.record = os.path.join(self.mac.helper_data, "record.json")
        write(self.record, '{"schemaVersion":2}\n')
        self.before = snapshot(self.mac.applications), self.system()
        self.old_helper = read(self.mac.helper)
        self.script, self.payload, self.sha = self.mac.stage_update(NEW)
        self.marker = os.path.join(self.mac.helper_data, "update.marker")
        self.result_file = os.path.join(self.mac.helper_pub, "update.result")
        self.assertEqual(read(self.script), update_root_text())

    def system(self):
        """The helper's files, without what an update brings with it and leaves behind for the
        helper (its stage with the marker next to it, and its result)."""
        return {name: entry for name, entry in snapshot(self.mac.library).items() if not name.startswith(UPDATE_LEAVES)}

    def arguments(self, **changes):
        values = {"zip": self.payload, "sha": self.sha, "version": NEW, "uid": "501", "root": self.mac.root,
                  "old": "current", "mode": "update"}
        values.update(changes)
        return [values[name] for name in ("zip", "sha", "version", "uid", "root", "old", "mode")]

    def update(self, job=True, arguments=None, **changes):
        run = self.mac.run_update(self.script, *(arguments or self.arguments()), job=job, **changes)
        self.assertNotIn("\x1b", run.out + run.err)
        return run

    def result(self):
        self.assertTrue(os.path.isfile(self.result_file), "no result was written")
        found = UPDATE_RESULT.match(read(self.result_file))
        self.assertIsNotNone(found, "not a result:\n" + read(self.result_file))
        if found.group(2) and re.fullmatch(r"(?:0|[1-9][0-9]{0,3})(?:\.(?:0|[1-9][0-9]{0,3})){2}", found.group(1)):
            self.assertIsNotNone(SWIFT_UPDATE_RESULT.fullmatch(read(self.result_file)),
                                 "not a result the app reads:\n" + read(self.result_file))
        return dict(zip(("version", "sha256", "outcome", "reason", "time"), found.groups()))

    def assertFinished(self, run, outcome, reason, job=True, version=NEW, sha=None):
        """What every way out of an update leaves: the result, no marker, the job out of launchd
        (which ends the process: nothing runs after that), and nothing of root's own temporary
        files."""
        result = self.result()
        self.assertEqual((result["outcome"], result["reason"]), (outcome, reason), run.err)
        self.assertEqual((result["version"], result["sha256"]), (version, self.sha if sha is None else sha))
        self.assertLess(abs(time.time() - int(result["time"])), 600)
        self.assertEqual(mode_of(self.result_file), 0o644)
        self.assertEqual(sorted(os.listdir(self.mac.helper_pub)), ["helper.pin", "update.result"])
        self.assertFalse(os.path.lexists(self.marker), "the marker of a running update was left")
        self.assertIsNone(self.mac.job("system", UPDATE_JOB))
        self.assertEqual(self.mac.calls()[-1], "launchctl bootout system/" + UPDATE_JOB)
        self.assertEqual(os.listdir(self.mac.root_tmp), [])
        if job:
            self.assertEqual(run.code, -signal.SIGKILL, "launchd ends the job when it is booted out")
        # Nobody is at a terminal: nothing that tells a person what to type or to drag.
        for advice in ("Trash", "curl", "uninstall", "Drag", "run this command"):
            self.assertNotIn(advice, run.out + run.err)

    def assertOldInstallation(self, record='{"schemaVersion":2}\n'):
        self.assertEqual(snapshot(self.mac.applications), self.before[0])
        self.assertEqual(self.system(), self.before[1])
        self.assertEqual(read(self.record), record)
        self.assertEqual(self.mac.job("system", HELPER), self.mac.daemon_plist)
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        self.assertIsNotNone(self.mac.right())

    def assertNewInstallation(self):
        self.assertEqual(os.listdir(self.mac.applications), ["ZoneCloak.app"])
        self.assertEqual(version_of(self.app), NEW)
        self.assertEqual(read(self.mac.helper), read(os.path.join(self.app, "Contents", "Library", "Helpers", HELPER)))
        self.assertNotEqual(read(self.mac.helper), self.old_helper)
        self.assertEqual(read(os.path.join(self.mac.helper_data, "pin")), code_hash(self.app) + "\n")
        self.assertEqual(read(os.path.join(self.mac.helper_data, "owner")), "501\n")
        self.assertEqual(read(os.path.join(self.mac.helper_pub, "helper.pin")), code_hash(self.mac.helper) + "\n")
        self.assertEqual(self.mac.job("system", HELPER), self.mac.daemon_plist)
        self.assertEqual(os.listdir(os.path.dirname(self.mac.helper)), [HELPER])
        self.assertEqual(os.listdir(os.path.dirname(self.mac.daemon_plist)), [HELPER + ".plist"])

    def agent(self):
        """The version the agent's process was started from, and its process number."""
        pid = os.path.join(self.mac.fake, "agent.pid")
        return read(os.path.join(self.mac.fake, "agent.version")).strip(), read(pid).strip() if os.path.exists(pid) else "4242"

    def changes(self):
        """The recorded calls that change something: anything but root's own temporary directory,
        the result, and the update's own job leaving launchd."""
        found = []
        for call in self.mac.calls():
            if "/private/var/tmp/zonecloak-install." in call.split(" -> ")[-1] or "update.result" in call:
                continue
            if call.startswith(("chown ", "mv ", "security authorizationdb write", "security authorizationdb remove",
                                "launchctl bootstrap", "launchctl kickstart", "launchctl enable", "launchctl disable")):
                found.append(call)
            elif call == "launchctl bootout system/" + HELPER or call.startswith("launchctl bootout gui/"):
                found.append(call)
        return found


class UpdateModeTests(UpdateModeTestCase):
    def test_update_replaces_helper_and_app_and_starts_the_agent_again(self):
        # SUDO_UID says nothing here: nobody ran sudo, and the owner is the one root recorded.
        run = self.update(SUDO_UID="999", SUDO_USER="somebody")
        self.assertFinished(run, "installed", "none")
        self.assertNewInstallation()
        self.assertEqual(read(self.record), '{"schemaVersion":2}\n', "what the helper recorded is the helper's")
        self.assertEqual(self.agent(), (NEW, "4243"), "the agent is a new process, from the new app")
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        calls = self.mac.calls()
        order = [self.index_of(calls, prefix) for prefix in (
            "launchctl bootout system/" + HELPER, "launchctl bootstrap system ", "helper %s admin status --json" % NEW,
            "launchctl print gui/501", "launchctl kickstart -k gui/501/" + AGENT, "launchctl bootout system/" + UPDATE_JOB)]
        self.assertEqual(order, sorted(order))
        self.assertEqual(self.mac.calls("launchctl kickstart"), ["launchctl kickstart -k gui/501/" + AGENT])
        self.assertEqual(self.mac.calls("sudo"), [])
        self.assertEqual(self.mac.calls("pgrep"), [], "the process list would show the old agent and call it new")
        self.assertEqual(self.mac.calls("helper %s admin thaw" % NEW) + self.mac.calls("helper %s admin thaw" % OLD), [])
        self.assertEqual(self.mac.calls("helper %s admin restore-all" % NEW) + self.mac.calls("helper %s admin restore-all" % OLD), [])

    def test_parked_old_app_goes_only_after_the_agent_started_again(self):
        # Until then the agent runs from it, and a failure moves it back.
        run = self.update()
        self.assertFinished(run, "installed", "none")
        notes = self.mac.calls("note kickstart-siblings ")
        self.assertEqual(len(notes), 1)
        self.assertRegex(notes[0], r"^note kickstart-siblings \./ZoneCloak\.app \./ZoneCloak\.app\.old-[0-9]+$")
        self.assertEqual(os.listdir(self.mac.applications), ["ZoneCloak.app"])

    def test_it_exits_by_itself_when_it_is_not_launchds_job(self):
        # Started by hand (or by a test on a Mac): taking a job out of launchd that is not there
        # fails, and the script ends with its own status.
        run = self.update(job=False)
        self.assertEqual(run.code, 0, run.err)
        self.assertFinished(run, "installed", "none", job=False)
        self.assertNewInstallation()

    def test_old_copy_that_cannot_be_deleted_is_said_without_advice_for_a_person(self):
        # Installed all the same; what stays is named once, and nobody is told to drag anything.
        run = self.update(job=False, FAKE_RM_FAIL="ZoneCloak.app.old-")
        self.assertEqual(run.code, 3, run.err)
        self.assertFinished(run, "installed", "none", job=False)
        left = [name for name in os.listdir(self.mac.applications) if name != "ZoneCloak.app"]
        self.assertEqual(len(left), 1)
        self.assertEqual(run.err.count("An old copy could not be deleted: " + os.path.join(self.mac.applications, left[0])), 1, run.err)
        self.assertEqual(run.err.count(left[0]), 1, "said once")
        self.assertEqual(version_of(self.app), NEW)

    def kill_while_it_waits_for_the_new_helper(self):
        """An update that ends without a word (SIGKILL, the power): the swap has happened, and
        nothing of what it parked was put back or taken away."""
        process = self.mac.start_update(self.script, *self.arguments(), FAKE_HELPER_BLOCK="1")
        blocked = os.path.join(self.mac.fake, "blocked")
        deadline = time.time() + 60
        while not os.path.exists(blocked) and process.poll() is None and time.time() < deadline:
            time.sleep(0.02)
        self.assertTrue(os.path.exists(blocked), "the update never got to waiting for the new helper")
        os.killpg(process.pid, signal.SIGKILL)
        process.communicate(timeout=60)
        os.remove(blocked)
        os.remove(os.path.join(self.mac.fake, "update-job.pid"))
        self.assertTrue(os.path.exists(self.marker))
        self.assertFalse(os.path.exists(self.result_file))
        tools, daemons = os.path.dirname(self.mac.helper), os.path.dirname(self.mac.daemon_plist)
        self.assertEqual(len(os.listdir(tools)), 2, "the old helper is parked next to the new one")
        self.assertEqual(len(os.listdir(daemons)), 2)
        self.assertEqual(len(os.listdir(self.mac.applications)), 2)
        self.assertEqual(len(os.listdir(self.mac.root_tmp)), 1)

    def test_update_that_was_killed_and_is_run_again_leaves_nothing_parked(self):
        # The helper finds its marker without a job and starts the same update once more: that
        # run completes, and takes away what the first one parked (the old helper's program and
        # job file under the names this part gives them, the old app, root's own copy).
        self.kill_while_it_waits_for_the_new_helper()
        run = self.update()
        self.assertFinished(run, "installed", "none")
        self.assertNewInstallation()
        self.assertEqual(self.agent()[0], NEW)

    def test_what_is_not_this_parts_own_next_to_the_helper_stays(self):
        # Only the names this part gives (a process number after .old- or .new-): other software
        # keeps its helpers and jobs in the same two directories.
        tools, daemons = os.path.dirname(self.mac.helper), os.path.dirname(self.mac.daemon_plist)
        kept = [os.path.join(tools, "com.example.helper"), os.path.join(tools, ".%s.old-mine" % HELPER),
                os.path.join(tools, ".%s.old-" % HELPER), os.path.join(tools, ".%s.older-12" % HELPER),
                os.path.join(tools, ".%s.old-12x" % HELPER), os.path.join(tools, "%s.old-12" % HELPER),
                os.path.join(daemons, "com.example.helper.plist"), os.path.join(daemons, ".%s.plist.new-x1" % HELPER),
                os.path.join(daemons, ".com.example.plist.old-12")]
        gone = [os.path.join(tools, ".%s.old-12" % HELPER), os.path.join(tools, ".%s.new-345" % HELPER),
                os.path.join(daemons, ".%s.plist.old-12" % HELPER), os.path.join(daemons, ".%s.plist.new-345" % HELPER)]
        for path in kept + gone:
            write(path, "x\n")
        os.mkdir(os.path.join(tools, ".%s.old-77" % HELPER))     # not a file: not what this part parks
        self.before = snapshot(self.mac.applications), self.system()
        run = self.update()
        self.assertFinished(run, "installed", "none")
        for path in kept:
            self.assertTrue(os.path.exists(path), path)
        for path in gone:
            self.assertFalse(os.path.lexists(path), path)
        self.assertTrue(os.path.isdir(os.path.join(tools, ".%s.old-77" % HELPER)))

    def test_failed_update_leaves_what_an_earlier_run_parked(self):
        # Only a run that completes clears up after an earlier one: a failure puts back its own
        # and touches nothing else.
        tools = os.path.dirname(self.mac.helper)
        write(os.path.join(tools, ".%s.old-12" % HELPER), "x\n")
        self.before = snapshot(self.mac.applications), self.system()
        run = self.update(FAKE_HELPER_SILENT=NEW)
        self.assertFinished(run, "rolled-back", "helper-start")
        self.assertOldInstallation()

    def test_the_record_is_kept_before_the_old_helper_stops(self):
        # Seen from the first thing the new helper is asked: root's stage holds the old record.
        probe = os.path.join(self.mac.base, "kept")
        stub = os.path.join(self.mac.root, "bin", "launchctl")
        real = stub + ".real"
        os.rename(stub, real)
        write(stub, '#!/bin/bash\nif [ "$1 $2" = "bootout system/%s" ]; then cat "%s"/zonecloak-install.*/saved-record.json >"%s" 2>/dev/null; fi\n'
              'exec "%s" "$@"\n' % (HELPER, self.mac.root_tmp, probe, real))
        os.chmod(stub, 0o755)
        run = self.update()
        self.assertFinished(run, "installed", "none")
        self.assertEqual(read(probe), '{"schemaVersion":2}\n')

    def test_nobody_logged_in_installs_and_starts_no_agent(self):
        run = self.update(FAKE_NOBODY_LOGGED_IN="1")
        self.assertFinished(run, "installed", "none")
        self.assertNewInstallation()
        self.assertEqual(self.mac.calls("launchctl kickstart"), [])
        self.assertEqual(self.mac.calls("launchctl print gui/"), ["launchctl print gui/501"])
        self.assertIn("nobody is logged in", run.out)

    def test_no_agent_in_launchd_installs_and_starts_none(self):
        os.remove(os.path.join(self.mac.fake, "launchd", "gui", AGENT))
        run = self.update()
        self.assertFinished(run, "installed", "none")
        self.assertNewInstallation()
        self.assertEqual(self.mac.calls("launchctl kickstart"), [])
        self.assertEqual(self.mac.calls("launchctl print gui/"), ["launchctl print gui/501", "launchctl print gui/501/" + AGENT])
        self.assertIsNone(self.mac.job("gui", AGENT))

    def test_agent_without_a_process_counts_as_started_once_it_has_one(self):
        # launchd has the job, but its process is gone for the moment: any process is a new one.
        os.remove(os.path.join(self.mac.fake, "running"))
        run = self.update()
        self.assertFinished(run, "installed", "none")
        self.assertEqual(self.agent()[0], NEW)

    # -- refused before anything is touched -------------------------------------------------------

    def refused(self, run, outcome="rolled-back", **expected):
        self.assertFinished(run, outcome, "check", **expected)
        self.assertEqual(self.changes(), [], "refused, and yet something was changed")
        self.assertEqual(snapshot(self.mac.applications), self.before[0])
        self.assertEqual(self.system(), self.before[1])
        self.assertEqual(self.agent(), (OLD, "4242"))

    def test_another_owner_than_the_recorded_one_is_refused(self):
        run = self.update(arguments=self.arguments(uid="502"))
        self.refused(run)
        self.assertIn("This update is not for the account the system helper serves", run.err)
        self.assertEqual(self.mac.calls("ditto"), [], "not even unpacked")

    def test_owner_record_that_is_missing_or_no_file_is_refused(self):
        owner = os.path.join(self.mac.helper_data, "owner")
        os.remove(owner)
        self.before = snapshot(self.mac.applications), self.system()
        run = self.update()
        self.refused(run)
        self.assertIn("This update is not for the account the system helper serves", run.err)

    def test_owner_record_that_is_a_link_is_refused(self):
        owner = os.path.join(self.mac.helper_data, "owner")
        os.rename(owner, owner + ".real")
        os.symlink(owner + ".real", owner)
        self.before = snapshot(self.mac.applications), self.system()
        self.refused(self.update())

    def test_root_and_what_is_no_user_are_no_owner(self):
        for uid in ("0", "", "501x", "-1"):
            with self.subTest(uid=uid):
                write(self.marker, "again\n")
                write(os.path.join(self.mac.helper_data, "owner"), uid + "\n")
                self.before = snapshot(self.mac.applications), self.system()
                self.refused(self.update(arguments=self.arguments(uid=uid)))

    def test_helper_that_is_not_in_launchd_is_no_installation_to_update(self):
        os.remove(os.path.join(self.mac.fake, "launchd", "system", HELPER))
        run = self.update()
        # Nothing was changed, but no helper answers: that is not "as it was and running".
        self.assertFinished(run, "failed", "check")
        self.assertEqual(self.changes(), [])
        self.assertEqual(self.system(), self.before[1])
        self.assertIn("there is no installation to update", run.err)
        self.assertEqual(self.mac.calls("helper %s admin thaw" % OLD), ["helper %s admin thaw" % OLD])

    def test_missing_app_is_no_installation_to_update(self):
        shutil.rmtree(self.app)
        self.before = snapshot(self.mac.applications), self.system()
        run = self.update()
        self.refused(run)
        self.assertIn("there is no installation to update", run.err)
        self.assertEqual(os.listdir(self.mac.applications), [])

    def test_app_that_is_not_zonecloak_is_left_alone(self):
        for identifier in ("com.example.other", ""):
            with self.subTest(identifier=identifier):
                write(self.marker, "again\n")
                write(os.path.join(self.app, "Contents", "Info.plist"), INFO_PLIST.format(identifier=identifier, version=OLD))
                self.before = snapshot(self.mac.applications), self.system()
                run = self.update()
                self.refused(run)
                self.assertIn("is not ZoneCloak; it was left alone", run.err)

    def test_missing_helper_program_or_job_file_is_no_installation_to_update(self):
        for path in (self.mac.helper, self.mac.daemon_plist):
            with self.subTest(path=os.path.basename(path)):
                write(self.marker, "again\n")
                os.rename(path, path + ".away")
                self.before = snapshot(self.mac.applications), self.system()
                run = self.update()
                self.assertFinished(run, "failed" if path == self.mac.helper else "rolled-back", "check")
                self.assertEqual(self.changes(), [])
                self.assertEqual(self.system(), self.before[1])
                os.rename(path + ".away", path)

    def test_mac_without_zonecloak_gets_nothing(self):
        mac = FakeMac()
        self.addCleanup(mac.destroy)
        archive, sha = mac.make_release()
        script = os.path.join(mac.base, "update-root.sh")
        write(script, update_root_text())
        run = mac.run_update(script, archive, sha, NEW, "501", mac.root, "current", "update")
        self.assertEqual(run.code, -signal.SIGKILL)
        self.assertEqual(mac.system_parts(), [], "not even a directory for the result")
        self.assertEqual(os.listdir(mac.applications), [])
        self.assertEqual(os.listdir(mac.root_tmp), [])
        self.assertEqual(mac.calls()[-1], "launchctl bootout system/" + UPDATE_JOB)

    def test_archive_with_another_checksum_is_refused(self):
        with open(self.payload, "ab") as handle:
            handle.write(b"\0" * 512)
        run = self.update()
        self.refused(run)
        self.assertIn("The checksum of root's copy does not match", run.err)

    def test_missing_archive_is_refused(self):
        os.remove(self.payload)
        self.before = snapshot(self.mac.applications), self.system()
        self.refused(self.update())

    def test_signature_that_does_not_verify_is_refused(self):
        run = self.update(FAKE_CODESIGN_FAIL_MATCH="/private/var/tmp/")
        self.refused(run)
        self.assertIn("The code signature did not verify", run.err)

    def test_entitlement_that_is_not_allowed_is_refused(self):
        for entitlement, match in (("com.apple.security.cs.disable-library-validation", "unpacked/ZoneCloak.app"),
                                   ("com.apple.security.network.client", "unpacked/ZoneCloak.app"),
                                   ("com.apple.security.automation.apple-events", "Helpers/" + HELPER)):
            with self.subTest(entitlement=entitlement, match=match):
                write(self.marker, "again\n")
                run = self.update(FAKE_ENTITLEMENT=entitlement, FAKE_ENTITLEMENT_MATCH=match)
                self.refused(run)
                self.assertIn("it carries the entitlement " + entitlement, run.err)

    def test_what_is_no_checksum_or_no_version_is_written_nowhere(self):
        long_version = "1." * 16 + "1"
        self.assertEqual(len(long_version), 33)
        cases = [({"sha": "A" * 64}, NEW, ""), ({"sha": self.sha[:63]}, NEW, ""), ({"sha": self.sha + "0"}, NEW, ""),
                 ({"sha": self.sha[:60] + "\nx=y"}, NEW, ""), ({"sha": ""}, NEW, "")]
        cases += [({"version": version}, "", self.sha) for version in (
            "", "v1.0", "1.0\noutcome=installed", "1.0 ", "1..0", ".1", "1.", "1.0-", "1.0-rc_1", "1.0+build", "1.0-a-b", "-dev",
            "1.0/../x", "$(id)", long_version)]
        for changes, version, sha in cases:
            with self.subTest(changes=changes):
                write(self.marker, "again\n")
                run = self.update(arguments=self.arguments(**changes))
                self.refused(run, version=version, sha=sha)
                self.assertEqual(self.mac.calls("ditto"), [])

    def test_versions_a_release_can_have_are_taken(self):
        # Seen in the result of a run that stops at the checksum, which comes after.
        for version in ("0.4.0", "1", "10.20.30", "0.4.1-dev", "1.2.3-rc.1", "1." * 15 + "12"):
            with self.subTest(version=version):
                write(self.marker, "again\n")
                run = self.update(arguments=self.arguments(version=version, sha="0" * 64))
                self.refused(run, version=version, sha="0" * 64)

    def test_mode_that_is_neither_is_refused_at_once(self):
        run = self.update(arguments=self.arguments(mode="upgrade"))
        self.assertEqual(run.code, 1)
        self.assertIn("not a mode of this part: upgrade", run.err)
        self.assertEqual(self.mac.calls(), [])
        self.assertFalse(os.path.exists(self.result_file))
        self.assertTrue(os.path.exists(self.marker))

    def test_install_mode_from_this_file_still_wants_sudo(self):
        # The same text as in install.sh: without MODE it is the installer's root part, which
        # runs through sudo only. Nothing is touched, and nothing of an update happens.
        for arguments in (self.arguments()[:6], self.arguments(mode="install"), self.arguments(mode="")):
            with self.subTest(arguments=arguments[6:]):
                run = self.update(arguments=arguments)
                self.assertEqual(run.code, 1)
                self.assertIn("this part runs through sudo only", run.err)
                self.assertEqual(self.mac.calls(), [])
                self.assertFalse(os.path.exists(self.result_file))

    # -- failures after something was changed: everything goes back -------------------------------

    def test_helper_program_that_cannot_be_replaced_leaves_the_old_installation(self):
        run = self.update(FAKE_MV_FAIL_FROM="PrivilegedHelperTools/" + HELPER, FAKE_MV_FAIL_TO=".old-", FAKE_MV_FAIL_TEXT="Read-only file system")
        self.assertFinished(run, "rolled-back", "helper-files")
        self.assertOldInstallation()
        self.assertNotIn("launchctl bootout system/" + HELPER, self.mac.calls(), "the old helper was never stopped")
        self.assertEqual(self.agent(), (OLD, "4242"))

    def test_right_that_cannot_be_written_leaves_the_old_installation(self):
        run = self.update(FAKE_SECURITY_WRITE_EXIT="1")
        self.assertFinished(run, "rolled-back", "helper-files")
        self.assertOldInstallation()

    def test_app_management_protection_is_named_and_the_old_version_runs_on(self):
        run = self.update(FAKE_MV_FAIL_FROM=self.app, FAKE_MV_FAIL_TO="ZoneCloak.app.old-")
        self.assertFinished(run, "rolled-back", "app-management")
        self.assertOldInstallation()
        self.assertNotIn("launchctl bootout system/" + HELPER, self.mac.calls(), "the old helper was never stopped")
        self.assertEqual(self.mac.calls("launchctl kickstart"), [])
        self.assertEqual(self.agent(), (OLD, "4242"))
        self.assertIn("The installed version could not be moved aside: the App Management protection of macOS did not allow it", run.err)
        self.assertIn("Operation not permitted", run.err)

    def test_app_that_cannot_be_moved_for_another_reason(self):
        run = self.update(FAKE_MV_FAIL_FROM=self.app, FAKE_MV_FAIL_TO="ZoneCloak.app.old-", FAKE_MV_FAIL_TEXT="Read-only file system")
        self.assertFinished(run, "rolled-back", "app-swap")
        self.assertOldInstallation()

    def test_placed_app_that_is_not_what_was_checked_goes_again(self):
        run = self.update(FAKE_CDHASH_OTHER_MATCH="/Applications/ZoneCloak.app")
        self.assertFinished(run, "rolled-back", "app-swap")
        self.assertOldInstallation()

    def test_new_helper_that_does_not_answer_brings_the_old_one_back(self):
        run = self.update(FAKE_HELPER_SILENT=NEW)
        self.assertFinished(run, "rolled-back", "helper-start")
        self.assertOldInstallation()
        self.assertEqual(len(self.mac.calls("helper %s admin status --json" % NEW)), 30)
        # The old helper is asked whether it is back, and it is: nothing more is done to it.
        self.assertEqual(len(self.mac.calls("helper %s admin status --json" % OLD)), 1)
        self.assertEqual(self.mac.calls("launchctl kickstart"), [])
        self.assertEqual(self.mac.calls("helper %s admin thaw" % OLD), [])
        # An earlier helper's record is its own: no new helper is asked to put anything back.
        self.assertEqual(self.mac.calls("helper %s admin restore-all" % NEW), [])
        self.assertEqual(self.agent(), (OLD, "4242"))

    def test_launchd_that_refuses_the_new_helper_brings_the_old_one_back(self):
        # Refused five times, and the sixth bootstrap is the old helper's.
        stub = os.path.join(self.mac.root, "bin", "launchctl")
        os.rename(stub, stub + ".real")
        write(stub, '#!/bin/bash\nif [ "$1 $2" = "bootstrap system" ] && [ "$(grep -c "^refused" "$ZC_FAKE/refusals" 2>/dev/null)" != 5 ]; then\n'
              '  echo refused >>"$ZC_FAKE/refusals"; printf "launchctl %%s\\n" "$*" >>"$ZC_FAKE/calls.log"; echo "Bootstrap failed: 5" >&2; exit 5\nfi\n'
              'exec "%s.real" "$@"\n' % stub)
        os.chmod(stub, 0o755)
        run = self.update()
        self.assertFinished(run, "rolled-back", "helper-start")
        self.assertOldInstallation()

    def test_old_helper_that_refuses_a_rewritten_record_gets_its_own_back(self):
        # The new helper wrote the record anew before it turned out not to answer; the old helper
        # cannot read that. It gets the record back that was kept before it stopped, and is
        # started once more.
        run = self.update(FAKE_HELPER_SILENT=NEW, FAKE_HELPER_REWRITES_RECORD=NEW, FAKE_HELPER_REFUSES_RECORD=OLD)
        self.assertFinished(run, "rolled-back", "helper-start")
        self.assertOldInstallation()
        calls = self.mac.calls()
        self.assertEqual(self.mac.calls("launchctl kickstart"), ["launchctl kickstart -k system/" + HELPER])
        # Asked for 15 seconds first; the record goes back only when that brought no answer.
        asked = [position for position, call in enumerate(calls) if call == "helper %s admin status --json" % OLD]
        kick = calls.index("launchctl kickstart -k system/" + HELPER)
        self.assertEqual(len([position for position in asked if position < kick]), 15)
        self.assertEqual(len([position for position in asked if position > kick]), 1)
        self.assertEqual(self.mac.calls("helper %s admin thaw" % OLD), [])
        self.assertEqual([name for name in os.listdir(self.mac.helper_data) if name.startswith(".record")], [])

    def test_record_that_the_old_helper_reads_is_not_put_back(self):
        # The new helper's record stays when the old helper answers with it.
        run = self.update(FAKE_HELPER_SILENT=NEW, FAKE_HELPER_REWRITES_RECORD=NEW)
        self.assertFinished(run, "rolled-back", "helper-start")
        self.assertEqual(read(self.record), '{"schemaVersion":99}\n')
        self.assertEqual(self.mac.calls("launchctl kickstart"), [])

    def test_no_helper_answering_at_the_end_lets_the_frozen_apps_go(self):
        run = self.update(FAKE_HELPER_SILENT="%s %s" % (OLD, NEW))
        self.assertFinished(run, "failed", "helper-start")
        # The files are back all the same, and the old helper is in launchd.
        self.assertOldInstallation()
        self.assertEqual(self.mac.calls("helper %s admin thaw" % OLD), ["helper %s admin thaw" % OLD])
        self.assertTrue(os.path.exists(os.path.join(self.mac.fake, "helper-thawed")))
        calls = self.mac.calls()
        self.assertLess(calls.index("launchctl kickstart -k system/" + HELPER), calls.index("helper %s admin thaw" % OLD))
        self.assertEqual(len(self.mac.calls("helper %s admin status --json" % OLD)), 30, "15 seconds, its record back, 15 more")

    def test_helper_from_before_thaw_existed_changes_nothing_about_the_end(self):
        run = self.update(FAKE_HELPER_SILENT="%s %s" % (OLD, NEW), FAKE_HELPER_NO_THAW=OLD)
        self.assertFinished(run, "failed", "helper-start")
        self.assertEqual(self.mac.calls("helper %s admin thaw" % OLD), ["helper %s admin thaw" % OLD])
        self.assertFalse(os.path.exists(os.path.join(self.mac.fake, "helper-thawed")))

    def test_old_helper_that_cannot_be_started_again_is_a_failure_and_the_apps_go_on(self):
        # The new helper does not answer, and then launchd takes no job at all any more.
        stub = os.path.join(self.mac.root, "bin", "launchctl")
        os.rename(stub, stub + ".real")
        write(stub, '#!/bin/bash\nif [ "$1 $2" = "bootstrap system" ] && [ -e "$ZC_FAKE/one-bootstrap" ]; then\n'
              '  printf "launchctl %%s\\n" "$*" >>"$ZC_FAKE/calls.log"; echo "Bootstrap failed: 5" >&2; exit 5\nfi\n'
              '[ "$1 $2" != "bootstrap system" ] || : >"$ZC_FAKE/one-bootstrap"\nexec "%s.real" "$@"\n' % stub)
        os.chmod(stub, 0o755)
        run = self.update(FAKE_HELPER_SILENT=NEW)
        self.assertFinished(run, "failed", "helper-start")
        self.assertIsNone(self.mac.job("system", HELPER))
        self.assertEqual(self.mac.calls("helper %s admin thaw" % OLD), ["helper %s admin thaw" % OLD])
        self.assertEqual(snapshot(self.mac.applications), self.before[0])

    def test_old_app_that_cannot_be_moved_back_is_a_failure(self):
        run = self.update(FAKE_HELPER_SILENT=NEW, FAKE_MV_FAIL_FROM=".old-", FAKE_MV_FAIL_TO=self.app)
        self.assertFinished(run, "failed", "helper-start")
        self.assertEqual(sorted(name.split("-")[0] for name in os.listdir(self.mac.applications)), ["ZoneCloak.app.old"])

    def test_agent_that_does_not_come_back_as_a_new_process_puts_everything_back(self):
        run = self.update(FAKE_AGENT_KEEPS_PID="1")
        self.assertFinished(run, "rolled-back", "agent-restart")
        self.assertOldInstallation()
        self.assertEqual(self.agent(), (OLD, "4242"))
        self.assertIn("ZoneCloak's agent did not come back as a new process within 20 seconds", run.err)
        calls = self.mac.calls()
        kick = calls.index("launchctl kickstart -k gui/501/" + AGENT)
        # 20 seconds of looking at the job's process, by launchd's word and nothing else.
        looks = [call for call in calls[kick:] if call == "launchctl print gui/501/" + AGENT]
        self.assertEqual(len(looks), 21)
        self.assertEqual(self.mac.calls("pgrep"), [])
        # With the old app and the old helper back, the agent is told to start once more: what
        # runs then is the app in place.
        self.assertEqual(self.mac.calls("launchctl kickstart"), ["launchctl kickstart -k gui/501/" + AGENT] * 2)
        self.assertLess(self.index_of(calls[kick + 1:], "launchctl bootstrap system "), calls[kick + 1:].index("launchctl kickstart -k gui/501/" + AGENT))
        notes = self.mac.calls("note kickstart-siblings ")
        self.assertEqual(notes[1], "note kickstart-siblings ./ZoneCloak.app", "the old app is back by then")

    def test_agent_started_again_after_a_put_back_runs_the_old_app(self):
        # The first kickstart got lost (no new process within 20 s); the one after the put-back
        # is what launchd acts on.
        stub = os.path.join(self.mac.root, "bin", "launchctl")
        os.rename(stub, stub + ".real")
        write(stub, '#!/bin/bash\nif [ "$1" = kickstart ] && [ ! -e "$ZC_FAKE/one-kick" ]; then\n'
              '  : >"$ZC_FAKE/one-kick"; printf "launchctl %%s\\n" "$*" >>"$ZC_FAKE/calls.log"; exit 0\nfi\nexec "%s.real" "$@"\n' % stub)
        os.chmod(stub, 0o755)
        run = self.update()
        self.assertFinished(run, "rolled-back", "agent-restart")
        self.assertOldInstallation()
        self.assertEqual(self.agent(), (OLD, "4243"))

    # -- interrupted ------------------------------------------------------------------------------

    def interrupted(self, signal_number):
        process = self.mac.start_update(self.script, *self.arguments(), FAKE_HELPER_BLOCK="1")
        blocked = os.path.join(self.mac.fake, "blocked")
        deadline = time.time() + 60
        while not os.path.exists(blocked) and process.poll() is None and time.time() < deadline:
            time.sleep(0.02)
        self.assertTrue(os.path.exists(blocked), "the update never got to waiting for the new helper")
        self.assertEqual(version_of(self.app), NEW)               # the swap has happened
        os.killpg(process.pid, signal_number)
        write(os.path.join(self.mac.fake, "release"), "")         # whoever is asked next answers
        out, err = process.communicate(timeout=120)
        return Run(process.returncode, out.decode("utf-8"), err.decode("utf-8"))

    def test_terminated_while_it_waits_for_the_new_helper_puts_everything_back(self):
        for signal_number in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
            with self.subTest(signal=signal_number):
                for name in ("blocked", "release"):
                    if os.path.exists(os.path.join(self.mac.fake, name)):
                        os.remove(os.path.join(self.mac.fake, name))
                write(self.marker, "again\n")
                run = self.interrupted(signal_number)
                self.assertFinished(run, "rolled-back", "interrupted")
                self.assertOldInstallation()
                self.assertEqual(self.agent(), (OLD, "4242"))

    def test_status_after_an_interruption_when_it_is_not_launchds_job(self):
        process = self.mac.start_update(self.script, *self.arguments(), job=False, FAKE_HELPER_BLOCK="1")
        blocked = os.path.join(self.mac.fake, "blocked")
        deadline = time.time() + 60
        while not os.path.exists(blocked) and process.poll() is None and time.time() < deadline:
            time.sleep(0.02)
        os.killpg(process.pid, signal.SIGTERM)
        write(os.path.join(self.mac.fake, "release"), "")
        process.communicate(timeout=120)
        self.assertEqual(process.returncode, 143)
        self.assertEqual(self.result()["reason"], "interrupted")

    def test_exit_status_of_a_failure_when_it_is_not_launchds_job(self):
        run = self.update(job=False, FAKE_HELPER_SILENT=NEW)
        self.assertEqual(run.code, 1)
        self.assertFinished(run, "rolled-back", "helper-start", job=False)


class UpdateModeStaticTests(unittest.TestCase):
    def body(self):
        text = read(TEMPLATE)
        start = text.index("\n  root_part() {\n")
        return text[start:text.index("\n  }\n", start)]

    def test_an_update_runs_as_root_only(self):
        # Not run here: outside a test root this is the real system. The line is there, before
        # the first thing an update does.
        body = self.body()
        check = '      if [ -z "$r_root" ] && [ "$EUID" -ne 0 ]; then\n        r_fail "更新只能由 root 运行" "an update runs as root only"\n      fi\n'
        self.assertEqual(body.count(check), 1)
        update = body.index('    elif [ "$r_mode" = update ]; then\n')
        self.assertLess(update, body.index(check))
        self.assertLess(body.index(check), body.index("      r_guard\n", update))
        self.assertNotIn("EUID=", body)

    def test_a_dash_stands_for_no_test_root(self):
        # For launchd's list of arguments, where an empty one may not arrive as one. Not run
        # here either: without a test root this is the real system. A dash can never be a test
        # root (that is an absolute path), and it is taken for "none" before the root is used.
        body = self.body()
        line = "    [ \"$r_root\" != - ] || r_root=''\n"
        self.assertEqual(body.count(line), 1)
        self.assertLess(body.index('    r_root="$5"\n'), body.index(line))
        self.assertEqual(body.index("$r_root"), body.index(line) + line.index("$r_root"), "nothing looks at the root before that")
        self.assertIn("OWNER_UID - current update", update_root_text().split("root_part() {")[0])

    def test_an_update_never_looks_at_what_sudo_left(self):
        body = self.body()
        lines = [line.strip() for line in body.splitlines() if "SUDO_" in line and not line.strip().startswith("#")]
        self.assertEqual(len(lines), 2)
        install = body.index('    if [ "$r_mode" = install ]; then\n')
        self.assertLess(install, body.index("SUDO_UID"))
        self.assertIn('    if [ "$r_mode" = install ]; then\n      [ "$SUDO_UID" = "$r_uid" ] || r_fail', body)

    def test_taking_the_job_out_of_launchd_is_the_last_thing_it_does(self):
        body = self.body()
        start = body.index("    r_finish_update() {\n")
        function = body[start:body.index("\n    }\n", start)]
        self.assertTrue(function.rstrip().endswith('launchctl bootout "system/$r_job" >/dev/null 2>&1 </dev/null'), function[-200:])
        start = body.index("    r_on_exit() {\n")
        handler = body[start:body.index("\n    }\n", start)]
        self.assertTrue(handler.rstrip().endswith('[ "$r_mode" != update ] || r_finish_update\n      exit "$r_code"'), handler[-200:])
        self.assertEqual(body.count("r_finish_update"), 3, "defined, described and called from the one place every way out passes")

    def test_result_is_written_in_one_step_where_everybody_can_read_it(self):
        body = self.body()
        self.assertIn('r_write "$r_pub/update.result" 644 "$r_result"', body)
        self.assertIn("r_job=\"$r_label.update\"", body)
        self.assertIn('rm -f -- "$r_data/update.marker"', body)


class StrayCopyTests(InstallTestCase):
    """The release zip was opened before the installer ran. A 0.3.0 copy that ran from there took
    0.2's configuration and left the list it made of it in the state directory."""

    def setUp(self):
        super().setUp()
        self.migration = os.path.join(self.mac.state_dir, "migrated-protected.json")
        apps = [{"bundleID": "com.apple.Safari", "bundlePath": "/Applications/Safari.app"}]
        write(self.migration, json.dumps({"schemaVersion": 1, "protectedApps": apps}).replace("/", "\\/") + "\n")

    def test_list_left_by_a_copy_that_was_only_opened_is_handed_over(self):
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.protected(), ["/Applications/Safari.app"])
        self.assertFalse(os.path.exists(self.migration), "handed over once")
        calls = self.mac.calls()
        self.assertLess(self.index_of(calls, "zonecloak %s show" % NEW), self.index_of(calls, "sudo %s admin set-protected" % self.mac.helper))

    def test_dry_run_says_that_the_list_is_handed_over(self):
        before = snapshot(self.mac.root), snapshot(self.mac.home), snapshot(self.mac.fake)
        run = self.install("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual((snapshot(self.mac.root), snapshot(self.mac.home), snapshot(self.mac.fake)), before)
        self.assertIn("hand the apps of the 0.2 rules to the system helper (through sudo)", run.out)

    def test_list_that_cannot_be_handed_over_is_said(self):
        run = self.install(FAKE_SET_PROTECTED_EXIT="1")
        self.assertEqual(run.code, 3)
        self.assertIn("add them on the Apps page", run.err)
        self.assertTrue(os.path.exists(self.migration), "kept for the person to see")


# ---------------------------------------------------------------------------------------------
# install.sh: options and environment
# ---------------------------------------------------------------------------------------------

class InstallOptionTests(InstallTestCase):
    def whole_machine(self):
        return snapshot(self.mac.root), snapshot(self.mac.home), snapshot(self.mac.fake)

    def test_dry_run_of_a_fresh_install_changes_nothing(self):
        before = self.whole_machine()
        run = self.install("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.whole_machine(), before)            # not even a call was recorded
        self.assertIn("[dry-run]", run.out)
        self.assertIn("download: " + URL, run.out)
        self.assertIn(self.sha, run.out)
        self.assertIn("through sudo (asks for your password once)", run.out)
        self.assertIn("install the system helper: " + self.mac.helper, run.out)
        self.assertIn("put the app into /Applications, owned by root: " + self.app, run.out)
        self.assertIn("write and start the agent: " + self.mac.agent_plist, run.out)
        self.assertIn("open its window", run.out)

    def test_dry_run_of_an_update_changes_nothing(self):
        self.mac.make_app(self.mac.applications, OLD, with_helper=False)
        self.mac.set_running(self.app)
        before = self.whole_machine()
        run = self.install("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.whole_machine(), before)
        self.assertIn("quit --handover", run.out)
        self.assertIn("hand the apps of the 0.2 rules to the system helper", run.out)

    def test_dry_run_of_an_update_of_0_3_changes_nothing(self):
        self.mac.install_current(OLD)
        before = self.whole_machine()
        run = self.install("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.whole_machine(), before)
        self.assertIn("take ZoneCloak's agent out of launchd: gui/501/" + AGENT, run.out)

    def test_state_directory_reaches_the_app_through_its_launchd_job(self):
        state = os.path.join(self.mac.base, "zc home")
        run = self.install(ZC_HOME=state)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(plist_of(self.mac.agent_plist)["EnvironmentVariables"], {"ZC_STARTED_BY": "launchd", "ZC_HOME": state})
        self.assertEqual(self.mac.calls("note status-home"), ["note status-home " + state])

    def assertAgentJobIsTheAppsRendering(self, fixture, state=None):
        """The job's file this installer wrote, byte for byte the one the app writes when it puts the
        job back (AgentJobFile.render): the fixture names /Applications and, with STATE, its own
        state directory where this fake Mac has its own."""
        with open(self.mac.agent_plist, "rb") as handle:
            written = handle.read()
        written = written.replace((self.mac.applications + "/").encode(), b"/Applications/")
        if state is not None:
            written = written.replace(state.encode(), b"/opt/zc state")
        with open(os.path.join(JOB_FIXTURES, fixture), "rb") as handle:
            self.assertEqual(written, handle.read())

    def test_the_agent_job_file_is_the_one_the_app_puts_back(self):
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertAgentJobIsTheAppsRendering("agent-job.plist")
        self.assertEqual(mode_of(self.mac.agent_plist), 0o644)

    def test_the_agent_job_file_with_a_state_directory_is_the_one_the_app_puts_back(self):
        state = os.path.join(self.mac.base, "zc state")
        run = self.install(ZC_HOME=state + "//")
        self.assertEqual(run.code, 0, run.err)
        self.assertAgentJobIsTheAppsRendering("agent-job-zc-home.plist", state=state)

    def test_state_directory_that_would_break_the_launchd_job_is_refused(self):
        run = self.install(ZC_HOME=os.path.join(self.mac.base, "a&b"))
        self.assertEqual(run.code, 1)
        self.assertIn("ZC_HOME cannot hold &, < or >", run.err)
        self.assertNothingInstalled()

    def test_relative_temporary_directory_is_not_used(self):
        relative = os.path.join(self.mac.base, "reltmp")
        os.makedirs(relative)
        run = self.install(TMPDIR="reltmp", cwd=self.mac.base)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(os.listdir(relative), [])
        self.assertEqual(version_of(self.app), NEW)

    def test_local_archive_is_used_instead_of_a_download(self):
        run = self.install(ZC_INSTALL_ZIP=self.archive)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)
        self.assertEqual(self.mac.calls("curl "), [])
        self.assertTrue(os.path.exists(self.archive))
        self.assertIn(" " + self.archive + " ", self.mac.calls("sudo ")[0])

    def test_local_archive_has_to_match_the_checksum_all_the_same(self):
        other, _ = self.mac.make_release(version="9.9.9", name="other.zip")
        run = self.install(ZC_INSTALL_ZIP=other)
        self.assertEqual(run.code, 1)
        self.assertIn("checksum does not match", run.err)
        self.assertNothingInstalled()
        run = self.install(ZC_INSTALL_ZIP=os.path.join(self.mac.base, "missing.zip"))
        self.assertEqual(run.code, 1)
        self.assertIn("No such file", run.err)

    def test_home_with_awkward_characters(self):
        # Spaces for the quoting, the rest for the pattern the process list is searched with.
        home = os.path.join(self.mac.base, "My Home (1)+[x] $HOME {a,b}|^")
        shutil.copytree(self.mac.home, home)
        old = self.mac.make_app(os.path.join(home, "Applications"), OLD, with_helper=False)
        self.mac.set_running(old)
        before = snapshot(home)
        run = self.install(HOME=home, FAKE_QUIT_LIES=OLD)
        self.assertEqual(run.code, 1)                              # the running old version was seen
        self.assertIn("still running after 30 seconds", run.err)
        self.assertEqual(snapshot(home), before)
        run = self.install(HOME=home)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)
        self.assertFalse(os.path.exists(old))
        self.assertTrue(os.path.exists(os.path.join(home, "Library", "LaunchAgents", AGENT + ".plist")))


# ---------------------------------------------------------------------------------------------
# both scripts: a copy that was cut short
# ---------------------------------------------------------------------------------------------

class TruncationTests(ScriptTestCase):
    def run_every_cut(self, script):
        with open(script, "rb") as handle:
            data = handle.read()
        last_line = data.rstrip(b"\n").rfind(b"\n") + 1
        self.assertEqual(data[last_line:], b'main "$@"\n')
        points = set(range(0, last_line, 97)) | set(range(last_line - 300, len(data)))
        before = snapshot(self.mac.root), snapshot(self.mac.home)
        checked = 0
        for point in sorted(points):
            piece = data[:point]
            if piece[last_line:].strip() in (b"main", b'main "$@"'):
                continue      # nothing is missing but the arguments or the final newline
            done = subprocess.run([BASH], input=piece, capture_output=True, env=self.mac.env, timeout=60)
            where = "cut at byte %d of %d" % (point, len(data))
            self.assertEqual(self.mac.calls(), [], where)
            self.assertEqual(done.stdout, b"", where)
            self.assertNotIn(b"TEST MODE", done.stderr, where)
            checked += 1
        self.assertGreater(checked, 400)
        self.assertEqual((snapshot(self.mac.root), snapshot(self.mac.home)), before)

    def test_truncated_installer_runs_nothing(self):
        _, sha = self.mac.make_release()
        self.mac.make_app(self.mac.applications, OLD)
        self.run_every_cut(self.mac.make_installer(sha))

    def test_truncated_uninstaller_runs_nothing(self):
        self.mac.make_app(self.mac.applications, NEW)
        self.mac.make_state()
        self.run_every_cut(UNINSTALL)


# ---------------------------------------------------------------------------------------------
# uninstall.sh
# ---------------------------------------------------------------------------------------------

class UninstallTestCase(ScriptTestCase):
    def uninstall(self, *arguments, unsets=(), **changes):
        """UNSETS: the session variables this run may take back, and must (those the tool's own
        record names with the value they have). Nothing else in the session is ever changed."""
        run = self.mac.run(UNINSTALL, *arguments, **changes)
        self.assertNotIn("\x1b", run.out + run.err, "colour codes although nothing is a terminal")
        self.assertEqual(self.mac.calls("curl "), [])
        self.assertEqual(self.mac.calls("launchctl unsetenv"), ["launchctl unsetenv " + name for name in unsets])
        self.assertEqual(self.mac.calls("launchctl setenv"), [])
        return run

    def profiles(self):
        return {name: read(os.path.join(self.mac.home, name)) for name in (".zshrc", ".bash_profile", ".profile")}


class UninstallWithAppTests(UninstallTestCase):
    def setUp(self):
        super().setUp()
        self.app = self.mac.make_app(self.mac.applications, NEW)
        self.mac.set_running(self.app)
        self.mac.make_state()
        self.before = snapshot(self.mac.root), snapshot(self.mac.home)

    def assertNothingRemoved(self):
        self.assertEqual((snapshot(self.mac.root), snapshot(self.mac.home)), self.before)

    def test_uninstall_restores_quits_and_removes(self):
        profiles = self.profiles()
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(self.app))
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertTrue(os.path.isdir(os.path.dirname(self.mac.state_dir)))      # only the tool's own directory went
        self.assertEqual(os.listdir(self.mac.applications), [])
        self.assertIsNone(self.mac.running())
        calls = self.mac.calls("zonecloak ")
        self.assertEqual(calls, ["zonecloak %s restore --wait" % NEW, "zonecloak %s quit" % NEW])
        # With the app there, the app does the undoing: the script only looks for the app's own preferences.
        self.assertEqual(self.mac.calls("defaults "), ["defaults read app.zonecloak.ZoneCloak",
                                                       "defaults read app.zonecloak.ZCProbe",
                                                       "defaults read app.zonecloak.ZCProbeSandboxed"])
        self.assertEqual(self.profiles(), profiles)
        self.assertIn("changes undone: 2", run.out)
        self.assertIn("ZoneCloak has been uninstalled.", run.out)
        self.assertIn("ZoneCloak 已卸载", run.out)

    def test_uninstall_runs_piped_in_as_well(self):
        # The README pipes it in from the release, as it does with the installer.
        run = self.uninstall(piped=True)
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(self.app))
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertEqual(self.mac.calls("zonecloak "), ["zonecloak %s restore --wait" % NEW, "zonecloak %s quit" % NEW])

    def test_copy_that_cannot_say_what_it_is_is_not_run_and_not_removed(self):
        os.remove(os.path.join(self.app, "Contents", "Info.plist"))
        before = snapshot(self.mac.root), snapshot(self.mac.home)
        run = self.uninstall()
        self.assertEqual(run.code, 1)
        self.assertEqual((snapshot(self.mac.root), snapshot(self.mac.home)), before)
        self.assertEqual(self.mac.calls("zonecloak "), [])
        self.assertIn("does not say that it is ZoneCloak", run.err)
        self.assertIn("drag it to the Trash", run.err)

    def test_own_folders_in_the_private_cache_and_temporary_folders_are_removed(self):
        # Measured on the hosted Macs: next to a folder named after the app, the system keeps one
        # for each helper process of the web view, named "<helper>+<the app's identifier>".
        ours, theirs = [], []
        for base in (self.mac.user_cache, self.mac.user_temp):
            for name in ("app.zonecloak.ZoneCloak", "app.zonecloak.ZCProbe", "app.zonecloak.ZCProbeSandboxed",
                         "com.apple.WebKit.Networking+app.zonecloak.ZCProbe", "com.apple.WebKit.WebContent+app.zonecloak.ZCProbe",
                         "com.apple.WebKit.GPU+app.zonecloak.ZoneCloak"):
                ours.append(os.path.join(base, name))
                write(os.path.join(base, name, "Cache.db"), "x")
            for name in ("com.example.Other", "com.apple.WebKit.WebContent+com.example.Other", "app.zonecloak.ZCProbe.backup",
                         "notapp.zonecloak.ZCProbe"):
                theirs.append(os.path.join(base, name))
                write(os.path.join(base, name, "Cache.db"), "x")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        for path in ours:
            self.assertFalse(os.path.exists(path), path)
        for path in theirs:
            self.assertTrue(os.path.isdir(path), path)
        self.assertIn("removed: " + ours[0], run.out)

    def test_own_folders_in_the_library_are_removed(self):
        # The places macOS keeps per app under ~/Library, by the app's identifier. None of them
        # was seen on the hosted Macs after a run; they are removed should a system make them.
        library = os.path.join(self.mac.home, "Library")
        ours = [os.path.join(library, "Caches", "app.zonecloak.ZoneCloak"),
                os.path.join(library, "Caches", "app.zonecloak.ZCProbe"),
                os.path.join(library, "HTTPStorages", "app.zonecloak.ZoneCloak"),
                os.path.join(library, "WebKit", "app.zonecloak.ZCProbe"),
                os.path.join(library, "Saved Application State", "app.zonecloak.ZoneCloak.savedState")]
        theirs = [os.path.join(library, "Caches", "com.example.Other"),
                  os.path.join(library, "WebKit", "com.example.Other"),
                  os.path.join(library, "Saved Application State", "com.example.Other.savedState")]
        for path in ours + theirs:
            write(os.path.join(path, "data"), "x")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        for path in ours:
            self.assertFalse(os.path.exists(path), path)
        for path in theirs:
            self.assertTrue(os.path.isdir(path), path)

    def test_dry_run_leaves_the_private_folders_alone(self):
        folder = os.path.join(self.mac.user_cache, "app.zonecloak.ZoneCloak")
        write(os.path.join(folder, "Cache.db"), "x")
        run = self.uninstall("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertTrue(os.path.isdir(folder))
        self.assertIn("would remove: " + folder, run.out)

    def test_own_preferences_are_removed_and_nobody_elses(self):
        self.mac.set_default("app.zonecloak.ZoneCloak", "NSStatusItem Preferred Position Item-0", "float", "1234")
        self.mac.set_default("app.zonecloak.ZCProbe", "refuseQuit", "boolean", "0")
        self.mac.set_default("app.zonecloak.Other", "kept", "string", "not one of the three")
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "disable_non_proxied_udp")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(sorted(os.listdir(os.path.join(self.mac.fake, "defaults"))), ["app.zonecloak.Other", "com.google.Chrome"])
        self.assertEqual(self.mac.calls("defaults delete"), ["defaults delete app.zonecloak.ZoneCloak",
                                                             "defaults delete app.zonecloak.ZCProbe"])
        self.assertIn("removed the preferences: app.zonecloak.ZoneCloak", run.out)
        # They go last, after the app that might still write them has quit and is gone.
        calls = self.mac.calls()
        self.assertLess(self.index_of(calls, "zonecloak %s quit" % NEW), self.index_of(calls, "defaults delete"))

    def test_own_preferences_that_cannot_be_removed_are_reported(self):
        self.mac.set_default("app.zonecloak.ZoneCloak", "x", "string", "y")
        run = self.uninstall(FAKE_DEFAULTS_DELETE_EXIT="1")
        self.assertEqual(run.code, 3)
        self.assertIn("run it yourself: defaults delete app.zonecloak.ZoneCloak", run.out)
        self.assertFalse(os.path.exists(self.app))

    def test_uninstall_waits_for_the_app_to_go(self):
        run = self.uninstall(FAKE_QUIT_LINGER="3")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(len(self.mac.calls("sleep 0.5")), 3)
        self.assertFalse(os.path.exists(self.app))

    def test_uninstall_of_a_copy_that_was_not_running(self):
        os.remove(os.path.join(self.mac.fake, "running"))
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(self.app))
        self.assertFalse(os.path.exists(self.mac.state_dir))

    def test_conflicts_stop_the_uninstall(self):
        self.before = snapshot(self.mac.root), snapshot(self.mac.home)
        run = self.uninstall(FAKE_RESTORE_EXIT="6",
                             FAKE_RESTORE_OUTPUT="not undone, changed by something else since: TZ in the login session")
        self.assertEqual(run.code, 6)
        self.assertNothingRemoved()
        self.assertEqual(self.mac.running(), self.app)
        self.assertEqual(self.mac.calls("zonecloak "), ["zonecloak %s restore --wait" % NEW])     # not even asked to quit
        self.assertIn("not undone, changed by something else since: TZ in the login session", run.err)
        self.assertIn("Nothing was removed.", run.err)
        self.assertIn("--force", run.err)

    def test_failed_restore_stops_the_uninstall(self):
        run = self.uninstall(FAKE_RESTORE_EXIT="3", FAKE_RESTORE_OUTPUT="ZoneCloak did not answer")
        self.assertEqual(run.code, 1)
        self.assertNothingRemoved()
        self.assertEqual(self.mac.calls("zonecloak "), ["zonecloak %s restore --wait" % NEW])
        self.assertIn("ZoneCloak did not answer", run.err)
        self.assertIn("exit status 3", run.err)

    def test_command_line_that_cannot_run_stops_the_uninstall(self):
        os.chmod(os.path.join(self.app, "Contents", "MacOS", "zonecloak"), 0o644)
        self.before = snapshot(self.mac.root), snapshot(self.mac.home)
        run = self.uninstall()
        self.assertEqual(run.code, 1)
        self.assertNothingRemoved()
        self.assertIn("cannot be run", run.err)

    def test_force_uninstalls_all_the_same_and_says_what_stays_behind(self):
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "disable_non_proxied_udp")
        self.mac.set_session_variable("TZ", "Asia/Tokyo")
        run = self.uninstall("--force", FAKE_RESTORE_EXIT="6",
                             FAKE_RESTORE_OUTPUT="not undone, changed by something else since: TZ in the login session")
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(self.app))
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertIn("not undone, changed by something else since: TZ in the login session", run.err)
        self.assertIn("may be left behind", run.out)
        # What is still there is said, with the command for it, and not touched: the app knew
        # more about these than this script does, and left them alone.
        self.assertIn("still set: com.google.Chrome WebRtcIPHandling = disable_non_proxied_udp", run.out)
        self.assertIn("defaults delete com.google.Chrome WebRtcIPHandling", run.out)
        self.assertTrue(self.mac.has_default("com.google.Chrome", "WebRtcIPHandling"))
        self.assertEqual(self.mac.calls("defaults delete"), [])
        self.assertIn("launchctl unsetenv TZ", run.out)
        self.assertIn("login item may still be registered", run.out)

    def test_app_that_does_not_quit_is_kept(self):
        run = self.uninstall(FAKE_WONT_QUIT=NEW)
        self.assertEqual(run.code, 1)
        self.assertNothingRemoved()
        self.assertEqual(self.mac.running(), self.app)
        self.assertIn("ZoneCloak did not quit; the app and the state directory were kept.", run.err)
        # What the command itself said is shown: without it nobody can tell why.
        self.assertIn("quit: exit status 3", run.err)
        self.assertIn("ZoneCloak did not answer", run.err)

    def test_refusal_to_quit_counts_even_when_no_process_is_seen(self):
        self.mac.set_running("/Volumes/Elsewhere/ZoneCloak.app")
        run = self.uninstall(FAKE_WONT_QUIT=NEW)
        self.assertEqual(run.code, 1)
        self.assertNothingRemoved()
        self.assertIn("ZoneCloak did not quit", run.err)

    def test_app_that_says_it_quits_but_stays_is_kept(self):
        run = self.uninstall(FAKE_QUIT_LIES=NEW)
        self.assertEqual(run.code, 1)
        self.assertNothingRemoved()
        self.assertEqual(len(self.mac.calls("sleep 0.5")), 60)
        # A command of the tool that is still running in another window counts as well.
        self.assertIn("zonecloak command still running in another window", run.err)
        self.assertNotIn("quit: exit status", run.err)            # the command itself had said yes

    def test_force_with_an_app_that_does_not_quit(self):
        run = self.uninstall("--force", FAKE_WONT_QUIT=NEW)
        self.assertEqual(run.code, 3)
        self.assertFalse(os.path.exists(self.app))
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertIn("This script will not kill it", run.err)
        self.assertIn("Activity Monitor", run.err)

    def test_app_that_cannot_be_deleted_is_reported(self):
        run = self.uninstall(FAKE_RM_FAIL="ZoneCloak.app")
        self.assertEqual(run.code, 3)
        self.assertTrue(os.path.isdir(self.app))
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertIn("drag it to the Trash: " + self.app, run.err)
        self.assertNotIn("has been uninstalled", run.out)

    def test_both_copies_are_removed(self):
        other = self.mac.make_app(self.mac.home_applications, OLD)
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(self.app))
        self.assertFalse(os.path.exists(other))
        # The copy in /Applications is the one that is asked.
        self.assertEqual(self.mac.calls("zonecloak "), ["zonecloak %s restore --wait" % NEW, "zonecloak %s quit" % NEW])

    def test_second_copy_that_keeps_running_stops_the_uninstall(self):
        other = self.mac.make_app(self.mac.home_applications, NEW)
        self.mac.set_running(other)
        self.before = snapshot(self.mac.root), snapshot(self.mac.home)
        run = self.uninstall(FAKE_QUIT_LIES=NEW)
        self.assertEqual(run.code, 1)
        self.assertNothingRemoved()
        self.assertEqual(self.mac.running(), other)

    def test_copy_at_home_is_found(self):
        shutil.rmtree(self.app)
        app = self.mac.make_app(self.mac.home_applications, NEW)
        self.mac.set_running(app)
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(app))
        self.assertFalse(os.path.exists(self.mac.state_dir))

    def test_another_app_of_the_same_name_is_left_alone(self):
        shutil.rmtree(self.app)
        self.mac.make_app(self.mac.applications, "7.0", identifier="com.example.Other")
        self.before = snapshot(self.mac.root), snapshot(self.mac.home)
        run = self.uninstall()
        self.assertEqual(run.code, 1)
        self.assertNothingRemoved()
        self.assertIn("does not say that it is ZoneCloak", run.err)
        self.assertEqual(self.mac.calls("zonecloak "), [])

    def test_dry_run_changes_nothing(self):
        run = self.uninstall("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertNothingRemoved()
        self.assertEqual(self.mac.running(), self.app)
        # It only looked: the app's command line was not run, and nothing was asked to change.
        for call in self.mac.calls():
            self.assertTrue(call.startswith("defaults read "), call)
        self.assertIn("[dry-run]", run.out)
        self.assertIn("restore --wait", run.out)
        self.assertIn("would remove the state directory: " + self.mac.state_dir, run.out)
        self.assertIn("would remove: " + self.app, run.out)

    def test_dry_run_leaves_own_preferences_alone(self):
        self.mac.set_default("app.zonecloak.ZoneCloak", "x", "string", "y")
        run = self.uninstall("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertTrue(self.mac.has_default("app.zonecloak.ZoneCloak", "x"))
        self.assertIn("would remove the preferences: app.zonecloak.ZoneCloak", run.out)
        self.assertEqual(self.mac.calls("defaults delete"), [])

    def test_forced_directory_with_awkward_characters(self):
        # Spaces for the quoting, the rest for the pattern the process list is searched with.
        target = os.path.join(self.mac.base, "My Apps (1)+[x] $HOME {a,b}|^")
        app = self.mac.make_app(target, NEW)
        self.mac.set_running(app)
        before = snapshot(target)
        run = self.uninstall(ZC_INSTALL_DIR=target, FAKE_QUIT_LIES=NEW)
        self.assertEqual(run.code, 1)                                # the app that stayed was seen
        self.assertEqual(snapshot(target), before)
        self.assertTrue(os.path.isdir(self.mac.state_dir))
        run = self.uninstall(ZC_INSTALL_DIR=target)
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(app))
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertTrue(os.path.isdir(self.app))                     # only the named directory is looked at

    def test_state_directory_override_is_the_one_removed(self):
        state = self.mac.make_state(os.path.join(self.mac.base, "zc home"))
        write(os.path.join(state, "config.json.unreadable-1700000000"), "{")
        write(os.path.join(state, ".state.json.4242.tmp"), "{")
        run = self.uninstall(ZC_HOME=state + "/")
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(state))
        self.assertTrue(os.path.isdir(self.mac.state_dir))
        self.assertFalse(os.path.exists(self.app))

    def test_state_directory_override_holding_the_agents_files_is_removed(self):
        # Every file the agent writes there (Sources/ZCCore/AgentFiles.swift, UpdatePolicy.swift,
        # the app's window mark and debug pictures), with the copies set aside and cut-short writes.
        state = self.mac.make_state(os.path.join(self.mac.base, "agent home"))
        for name in ("agent.json", "languages.json", "update.json", "migrated-protected.json", "window-opening",
                     "agent.json.unreadable-1700000000", "languages.json.unreadable-1700000000",
                     ".agent.json.4242.tmp", ".languages.json.4242.tmp", ".update.json.4242.tmp",
                     ".migrated-protected.json.4242.tmp"):
            write(os.path.join(state, name), "{}")
        os.makedirs(os.path.join(state, "debug"))
        write(os.path.join(state, "debug", "overview-content.png"), "")
        run = self.uninstall(ZC_HOME=state)
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(state))

    def test_relative_state_directory_override_is_ignored(self):
        # The app ignores a ZC_HOME that is not absolute and uses the usual place; so does this.
        run = self.uninstall(ZC_HOME="state")
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertFalse(os.path.exists(self.app))

    def test_state_directory_override_holding_other_files_is_kept(self):
        state = self.mac.make_state(os.path.join(self.mac.base, "documents"))
        write(os.path.join(state, "thesis.txt"), "not the tool's\n")
        run = self.uninstall(ZC_HOME=state)
        self.assertEqual(run.code, 3)
        self.assertEqual(read(os.path.join(state, "thesis.txt")), "not the tool's\n")
        self.assertTrue(os.path.exists(os.path.join(state, "config.json")))
        self.assertIn("thesis.txt", run.err)
        self.assertIn("it was not removed: " + state, run.err)

    def test_state_directory_override_must_not_be_the_home_directory(self):
        for value in (self.mac.home, self.mac.home + "/", "/", "/tmp"):
            with self.subTest(value=value):
                run = self.uninstall(ZC_HOME=value)
                self.assertEqual(run.code, 1)
                self.assertNothingRemoved()
                self.assertIn("ZC_HOME cannot be this directory", run.err)
                self.assertEqual(self.mac.calls(), [])

    def test_state_directory_that_is_a_link_is_not_followed(self):
        elsewhere = self.mac.make_state(os.path.join(self.mac.base, "elsewhere"))
        shutil.rmtree(self.mac.state_dir)
        os.symlink(elsewhere, self.mac.state_dir)
        run = self.uninstall()
        self.assertEqual(run.code, 3)
        self.assertTrue(os.path.islink(self.mac.state_dir))
        self.assertTrue(os.path.exists(os.path.join(elsewhere, "config.json")))
        self.assertIn("not a plain directory", run.err)

    def test_unknown_option_is_a_usage_error(self):
        run = self.uninstall("--purge")
        self.assertEqual(run.code, 2)
        self.assertIn("Usage: bash uninstall.sh [--dry-run] [--force]", run.err)
        self.assertNothingRemoved()

    def test_other_systems_are_refused(self):
        run = self.uninstall(FAKE_UNAME_S="Linux")
        self.assertEqual(run.code, 1)
        self.assertIn("macOS only", run.err)
        self.assertNothingRemoved()

    def test_root_is_refused(self):
        run = self.uninstall(FAKE_UID="0")
        self.assertEqual(run.code, 1)
        self.assertIn("Do not run this with sudo or as root", run.err)
        self.assertNothingRemoved()
        self.assertEqual(self.mac.calls(), [])


class UninstallWithoutAppTests(UninstallTestCase):
    def setUp(self):
        super().setUp()
        self.mac.make_state()

    def test_keys_with_our_values_are_removed_and_others_kept(self):
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "disable_non_proxied_udp")
        self.mac.set_default("com.google.Chrome", "DefaultGeolocationSetting", "integer", "1")
        self.mac.set_default("com.google.Chrome", "HomepageLocation", "string", "https://example.org/")
        self.mac.set_default("com.microsoft.Edge", "WebRtcLocalhostIpHandling", "string", "default_public_interface_only")
        self.mac.set_default("com.microsoft.Edge", "DefaultGeolocationSetting", "integer", "2")
        self.mac.set_default("com.microsoft.Edge", "WebRtcIPHandling", "string", "disable_non_proxied_udp")
        self.mac.record(("com.google.Chrome", "WebRtcIPHandling"), ("com.google.Chrome", "DefaultGeolocationSetting"),
                        ("com.microsoft.Edge", "WebRtcLocalhostIpHandling"), ("com.microsoft.Edge", "DefaultGeolocationSetting"))
        profiles = self.profiles()
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        # Removed: the tool's record names the key, and the current value is one the tool writes.
        self.assertFalse(self.mac.has_default("com.google.Chrome", "WebRtcIPHandling"))
        self.assertFalse(self.mac.has_default("com.microsoft.Edge", "WebRtcLocalhostIpHandling"))
        self.assertFalse(self.mac.has_default("com.microsoft.Edge", "DefaultGeolocationSetting"))
        self.assertEqual(sorted(self.mac.calls("defaults delete")),
                         ["defaults delete com.google.Chrome WebRtcIPHandling",
                          "defaults delete com.microsoft.Edge DefaultGeolocationSetting",
                          "defaults delete com.microsoft.Edge WebRtcLocalhostIpHandling"])
        self.assertIn("removed: com.google.Chrome WebRtcIPHandling = disable_non_proxied_udp", run.out)
        # Kept and printed with the command: a value the tool does not write.
        self.assertTrue(self.mac.has_default("com.google.Chrome", "DefaultGeolocationSetting"))
        self.assertIn("kept (not a value ZoneCloak writes): com.google.Chrome DefaultGeolocationSetting = 1", run.out)
        self.assertIn("to remove it: defaults delete com.google.Chrome DefaultGeolocationSetting", run.out)
        # Never looked at: keys that are not on the list, even with a value from the list.
        self.assertTrue(self.mac.has_default("com.google.Chrome", "HomepageLocation"))
        self.assertTrue(self.mac.has_default("com.microsoft.Edge", "WebRtcIPHandling"))
        self.assertNotIn("HomepageLocation", run.out)
        self.assertNotIn("com.microsoft.Edge WebRtcIPHandling", run.out)
        # Then the state directory, and the reminder that only a person can act on.
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertIn("System Settings > General > Date & Time", run.out)
        self.assertIn("系统设置 > 通用 > 日期与时间", run.out)
        self.assertEqual(self.profiles(), profiles)
        self.assertEqual(self.mac.calls("zonecloak "), [])

    def test_key_the_tool_has_no_record_of_is_kept_whatever_its_value(self):
        # Somebody set the very value the tool would write. Without a record it is theirs.
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "disable_non_proxied_udp")
        self.mac.set_default("com.microsoft.Edge", "DefaultGeolocationSetting", "integer", "2")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.calls("defaults delete"), [])
        self.assertTrue(self.mac.has_default("com.google.Chrome", "WebRtcIPHandling"))
        self.assertTrue(self.mac.has_default("com.microsoft.Edge", "DefaultGeolocationSetting"))
        self.assertIn("kept (ZoneCloak has no record of writing it): com.google.Chrome WebRtcIPHandling = disable_non_proxied_udp", run.out)
        self.assertIn("to remove it: defaults delete com.google.Chrome WebRtcIPHandling", run.out)
        self.assertIn("kept (ZoneCloak has no record of writing it): com.microsoft.Edge DefaultGeolocationSetting = 2", run.out)
        self.assertFalse(os.path.exists(self.mac.state_dir))

    def test_record_of_one_browser_does_not_cover_the_other(self):
        self.mac.set_default("com.google.Chrome", "DefaultGeolocationSetting", "integer", "2")
        self.mac.set_default("com.microsoft.Edge", "DefaultGeolocationSetting", "integer", "2")
        self.mac.record(("com.google.Chrome", "WebRtcIPHandling"), ("com.microsoft.Edge", "DefaultGeolocationSetting"))
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.calls("defaults delete"), ["defaults delete com.microsoft.Edge DefaultGeolocationSetting"])
        self.assertTrue(self.mac.has_default("com.google.Chrome", "DefaultGeolocationSetting"))
        self.assertIn("kept (ZoneCloak has no record of writing it): com.google.Chrome DefaultGeolocationSetting = 2", run.out)

    def test_record_is_read_however_it_is_laid_out(self):
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "default_public_interface_only")
        self.mac.record(("com.google.Chrome", "WebRtcIPHandling"), compact=True)
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(self.mac.has_default("com.google.Chrome", "WebRtcIPHandling"))

    def test_without_the_state_directory_no_key_is_removed(self):
        shutil.rmtree(self.mac.state_dir)
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "disable_non_proxied_udp")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.calls("defaults delete"), [])
        self.assertIn("kept (ZoneCloak has no record of writing it): com.google.Chrome WebRtcIPHandling", run.out)

    def test_record_that_is_a_link_is_not_followed(self):
        elsewhere = os.path.join(self.mac.base, "elsewhere.json")
        self.mac.record(("com.google.Chrome", "WebRtcIPHandling"))
        os.rename(os.path.join(self.mac.state_dir, "manifest.json"), elsewhere)
        os.symlink(elsewhere, os.path.join(self.mac.state_dir, "manifest.json"))
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "disable_non_proxied_udp")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.calls("defaults delete"), [])
        self.assertTrue(os.path.exists(elsewhere))

    def test_another_copy_elsewhere_stops_the_cleanup(self):
        # The app is neither in /Applications nor in ~/Applications, but it is not gone: it sits
        # where somebody unpacked it. Its own "restore" has not been asked for.
        stray = self.mac.make_app(os.path.join(self.mac.home, "Downloads"), NEW)
        self.mac.set_spotlight(stray)
        run = self.uninstall()
        self.assertEqual(run.code, 1)
        self.assertTrue(os.path.isdir(self.mac.state_dir))
        self.assertTrue(os.path.isdir(stray))
        self.assertIn("another copy of ZoneCloak", run.err)
        self.assertIn(stray, run.err)
        self.assertIn("ZC_INSTALL_DIR=%s" % shell_quoted(os.path.dirname(stray)), run.err)
        self.assertEqual(self.mac.calls("zonecloak "), [])

        run = self.uninstall("--force")
        self.assertEqual(run.code, 3)
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertTrue(os.path.isdir(stray), "the copy itself is never touched from here")

    def test_search_results_that_are_gone_or_in_the_trash_do_not_stop_the_cleanup(self):
        trashed = self.mac.make_app(os.path.join(self.mac.home, ".Trash"), NEW)
        self.mac.set_spotlight(trashed, os.path.join(self.mac.home, "Desktop", "ZoneCloak.app"), "")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(self.mac.state_dir))

    def test_search_that_is_switched_off_does_not_stop_the_cleanup(self):
        run = self.uninstall(FAKE_MDFIND_EXIT="1")
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(self.mac.state_dir))

    def test_own_folders_are_removed_without_the_app_too(self):
        folder = os.path.join(self.mac.user_temp, "app.zonecloak.ZCProbe")
        write(os.path.join(folder, "x"), "x")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(folder))

    def test_login_item_the_tool_registered_is_pointed_out(self):
        # Only the app can unregister it. The script says where a person can, and does not call that done.
        self.mac.record(login_item=True)
        run = self.uninstall()
        self.assertEqual(run.code, 3)
        self.assertIn("System Settings > General > Login Items", run.out)
        self.assertIn("系统设置 > 通用 > 登录项", run.out)
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertIn("Uninstalled, except for the items above", run.err)

    def test_login_item_is_not_mentioned_when_the_tool_never_registered_one(self):
        self.mac.record(("com.google.Chrome", "WebRtcIPHandling"))
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertNotIn("Login Items", run.out + run.err)

    def test_own_preferences_are_removed_without_the_app_too(self):
        self.mac.set_default("app.zonecloak.ZCProbeSandboxed", "x", "string", "y")
        self.mac.set_default("app.zonecloak.ZoneCloak", "x", "string", "y")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(os.path.join(self.mac.fake, "defaults")) and os.listdir(os.path.join(self.mac.fake, "defaults")))
        self.assertIn("removed the preferences: app.zonecloak.ZCProbeSandboxed", run.out)

    def test_value_of_another_type_is_not_ours(self):
        self.mac.set_default("com.google.Chrome", "DefaultGeolocationSetting", "string", "2")
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "array", "(\n    disable_non_proxied_udp\n)")
        self.mac.set_default("com.microsoft.Edge", "WebRtcLocalhostIpHandling", "string", "default")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.calls("defaults delete"), [])
        self.assertIn("kept (not a value ZoneCloak writes): com.google.Chrome DefaultGeolocationSetting = 2", run.out)
        self.assertIn("kept (not a value ZoneCloak writes): com.google.Chrome WebRtcIPHandling = ( ...", run.out)
        self.assertIn("kept (not a value ZoneCloak writes): com.microsoft.Edge WebRtcLocalhostIpHandling = default", run.out)

    def test_key_that_cannot_be_deleted_is_reported(self):
        self.mac.set_default("com.google.Chrome", "DefaultGeolocationSetting", "integer", "2")
        self.mac.record(("com.google.Chrome", "DefaultGeolocationSetting"))
        run = self.uninstall(FAKE_DEFAULTS_DELETE_EXIT="1")
        self.assertEqual(run.code, 3)
        self.assertIn("could not remove: com.google.Chrome DefaultGeolocationSetting = 2", run.out)
        self.assertIn("run it yourself: defaults delete com.google.Chrome DefaultGeolocationSetting", run.out)

    def test_firefox_policies_are_only_pointed_out(self):
        self.mac.set_default("org.mozilla.firefox", "EnterprisePoliciesEnabled", "boolean", "1")
        self.mac.set_default("org.mozilla.firefox", "Preferences", "dictionary",
                             '{\n        "media.peerconnection.ice.default_address_only" =         {\n'
                             "            Status = locked;\n            Value = 1;\n        };\n"
                             '        "media.peerconnection.ice.no_host" =         {\n'
                             "            Status = locked;\n            Value = 1;\n        };\n    }")
        self.mac.set_default("org.mozilla.firefox", "Permissions", "dictionary",
                             "{\n        Location =         {\n            BlockNewRequests = 1;\n"
                             "            Locked = 1;\n        };\n    }")
        before = snapshot(os.path.join(self.mac.fake, "defaults"))
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(snapshot(os.path.join(self.mac.fake, "defaults")), before)
        for call in self.mac.calls("defaults "):
            self.assertRegex(call, r"^defaults read(-type)? ")       # nothing written, nothing deleted
        self.assertIn("org.mozilla.firefox  Preferences > media.peerconnection.ice.default_address_only", run.out)
        self.assertIn("org.mozilla.firefox  Preferences > media.peerconnection.ice.no_host", run.out)
        self.assertNotIn("proxy_only_if_behind_proxy", run.out)
        self.assertIn("org.mozilla.firefox  Permissions > Location", run.out)
        self.assertIn("remove them by hand", run.out)
        self.assertIn("defaults read org.mozilla.firefox", run.out)

    def test_firefox_without_our_entries_is_not_mentioned(self):
        self.mac.set_default("org.mozilla.firefox", "Preferences", "dictionary",
                             '{\n        "browser.startup.homepage" =         {\n            Status = locked;\n'
                             '            Value = "https://example.org/";\n        };\n    }')
        self.mac.set_default("org.mozilla.firefox", "Permissions", "dictionary",
                             "{\n        Camera =         {\n            BlockNewRequests = 1;\n        };\n    }")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertNotIn("Firefox", run.out)

    def test_session_variables_are_pointed_out_and_not_unset(self):
        self.mac.set_session_variable("TZ", "Asia/Tokyo")
        self.mac.set_session_variable("__XPC_TZ", "Asia/Tokyo")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertIn("(TZ=Asia/Tokyo __XPC_TZ=Asia/Tokyo)", run.out)
        self.assertIn("    launchctl unsetenv TZ\n", run.out)
        self.assertIn("    launchctl unsetenv __XPC_TZ\n", run.out)
        self.assertEqual(self.mac.calls("launchctl "), ["launchctl getenv TZ", "launchctl getenv __XPC_TZ"])

    def test_one_session_variable_is_enough_for_the_notice(self):
        self.mac.set_session_variable("__XPC_TZ", "Europe/Kyiv")
        run = self.uninstall()
        self.assertIn("(__XPC_TZ=Europe/Kyiv)", run.out)
        self.assertIn("launchctl unsetenv TZ", run.out)
        self.assertIn("launchctl unsetenv __XPC_TZ", run.out)

    def test_session_variables_the_tool_recorded_are_taken_back(self):
        # The self-check puts a zone into the login session for a few seconds, and records that
        # first. A tool that died in those seconds left the variables and the record.
        for plain in (False, True):
            with self.subTest(plain_slashes=plain):
                self.setUp()
                self.mac.set_session_variable("TZ", "America/New_York")
                self.mac.set_session_variable("__XPC_TZ", "America/New_York")
                self.mac.record(session={"TZ": "America/New_York", "__XPC_TZ": "America/New_York"}, plain_slashes=plain)
                run = self.uninstall(unsets=("TZ", "__XPC_TZ"))
                self.assertEqual(run.code, 0, run.err)
                self.assertFalse(self.mac.has_session_variable("TZ"))
                self.assertFalse(self.mac.has_session_variable("__XPC_TZ"))
                self.assertIn("removed the session variable: TZ=America/New_York", run.out)
                self.assertIn("removed the session variable: __XPC_TZ=America/New_York", run.out)
                self.assertNotIn("cannot tell who set them", run.out)

    def test_session_variable_with_another_value_than_recorded_is_somebody_elses(self):
        self.mac.set_session_variable("TZ", "Europe/Berlin")
        self.mac.set_session_variable("__XPC_TZ", "America/New_York")
        self.mac.record(session={"TZ": "America/New_York", "__XPC_TZ": "America/New_York"})
        run = self.uninstall(unsets=("__XPC_TZ",))
        self.assertEqual(run.code, 0, run.err)
        self.assertTrue(self.mac.has_session_variable("TZ"))
        self.assertFalse(self.mac.has_session_variable("__XPC_TZ"))
        self.assertIn("(TZ=Europe/Berlin)", run.out)
        self.assertIn("cannot tell who set them", run.out)

    def test_record_of_one_session_variable_does_not_cover_the_other(self):
        self.mac.set_session_variable("TZ", "Asia/Tokyo")
        self.mac.set_session_variable("__XPC_TZ", "Asia/Tokyo")
        self.mac.record(session={"__XPC_TZ": "Asia/Tokyo"})
        run = self.uninstall(unsets=("__XPC_TZ",))
        self.assertTrue(self.mac.has_session_variable("TZ"))
        self.assertIn("(TZ=Asia/Tokyo)", run.out)

    def test_session_variable_that_cannot_be_taken_back_is_not_called_done(self):
        self.mac.set_session_variable("TZ", "Asia/Tokyo")
        self.mac.record(session={"TZ": "Asia/Tokyo"})
        run = self.uninstall(unsets=("TZ",), FAKE_UNSETENV_FAILS="1")
        self.assertEqual(run.code, 3)
        self.assertIn("could not remove the session variable: TZ=Asia/Tokyo", run.out)
        self.assertIn("launchctl unsetenv TZ", run.out)

    def test_dry_run_takes_no_session_variable_back(self):
        self.mac.set_session_variable("TZ", "Asia/Tokyo")
        self.mac.record(session={"TZ": "Asia/Tokyo"})
        run = self.uninstall("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertTrue(self.mac.has_session_variable("TZ"))
        self.assertIn("would remove the session variable: TZ=Asia/Tokyo", run.out)

    def test_clean_machine_gets_no_notices(self):
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertNotIn("launchctl unsetenv", run.out)
        self.assertNotIn("Firefox", run.out)
        self.assertNotIn("defaults delete", run.out)
        self.assertNotIn("Login Items", run.out)
        self.assertIn("none of the policy keys on the list is set", run.out)
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertIn("ZoneCloak has been uninstalled.", run.out)

    def test_missing_state_directory_is_fine(self):
        shutil.rmtree(self.mac.state_dir)
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertIn("there is no state directory", run.out)

    def test_dry_run_changes_nothing(self):
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "default_public_interface_only")
        self.mac.set_default("com.google.Chrome", "DefaultGeolocationSetting", "integer", "3")
        self.mac.record(("com.google.Chrome", "WebRtcIPHandling"), ("com.google.Chrome", "DefaultGeolocationSetting"))
        self.mac.set_session_variable("TZ", "Asia/Tokyo")
        before = snapshot(self.mac.root), snapshot(self.mac.home), snapshot(os.path.join(self.mac.fake, "defaults"))
        run = self.uninstall("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual((snapshot(self.mac.root), snapshot(self.mac.home),
                          snapshot(os.path.join(self.mac.fake, "defaults"))), before)
        self.assertEqual(self.mac.calls("defaults delete"), [])
        self.assertIn("would remove: com.google.Chrome WebRtcIPHandling = default_public_interface_only", run.out)
        self.assertIn("kept (not a value ZoneCloak writes): com.google.Chrome DefaultGeolocationSetting = 3", run.out)
        self.assertIn("would remove the state directory: " + self.mac.state_dir, run.out)
        self.assertIn("nothing was changed", run.out)

    def test_copy_still_running_from_the_trash_stops_the_cleanup(self):
        self.mac.set_running(os.path.join(self.mac.home, ".Trash", "ZoneCloak.app"))
        self.mac.set_default("com.google.Chrome", "DefaultGeolocationSetting", "integer", "2")
        self.mac.record(("com.google.Chrome", "DefaultGeolocationSetting"))
        run = self.uninstall()
        self.assertEqual(run.code, 1)
        self.assertTrue(os.path.isdir(self.mac.state_dir))
        self.assertTrue(self.mac.has_default("com.google.Chrome", "DefaultGeolocationSetting"))
        self.assertIn("ZoneCloak is still running (perhaps the copy in the Trash)", run.err)
        self.assertEqual(self.mac.calls("pgrep "), ["pgrep -x -U 501 zonecloak"])
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3)
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertFalse(self.mac.has_default("com.google.Chrome", "DefaultGeolocationSetting"))
        self.assertIn("This script will not kill it", run.err)

    def test_somebody_elses_copy_does_not_stop_the_cleanup(self):
        # Another person on this Mac runs ZoneCloak. Their state is not what is cleaned up here.
        self.mac.set_running("/Applications/ZoneCloak.app")
        run = self.uninstall(FAKE_PROCESS_UID="502")
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(self.mac.state_dir))

    def test_home_directory_is_needed_for_the_usual_state_directory(self):
        for value in ("", "home"):
            with self.subTest(value=value):
                run = self.uninstall(HOME=value)
                self.assertEqual(run.code, 1)
                self.assertIn("There is no usable HOME", run.err)
                self.assertTrue(os.path.isdir(self.mac.state_dir))


class UninstallCurrentTests(UninstallTestCase):
    """A 0.3 installation: the app undoes its own changes, its agent leaves launchd, the helper puts
    back what it changed and only then are the helper, its data, the right and the app removed
    (through sudo), and last this person's part."""

    def setUp(self):
        super().setUp()
        self.app = self.mac.install_current(NEW)
        self.mac.make_state()
        self.before = snapshot(self.mac.root), snapshot(self.mac.home)

    def assertNothingRemoved(self):
        self.assertEqual(snapshot(self.mac.root), self.before[0])
        self.assertEqual(snapshot(self.mac.home), self.before[1])
        self.assertIsNotNone(self.mac.right())

    def assertEverythingRemoved(self):
        self.assertEqual(self.mac.system_parts(), [])
        self.assertIsNone(self.mac.right())
        self.assertIsNone(self.mac.job("system", HELPER))
        self.assertIsNone(self.mac.job("gui", AGENT))
        self.assertEqual(os.listdir(self.mac.applications), [])
        self.assertFalse(os.path.lexists(self.mac.agent_plist))
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertIsNone(self.mac.running())
        # Neither the installation nor the uninstallation wrote an override that would outlast it.
        self.assertIsNone(self.mac.override("system", HELPER))
        self.assertIsNone(self.mac.override("gui", AGENT))

    def test_uninstall_puts_back_and_removes_everything(self):
        profiles = self.profiles()
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEverythingRemoved()
        self.assertTrue(os.path.exists(os.path.join(self.mac.fake, "helper-restored")))
        calls = self.mac.calls()
        # The app's own changes first, then the agent leaves launchd (nothing reports to the helper
        # any more, and the app's fallback cannot freeze anything), then root: the helper puts back
        # what it changed before anything of it is removed.
        order = [self.index_of(calls, prefix) for prefix in (
            "zonecloak %s restore --wait" % NEW, "launchctl bootout gui/501/" + AGENT, "sudo ",
            "helper %s admin restore-all" % NEW, "launchctl bootout system/" + HELPER,
            "security authorizationdb remove " + RIGHT)]
        self.assertEqual(order, sorted(order))
        sudo = self.mac.calls("sudo ")
        self.assertEqual(len(sudo), 1)
        self.assertRegex(sudo[0], r"^sudo \S*bash -c <script> zonecloak-root 0 %s$" % re.escape(self.mac.root))
        self.assertEqual(self.profiles(), profiles)
        self.assertIn("restored: the zone link, 2 fixes", run.out)
        self.assertIn("ZoneCloak has been uninstalled.", run.out)
        # What the part that needs an administrator does is said before sudo asks.
        self.assertLess(run.out.index("The part that needs an administrator"), run.out.index("The system helper puts back everything it changed"))

    def test_uninstall_runs_piped_in_as_well(self):
        run = self.uninstall(piped=True)
        self.assertEqual(run.code, 0, run.err)
        self.assertEverythingRemoved()

    def make_region_kext(self, identifier):
        kext = os.path.join(self.mac.library, "Extensions", "ZoneCloakRegion.kext")
        write(os.path.join(kext, "Contents", "Info.plist"),
              "<plist><dict>\n<key>CFBundleIdentifier</key>\n<string>%s</string>\n</dict></plist>\n" % identifier)
        return kext

    def test_uninstall_takes_out_the_region_kext_the_helper_left(self):
        # 0.4.5: a region kext the helper's restore did not take out is unloaded and removed.
        kext = self.make_region_kext("dev.lumen.region")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.lexists(kext))
        self.assertEqual(self.mac.calls("kmutil "), ["kmutil unload -b dev.lumen.region"])
        self.assertLess(self.index_of(self.mac.calls(), "helper %s admin restore-all" % NEW), self.index_of(self.mac.calls(), "kmutil "))
        self.assertIn("Taking out the region kernel extension", run.out)

    def test_uninstall_leaves_a_kext_that_is_not_ours(self):
        kext = self.make_region_kext("com.example.other")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertTrue(os.path.isdir(kext))
        self.assertEqual(self.mac.calls("kmutil "), [])

    def leave_an_update(self, job):
        """What an update leaves, or has in place while it runs: its result, the directory the
        helper checked it in, the marker of a running update, and (JOB) its job in launchd."""
        marker = os.path.join(self.mac.helper_data, "update.marker")
        write(marker, "%s %s\n" % (NEW, "0" * 64))
        write(os.path.join(self.mac.helper_pub, "update.result"), "zonecloak-update 1\n")
        write(os.path.join(self.mac.helper_data, "update", "payload.zip"), "an archive\n")
        write(os.path.join(self.mac.helper_data, "update", "unpacked", "ZoneCloak.app", "Contents", "Info.plist"), "<plist/>\n")
        write(os.path.join(self.mac.helper_data, "log", "update.log"), "==> ...\n")
        if job:
            write(os.path.join(self.mac.fake, "launchd", "system", UPDATE_JOB), os.path.join(self.mac.helper_data, "update", "job.plist") + "\n")
        # The helper says, each time it is called, whether the marker is there.
        real = os.path.join(self.mac.base, "helper.real")
        os.rename(self.mac.helper, real)
        write(self.mac.helper, '#!/bin/bash\nif [ -e "%s" ]; then echo "note marker there: $*" >>"$ZC_FAKE/calls.log"; fi\nexec "%s" "$@"\n' % (marker, real))
        os.chmod(self.mac.helper, 0o755)
        return marker

    def test_uninstall_removes_what_an_update_left(self):
        self.leave_an_update(job=False)
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEverythingRemoved()
        self.assertEqual(self.mac.calls("launchctl bootout system/" + UPDATE_JOB), [], "no job, nothing to take out")
        self.assertEqual(self.mac.calls("helper %s admin restore-all" % NEW), ["helper %s admin restore-all" % NEW])
        self.assertEqual(self.mac.calls("note marker there"), [])

    def test_uninstall_stops_an_update_that_is_under_way_first(self):
        self.leave_an_update(job=True)
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEverythingRemoved()
        self.assertIsNone(self.mac.job("system", UPDATE_JOB))
        calls = self.mac.calls()
        order = [self.index_of(calls, prefix) for prefix in (
            "sudo ", "launchctl bootout system/" + UPDATE_JOB, "helper %s admin restore-all" % NEW)]
        order.append(calls.index("launchctl bootout system/" + HELPER))
        self.assertEqual(order, sorted(order))
        self.assertEqual(calls.count("launchctl bootout system/" + HELPER), 1)
        # With the marker in place a helper that is stopped keeps the apps frozen: it is gone
        # before the helper is asked for anything.
        self.assertEqual(self.mac.calls("note marker there"), [])
        self.assertIn("Stopping the update that is under way", run.out)

    def test_update_job_that_does_not_leave_launchd_is_said(self):
        self.leave_an_update(job=True)
        stub = os.path.join(self.mac.root, "bin", "launchctl")
        os.rename(stub, stub + ".real")
        write(stub, '#!/bin/bash\nif [ "$1 $2" = "bootout system/%s" ]; then printf "launchctl %%s\\n" "$*" >>"$ZC_FAKE/calls.log"; exit 36; fi\n'
              'exec "%s.real" "$@"\n' % (UPDATE_JOB, stub))
        os.chmod(stub, 0o755)
        run = self.uninstall()
        self.assertEqual(run.code, 3)
        self.assertIn("launchd still has the update's job: system/" + UPDATE_JOB, run.err)
        # A minute: the update puts things back before it ends.
        self.assertEqual(len(self.mac.calls("launchctl print system/" + UPDATE_JOB)), 122)
        self.assertIsNone(self.mac.job("system", HELPER), "the rest goes all the same")

    def test_dry_run_names_the_update_job(self):
        self.leave_an_update(job=True)
        before = snapshot(self.mac.root)
        run = self.uninstall("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertIn("stop an update that is under way, if there is one: system/" + UPDATE_JOB, run.out)
        self.assertEqual(snapshot(self.mac.root), before)
        self.assertIsNotNone(self.mac.job("system", UPDATE_JOB))

    def test_helper_that_cannot_put_everything_back_removes_nothing(self):
        run = self.uninstall(FAKE_RESTORE_ALL_EXIT="6")
        self.assertEqual(run.code, 6)
        self.assertIn("could not restore: the computer name was changed since", run.out + run.err)
        self.assertIn("nothing was removed", run.err)
        self.assertEqual(snapshot(self.mac.root), self.before[0])
        self.assertIsNotNone(self.mac.right())
        self.assertTrue(os.path.exists(self.mac.agent_plist))
        self.assertTrue(os.path.isdir(self.mac.state_dir))
        # The agent this script took out of launchd runs again.
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        self.assertEqual(self.mac.running(), self.app)
        self.assertEqual(self.mac.calls("launchctl bootout system/"), [])

    def test_agent_switched_off_meanwhile_is_switched_on_when_it_runs_again(self):
        # Switched off while it ran ("launchctl disable" leaves a loaded job alone): after the
        # stop it is loaded again all the same, as it was before this script.
        self.mac.set_override("gui", AGENT, "disabled")
        run = self.uninstall(FAKE_RESTORE_ALL_EXIT="6")
        self.assertEqual(run.code, 6)
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        self.assertEqual(self.mac.override("gui", AGENT), "enabled")
        self.assertIn("ZoneCloak is running again.", run.err)

    def test_helper_of_another_account_is_left_to_that_account_unless_forced(self):
        # That account's agent, state and own changes can only be put back from that account.
        write(os.path.join(self.mac.helper_data, "owner"), "502\n")
        self.before = snapshot(self.mac.root), snapshot(self.mac.home)
        run = self.uninstall()
        self.assertEqual(run.code, 1)
        self.assertIn("belongs to another account (user id 502)", run.err)
        self.assertIn("Nothing was removed.", run.err)
        self.assertEqual(snapshot(self.mac.root), self.before[0])
        self.assertEqual(self.mac.calls("helper "), [], "nothing of the other account's was put back either")
        self.assertEqual(self.mac.job("system", HELPER), self.mac.daemon_plist)
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist, "this account's agent runs again")
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3)
        self.assertIn("that account's agent and its own changes stay behind", run.err)
        self.assertEverythingRemoved()

    def test_force_removes_everything_even_when_the_helper_cannot_put_everything_back(self):
        run = self.uninstall("--force", FAKE_RESTORE_ALL_EXIT="6")
        self.assertEqual(run.code, 3)
        self.assertEverythingRemoved()
        self.assertIn("--force: removing it all the same", run.err)

    def test_missing_helper_program_stops_unless_forced(self):
        os.remove(self.mac.helper)
        self.before = snapshot(self.mac.root), snapshot(self.mac.home)
        run = self.uninstall()
        self.assertEqual(run.code, 1)
        self.assertIn("The system helper's program is gone", run.err)
        self.assertEqual(snapshot(self.mac.root), self.before[0])
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3)
        self.assertEverythingRemoved()

    def test_missing_helper_program_names_what_0_4_5_leaves_and_touches_nothing_unless_forced(self):
        # 0.4.5 (review PB-4): the warning names what a helper that is gone may have left of
        # 0.4.5's fixes; without --force nothing is emptied, copied or removed.
        os.remove(self.mac.helper)
        write(os.path.join(self.mac.helper_data, "record.json"), '{"originals":{"leasePin":{"service":"Wi-Fi"}}}\n')
        self.before = snapshot(self.mac.root), snapshot(self.mac.home)
        run = self.uninstall()
        self.assertEqual(run.code, 1)
        for item in ("the system time zone", "a network service it set up by hand", "Using DHCP", "/etc/ntp.conf",
                     "HideWiFiInfo", "com.apple/250.ZoneCloak"):
            self.assertIn(item, run.err)
        self.assertEqual(self.mac.calls("pfctl "), [])
        self.assertEqual(snapshot(self.mac.root), self.before[0])
        self.assertEqual(os.listdir(self.mac.root_tmp), [])

    def test_forced_without_the_helper_program_empties_the_anchor_and_keeps_a_copy_of_the_record(self):
        os.remove(self.mac.helper)
        record = '{"originals":{"leasePin":{"service":"Wi-Fi"}}}\n'
        write(os.path.join(self.mac.helper_data, "record.json"), record)
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3, run.err)
        self.assertEverythingRemoved()
        # The anchor's fixed name, nothing else of pf's.
        self.assertEqual(self.mac.calls("pfctl "), ["pfctl -a com.apple/250.ZoneCloak -F all"])
        self.assertIn("Emptying the pf anchor com.apple/250.ZoneCloak", run.out)
        # The copy: in root's temporary directory, made before the helper's data went, given to
        # the person, and said where.
        copies = os.listdir(self.mac.root_tmp)
        self.assertEqual(len(copies), 1)
        self.assertRegex(copies[0], r"^zonecloak-record\.\w{6}$")
        copy = os.path.join(self.mac.root_tmp, copies[0])
        self.assertEqual(read(copy), record)
        self.assertEqual(os.stat(copy).st_mode & 0o777, 0o600)
        self.assertIn("is kept, to put things back by hand: " + copy, run.out)
        self.assertEqual(self.mac.calls("chown "), ["chown 501 " + copy])
        # Only once launchd has let go of the helper: one still running could load the rules again.
        self.assertGreater(self.index_of(self.mac.calls(), "pfctl "), self.index_of(self.mac.calls(), "launchctl bootout system/" + HELPER))

    def test_forced_without_the_helper_program_keeps_its_data_when_no_copy_can_be_made(self):
        os.remove(self.mac.helper)
        write(os.path.join(self.mac.helper_data, "record.json"), "{}\n")
        # No temporary directory to make it in (a test may run as root: no mode stops it).
        os.rmdir(self.mac.root_tmp)
        write(self.mac.root_tmp, "not a directory\n")
        try:
            run = self.uninstall("--force")
        finally:
            os.remove(self.mac.root_tmp)
            os.makedirs(self.mac.root_tmp)
        self.assertEqual(run.code, 3)
        self.assertIn("Could not keep a copy of the system helper's record; its data was kept: " + self.mac.helper_data, run.err)
        self.assertTrue(os.path.isfile(os.path.join(self.mac.helper_data, "record.json")))
        self.assertEqual(os.listdir(self.mac.root_tmp), [])
        # The rest goes as before.
        self.assertFalse(os.path.lexists(self.mac.daemon_plist))
        self.assertIsNone(self.mac.right())

    # 0.4.6: what the helper changed goes back by the list it keeps next to its record, three-way.

    def undo_list(self, *lines):
        write(os.path.join(self.mac.helper_data, "undo-0.4.6.txt"), "zonecloak-undo 1\n" + "".join("\t".join(l) + "\n" for l in lines))

    @staticmethod
    def b64(text):
        return base64.b64encode(text.encode()).decode()

    def smb_domain(self):
        return os.path.join(self.mac.root, "Library", "Preferences", "SystemConfiguration", "com.apple.smb.server")

    def smb_file(self, key):
        # The defaults stub keeps DOMAIN/KEY under fake/defaults; the domain here is a path.
        return self.mac.fake + "/defaults" + self.smb_domain() + "/" + key

    def set_smb(self, key, value):
        write(self.smb_file(key), "string\n%s\n" % value)

    def test_forced_without_the_helper_program_puts_0_4_6_back_by_its_list(self):
        os.remove(self.mac.helper)
        write(os.path.join(self.mac.helper_data, "record.json"), "{}\n")
        write(os.path.join(self.mac.fake, "airport", "en1"), "off\n")
        self.set_smb("NetBIOSName", "MACBOOK-PRO")
        self.set_smb("ServerDescription", "MacBook Pro")
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "disable_non_proxied_udp")
        self.undo_list(("pf-anchor", "com.apple/251.ZoneCloakTunnel", "1234567890"),
                       ("wifi-power", "en1", "on", "off"),
                       ("smb", "NetBIOSName", self.b64("ANNAS-MBP"), self.b64("MACBOOK-PRO") + "," + self.b64("MACBOOKPRO")),
                       ("smb", "ServerDescription", "-", self.b64("MacBook Pro")),
                       ("defaults-user", "501", "com.google.Chrome", "WebRtcIPHandling", "-", self.b64("disable_non_proxied_udp")),
                       ("chrome-country", "variations_country", self.b64('"XX"')))
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3, run.err)
        self.assertEverythingRemoved()
        self.assertIn("pfctl -a com.apple/251.ZoneCloakTunnel -F all", self.mac.calls("pfctl "))
        self.assertIn("pfctl -X 1234567890", self.mac.calls("pfctl "))
        self.assertEqual(read(os.path.join(self.mac.fake, "airport", "en1")), "on\n")
        self.assertEqual(read(self.smb_file("NetBIOSName")), "string\nANNAS-MBP\n")
        self.assertFalse(os.path.exists(self.smb_file("ServerDescription")))
        self.assertFalse(self.mac.has_default("com.google.Chrome", "WebRtcIPHandling"))
        self.assertIn("Chrome writes it again when it starts", run.out)
        # Root wrote none of the person's preferences: the line went to their own part, whose
        # hand-over file is gone afterwards.
        self.assertEqual([c for c in self.mac.calls("sudo ") if "defaults" in c], [])
        self.assertEqual([n for n in os.listdir(self.mac.root_tmp) if n.startswith("zonecloak-userprefs.")], [])
        # No value of the person's is printed.
        for value in ("ANNAS-MBP", "MACBOOK-PRO", "MacBook Pro", "en1", "XX"):
            self.assertNotIn(value, run.out + run.err)
        # After launchd let go of the helper, like the router block's anchor.
        self.assertGreater(self.index_of(self.mac.calls(), "pfctl -a com.apple/251"), self.index_of(self.mac.calls(), "launchctl bootout system/" + HELPER))

    def test_0_4_6_list_leaves_what_was_changed_since(self):
        os.remove(self.mac.helper)
        write(os.path.join(self.mac.fake, "airport", "en1"), "on\n")
        self.set_smb("NetBIOSName", "MINE-NOW")
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "default")
        self.undo_list(("wifi-power", "en1", "on", "off"),
                       ("smb", "NetBIOSName", self.b64("ANNAS-MBP"), self.b64("MACBOOK-PRO")),
                       ("defaults-user", "501", "com.google.Chrome", "WebRtcIPHandling", "-", self.b64("disable_non_proxied_udp")))
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3, run.err)
        self.assertEqual(self.mac.calls("networksetup -setairportpower"), [])
        self.assertEqual(read(self.smb_file("NetBIOSName")), "string\nMINE-NOW\n")
        self.assertEqual(read(os.path.join(self.mac.fake, "defaults", "com.google.Chrome", "WebRtcIPHandling")), "string\ndefault\n")
        self.assertEqual(self.mac.calls("defaults write"), [])
        self.assertEqual(self.mac.calls("defaults delete " + self.smb_domain()), [])

    def test_0_4_6_list_lines_that_do_not_check_are_left(self):
        os.remove(self.mac.helper)
        self.undo_list(("pf-anchor", "com.apple/250.ZoneCloak", "1"),
                       ("wifi-power", "en1; rm -rf /", "on", "off"),
                       ("smb", "DOSCodePage", "-", self.b64("437")),
                       ("defaults-user", "501", "com.google.Chrome;x", "WebRtcIPHandling", "-", self.b64("x")),
                       ("defaults-user", "501", "com.google.Chrome", "WebRtcIPHandling", self.b64("theirs"), self.b64("x")),
                       ("something-later", "a", "b"))
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3, run.err)
        self.assertEqual([c for c in self.mac.calls("pfctl ") if "251" in c or "-X" in c], [])
        self.assertEqual(self.mac.calls("networksetup "), [])
        self.assertEqual(self.mac.calls("defaults write"), [])
        self.assertEqual([c for c in self.mac.calls("defaults ") if "Chrome" in c], [])
        self.assertIn("a line of a kind this script does not know, left alone", run.err)
        self.assertIn("had a value before, to put back by hand", run.out)

    def test_0_4_6_policies_that_are_not_text_are_named_to_put_back_by_hand(self):
        # Firefox's EnterprisePoliciesEnabled (a bool) and Preferences (a dictionary) are no
        # strings the script can compare: the helper lists them as report-only lines
        # (defaults-user-manual, the domain and the key in base64), and the script names each,
        # writing nothing; Chrome's string policy still goes back by its line (review L1-5).
        os.remove(self.mac.helper)
        write(os.path.join(self.mac.helper_data, "record.json"), "{}\n")
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "disable_non_proxied_udp")
        self.mac.set_default("org.mozilla.firefox", "EnterprisePoliciesEnabled", "bool", "1")
        self.mac.set_default("org.mozilla.firefox", "Preferences", "dict",
                             "{ \"media.peerconnection.ice.no_host\" = { Status = locked; Value = 1; }; }")
        self.undo_list(("defaults-user", "501", "com.google.Chrome", "WebRtcIPHandling", "-", self.b64("disable_non_proxied_udp")),
                       ("defaults-user-manual", "501", self.b64("org.mozilla.firefox"), self.b64("EnterprisePoliciesEnabled")),
                       ("defaults-user-manual", "501", self.b64("org.mozilla.firefox"), self.b64("Preferences")))
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3, run.err)
        self.assertFalse(self.mac.has_default("com.google.Chrome", "WebRtcIPHandling"))
        # Named, each, and left as they are: the script writes none of them.
        self.assertIn("org.mozilla.firefox EnterprisePoliciesEnabled: put back by hand", run.err)
        self.assertIn("org.mozilla.firefox Preferences: put back by hand", run.err)
        self.assertTrue(self.mac.has_default("org.mozilla.firefox", "EnterprisePoliciesEnabled"))
        self.assertTrue(self.mac.has_default("org.mozilla.firefox", "Preferences"))
        self.assertEqual([c for c in self.mac.calls("defaults ") if "firefox" in c and ("write" in c or "delete" in c)], [])
        self.assertNotIn("a line of a kind this script does not know", run.err)
        # The warning no longer says that every policy goes back by the list.
        self.assertNotIn("the browsers' WebRTC policies (put back with --force by the list the helper kept", run.err)
        self.assertIn("Firefox's EnterprisePoliciesEnabled and Preferences are only named, to put back by hand", run.err)
        self.assertIn("Firefox 的 EnterprisePoliciesEnabled 和 Preferences 只列出来", run.err)

    def test_0_4_6_report_only_lines_that_do_not_check_are_left_unnamed(self):
        # A report-only line whose fields do not check (an account that is no number, a domain or
        # key that is not base64 of a name, a field too many or too few) names nothing: it is said
        # and left, like any line the script cannot read.
        os.remove(self.mac.helper)
        self.undo_list(("defaults-user-manual", "x501", self.b64("org.mozilla.firefox"), self.b64("Preferences")),
                       ("defaults-user-manual", "501", self.b64("org.mozilla.firefox; rm -rf /"), self.b64("Preferences")),
                       ("defaults-user-manual", "501", self.b64("org.mozilla.firefox"), self.b64("-Preferences")),
                       ("defaults-user-manual", "501", "org.mozilla.firefox", "Preferences"),
                       ("defaults-user-manual", "501", self.b64("org.mozilla.firefox"), self.b64("Prefer\nences")),
                       ("defaults-user-manual", "501", self.b64("org.mozilla.firefox")),
                       ("defaults-user-manual", "501", self.b64("org.mozilla.firefox"), self.b64("Preferences"), "x"))
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3, run.err)
        self.assertNotIn("put back by hand", run.err.replace("only named, to put back by hand", ""))
        self.assertNotIn("rm -rf", run.out + run.err)
        self.assertEqual(run.err.count("a report-only line that does not check, left alone"), 7, run.err)
        self.assertEqual([c for c in self.mac.calls("defaults ") if "firefox" in c], [])

    def test_0_4_6_report_only_lines_of_another_account_say_so(self):
        os.remove(self.mac.helper)
        self.undo_list(("defaults-user-manual", "502", self.b64("org.mozilla.firefox"), self.b64("Preferences")))
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3, run.err)
        self.assertIn("org.mozilla.firefox Preferences: put back by hand, in another account's preferences", run.err)

    def test_0_4_6_preferences_of_another_account_are_not_handed_over(self):
        os.remove(self.mac.helper)
        self.mac.set_default("com.google.Chrome", "WebRtcIPHandling", "string", "disable_non_proxied_udp")
        self.undo_list(("defaults-user", "502", "com.google.Chrome", "WebRtcIPHandling", "-", self.b64("disable_non_proxied_udp")))
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3, run.err)
        self.assertIn("another account's preferences, left to that account", run.err)
        self.assertTrue(self.mac.has_default("com.google.Chrome", "WebRtcIPHandling"))

    def test_0_4_6_list_of_another_format_is_not_followed(self):
        os.remove(self.mac.helper)
        write(os.path.join(self.mac.helper_data, "undo-0.4.6.txt"), "zonecloak-undo 2\npf-anchor\tcom.apple/251.ZoneCloakTunnel\t1\n")
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3)
        self.assertIn("is not one this script reads", run.err)
        self.assertEqual([c for c in self.mac.calls("pfctl ") if "251" in c], [])

    def test_without_force_the_0_4_6_list_is_not_followed(self):
        os.remove(self.mac.helper)
        write(os.path.join(self.mac.fake, "airport", "en1"), "off\n")
        self.undo_list(("wifi-power", "en1", "on", "off"))
        run = self.uninstall()
        self.assertEqual(run.code, 1)
        self.assertIn("the Wi-Fi power", run.err)
        self.assertEqual(self.mac.calls("networksetup "), [])

    def test_failing_pfctl_is_said_and_the_uninstallation_goes_on(self):
        os.remove(self.mac.helper)
        run = self.uninstall("--force", FAKE_PFCTL_EXIT="1")
        self.assertEqual(run.code, 3)
        self.assertIn("sudo pfctl -a com.apple/250.ZoneCloak -F all", run.err)
        self.assertEverythingRemoved()

    def test_a_helper_that_puts_everything_back_needs_no_anchor_flush_or_copy(self):
        write(os.path.join(self.mac.helper_data, "record.json"), "{}\n")
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.calls("pfctl "), [])
        self.assertEqual(os.listdir(self.mac.root_tmp), [])

    def test_own_restore_conflicts_stop_before_anything_is_removed(self):
        run = self.uninstall(FAKE_RESTORE_EXIT="6", FAKE_RESTORE_OUTPUT="left alone (changed by someone else since): AppleLocale")
        self.assertEqual(run.code, 6)
        self.assertNothingRemoved()
        self.assertEqual(self.mac.calls("sudo "), [])
        self.assertEqual(self.mac.calls("launchctl bootout"), [])
        self.assertIn("left alone (changed by someone else since): AppleLocale", run.err)
        # The agent that took the request stopped its own fixes and put back what it could: a
        # fresh process applies them again (review UNIN-2).
        self.assertEqual(self.mac.calls("launchctl kickstart"), ["launchctl kickstart -k gui/501/" + AGENT])

    def interrupted(self, when, *arguments):
        env = self.mac.environment({"FAKE_SUDO_INTERRUPT": when})
        process = subprocess.Popen([BASH, UNINSTALL] + list(arguments), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, env=env, start_new_session=True)
        out, err = process.communicate(timeout=120)
        return Run(process.returncode, out.decode("utf-8"), err.decode("utf-8"))

    def test_interrupted_at_sudos_prompt_has_the_agent_run_again(self):
        # The agent is out of launchd and the helper still installed: left so, the helper would
        # take the silence for a reason to freeze the protected apps (review UNIN-1).
        run = self.interrupted("prompt")
        self.assertNotEqual(run.code, 0)
        self.assertEqual(self.mac.calls("sudo "), ["sudo /bin/bash -c <script> zonecloak-root 0 " + self.mac.root])
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        self.assertEqual(self.mac.running(), self.app)
        self.assertEqual(self.mac.job("system", HELPER), self.mac.daemon_plist)
        self.assertTrue(os.path.exists(self.mac.helper))

    def test_interrupted_while_root_removes_the_helper_finishes_the_uninstallation(self):
        # Root's part ignores the interruption and finishes; so does the script: an agent started
        # again without its helper would freeze the apps itself.
        run = self.interrupted("root")
        self.assertEqual(run.code, 0, run.err)
        self.assertIsNone(self.mac.job("system", HELPER))
        self.assertIsNone(self.mac.job("gui", AGENT))
        self.assertFalse(os.path.lexists(self.mac.agent_plist))
        self.assertFalse(os.path.exists(self.mac.helper))
        self.assertEqual(self.mac.calls("launchctl bootstrap gui/"), [])

    def test_sudo_that_refuses_removes_nothing_and_the_agent_runs_again(self):
        run = self.uninstall(FAKE_SUDO_EXIT="1")
        self.assertEqual(run.code, 1)
        self.assertIn("the system helper was not removed", run.err)
        self.assertEqual(snapshot(self.mac.root), self.before[0])
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)
        self.assertEqual(self.mac.running(), self.app)

    def test_app_dragged_to_the_trash_still_has_the_helper_put_everything_back(self):
        shutil.rmtree(self.app)
        run = self.uninstall()
        self.assertEqual(run.code, 3)
        self.assertEverythingRemoved()
        self.assertTrue(os.path.exists(os.path.join(self.mac.fake, "helper-restored")))
        self.assertEqual(self.mac.calls("zonecloak "), [])
        self.assertIn("Language & Region", run.err)

    def test_dry_run_changes_nothing(self):
        run = self.uninstall("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertNothingRemoved()
        for call in self.mac.calls():
            self.assertTrue(call.startswith("defaults read "), call)
        self.assertIn("[dry-run]", run.out)
        self.assertIn("restore --wait", run.out)
        self.assertIn("admin restore-all", run.out)
        self.assertIn("through sudo (asks for your password once)", run.out)
        self.assertIn("would remove the state directory: " + self.mac.state_dir, run.out)

    def test_right_that_cannot_be_removed_is_reported(self):
        run = self.uninstall(FAKE_SECURITY_REMOVE_EXIT="1")
        self.assertEqual(run.code, 3)
        self.assertIn("could not remove the authorization right: " + RIGHT, run.err)
        self.assertEqual(self.mac.system_parts(), [])
        self.assertEqual(os.listdir(self.mac.applications), [])

    def test_copies_an_interrupted_installation_left_are_removed_by_root(self):
        ours = [self.mac.make_app(os.path.join(self.mac.base, name), NEW) for name in ("a", "b")]
        shutil.move(ours[0], self.app + ".old-1234")
        shutil.move(ours[1], self.app + ".new-77-")
        theirs = self.mac.make_app(os.path.join(self.mac.base, "c"), "7.0", identifier="com.example.Other")
        shutil.move(theirs, self.app + ".old-555")
        kept = self.app + ".old-keep"
        write(os.path.join(kept, "Contents", "note.txt"), "kept on purpose\n")
        run = self.uninstall()
        self.assertEqual(run.code, 3)
        self.assertEqual(sorted(os.listdir(self.mac.applications)), ["ZoneCloak.app.old-555", "ZoneCloak.app.old-keep"])
        self.assertIn("not ZoneCloak, left alone: " + self.app + ".old-555", run.err)

    def test_app_that_does_not_quit_stops_the_uninstall_and_its_agent_comes_back(self):
        run = self.uninstall(FAKE_AGENT_LINGERS="1", FAKE_QUIT_LIES=NEW)
        self.assertEqual(run.code, 1)
        self.assertIn("ZoneCloak did not quit; nothing was removed", run.err)
        self.assertEqual(self.mac.calls("sudo "), [])
        self.assertEqual(snapshot(self.mac.root), self.before[0])
        self.assertEqual(self.mac.job("gui", AGENT), self.mac.agent_plist)

    def test_leftovers_of_an_interrupted_uninstallation_go_with_force(self):
        # The helper's program and job went, its data and the right stayed.
        os.remove(self.mac.helper)
        os.remove(self.mac.daemon_plist)
        os.remove(os.path.join(self.mac.fake, "launchd", "system", HELPER))
        shutil.rmtree(self.app)
        os.remove(self.mac.agent_plist)
        run = self.uninstall("--force")
        self.assertEqual(run.code, 3)
        self.assertEverythingRemoved()

    def test_second_copy_at_home_is_removed_by_this_person(self):
        other = self.mac.make_app(self.mac.home_applications, OLD, with_helper=False)
        run = self.uninstall()
        self.assertEqual(run.code, 0, run.err)
        self.assertEverythingRemoved()
        self.assertFalse(os.path.exists(other))
        # The copy in /Applications is the one that is asked.
        self.assertEqual(self.mac.calls("zonecloak "), ["zonecloak %s restore --wait" % NEW])

    def test_copy_that_cannot_say_what_it_is_is_not_run_and_not_removed(self):
        os.remove(os.path.join(self.app, "Contents", "Info.plist"))
        self.before = snapshot(self.mac.root), snapshot(self.mac.home)
        run = self.uninstall()
        self.assertEqual(run.code, 1)
        self.assertNothingRemoved()
        self.assertEqual(self.mac.calls("zonecloak "), [])
        self.assertEqual(self.mac.calls("sudo "), [])


# ---------------------------------------------------------------------------------------------
# what the scripts are made of
# ---------------------------------------------------------------------------------------------

# Things bash 3.2 or the tools of macOS do not have, or that this project keeps out of its scripts.
NOT_FOR_BASH_3_2 = [
    (r"\b(declare|local|typeset)\s+-\w*[AgnlU]", "declare -A, -g, -n, -l, -u"),
    (r"\b(mapfile|readarray|coproc)\b", "mapfile, readarray, coproc"),
    (r"\$\{!?\w+(\[[^]]*\])?(\^\^?|,,?)", "case-changing expansion"),
    (r"\$\{\w+(\[[^]]*\])?@[A-Za-z]\}", "${name@operator}"),
    (r"\$\{\w+\[-\d+\]\}", "negative array index"),
    (r"\$\{\w+:[^}]*:\s*-\d+\}", "negative substring length"),
    (r"&>>|\|&|;;&|;&", "&>>, |&, ;;& or ;&"),
    (r"\[\[\s+-v\s", "[[ -v name ]]"),
    (r"\b(BASHPID|EPOCHSECONDS|EPOCHREALTIME|SRANDOM|BASH_ARGV0)\b", "variables of newer bash"),
    (r"printf\s+(-v\s+\w+\s+)?['\"]?%\(", "printf %(...)T"),
    (r"\bread\s+(-\w+\s+)*-\w*[iN]\b", "read -i, read -N"),
    (r"\bwait\s+-n\b", "wait -n"),
    (r"\bshopt\s+-s\s+(globstar|lastpipe|inherit_errexit|autocd|checkjobs|dirspell)", "shell options of newer bash"),
    (r"\b(head|tail)\s+-[nc]\s*-\d", "negative head or tail count"),
    (r"<<", "here-document or here-string (bash 3.2 puts them into a temporary file of its own)"),
    (r"[<>]\(", "process substitution"),
    (r"`", "backticks"),
    (r"\$\(\s*case\b", "case inside $( ), which bash 3.2 cannot parse"),
    (r"\becho\s+-[en]\b", "echo -e, echo -n"),
]
NOT_ON_MACOS = [
    (r"\bsed\s+(-\w+\s+)*-i\b", "sed -i"),
    # Where a command stands: the right's definition has a key named "timeout".
    (r"(^|[;&|(!]|\b(then|do|else|elif|if|while|until)\b)\s*(readlink\s+-f|realpath|sha256sum|timeout|tac|nproc|seq)\b",
     "tools macOS does not ship"),
    (r"\bdate\s+(-d|--date)|\bstat\s+-c\b|\bgrep\s+-\w*P|\bxargs\s+-r\b|\bsort\s+-V\b|\bmktemp\s+--", "GNU-only options"),
]
NEVER = [
    # sudo is reached through "$sudo_tool" only, see test_sudo_is_the_systems_own_and_reached_one_way.
    (r"(^|[;&|(]|\bthen\b|\bdo\b|\belse\b)\s*(eval|sudo|kill|pkill|killall)\b", "eval, sudo by name or killing a process"),
    (r"\bxattr\b|\bspctl\b|\btccutil\b", "tampering with quarantine, Gatekeeper or privacy settings"),
    (r"\.(zshrc|zprofile|bashrc|bash_profile|profile)\b", "shell profiles"),
]


# Programs a shell script could be tempted to call. Anything from this list that one of the
# scripts uses has to be in the list it checks before doing anything.
PROGRAMS = set("""
    awk basename cat chmod chown cmp codesign cp curl cut date dd defaults diff dirname ditto du env expr file find getconf grep
    head hostname id install launchctl ln ls lsregister mdfind mkdir mktemp mv open osascript perl pgrep plutil ps python3
    readlink rm rmdir ruby say security sed shasum sleep sort stat sw_vers sysctl tail tar tee touch tr uname uniq unzip wc
    which whoami xargs zip
""".split())
# A word where a command can stand: at the start of a line, after ; & | ( ! or a keyword, with
# keywords and ! in front of it (if ! mv ...) and variables set for that one command
# (LC_ALL=C mv ...) skipped.
COMMAND = re.compile(r"(?:^|[;&|(!]|\b(?:then|do|else|elif|if|while|until)\b)\s*(?:(?:then|do|else|elif|if|while|until|!)\s+)*"
                     r"(?:[A-Z_]+=[\w./-]*\s+)*([A-Za-z_][\w.-]*)(?=[\s;)]|$)")


class StaticTests(unittest.TestCase):
    def assertNone(self, path, rules):
        for number, line in code_lines(path):
            for pattern, what in rules:
                self.assertIsNone(re.search(pattern, line), "%s:%d uses %s: %s" % (os.path.basename(path), number, what, line.strip()))

    def stubs(self):
        found = []
        for folder, _, names in os.walk(FAKE_MAC):
            found += [os.path.join(folder, name) for name in names]
        return sorted(found)

    def test_scripts_use_nothing_newer_than_bash_3_2(self):
        for path in (TEMPLATE, UNINSTALL):
            self.assertNone(path, NOT_FOR_BASH_3_2 + NOT_ON_MACOS + NEVER)

    def test_no_variable_name_runs_into_non_ascii_text(self):
        # bash 3.2 reads the name after a $ byte by byte and asks the C library whether each
        # byte is a letter. On a Mac in a UTF-8 locale the first byte of many Chinese characters
        # is one, so "$version：" names a variable that does not exist, and "set -u" ends the
        # script there. Braces end the name whatever the locale.
        pattern = re.compile(r"\$[A-Za-z_][A-Za-z0-9_]*[^\x00-\x7f]")
        for path in [TEMPLATE, UNINSTALL] + self.stubs():
            with open(path, encoding="utf-8") as handle:
                for number, line in enumerate(handle, 1):
                    self.assertIsNone(pattern.search(line), "%s:%d: write ${name} where text that is not ASCII follows: %s"
                                      % (os.path.basename(path), number, line.strip()))

    def test_no_bracket_range_of_letters_in_a_pattern(self):
        # bash 3.2 on a Mac in a UTF-8 locale matches a range in a bracket expression by the
        # locale's collation, where "a-f" holds "A" to "E" too: "*[!0-9a-f]*" let an upper-case
        # checksum through (CI, macOS 15, 26 and 27). Spell the characters out.
        piece = r"(?:[0-9A-Za-z]-[0-9A-Za-z]|[0-9A-Za-z._])"
        pattern = re.compile(r"\*\[!?\^?" + piece + r"*[A-Za-z]-[A-Za-z]" + piece + r"*\]")
        for path in [TEMPLATE, UNINSTALL, os.path.join(ROOT, "ci", "package.sh")]:
            for number, line in code_lines(path):
                if "sed " in line or "grep " in line or "tr " in line or "awk " in line:
                    continue
                self.assertIsNone(pattern.search(line), "%s:%d: spell the characters out instead of a range: %s"
                                  % (os.path.basename(path), number, line.strip()))

    def test_stubs_run_under_bash_3_2_too(self):
        self.assertEqual(len(self.stubs()), 28)
        for path in self.stubs():
            self.assertNone(path, NOT_FOR_BASH_3_2)
            self.assertTrue(os.access(path, os.X_OK), path)

    def test_every_program_is_checked_before_anything_is_done(self):
        for path in (TEMPLATE, UNINSTALL):
            with self.subTest(script=os.path.basename(path)):
                lines = [line for _, line in code_lines(path)]
                checked = {"uname"}       # asked for by itself: it decides whether this is a Mac at all
                for line in lines:
                    listed = re.match(r"\s*for tool in (.+); do$", line)
                    if listed:
                        checked |= set(listed.group(1).split())
                used = set()
                for line in lines:
                    used |= set(COMMAND.findall(line)) & PROGRAMS
                self.assertEqual(used - checked, set(), "called without having been checked for")
                self.assertEqual(checked - used, set(), "checked for but never called")

    def test_sudo_is_the_systems_own_and_reached_one_way(self):
        # The only way to root: the system's sudo running the system's bash with the text of the
        # script's own root_part (and, for the list 0.2 protected, the installed helper). Only the
        # test hook replaces them, with its directory's sudo, which cannot make anybody root.
        expected = {
            TEMPLATE: ['"$sudo_tool" "$root_shell" -c "$(declare -f root_part)"\'; root_part "$@"\' zonecloak-root \\',
                       'if "$sudo_tool" "$helper_bin" admin set-protected "$@" </dev/null; then'],
            UNINSTALL: ['"$sudo_tool" "$root_shell" -c "$(declare -f root_part)"\'; root_part "$@"\' zonecloak-root "$force" "$sysroot" </dev/null'],
        }
        for path, lines in expected.items():
            with self.subTest(script=os.path.basename(path)):
                code = [line.strip() for _, line in code_lines(path)]
                self.assertEqual([line for line in code if "$sudo_tool" in line and not line.startswith(("sudo_tool=", "[ -x"))], lines)
                self.assertIn("sudo_tool=/usr/bin/sudo", code)
                self.assertIn("root_shell=/bin/bash", code)
                text = read(path)
                hook = text[text.index('sudo_tool=/usr/bin/sudo'):]
                hook = hook[:hook.index("\n  fi\n") + 5]
                self.assertIn('if [ -n "$sysroot" ]; then', hook)
                self.assertIn('sudo_tool="$sysroot/bin/sudo"', hook)
                self.assertNotIn("sudo -E", text)
                self.assertNotIn("--preserve-env", text)

    def test_root_part_takes_nothing_from_the_persons_environment(self):
        # Root gets what it needs as arguments; the person's environment (which other programs of
        # the person can set) decides nothing there, and root reads no file of theirs but the
        # download, which it checks against the checksum this script carries.
        for path in (TEMPLATE, UNINSTALL):
            with self.subTest(script=os.path.basename(path)):
                text = read(path)
                start = text.index("\n  root_part() {\n")
                body = text[start:text.index("\n  }\n", start)]
                for name in ("HOME", "ZC_HOME", "TMPDIR", "ZC_TEST_ROOT", "ZC_INSTALL_ZIP", "ZC_INSTALL_DIR", "BASH"):
                    self.assertIsNone(re.search(r"\$\{?%s\b" % name, body), "%s in root_part of %s" % (name, os.path.basename(path)))
                self.assertIn('PATH="${r_root:+$r_root/bin:}/usr/bin:/bin:/usr/sbin:/sbin"', body)
                self.assertNotIn("$PATH", body.replace('PATH="${r_root:+$r_root/bin:}/usr/bin:/bin:/usr/sbin:/sbin"', ""))

    def test_root_part_survives_being_handed_over_as_text(self):
        # What "declare -f" prints of root_part is what root's bash parses: it has to parse in
        # the bash the scripts run with, and keep every line that matters.
        script = ('eval "$(sed -n \'/^  root_part() {$/,/^  }$/p\' "$1")"\n'
                  'printed="$(declare -f root_part)"\n'
                  '"$2" -n -c "$printed" || exit 1\n'
                  'printf "%s\\n" "$printed"\n')
        needles = {TEMPLATE: ("r_on_exit", "r_put_back", "admin status --json", "authorizationdb write", "launchctl bootstrap"),
                   UNINSTALL: ("admin restore-all", "authorizationdb remove", "launchctl bootout", "exit 6")}
        for path, wanted in needles.items():
            with self.subTest(script=os.path.basename(path)):
                done = subprocess.run([BASH, "-c", script, "bash", path, BASH], capture_output=True, text=True, timeout=60)
                self.assertEqual(done.returncode, 0, done.stderr)
                printed = done.stdout
                self.assertTrue(printed.startswith("root_part () "), printed[:80])
                for needle in wanted:
                    self.assertIn(needle, printed)

    def test_whole_script_is_one_function_called_on_the_last_line(self):
        for path in (TEMPLATE, UNINSTALL):
            with self.subTest(script=os.path.basename(path)):
                lines = [line for _, line in code_lines(path)]
                self.assertEqual(read(path).splitlines()[0], "#!/bin/bash")
                top_level = [line for line in lines if line and not line.startswith((" ", "\t"))]
                self.assertEqual(top_level, ["main() {", "}", 'main "$@"'])
                self.assertTrue(read(path).endswith('\n}\n\nmain "$@"\n'))

    def test_uninstaller_has_no_way_to_download(self):
        for _, line in code_lines(UNINSTALL):
            self.assertIsNone(re.search(r"\b(curl|wget|nc|ftp|scp|git)\b|https?://", line), line)

    def test_installer_downloads_from_one_place_only(self):
        urls = [line for _, line in code_lines(TEMPLATE) if re.search(r"https?://", line)]
        # The one other address is the uninstall command that a rollback which could not put the
        # helper's fixes back names: it is printed, never fetched.
        named = [line.strip() for line in urls if "uninstall.sh | bash" in line]
        self.assertEqual(named, ['"curl -fsSL https://github.com/$repo/releases/download/v$version/uninstall.sh | bash" ;;'])
        self.assertEqual([line for line in urls if "uninstall.sh | bash" not in line and "identity=" not in line],
                         ['  url="https://github.com/$repo/releases/download/v$version/$zip_name"'])
        self.assertEqual([line.strip() for line in urls if "identity=" in line],
                         ['identity="https://github.com/$repo/.github/workflows/ci.yml@refs/heads/main"'])
        self.assertEqual(len([line for _, line in code_lines(TEMPLATE) if re.search(r"\bcurl\b.*\$url", line)]), 1)

    def test_packaging_lines_produce_the_installer_the_other_tests_run(self):
        # The lines of ci/package.sh that make the two release scripts, run as they are with the
        # variables package.sh has at that point. The rest of package.sh needs a Mac.
        if not shutil.which("shasum"):
            self.skipTest("no shasum on this machine")
        package = read(PACKAGE)
        start = package.index("# The installer carries the version")
        end = package.index('ls -la "$out"', start)
        work = os.path.realpath(tempfile.mkdtemp(prefix="zc-package-"))
        self.addCleanup(shutil.rmtree, work)
        archive = os.path.join(work, "ZoneCloak-%s-x27.zip" % NEW)
        with open(archive, "wb") as handle:
            handle.write(b"not really a zip\n")
        script = "\n".join(["set -euo pipefail", "full_version='%s'" % NEW, "out='%s'" % work,
                            "zip='%s'" % archive, package[start:end]])
        done = subprocess.run([BASH, "-c", script], cwd=ROOT, capture_output=True, timeout=60,
                              env=dict(os.environ, GITHUB_REPOSITORY=REPO))
        self.assertEqual(done.returncode, 0, done.stderr.decode("utf-8"))
        expected = read(TEMPLATE)
        self.assertEqual(set(re.findall(r"@([A-Z][A-Z0-9_]*)@", expected)), {"VERSION", "ZIP_NAME", "ZIP_SHA256", "REPO"})
        for placeholder, value in (("@VERSION@", NEW), ("@ZIP_NAME@", os.path.basename(archive)),
                                   ("@ZIP_SHA256@", sha256_of(archive)), ("@REPO@", REPO)):
            expected = expected.replace(placeholder, value)
        self.assertEqual(read(os.path.join(work, "install.sh")), expected)
        self.assertEqual(read(os.path.join(work, "uninstall.sh")), read(UNINSTALL))

    def test_packaging_signs_hardened_and_records_both_code_hashes(self):
        # The signing lines: the helper and the app with --options runtime, inside out.
        package = read(PACKAGE)
        signing = [line.strip() for line in package.splitlines() if line.startswith("codesign --force")]
        self.assertEqual(signing[0], 'codesign --force --sign - --timestamp=none --options runtime --identifier dev.lumen.helper "$helper"')
        self.assertEqual(signing[-1], 'codesign --force --sign - --timestamp=none --options runtime '
                                      '--entitlements packaging/ZoneCloak.entitlements "$app"')
        self.assertIn('cp "$bin/zonecloakd" "$helper"', package)
        self.assertIn('helper="$app/Contents/Library/Helpers/dev.lumen.helper"', package)
        self.assertIn('"cdhash": {"app": app_cdhash, "helper": helper_cdhash}', package)
        # What package.sh checks after signing, run with the fake machine's codesign: a build
        # the installer would refuse fails here already.
        start = package.index("# --- signing facts")
        end = package.index("# --- end of the signing facts", start)
        mac = FakeMac()
        self.addCleanup(mac.destroy)
        app = mac.make_app(mac.base, NEW)
        helper = os.path.join(app, "Contents", "Library", "Helpers", HELPER)
        script = package[start:end] + '\nhardened "$@" && cdhash_of "$1"\n'
        env = dict(mac.env, PATH=os.path.join(mac.root, "bin") + ":" + SYSTEM_PATH)
        for target, changes, expected in (
                (app, {}, code_hash(app)), (helper, {}, code_hash(helper)),
                (app, {"FAKE_CODESIGN_PLAIN_MATCH": "ZoneCloak.app"}, "without runtime"),
                (helper, {"FAKE_ENTITLEMENT": "com.apple.security.get-task-allow"}, "carries the entitlement com.apple.security.get-task-allow")):
            with self.subTest(target=os.path.basename(target), changes=changes):
                # As package.sh calls it: the app may carry the one entitlement it is signed with.
                allowed = [APPLE_EVENTS] if target == app else []
                done = subprocess.run([BASH, "-c", script, "bash", target] + allowed, capture_output=True, text=True, timeout=60,
                                      env=dict(env, **changes))
                if expected.isalnum():
                    self.assertEqual(done.returncode, 0, done.stderr)
                    self.assertEqual(done.stdout.strip(), expected)
                else:
                    self.assertEqual(done.returncode, 1)
                    self.assertIn(expected, done.stderr)

    def test_packaging_stops_when_a_placeholder_is_left(self):
        if not shutil.which("shasum"):
            self.skipTest("no shasum on this machine")
        package = read(PACKAGE)
        start = package.index("# The installer carries the version")
        end = package.index('ls -la "$out"', start)
        work = os.path.realpath(tempfile.mkdtemp(prefix="zc-package-"))
        self.addCleanup(shutil.rmtree, work)
        os.makedirs(os.path.join(work, "scripts"))
        write(os.path.join(work, "scripts", "install.sh.in"), read(TEMPLATE) + "# @SOMETHING_NEW@\n")
        shutil.copy(UNINSTALL, os.path.join(work, "scripts", "uninstall.sh"))
        write(os.path.join(work, "a.zip"), "x")
        script = "\n".join(["set -euo pipefail", "full_version='%s'" % NEW, "out='%s'" % work,
                            "zip='%s'" % os.path.join(work, "a.zip"), package[start:end], "echo reached the end"])
        done = subprocess.run([BASH, "-c", script], cwd=work, capture_output=True, timeout=60,
                              env=dict(os.environ, GITHUB_REPOSITORY=REPO))
        self.assertEqual(done.returncode, 1)
        self.assertIn(b"still has a placeholder", done.stderr)
        self.assertNotIn(b"reached the end", done.stdout)


APPLE_EVENTS = "com.apple.security.automation.apple-events"
FORMERLY_DENIED = ("com.apple.security.cs.allow-dyld-environment-variables", "com.apple.security.cs.disable-library-validation",
                   "com.apple.security.get-task-allow", "com.apple.security.cs.allow-unsigned-executable-memory")
ENTITLEMENT_FORMATS = ("dict", "xml", "xml-line", "blob")


class EntitlementTests(unittest.TestCase):
    """What a signature may carry is a list of what is allowed (for the app the one entitlement it
    is signed with, for the helper nothing), in the installer's root part and in ci/package.sh
    alike, whichever way codesign prints it."""

    def setUp(self):
        self.mac = FakeMac()
        self.addCleanup(self.mac.destroy)
        self.app = self.mac.make_app(self.mac.base, NEW)
        self.helper = os.path.join(self.app, "Contents", "Library", "Helpers", HELPER)
        package = read(PACKAGE)
        start = package.index("# --- signing facts")
        packaged = package[start:package.index("# --- end of the signing facts", start)] + '\nhardened "$@"\n'
        installed = ('eval "$(sed -n \'/^    r_hardened() {$/,/^    }$/p\' "$ZC_TEMPLATE")"\n'
                     'r_hardened "$@" && exit 0\nprintf "%s\\n" "$r_why" >&2\nexit 1\n')
        self.checks = {"install.sh": installed, "package.sh": packaged}

    def check(self, script, target, allowed, **changes):
        env = dict(self.mac.env, PATH=os.path.join(self.mac.root, "bin") + ":" + SYSTEM_PATH, ZC_TEMPLATE=TEMPLATE, **changes)
        done = subprocess.run([BASH, "-c", script, "bash", target] + list(allowed), capture_output=True, env=env, timeout=60)
        return Run(done.returncode, done.stdout.decode("utf-8", "replace"), done.stderr.decode("utf-8", "replace"))

    def test_only_what_is_on_the_list_passes(self):
        app, helper = self.app, self.helper
        cases = [
            # target, what the signature carries besides its own, the list, the key that is refused
            ("the app as it is built", app, "", [APPLE_EVENTS], None),
            ("the helper as it is built", helper, "", [], None),
            ("the app's entitlement on the helper", helper, APPLE_EVENTS, [], APPLE_EVENTS),
            ("the app's entitlement without a list", app, "", [], APPLE_EVENTS),
            ("one more of Apple's that looks harmless", app, "com.apple.security.network.client", [APPLE_EVENTS], "com.apple.security.network.client"),
            ("one that is not Apple's", app, "keychain-access-groups", [APPLE_EVENTS], "keychain-access-groups"),
            ("the old name of get-task-allow", helper, "get-task-allow", [], "get-task-allow"),
            ("a longer name that starts like the allowed one", app, APPLE_EVENTS + ".more", [APPLE_EVENTS], APPLE_EVENTS + ".more"),
            ("a shorter one", helper, "com.apple.security.automation", [APPLE_EVENTS], "com.apple.security.automation"),
        ] + [("formerly on the list of the refused", target, key, allowed, key)
             for key in FORMERLY_DENIED for target, allowed in ((app, [APPLE_EVENTS]), (helper, []))]
        for name, script in sorted(self.checks.items()):
            for layout in ENTITLEMENT_FORMATS:
                for what, target, carried, allowed, refused in cases:
                    with self.subTest(script=name, layout=layout, what=what, carried=carried, target=os.path.basename(target)):
                        run = self.check(script, target, allowed, FAKE_ENTITLEMENT=carried, FAKE_ENTITLEMENT_FORMAT=layout)
                        if refused is None:
                            self.assertEqual(run.code, 0, run.err)
                        else:
                            self.assertEqual(run.code, 1, run.err)
                            self.assertIn("it carries the entitlement %s\n" % refused, run.err)

    def test_a_signature_without_entitlements_passes(self):
        for name, script in sorted(self.checks.items()):
            for target, allowed in ((self.app, [APPLE_EVENTS]), (self.app, []), (self.helper, [])):
                with self.subTest(script=name, target=os.path.basename(target), allowed=allowed):
                    self.assertEqual(self.check(script, target, allowed, FAKE_NO_ENTITLEMENTS="1").code, 0)

    def test_entitlements_that_cannot_be_read_do_not_pass(self):
        for name, script in sorted(self.checks.items()):
            with self.subTest(script=name):
                run = self.check(script, self.app, [APPLE_EVENTS], FAKE_ENTITLEMENTS_UNREADABLE="1")
                self.assertEqual(run.code, 1)
                self.assertIn("its entitlements cannot be read", run.err)

    def test_the_path_of_the_code_is_not_taken_for_an_entitlement(self):
        # codesign names the executable on its first line; a directory may be called anything.
        folder = os.path.join(self.mac.base, "com.apple.security.get-task-allow")
        app = self.mac.make_app(folder, NEW)
        for name, script in sorted(self.checks.items()):
            with self.subTest(script=name):
                self.assertEqual(self.check(script, app, [APPLE_EVENTS]).code, 0)

    def test_both_scripts_allow_what_the_build_signs_with_and_read_it_the_same_way(self):
        with open(os.path.join(ROOT, "packaging", "ZoneCloak.entitlements"), "rb") as handle:
            self.assertEqual(sorted(plistlib.load(handle)), [APPLE_EVENTS], "the app is signed with what the scripts allow")
        package, template = read(PACKAGE), read(TEMPLATE)
        self.assertIn('\nhardened "$app" %s\nhardened "$helper"\n' % APPLE_EVENTS, package)
        self.assertEqual(re.findall(r"^ *r_hardened \"\$\w+\"[^|\n]*", template, re.M),
                         ['    r_hardened "$r_app" %s ' % APPLE_EVENTS, '    r_hardened "$r_staged_helper" '])
        # The helper's entitlements are none: the signing line gives it none.
        self.assertIn('--options runtime --identifier dev.lumen.helper "$helper"', package)
        programs = [re.search(r"LC_ALL=C awk -v allowed=\" \$\* \" '(.*?)'", text, re.S) for text in (package, template)]
        self.assertTrue(all(programs))
        lines = [[line.strip() for line in program.group(1).splitlines()] for program in programs]
        self.assertEqual(lines[0], lines[1], "one way of reading what codesign prints")
        for key in FORMERLY_DENIED:
            self.assertNotIn(key, package + template, "a list of what is allowed needs no list of what is not")


class UpdateRootScriptTests(unittest.TestCase):
    """update-root.sh, which an update runs as root from the new app: root_part of the installer,
    cut out of the template by ci/package.sh. One text, not a copy."""

    HEADER_LINES = 4

    def setUp(self):
        self.work = os.path.realpath(tempfile.mkdtemp(prefix="zc-update-root-"))
        self.addCleanup(shutil.rmtree, self.work)
        self.made = os.path.join(self.work, "update-root.sh")

    def template_with(self, change):
        path = os.path.join(self.work, "install.sh.in")
        write(path, change(read(TEMPLATE)))
        return path

    def test_it_is_root_part_as_it_stands_in_the_template(self):
        done = make_update_root(self.made)
        self.assertEqual(done.returncode, 0, done.stderr)
        template = read(TEMPLATE)
        begin = template.index("\n  # >>> root_part begins")
        begin = template.index("\n", begin + 1) + 1
        end = template.index("  # <<< root_part ends")
        cut = template[begin:end]
        start = template.index("  root_part() {\n")
        function = template[start:template.index("\n  }\n", start) + len("\n  }\n")]
        self.assertTrue(cut.endswith(function), "the cut ends where root_part ends")
        self.assertLess(len(cut) - len(function), 200, "and holds nothing before it but shellcheck's line")
        text = read(self.made)
        lines = text.split("\n")
        self.assertEqual(lines[0], "#!/bin/bash")
        for line in lines[1:self.HEADER_LINES]:
            self.assertTrue(line.startswith("# "), line)
        self.assertEqual(text, "\n".join(lines[:self.HEADER_LINES]) + "\n" + cut + 'root_part "$@"\n')
        self.assertEqual(mode_of(self.made), 0o755)
        self.assertEqual(re.findall(r"@[A-Z][A-Z0-9_]*@", text), [])
        parsed = subprocess.run([BASH, "-n", self.made], capture_output=True, text=True, timeout=60)
        self.assertEqual(parsed.returncode, 0, parsed.stderr)

    def test_it_is_the_same_for_every_build(self):
        # Nothing of a build is inside root_part: cut out of a filled-in installer, it is the same.
        filled = self.template_with(lambda text: text.replace("@VERSION@", NEW).replace("@ZIP_NAME@", ZIP_NAME)
                                    .replace("@ZIP_SHA256@", "0" * 64).replace("@REPO@", REPO))
        self.assertEqual(make_update_root(self.made, filled).returncode, 0)
        self.assertEqual(read(self.made), update_root_text())

    def test_a_template_it_cannot_be_cut_out_of_stops_the_packaging(self):
        marker = "  # >>> root_part begins (ci/package.sh cuts from the next line on)\n"
        ending = "  # <<< root_part ends (ci/package.sh cuts up to the line before this one)\n"
        self.assertIn(marker, read(TEMPLATE))
        self.assertIn(ending, read(TEMPLATE))
        for name, change, says in (
                ("no first marker", lambda text: text.replace(marker, ""), "marker lines"),
                ("no last marker", lambda text: text.replace(ending, ""), "marker lines"),
                ("two first markers", lambda text: text.replace(marker, marker + marker), "marker lines"),
                ("markers around something else", lambda text: text.replace("  root_part() {\n", "  other_part() {\n"), "is not root_part"),
                ("more after the function", lambda text: text.replace(ending, "  tell again\n" + ending), "is not root_part"),
                ("a placeholder inside", lambda text: text.replace('    r_label=\'dev.lumen.helper\'\n', "    r_label='@LABEL@'\n", 1), "placeholder"),
                ("a syntax error inside", lambda text: text.replace("    r_exists() {", "    r_exists() { if", 1), "")):
            with self.subTest(name):
                done = make_update_root(self.made, self.template_with(change))
                self.assertEqual(done.returncode != 0, True, done.stdout)
                self.assertIn(says, done.stderr)

    def test_packaging_makes_it_before_anything_is_signed(self):
        # The app's signature seals its resources: a file added afterwards would break the seal.
        package = read(PACKAGE)
        call = '\nmake_update_root scripts/install.sh.in "$app/Contents/Resources/update-root.sh"\n'
        self.assertEqual(package.count(call), 1)
        self.assertLess(package.index(call), package.index("\ncodesign --force"))
        self.assertLess(package.index("\nmake_update_root() {"), package.index(call))

    def test_it_passes_shellcheck(self):
        if not shutil.which("shellcheck"):
            self.skipTest("no shellcheck on this machine")
        self.assertEqual(make_update_root(self.made).returncode, 0)
        done = subprocess.run(["shellcheck", "--severity=warning", self.made], capture_output=True, text=True, timeout=120)
        self.assertEqual(done.returncode, 0, done.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=1)
