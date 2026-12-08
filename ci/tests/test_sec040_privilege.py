"""Security review 0.4.0, privilege boundary and the updater (sec040-privilege).

The update job (update-root.sh in update mode) replaces "the installation that is there" with no
person and no password. What it replaces is found by path: /Applications/ZoneCloak.app, a folder
that every administrator's process may rename entries in (/Applications is root:admin 0775). The
helper believes the installed version from that path's Contents/Info.plist when that last file is
root's and not writable by others (Updater.swift `UpdateFiles.installedVersion`, HelperUpdate.swift
`installedVersion`); nothing holds the folders on the way, or the file's link count, to anything.
A hard link that a process of the owner made long ago to the Info.plist of the version installed
then is such a file: root's, 0644, one inode with two names.

So an administrator's process that knows no password can move the real installation aside, put a
folder of its own at /Applications/ZoneCloak.app whose Info.plist is that hard link (or whose
Contents is a link to an older root-owned bundle), and submit a genuine release that is newer than
the old version but OLDER than the one really installed: the helper reads the old version, judges
"newer", and the job, which checks only that the path is a folder and names ZoneCloak, installs it.
The root helper is rolled back to an older signed build without anyone's password ("never a
downgrade", HelperUpdate.judge).

These tests run the job's half of that on the fake Mac: the decoy passes the job's checks today and
the older build is installed over the newer one. After a fix (the job holds the installation it
replaces to root's own files, no link on the way and one link to the Info.plist, and to a version
older than the one it installs) they pass.

Run with: python3 ci/tests/test_sec040_privilege.py
"""

import os
import shutil
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import test_scripts as ts  # noqa: E402  (the fake Mac and its helpers)

REAL = "0.2.0"     # what is really installed
DECOY = ts.OLD     # 0.0.9: the version the hard-linked Info.plist names
OFFERED = ts.NEW   # 0.1.0: a genuine release, newer than the decoy, older than what is installed


class DowngradeThroughDecoyTests(ts.ScriptTestCase):
    def setUp(self):
        super().setUp()
        self.app = self.mac.install_current(REAL)
        self.mac.make_state()
        write = ts.write
        write(os.path.join(self.mac.helper_data, "record.json"), '{"schemaVersion":2}\n')
        self.helper_before = ts.read(self.mac.helper)
        self.assertIn(REAL, self.helper_before)
        self.script, self.payload, self.sha = self.mac.stage_update(OFFERED)
        self.result_file = os.path.join(self.mac.helper_pub, "update.result")
        # The attacker's plist: a second name of a root-owned Info.plist of an older version
        # (made while that version was installed; the inode outlives every update).
        self.kept = os.path.join(self.mac.home, "kept", "Info.plist")
        ts.write(self.kept, ts.INFO_PLIST.format(identifier=ts.BUNDLE_ID, version=DECOY))
        self.real_aside = os.path.join(self.mac.applications, "Real.app")

    def arguments(self):
        return [self.payload, self.sha, OFFERED, "501", self.mac.root, "current", "update"]

    def run_job(self):
        return self.mac.run_update(self.script, *self.arguments())

    def outcome(self):
        text = ts.read(self.result_file) if os.path.isfile(self.result_file) else ""
        for line in text.splitlines():
            if line.startswith("outcome="):
                return line[len("outcome="):]
        return None

    def assertNotDowngraded(self, run):
        self.assertNotEqual(self.outcome(), "installed",
                            "the job installed %s over the installed %s through a decoy at %s\n%s"
                            % (OFFERED, REAL, self.app, run.err[-2000:]))
        self.assertEqual(ts.read(self.mac.helper), self.helper_before, "the root helper was replaced by an older build")

    def test_a_hard_linked_info_plist_of_an_older_version_does_not_stand_for_the_installation(self):
        os.rename(self.app, self.real_aside)
        os.makedirs(os.path.join(self.app, "Contents"))
        os.link(self.kept, os.path.join(self.app, "Contents", "Info.plist"))
        self.assertEqual(os.stat(os.path.join(self.app, "Contents", "Info.plist")).st_nlink, 2)
        self.assertEqual(ts.version_of(self.app), DECOY, "what the helper reads as the installed version")
        run = self.run_job()
        self.assertNotDowngraded(run)

    def test_contents_that_is_a_link_does_not_stand_for_the_installation(self):
        older = os.path.join(self.mac.base, "older-root-owned")
        self.mac.make_app(older, DECOY)
        os.rename(self.app, self.real_aside)
        os.makedirs(self.app)
        os.symlink(os.path.join(older, "ZoneCloak.app", "Contents"), os.path.join(self.app, "Contents"))
        self.assertEqual(ts.version_of(self.app), DECOY)
        run = self.run_job()
        self.assertNotDowngraded(run)


if __name__ == "__main__":
    unittest.main(verbosity=2)
