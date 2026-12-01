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
import os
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
BASH = os.environ.get("ZC_TEST_BASH", "/bin/bash")

BUNDLE_ID = "app.zonecloak.ZoneCloak"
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


class FakeMac:
    """One throw-away machine.

    root/                   stands for /: bin/ (the stubs), usr/libexec/PlistBuddy, Applications/
    home/                   the home directory, with a profile for each shell
    fake/                   what the stubs record (calls.log) and read (served/, running, defaults/, launchctl/)
    tmp/                    TMPDIR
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
        for directory in (self.applications, os.path.join(self.fake, "served"), self.tmp, self.user_cache, self.user_temp,
                          os.path.join(self.home, "Library", "Application Support")):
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

    def make_app(self, directory, version, identifier=BUNDLE_ID):
        app = os.path.join(directory, "ZoneCloak.app")
        write(os.path.join(app, "Contents", "Info.plist"), INFO_PLIST.format(identifier=identifier, version=version))
        write(os.path.join(app, "Contents", "Resources", "verify.html"), "<!doctype html>\n")
        write(os.path.join(app, "Contents", "_CodeSignature", "CodeResources"), "sealed\n")
        cli = os.path.join(app, "Contents", "MacOS", "zonecloak")
        os.makedirs(os.path.dirname(cli))
        shutil.copy(os.path.join(FAKE_MAC, "app", "zonecloak"), cli)
        os.chmod(cli, 0o755)
        return app

    def make_release(self, version=NEW, identifier=BUNDLE_ID, name=ZIP_NAME, with_app=True):
        """Puts the archive of a build where the curl stub serves it. Returns its path and SHA-256."""
        build = tempfile.mkdtemp(prefix="build-", dir=self.base)
        if with_app:
            self.make_app(build, version, identifier)
        else:
            write(os.path.join(build, "README"), "no app in here\n")
        archive = os.path.join(self.fake, "served", name)
        with tarfile.open(archive, "w") as tar:
            for entry in sorted(os.listdir(build)):
                tar.add(os.path.join(build, entry), arcname=entry)
        shutil.rmtree(build)
        return archive, sha256_of(archive)

    def make_installer(self, sha, version=NEW, name=ZIP_NAME, repo=REPO):
        """The template filled in the way ci/package.sh does it."""
        text = read(TEMPLATE)
        for placeholder, value in (("@VERSION@", version), ("@ZIP_NAME@", name), ("@ZIP_SHA256@", sha), ("@REPO@", repo)):
            text = text.replace(placeholder, value)
        path = os.path.join(self.base, "install.sh")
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
        return run

    def assertNothingInstalled(self):
        self.assertEqual(os.listdir(self.mac.applications), [])
        self.assertFalse(os.path.exists(self.mac.home_applications))
        self.assertEqual(self.mac.calls("open "), [])


# ---------------------------------------------------------------------------------------------
# install.sh: a Mac without ZoneCloak
# ---------------------------------------------------------------------------------------------

class FreshInstallTests(InstallTestCase):
    def test_fresh_install_goes_to_applications(self):
        home_before = snapshot(self.mac.home)
        root_before = snapshot(self.mac.root)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(os.listdir(self.mac.applications), ["ZoneCloak.app"])
        self.assertEqual(version_of(self.app), NEW)
        cli = os.path.join(self.app, "Contents", "MacOS", "zonecloak")
        self.assertTrue(os.access(cli, os.X_OK))
        # Exactly the zip of this version was downloaded, and nothing else.
        downloads = self.mac.calls("curl ")
        self.assertEqual(len(downloads), 1)
        self.assertIn(" -fsSL ", downloads[0])
        self.assertTrue(downloads[0].endswith(" " + URL), downloads[0])
        # It went into the script's own temporary directory, which is gone again.
        self.assertRegex(downloads[0], r" -o %s/zonecloak-install\.\w+/%s " % (re.escape(self.mac.tmp), re.escape(ZIP_NAME)))
        # Every check came before anything was written next to the destination.
        calls = self.mac.calls()
        first_write = self.index_of(calls, "mv ")
        self.assertLess(self.index_of(calls, "codesign --verify --deep --strict "), first_write)
        self.assertLess(self.index_of(calls, "zonecloak %s version" % NEW), first_write)
        # Asking for the status is what starts it. A start by the installer on top of that
        # would be a second instance racing the first for the state directory.
        self.assertEqual(self.mac.calls("open "), [])
        self.assertIn("zonecloak %s status" % NEW, calls)
        self.assertEqual(self.mac.running(), self.app)
        # No profile edited, nothing else written into the home directory, and nothing but the
        # app anywhere else.
        self.assertEqual(snapshot(self.mac.home), home_before)
        self.assertEqual({name: entry for name, entry in snapshot(self.mac.root).items()
                          if not name.startswith("Applications/")}, root_before)
        # The window is asked for once the app answers, and only then: it is how the app is
        # used from here on, and nobody is sent to a terminal for the next step.
        self.assertEqual([call for call in calls if call.endswith(" show")], ["zonecloak %s show" % NEW])
        self.assertLess(self.index_of(calls, "zonecloak %s status" % NEW), self.index_of(calls, "zonecloak %s show" % NEW))
        self.assertEqual(self.mac.calls("open "), [], "the window is asked for through the app's own command, never by opening the app")
        # The closing message: what is on the screen now, how to get back to it, and where the
        # command line is for those who want it.
        self.assertIn("已安装 ZoneCloak %s" % NEW, run.out)
        self.assertIn("Installed ZoneCloak %s: %s" % (NEW, self.app), run.out)
        self.assertIn("The ZoneCloak window is open.", run.out)
        self.assertIn("ZoneCloak 的窗口已经打开。", run.out)
        self.assertIn("menu bar", run.out)
        # Where to find it later is said in terms every supported system has (there is no
        # Launchpad from macOS 26 on).
        self.assertIn("open it from the Applications folder (or find it with Spotlight)", run.out)
        self.assertNotIn("Launchpad", run.out)
        self.assertNotIn("启动台", run.out)
        # That it is installed is said before the window is asked for: asking can take a
        # while, and whoever interrupts it there has been told where things stand.
        self.assertLess(run.out.index("Installed ZoneCloak"), run.out.index("Opening its window"))
        self.assertLess(run.out.index("Opening its window"), run.out.index("The ZoneCloak window is open."))
        self.assertIn("  " + cli + "\n", run.out)
        self.assertIn("PATH was not changed", run.out)
        self.assertNotIn("doctor", run.out, "the self-check is a page of the window now")

    def test_window_that_does_not_come_up_is_not_claimed_and_does_not_fail_the_install(self):
        run = self.install(FAKE_SHOW_FAILS=NEW)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)
        self.assertIn("zonecloak %s show" % NEW, self.mac.calls())
        self.assertNotIn("window is open", run.out)
        self.assertNotIn("窗口已经打开", run.out)
        self.assertIn("Open ZoneCloak from the Applications folder (or find it with Spotlight), or click its icon in the menu bar.", run.out)
        self.assertIn("Installed ZoneCloak %s: %s" % (NEW, self.app), run.out)

    def test_update_shows_the_window_of_the_new_version(self):
        self.mac.make_app(self.mac.applications, OLD)
        self.mac.set_running(self.app)
        self.mac.make_state()
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        calls = self.mac.calls()
        self.assertEqual([call for call in calls if call.endswith(" show")], ["zonecloak %s show" % NEW],
                         "the old version is never asked for a window: it may not have one")
        self.assertIn("The ZoneCloak window is open.", run.out)

    def test_fresh_install_runs_from_a_file_as_well(self):
        run = self.install(piped=False)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)

    def test_fresh_install_falls_back_to_the_applications_folder_at_home(self):
        shutil.rmtree(self.mac.applications)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        app = os.path.join(self.mac.home_applications, "ZoneCloak.app")
        self.assertEqual(version_of(app), NEW)
        self.assertEqual(os.listdir(self.mac.home_applications), ["ZoneCloak.app"])
        self.assertFalse(os.path.exists(self.mac.applications))
        self.assertEqual(self.mac.running(), app)
        self.assertIn(app, run.out)

    @unittest.skipUnless(read_only_directories_stop_this_user(), "this user can write to a read-only directory")
    def test_fresh_install_falls_back_when_applications_is_not_writable(self):
        os.chmod(self.mac.applications, 0o555)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(os.listdir(self.mac.applications), [])
        self.assertEqual(version_of(os.path.join(self.mac.home_applications, "ZoneCloak.app")), NEW)

    def test_fresh_install_that_does_not_answer_is_kept_and_reported(self):
        run = self.install(FAKE_NO_ANSWER=NEW)
        self.assertEqual(run.code, 3)
        self.assertEqual(version_of(self.app), NEW)
        self.assertEqual(os.listdir(self.mac.applications), ["ZoneCloak.app"])
        self.assertIn("did not answer within 30 seconds", run.err)
        self.assertNotIn("Installed ZoneCloak", run.out)

    def test_fresh_install_never_moves_into_something_that_appeared(self):
        # mv puts its source inside an existing directory of the destination's name.
        run = self.install(FAKE_DITTO_ALSO_CREATES=self.app)
        self.assertEqual(run.code, 1)
        self.assertIn("already exists", run.err)
        self.assertEqual(os.listdir(self.mac.applications), ["ZoneCloak.app"])
        self.assertEqual(os.listdir(self.app), [])
        self.assertEqual(self.mac.calls("open "), [])

    def test_copies_left_by_an_interrupted_run_are_removed(self):
        os.makedirs(os.path.join(self.app + ".old-999", "Contents"))
        os.makedirs(os.path.join(self.app + ".new-999", "Contents"))
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(os.listdir(self.mac.applications), ["ZoneCloak.app"])

    def test_messages_are_chinese_first_then_english(self):
        run = self.install()
        steps = [line for line in run.out.splitlines() if line.startswith("==> ")]
        self.assertGreaterEqual(len(steps), 5)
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
        for product in ("15.0", "26.7.2", "27.0.1"):
            with self.subTest(product=product):
                shutil.rmtree(self.app, ignore_errors=True)
                run = self.install(FAKE_MACOS_VERSION=product)
                self.assertEqual(run.code, 0, run.err)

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
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertIn("Missing commands: ditto codesign PlistBuddy", run.err)
        self.assertEqual(self.mac.calls(), [])
        self.assertNothingInstalled()

    def test_checksum_mismatch_installs_nothing(self):
        run = self.install(FAKE_CURL_TRUNCATE="64")
        self.assertEqual(run.code, 1)
        self.assertIn("checksum does not match", run.err)
        self.assertIn("expected " + self.sha, run.err)
        self.assertEqual(self.mac.calls("ditto "), [])     # a file that is not the build is never unpacked
        self.assertEqual(self.mac.calls("zonecloak "), [])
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
        self.assertEqual(self.mac.calls("mv "), [])
        self.assertNothingInstalled()

    def test_wrong_bundle_identifier_installs_nothing(self):
        _, sha = self.mac.make_release(identifier="com.example.Other")
        self.installer = self.mac.make_installer(sha)
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertIn("Unexpected bundle identifier (com.example.Other, expected %s)" % BUNDLE_ID, run.err)
        self.assertEqual(self.mac.calls("mv "), [])
        self.assertNothingInstalled()

    def test_binary_that_does_not_run_installs_nothing(self):
        run = self.install(FAKE_BROKEN=NEW)
        self.assertEqual(run.code, 1)
        self.assertIn("does not run on this Mac", run.err)
        self.assertIn("bad CPU type", run.err)
        self.assertNothingInstalled()

    def test_copy_that_no_longer_verifies_is_not_installed(self):
        # The check is repeated on the copy next to the destination, which is what gets swapped in.
        run = self.install(FAKE_CODESIGN_FAIL_MATCH=".new-")
        self.assertEqual(run.code, 1)
        self.assertEqual(len(self.mac.calls("codesign ")), 2)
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


# ---------------------------------------------------------------------------------------------
# install.sh: a Mac that already has ZoneCloak
# ---------------------------------------------------------------------------------------------

class UpdateTestCase(InstallTestCase):
    def setUp(self):
        super().setUp()
        self.mac.make_app(self.mac.applications, OLD)
        self.mac.set_running(self.app)
        self.mac.make_state()
        self.before = snapshot(self.mac.applications)
        self.state_before = snapshot(self.mac.state_dir)

    def assertOldVersionUntouched(self):
        self.assertEqual(snapshot(self.mac.applications), self.before)
        self.assertEqual(snapshot(self.mac.state_dir), self.state_before)
        self.assertFalse(os.path.exists(self.mac.home_applications))


class UpdateTests(UpdateTestCase):
    def test_update_in_place_with_handover(self):
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)
        self.assertEqual(os.listdir(self.mac.applications), ["ZoneCloak.app"])   # one copy, where the old one was
        self.assertFalse(os.path.exists(self.mac.home_applications))
        self.assertEqual(self.mac.running(), self.app)
        calls = self.mac.calls()
        asked_to_quit = self.index_of(calls, "zonecloak %s quit --handover" % OLD)
        parked = self.index_of(calls, "mv %s -> %s.old-" % (self.app, self.app))
        placed = self.index_of(calls, "mv %s.new-" % self.app)
        answered = self.index_of(calls, "zonecloak %s status" % NEW)
        self.assertLess(asked_to_quit, parked)
        self.assertLess(parked, placed)
        self.assertLess(placed, answered)
        # The new version is started by being asked, once: not by the installer as well.
        self.assertEqual(self.mac.calls("open "), [])
        # Handover only: a plain quit would make the old version undo its changes.
        self.assertEqual([call for call in calls if call.startswith("zonecloak") and " quit" in call],
                         ["zonecloak %s quit --handover" % OLD])
        # The old copy was still there when the new version was asked, and is gone now.
        siblings = [call for call in calls if call.startswith("note status-siblings")]
        self.assertEqual(len(siblings), 1)
        self.assertIn("ZoneCloak.app.old-", siblings[0])
        # The state directory is the new version's to take over, not the installer's to touch.
        self.assertEqual(snapshot(self.mac.state_dir), self.state_before)
        self.assertIn("Installed ZoneCloak %s: %s" % (NEW, self.app), run.out)

    def test_update_waits_for_the_old_process_to_go(self):
        run = self.install(FAKE_QUIT_LINGER="5")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)
        calls = self.mac.calls()
        naps = [position for position, call in enumerate(calls) if call == "sleep 0.5"]
        self.assertEqual(len(naps), 5)
        self.assertLess(naps[-1], self.index_of(calls, "mv %s -> " % self.app))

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
        self.assertEqual(self.mac.calls("mv " + self.app), [])
        self.assertEqual(self.mac.calls("open "), [])
        self.assertEqual(self.mac.calls("zonecloak %s status" % NEW), [])

    def test_refusal_to_quit_counts_even_when_no_process_is_seen(self):
        # The copy that is running is not the one the process list is searched for. Its answer
        # alone says that it stays.
        self.mac.set_running("/Volumes/Elsewhere/ZoneCloak.app")
        run = self.install(FAKE_WONT_QUIT=OLD)
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertIn("did not quit (exit status 3); nothing was changed", run.err)
        self.assertEqual(self.mac.calls("mv " + self.app), [])
        self.assertEqual(self.mac.calls("open "), [])

    def test_old_version_that_keeps_running_changes_nothing(self):
        # It said it would quit, and thirty seconds later its process is still there.
        run = self.install(FAKE_QUIT_LIES=OLD)
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertEqual(self.mac.running(), self.app)
        self.assertIn("still running after 30 seconds; nothing was changed", run.err)
        self.assertEqual(len(self.mac.calls("sleep 0.5")), 60)
        self.assertEqual(self.mac.calls("mv " + self.app), [])
        self.assertEqual(self.mac.calls("open "), [])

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

    def test_new_binary_that_does_not_run_never_stops_the_old_version(self):
        run = self.install(FAKE_BROKEN=NEW)
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertEqual(self.mac.running(), self.app)
        self.assertEqual(self.mac.calls("zonecloak %s quit" % OLD), [])

    def test_bad_download_never_stops_the_old_version(self):
        for changes in ({"FAKE_CURL_TRUNCATE": "64"}, {"FAKE_CODESIGN_EXIT": "1"}, {"FAKE_CURL_EXIT": "22"}):
            with self.subTest(changes=changes):
                run = self.install(**changes)
                self.assertEqual(run.code, 1)
                self.assertOldVersionUntouched()
                self.assertEqual(self.mac.running(), self.app)
                self.assertEqual(self.mac.calls("zonecloak %s" % OLD), [])

    def test_copy_at_home_is_updated_where_it_is(self):
        shutil.rmtree(self.app)
        app = self.mac.make_app(self.mac.home_applications, OLD)
        self.mac.set_running(app)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(app), NEW)
        self.assertEqual(os.listdir(self.mac.home_applications), ["ZoneCloak.app"])
        self.assertEqual(os.listdir(self.mac.applications), [])     # never a second copy elsewhere
        self.assertEqual(self.mac.running(), app)

    def test_second_copy_is_left_alone_and_mentioned(self):
        other = self.mac.make_app(self.mac.home_applications, OLD)
        other_before = snapshot(other)
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(self.app), NEW)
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
        self.assertEqual(self.mac.running(), self.app)
        left = [name for name in os.listdir(self.mac.applications) if name != "ZoneCloak.app"]
        self.assertEqual(len(left), 1)
        self.assertEqual(version_of(os.path.join(self.mac.applications, left[0])), OLD)
        self.assertIn("drag it to the Trash: " + os.path.join(self.mac.applications, left[0]), run.err)
        self.assertIn("Installed ZoneCloak", run.out)


class RollbackTests(UpdateTestCase):
    def assertOldVersionBackAndRunning(self, run):
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()                          # the same bundle, nothing next to it
        self.assertEqual(version_of(self.app), OLD)
        self.assertEqual(self.mac.running(), self.app)
        # Started again the way every version is started: by asking it. Nothing is opened.
        self.assertEqual(self.mac.calls("zonecloak %s status" % OLD), ["zonecloak %s status" % OLD])
        self.assertEqual(self.mac.calls("open "), [])
        self.assertIn("back in place and was started again: " + self.app, run.err)
        self.assertNotIn("Installed ZoneCloak", run.out)

    def test_new_version_that_never_answers_is_replaced_by_the_old_one(self):
        run = self.install(FAKE_NO_ANSWER=NEW, FAKE_WONT_START=NEW)
        self.assertOldVersionBackAndRunning(run)
        self.assertIn("did not answer within 30 seconds", run.err)
        calls = self.mac.calls()
        # It asks again and again, a second apart: thirty times, or fewer on a machine so slow
        # that thirty seconds have passed before that.
        asked = len(self.mac.calls("zonecloak %s status" % NEW))
        self.assertGreaterEqual(asked, 2)
        self.assertLessEqual(asked, 30)
        self.assertEqual(len(self.mac.calls("sleep 1")), asked - 1)
        # The old version is asked only after the new one has been given up on.
        last_status = max(position for position, call in enumerate(calls) if call == "zonecloak %s status" % NEW)
        self.assertLess(last_status, calls.index("zonecloak %s status" % OLD))

    def test_hung_new_version_is_asked_to_quit_before_the_old_one_returns(self):
        run = self.install(FAKE_NO_ANSWER=NEW)
        self.assertOldVersionBackAndRunning(run)
        calls = self.mac.calls()
        asked = self.index_of(calls, "zonecloak %s quit --handover" % NEW)
        self.assertLess(asked, self.index_of(calls, "mv %s -> %s.new-" % (self.app, self.app)))

    def test_hung_new_version_that_will_not_quit_is_never_killed(self):
        run = self.install(FAKE_NO_ANSWER=NEW, FAKE_WONT_QUIT=NEW)
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertIn("this script will not kill it", run.err)
        self.assertIn("Activity Monitor", run.err)
        self.assertIn("Open it yourself once that process has ended: " + self.app, run.err)
        # The old version cannot take the state lock while that process lives, so it is not started.
        self.assertEqual(self.mac.calls("open "), [])
        self.assertEqual(self.mac.calls("zonecloak %s status" % OLD), [])

    def test_operation_not_permitted_when_moving_the_old_copy(self):
        run = self.install(FAKE_MV_FAIL_TO=".old-")
        self.assertOldVersionBackAndRunning(run)
        self.assertIn("Operation not permitted", run.err)
        self.assertIn("App Management", run.err)
        self.assertIn("App 管理", run.err)
        self.assertIn("请把 %s 拖进废纸篓" % self.app, run.err)
        self.assertIn("Drag %s to the Trash" % self.app, run.err)
        self.assertIn("then run this command again", run.err)
        # It must talk nobody into opening the terminal's access to apps.
        self.assertIn("There is no need to give the terminal that permission.", run.err)
        self.assertIn("不必为此给终端程序授权", run.err)
        self.assertNotRegex(run.err, r"(?i)\b(grant|allow|enable|turn on)\b[^.]*\bterminal\b")
        self.assertEqual(self.mac.calls("zonecloak %s status" % NEW), [])

    def test_operation_not_permitted_when_placing_the_new_copy(self):
        run = self.install(FAKE_MV_FAIL_FROM=".new-")
        self.assertOldVersionBackAndRunning(run)
        self.assertIn("App Management", run.err)
        self.assertIn("Drag %s to the Trash" % self.app, run.err)

    def test_other_failure_of_the_swap_is_rolled_back_too(self):
        run = self.install(FAKE_MV_FAIL_FROM=".new-", FAKE_MV_FAIL_TEXT="Read-only file system")
        self.assertOldVersionBackAndRunning(run)
        self.assertIn("Read-only file system", run.err)
        self.assertNotIn("App Management", run.err)

    def test_no_write_access_next_to_the_installed_copy(self):
        run = self.install(FAKE_MV_FAIL_TO=".new-", FAKE_MV_FAIL_TEXT="Permission denied")
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertEqual(self.mac.running(), self.app)            # it was never asked to quit
        self.assertEqual(self.mac.calls("zonecloak %s" % OLD), [])
        self.assertEqual(self.mac.calls("open "), [])
        self.assertIn("Permission denied", run.err)
        self.assertIn("the installed version was not changed", run.err)
        self.assertIn("Drag %s to the Trash" % self.app, run.err)
        self.assertNotIn("App Management", run.err)

    def test_old_version_that_was_not_running_is_not_started_after_a_rollback(self):
        os.remove(os.path.join(self.mac.fake, "running"))
        run = self.install(FAKE_NO_ANSWER=NEW, FAKE_WONT_START=NEW)
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertIsNone(self.mac.running())
        self.assertEqual(self.mac.calls("open "), [])
        self.assertEqual(self.mac.calls("zonecloak %s status" % OLD), [])
        self.assertIn("it was not running before, so it was not started", run.err)

    def test_old_copy_that_cannot_be_moved_back_is_pointed_to(self):
        # The new version never answers, it is moved away again, and then the old copy will not
        # go back to its place.
        run = self.install(FAKE_NO_ANSWER=NEW, FAKE_WONT_START=NEW, FAKE_MV_FAIL_FROM=".old-")
        self.assertEqual(run.code, 1)
        names = os.listdir(self.mac.applications)
        self.assertEqual(len(names), 1, names)
        self.assertTrue(names[0].startswith("ZoneCloak.app.old-"), names)
        old = os.path.join(self.mac.applications, names[0])
        self.assertEqual(version_of(old), OLD)
        self.assertIn("the old version cannot be moved back (", run.err)
        self.assertIn("旧版本移不回去（", run.err)
        self.assertIn("the old version is at: " + old, run.err)
        self.assertIn("Rename it to ZoneCloak.app, or run this command again.", run.err)
        self.assertIn("请把它改名为 ZoneCloak.app，或重新运行本命令。", run.err)
        self.assertEqual(self.mac.calls("open "), [])             # there is nothing in place to start

    def test_state_directory_reaches_an_old_version_that_is_started_again(self):
        # The command line that starts it hands ZC_HOME on, as it does for a new version.
        state = os.path.join(self.mac.base, "zc home")
        run = self.install(FAKE_NO_ANSWER=NEW, FAKE_WONT_START=NEW, ZC_HOME=state)
        self.assertEqual(run.code, 1)
        calls = self.mac.calls()
        asked = calls.index("zonecloak %s status" % OLD)
        self.assertIn("note status-home " + state, calls[asked:asked + 3])
        self.assertEqual(self.mac.calls("open "), [])

    def test_rollback_that_fails_says_where_both_copies_are(self):
        # The new version never answers, and then it cannot be moved away either.
        run = self.install(FAKE_NO_ANSWER=NEW, FAKE_WONT_START=NEW,
                           FAKE_MV_FAIL_FROM=self.app, FAKE_MV_FAIL_TO=".new-")
        self.assertEqual(run.code, 1)
        names = sorted(os.listdir(self.mac.applications))
        self.assertEqual(len(names), 2)
        self.assertEqual(names[0], "ZoneCloak.app")
        self.assertTrue(names[1].startswith("ZoneCloak.app.old-"))
        self.assertEqual(version_of(self.app), NEW)
        old = os.path.join(self.mac.applications, names[1])
        self.assertEqual(snapshot(old), {name[len("ZoneCloak.app/"):]: entry for name, entry in self.before.items()
                                         if name.startswith("ZoneCloak.app/")})
        self.assertIn("the new version is at: " + self.app, run.err)
        self.assertIn("the old version is at: " + old, run.err)
        self.assertNotIn("run this command again", run.err)

    def test_swap_never_moves_into_something_that_appeared(self):
        # Between the two renames a directory turns up where the app belongs.
        run = self.install(FAKE_MV_REAPPEARS="/Applications/ZoneCloak.app")
        self.assertEqual(run.code, 1)
        names = sorted(os.listdir(self.mac.applications))
        self.assertEqual(len(names), 2, names)
        self.assertEqual(names[0], "ZoneCloak.app")
        self.assertTrue(names[1].startswith("ZoneCloak.app.old-"))
        self.assertEqual(os.listdir(self.app), [])                    # left alone, and nothing moved into it
        old = os.path.join(self.mac.applications, names[1])
        self.assertEqual(snapshot(old), {name[len("ZoneCloak.app/"):]: entry for name, entry in self.before.items()
                                         if name.startswith("ZoneCloak.app/")})
        self.assertIn("something else has appeared at " + self.app, run.err)
        self.assertIn("the old version is at: " + old, run.err)
        self.assertNotIn("Trash", run.err)

    def interrupt(self, signal_number):
        env = self.mac.environment({"FAKE_STATUS_BLOCK": NEW})
        with open(self.installer, "rb") as handle:
            process = subprocess.Popen([BASH, "-s"], stdin=handle, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       env=env, start_new_session=True)
        blocked = os.path.join(self.mac.fake, "blocked")
        deadline = time.time() + 60
        while not os.path.exists(blocked) and process.poll() is None and time.time() < deadline:
            time.sleep(0.02)
        self.assertTrue(os.path.exists(blocked), "the installer never got to waiting for the new version")
        self.assertEqual(version_of(self.app), NEW)               # the swap has happened
        os.killpg(process.pid, signal_number)                     # as Ctrl-C does: the whole group gets it
        out, err = process.communicate(timeout=120)
        return Run(process.returncode, out.decode("utf-8"), err.decode("utf-8"))

    def test_interrupted_while_waiting_puts_the_old_version_back(self):
        run = self.interrupt(signal.SIGINT)
        self.assertEqual(run.code, 130)
        self.assertOldVersionUntouched()
        self.assertEqual(self.mac.running(), self.app)
        self.assertEqual(os.listdir(self.mac.tmp), [])
        self.assertIn("back in place and was started again", run.err)

    def test_terminated_while_waiting_puts_the_old_version_back(self):
        run = self.interrupt(signal.SIGTERM)
        self.assertEqual(run.code, 143)
        self.assertOldVersionUntouched()
        self.assertEqual(self.mac.running(), self.app)
        self.assertEqual(os.listdir(self.mac.tmp), [])


class StoppedUpdateTests(UpdateTestCase):
    """An update that ends after the old version was asked to quit and before anything was
    replaced: nothing is changed, but the app the person was using has to be running again."""

    def test_update_that_cannot_go_on_starts_the_old_version_again(self):
        self.mac.add_foreign_process()
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertOldVersionUntouched()
        self.assertIn("still running after 30 seconds; nothing was changed", run.err)
        self.assertIn("zonecloak %s quit --handover" % OLD, self.mac.calls())
        # This person's app did quit when it was asked. It was running before, so it runs again.
        self.assertEqual(self.mac.running(), self.app)
        self.assertEqual(self.mac.calls("zonecloak %s status" % OLD), ["zonecloak %s status" % OLD])
        self.assertIn("The installed version is running again: " + self.app, run.err)
        self.assertEqual(self.mac.calls("open "), [])

    def test_old_version_that_cannot_be_started_again_is_pointed_to(self):
        self.mac.add_foreign_process()
        run = self.install(FAKE_NO_ANSWER=OLD, FAKE_WONT_START=OLD)
        self.assertEqual(run.code, 1)
        self.assertIn("could not be started again. Open it yourself: " + self.app, run.err)

    def test_interrupt_after_the_old_version_quit_starts_it_again(self):
        self.mac.add_foreign_process(blocks=True)
        # The first look at the process list (was it running?) must not block: let it through.
        release = os.path.join(self.mac.fake, "release")
        looked = os.path.join(self.mac.fake, "looked")
        write(release, "")
        with open(self.installer, "rb") as handle:
            process = subprocess.Popen([BASH, "-s"], stdin=handle, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       env=self.mac.environment({}), start_new_session=True)
        # Wait until the old version has been asked to quit, then hold the installer in its wait.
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
        os.killpg(process.pid, signal.SIGINT)        # Ctrl-C while it says "Asking the installed version to quit"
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
        app = self.mac.make_app(self.mac.applications, OLD)
        os.remove(os.path.join(app, "Contents", "Info.plist"))
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(app), NEW)
        # Every call went to the new version: the stub records an unknown version as nothing.
        self.assertEqual([call for call in self.mac.calls("zonecloak ") if not call.startswith("zonecloak %s " % NEW)], [])

    def test_running_copy_that_cannot_say_what_it_is_stops_the_update(self):
        app = self.mac.make_app(self.mac.applications, OLD)
        os.remove(os.path.join(app, "Contents", "Info.plist"))
        self.mac.set_running(app)
        run = self.install()
        self.assertEqual(run.code, 1)
        self.assertEqual(self.mac.calls("zonecloak  "), [])
        self.assertTrue(os.path.isdir(app))
        self.assertIn("cannot be asked to quit", run.err)
        self.assertIn("Activity Monitor", run.err)

    def test_fresh_install_that_another_copy_answers_says_so(self):
        # Somebody unpacked the archive by hand and runs the app from where it landed. That
        # copy holds the state directory, and it is that copy that answers.
        stray = self.mac.make_app(os.path.join(self.mac.home, "Downloads"), OLD)
        self.mac.set_running(stray)
        self.mac.make_state()
        run = self.install()
        self.assertEqual(run.code, 3)
        self.assertEqual(version_of(self.app), NEW)               # the new copy is in place all the same
        self.assertEqual(self.mac.running(), stray)
        self.assertNotIn("window is open", run.out)
        self.assertEqual([call for call in self.mac.calls() if call.endswith(" show")], [],
                         "the copy that answers is not the one that was installed: its window is not asked for")
        self.assertIn("another copy of ZoneCloak is running", run.err)
        self.assertIn("after that, open " + self.app, run.err)

    def test_copy_that_is_not_running_and_cannot_be_run_is_replaced(self):
        # A copy that sits in /Applications, is not running, and whose program cannot be run at
        # all (unpacked from the zip by hand and stopped by the system, built for another kind
        # of Mac, damaged). Nothing has to quit, so nothing stands in the way of replacing it,
        # and nobody is told to quit an app that has no icon in the menu bar.
        app = self.mac.make_app(self.mac.applications, OLD)
        run = self.install(FAKE_BROKEN=OLD)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(app), NEW)
        self.assertIn("cannot be run (exit status 126) and nothing runs from it", run.err)
        self.assertNotIn("menu-bar icon, then run this command again", run.err)

    def test_copy_that_the_system_ends_at_once_is_replaced(self):
        # What a shell sees of a program the system will not let run (a copy unpacked by hand
        # that is still in quarantine, a broken signature): ended by a signal, status 137.
        app = self.mac.make_app(self.mac.applications, OLD)
        run = self.install(FAKE_KILLED=OLD)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(app), NEW)
        self.assertIn("cannot be run (exit status 137) and nothing runs from it", run.err)
        self.assertNotIn("menu-bar icon, then run this command again", run.err)

    def test_running_copy_whose_program_cannot_be_run_still_stops_the_update(self):
        app = self.mac.make_app(self.mac.applications, OLD)
        self.mac.set_running(app)
        run = self.install(FAKE_BROKEN=OLD)
        self.assertEqual(run.code, 1)
        self.assertEqual(version_of(app), OLD)
        self.assertIn("did not quit (exit status 126); nothing was changed", run.err)

    def test_only_what_the_installer_itself_left_is_removed(self):
        self.mac.make_app(self.mac.applications, OLD)
        kept = self.app + ".old-keep-0.0.8"                       # somebody's own copy under a name of their choosing
        write(os.path.join(kept, "Contents", "note.txt"), "kept on purpose\n")
        for name in (".old-999", ".new-999", ".old-12-", ".new-12--"):
            os.makedirs(os.path.join(self.app + name, "Contents"))
        run = self.install()
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(sorted(os.listdir(self.mac.applications)), ["ZoneCloak.app", "ZoneCloak.app.old-keep-0.0.8"])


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
        self.assertIn("install to: " + self.app, run.out)
        self.assertIn("open its window", run.out)

    def test_dry_run_of_an_update_changes_nothing(self):
        self.mac.make_app(self.mac.applications, OLD)
        self.mac.set_running(self.app)
        before = self.whole_machine()
        run = self.install("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.whole_machine(), before)
        self.assertEqual(self.mac.running(), self.app)
        self.assertIn("quit --handover", run.out)
        self.assertIn("replace it where it is: " + self.app, run.out)
        self.assertIn("open its window", run.out)

    def test_dry_run_names_the_directory_it_would_create(self):
        shutil.rmtree(self.mac.applications)
        run = self.install("--dry-run")
        self.assertEqual(run.code, 0, run.err)
        self.assertIn("create the directory: " + self.mac.home_applications, run.out)
        self.assertFalse(os.path.exists(self.mac.home_applications))

    def test_directory_can_be_forced(self):
        target = os.path.join(self.mac.base, "elsewhere")
        run = self.install(ZC_INSTALL_DIR=target + "/")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(os.path.join(target, "ZoneCloak.app")), NEW)
        self.assertEqual(os.listdir(self.mac.applications), [])

    def test_forced_directory_with_awkward_characters(self):
        # Spaces for the quoting, the rest for the pattern the process list is searched with.
        target = os.path.join(self.mac.base, "My Apps (1)+[x] $HOME {a,b}|^")
        app = self.mac.make_app(target, OLD)
        self.mac.set_running(app)
        before = snapshot(target)
        run = self.install(ZC_INSTALL_DIR=target, FAKE_QUIT_LIES=OLD)
        self.assertEqual(run.code, 1)                              # the running old version was seen
        self.assertIn("still running after 30 seconds", run.err)
        self.assertEqual(snapshot(target), before)
        run = self.install(ZC_INSTALL_DIR=target)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(version_of(app), NEW)
        self.assertEqual(os.listdir(target), ["ZoneCloak.app"])
        self.assertEqual(self.mac.running(), app)
        self.assertEqual(os.listdir(self.mac.applications), [])

    def test_relative_forced_directory_is_refused(self):
        for value in ("Applications", "./apps", "/"):
            with self.subTest(value=value):
                run = self.install(ZC_INSTALL_DIR=value)
                self.assertEqual(run.code, 1)
                self.assertIn("ZC_INSTALL_DIR must be an absolute path", run.err)
                self.assertNothingInstalled()

    def test_state_directory_reaches_the_app_through_the_command_line(self):
        # The command line starts the app and hands ZC_HOME on to it. All the installer has to
        # do is leave the variable in the environment of that call.
        state = os.path.join(self.mac.base, "zc home")
        run = self.install(ZC_HOME=state)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.mac.calls("note status-home"), ["note status-home " + state])
        self.assertEqual(self.mac.calls("open "), [])

    def test_relative_temporary_directory_is_not_used(self):
        # What the script creates it removes again, and it only removes absolute paths.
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

    def test_local_archive_has_to_match_the_checksum_all_the_same(self):
        other, _ = self.mac.make_release(version="9.9.9", name="other.zip")
        run = self.install(ZC_INSTALL_ZIP=other)
        self.assertEqual(run.code, 1)
        self.assertIn("checksum does not match", run.err)
        self.assertNothingInstalled()
        run = self.install(ZC_INSTALL_ZIP=os.path.join(self.mac.base, "missing.zip"))
        self.assertEqual(run.code, 1)
        self.assertIn("No such file", run.err)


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
        self.assertIn("2 change(s) undone", run.out)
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
                             FAKE_RESTORE_OUTPUT="left alone (changed by someone else since): TZ in the login session")
        self.assertEqual(run.code, 6)
        self.assertNothingRemoved()
        self.assertEqual(self.mac.running(), self.app)
        self.assertEqual(self.mac.calls("zonecloak "), ["zonecloak %s restore --wait" % NEW])     # not even asked to quit
        self.assertIn("left alone (changed by someone else since): TZ in the login session", run.err)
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
                             FAKE_RESTORE_OUTPUT="left alone (changed by someone else since): TZ in the login session")
        self.assertEqual(run.code, 0, run.err)
        self.assertFalse(os.path.exists(self.app))
        self.assertFalse(os.path.exists(self.mac.state_dir))
        self.assertIn("left alone (changed by someone else since): TZ in the login session", run.err)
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
    (r"\b(readlink\s+-f|realpath|sha256sum|timeout|tac|nproc|seq)\b", "tools macOS does not ship"),
    (r"\bdate\s+(-d|--date)|\bstat\s+-c\b|\bgrep\s+-\w*P|\bxargs\s+-r\b|\bsort\s+-V\b|\bmktemp\s+--", "GNU-only options"),
]
NEVER = [
    (r"(^|[;&|(]|\bthen\b|\bdo\b|\belse\b)\s*(eval|sudo|kill|pkill|killall)\b", "eval, sudo or killing a process"),
    (r"\bxattr\b|\bspctl\b|\btccutil\b", "tampering with quarantine, Gatekeeper or privacy settings"),
    (r"\.(zshrc|zprofile|bashrc|bash_profile|profile)\b", "shell profiles"),
]


# Programs a shell script could be tempted to call. Anything from this list that one of the
# scripts uses has to be in the list it checks before doing anything.
PROGRAMS = set("""
    awk basename cat chmod chown cmp codesign cp curl cut date dd defaults diff dirname ditto du env expr file find getconf grep
    head hostname id install launchctl ln ls lsregister mdfind mkdir mktemp mv open osascript perl pgrep plutil ps python3
    readlink rm rmdir ruby say sed shasum sleep sort stat sw_vers sysctl tail tar tee touch tr uname uniq unzip wc
    which whoami xargs zip
""".split())
# A word where a command can stand: at the start of a line, after ; & | ( ! or a keyword, with
# variables set for that one command (LC_ALL=C mv ...) skipped.
COMMAND = re.compile(r"(?:^|[;&|(!]|\b(?:then|do|else|elif|if|while|until)\b)\s*(?:[A-Z_]+=[\w./-]*\s+)*([A-Za-z_][\w.-]*)(?=[\s;)]|$)")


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

    def test_stubs_run_under_bash_3_2_too(self):
        self.assertEqual(len(self.stubs()), 19)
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
        self.assertEqual(urls, ['  url="https://github.com/$repo/releases/download/v$version/$zip_name"'])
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


if __name__ == "__main__":
    unittest.main(verbosity=1)
