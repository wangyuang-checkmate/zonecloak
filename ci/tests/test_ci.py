#!/usr/bin/env python3
"""Tests of the CI harness and the release path: what a run plans, when it may publish, what the
release consists of, and that a step which did not run, a self-check that verified nothing or an
app that had to be killed cannot pass for a success. Each test runs the real scripts of ci/ in a
throw-away copy of the tree, with stub commands in front of PATH (no network, no remote, no Mac).
They grew out of a review of the release path; the Linux job runs them.
Run with: python3 ci/tests/test_ci.py"""

import base64
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))

STUBS = {
    # gh: what it is asked is recorded; "release view" answers as GH_VIEW says.
    "gh": """#!/bin/bash
printf 'gh %s\\n' "$*" >>"$STUB_STATE/calls.log"
case "$1 $2" in
  "release view")
    case "${GH_VIEW:-missing}" in
      exists) echo '{"tagName":"x","isDraft":false}'; exit 0 ;;
      draft) echo '{"tagName":"x","isDraft":true}'; exit 0 ;;
      missing) echo "release not found" >&2; exit 1 ;;
      *) echo "error connecting to api.github.com" >&2; exit 1 ;;
    esac ;;
  "api repos/"*)
    # Asked for a tag: there is none unless the test says so.
    case "${GH_TAG:-missing}" in
      exists) exit 0 ;;
      missing) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
      *) echo "error connecting to api.github.com" >&2; exit 1 ;;
    esac ;;
  "release create") exit "${GH_CREATE_EXIT:-0}" ;;
  "release delete") exit "${GH_DELETE_EXIT:-0}" ;;
esac
exit 0
""",
    # curl: serves $STUB_STATE/served/<last part of the URL> to -o FILE or to standard output.
    "curl": """#!/bin/bash
printf 'curl %s\\n' "$*" >>"$STUB_STATE/calls.log"
out=''; url=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift ;;
    --retry|--retry-delay) shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
[ -z "${CURL_EXIT:-}" ] || { echo "curl: (22) The requested URL returned error: 404" >&2; exit "$CURL_EXIT"; }
served="$STUB_STATE/served/${url##*/}"
[ -f "$served" ] || { echo "curl: (22) The requested URL returned error: 404" >&2; exit 22; }
if [ -n "$out" ]; then cp "$served" "$out"; else cat "$served"; fi
""",
    # What the fixture part of ci/e2e.sh needs of a Mac, as far as building the fixture goes.
    "ditto": "#!/bin/bash\ncp -R \"$1\" \"$2\"\n",
    "PlistBuddy": "#!/bin/bash\nexit 0\n",
    "lsregister": "#!/bin/bash\nexit 0\n",
    "codesign": "#!/bin/bash\nexit 0\n",
    "defaults": "#!/bin/bash\nexit 0\n",
    "xattr": "#!/bin/bash\nexit 0\n",
    "sudo": "#!/bin/bash\nexit 0\n",
    "screencapture": "#!/bin/bash\nexit 0\n",
    "open": """#!/bin/bash
printf 'open %s\\n' "$*" >>"$STUB_STATE/calls.log"
: >"$STUB_STATE/fixture-running"
printf '{"pid": 4242}' >"$RUNNER_TEMP/zc-e2e-local/fixture-report.json"
""",
    "pgrep": """#!/bin/bash
if [ "$1" = "-x" ] && [ "$2" = zcfixture ] && [ -f "$STUB_STATE/fixture-running" ]; then echo 4242; exit 0; fi
exit 1
""",
    "pkill": "#!/bin/bash\nrm -f \"$STUB_STATE/fixture-running\"\nexit 0\n",
}


def write(path, text, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)
    os.chmod(path, mode)


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


NOTES = """# ZoneCloak @VERSION@

```bash
curl -fsSL https://github.com/@REPO@/releases/download/v@VERSION@/install.sh | bash
```

Uninstall:

```bash
curl -fsSL https://github.com/@REPO@/releases/download/v@VERSION@/uninstall.sh | bash
```
"""


class Tree:
    """A copy of the parts of the repository the CI scripts read, with stubs in front of PATH."""

    def __init__(self):
        self.base = os.path.realpath(tempfile.mkdtemp(prefix="zc-review-ci-"))
        self.root = os.path.join(self.base, "repo")
        for name in ("ci", "docs", "scripts", "Resources"):
            shutil.copytree(os.path.join(ROOT, name), os.path.join(self.root, name))
        shutil.copy(os.path.join(ROOT, "VERSION"), os.path.join(self.root, "VERSION"))
        # The notes of the version the tests release: their own, so that what a release is
        # required to say can change without rewriting what an earlier release said.
        write(os.path.join(self.root, "docs", "release-notes", "0.1.0.md"), NOTES)
        self.state = os.path.join(self.base, "stub-state")
        self.bin = os.path.join(self.base, "bin")
        os.makedirs(os.path.join(self.state, "served"))
        for name, text in STUBS.items():
            write(os.path.join(self.bin, name), text, 0o755)
        self.results = os.path.join(self.base, "results")
        self.env = {
            "PATH": self.bin + ":/usr/bin:/bin",
            "HOME": os.path.join(self.base, "home"),
            "RUNNER_TEMP": os.path.join(self.base, "runner-temp"),
            "ZC_RESULTS": self.results,
            "STUB_STATE": self.state,
            "GITHUB_REPOSITORY": "example/zonecloak",
            "GITHUB_SHA": "0123456789abcdef0123456789abcdef01234567",
            "GITHUB_RUN_ID": "77",
            "GITHUB_OUTPUT": os.path.join(self.base, "github-output"),
            # The scripts that drive real apps refuse to run outside CI unless told to.
            "ZC_ALLOW_LOCAL_RUN": "1",
        }
        for key in ("HOME", "RUNNER_TEMP"):
            os.makedirs(self.env[key])

    def destroy(self):
        shutil.rmtree(self.base)

    def set_version(self, version, readme_version=None):
        write(os.path.join(self.root, "VERSION"), version + "\n")
        named = readme_version or version
        write(os.path.join(self.root, "README.md"),
              "# ZoneCloak\n\n```bash\ncurl -fsSL https://github.com/example/zonecloak/releases/download/v%s/install.sh | bash\n```\n"
              "\n```bash\ncurl -fsSL https://github.com/example/zonecloak/releases/download/v%s/uninstall.sh | bash\n```\n"
              % (named, named))

    def plan(self):
        return json.loads(read(os.path.join(self.root, "ci", "plan.json")))

    def set_plan(self, plan):
        write(os.path.join(self.root, "ci", "plan.json"), json.dumps(plan, indent=2) + "\n")

    def run(self, *command, **changes):
        env = dict(self.env)
        env.update(changes)
        return subprocess.run(list(command), cwd=self.root, env=env, capture_output=True, text=True, timeout=300)

    def outputs(self):
        return dict(line.split("=", 1) for line in read(self.env["GITHUB_OUTPUT"]).splitlines() if "=" in line)

    def calls(self, prefix=""):
        path = os.path.join(self.state, "calls.log")
        if not os.path.exists(path):
            return []
        return [line for line in read(path).splitlines() if line.startswith(prefix)]

    def steps(self):
        path = os.path.join(self.results, "steps.jsonl")
        return [json.loads(line) for line in read(path).splitlines()] if os.path.exists(path) else []

    def verdicts(self):
        path = os.path.join(self.results, "experiments.jsonl")
        return {entry["id"]: entry["verdict"] for entry in map(json.loads, read(path).splitlines())} if os.path.exists(path) else {}

    def make_artifact(self, version="0.1.0", builder="x27", directory="dist/in/app-x27"):
        """What the build job uploads: the zip, the installer filled in for it, the uninstaller."""
        folder = os.path.join(self.root, directory)
        os.makedirs(folder, exist_ok=True)
        name = "ZoneCloak-%s-%s.zip" % (version, builder)
        with open(os.path.join(folder, name), "wb") as handle:
            handle.write(b"not really a zip: " + version.encode() + b"\n")
        with open(os.path.join(folder, name), "rb") as handle:
            digest = hashlib.sha256(handle.read()).hexdigest()
        text = read(os.path.join(ROOT, "scripts", "install.sh.in"))
        for placeholder, value in (("@VERSION@", version), ("@ZIP_NAME@", name), ("@ZIP_SHA256@", digest),
                                   ("@REPO@", "example/zonecloak")):
            text = text.replace(placeholder, value)
        write(os.path.join(folder, "install.sh"), text)
        shutil.copy(os.path.join(ROOT, "scripts", "uninstall.sh"), os.path.join(folder, "uninstall.sh"))
        write(os.path.join(folder, "build-%s.json" % builder), "{}\n")
        return folder, name, digest


def bundle_about(digest, name="ZoneCloak.zip"):
    """A Sigstore bundle as far as the release script looks into one: an envelope whose statement
    names the archive's digest. (Whether it PROVES anything is the app's verifier's business.)"""
    statement = {"_type": "https://in-toto.io/Statement/v1", "subject": [{"name": name, "digest": {"sha256": digest}}]}
    return {"mediaType": "application/vnd.dev.sigstore.bundle.v0.3+json",
            "dsseEnvelope": {"payloadType": "application/vnd.in-toto+json",
                             "payload": base64.b64encode(json.dumps(statement).encode()).decode()}}


class TreeTestCase(unittest.TestCase):
    def setUp(self):
        self.tree = Tree()
        self.addCleanup(self.tree.destroy)


# ---------------------------------------------------------------------------------------------
# plan: when a run publishes, and what "the full matrix" is
# ---------------------------------------------------------------------------------------------

class PlanTests(TreeTestCase):
    def test_dev_version_never_publishes_and_never_asks(self):
        self.tree.set_version("0.1.0-dev")
        done = self.tree.run("ci/run.sh", "plan")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.tree.outputs()["publish"], "no")
        self.assertEqual(self.tree.calls("gh "), [])

    def test_released_version_is_an_ordinary_run(self):
        self.tree.set_version("0.1.0")
        done = self.tree.run("ci/run.sh", "plan", GH_VIEW="exists")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.tree.outputs()["publish"], "no")

    def test_unreleased_version_switches_to_full_and_publishes(self):
        self.tree.set_version("0.1.0")
        plan = self.tree.plan()
        plan["mode"] = "smoke"
        self.tree.set_plan(plan)
        done = self.tree.run("ci/run.sh", "plan", GH_VIEW="missing")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.tree.outputs()["publish"], "release")
        self.assertEqual(self.tree.outputs()["mode"], "full")

    def test_an_answer_that_cannot_be_read_stops_the_run(self):
        self.tree.set_version("0.1.0")
        done = self.tree.run("ci/run.sh", "plan", GH_VIEW="broken")
        self.assertEqual(done.returncode, 1)
        self.assertNotIn("publish", self.tree.outputs() if os.path.exists(self.tree.env["GITHUB_OUTPUT"]) else {})

    def test_probe_is_not_combined_with_a_release(self):
        self.tree.set_version("0.1.0")
        plan = self.tree.plan()
        plan["release_probe"] = True
        self.tree.set_plan(plan)
        self.tree.run("ci/run.sh", "plan", GH_VIEW="missing")
        self.assertEqual(self.tree.outputs()["publish"], "release")

    def test_release_is_refused_while_the_plan_is_narrowed(self):
        # plan.json was left narrowed by an experiment when VERSION lost its -dev: fewer systems,
        # only a part of the end-to-end run, or a system that fails on purpose. No release from that.
        full = self.tree.plan()
        narrowings = {
            "one system": lambda plan: plan.update(systems=plan["systems"][-1:]),
            "only the fixture part": lambda plan: plan.update(e2e=["fixture"]),
            "only a part of the window checks": lambda plan: plan.update(ui=["gallery"]),
            "a system that fails on purpose": lambda plan: plan["systems"][0].update(selftest_fail=True),
            "no released version to update from": lambda plan: plan.pop("update_from"),
        }
        for name, narrow in narrowings.items():
            with self.subTest(narrowing=name):
                self.tree.set_version("0.1.0")
                plan = json.loads(json.dumps(full))
                narrow(plan)
                self.tree.set_plan(plan)
                if os.path.exists(self.tree.env["GITHUB_OUTPUT"]):
                    os.remove(self.tree.env["GITHUB_OUTPUT"])
                done = self.tree.run("ci/run.sh", "plan", GH_VIEW="missing")
                self.assertEqual(done.returncode, 1)
                self.assertIn("not the full matrix", done.stderr)
                self.assertFalse(os.path.exists(self.tree.env["GITHUB_OUTPUT"]) and "publish" in self.tree.outputs())

    def test_narrowed_plan_is_fine_for_a_run_that_does_not_publish(self):
        self.tree.set_version("0.1.0-dev")
        plan = self.tree.plan()
        plan["systems"] = plan["systems"][-1:]
        plan["e2e"] = ["fixture"]
        self.tree.set_plan(plan)
        done = self.tree.run("ci/run.sh", "plan")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.tree.outputs()["publish"], "no")

    def test_draft_left_by_a_release_that_was_cut_off_stops_the_run(self):
        self.tree.set_version("0.1.0")
        done = self.tree.run("ci/run.sh", "plan", GH_VIEW="draft")
        self.assertEqual(done.returncode, 1)
        self.assertIn("exists as a draft", done.stderr)

    def test_plan_names_the_system_a_release_is_installed_on_afterwards(self):
        self.tree.set_version("0.1.0-dev")
        self.tree.run("ci/run.sh", "plan")
        self.assertEqual(self.tree.outputs()["published_on"], self.tree.plan()["systems"][-1]["runner"])


# ---------------------------------------------------------------------------------------------
# the end-to-end script: skipped is not failed
# ---------------------------------------------------------------------------------------------

class EndToEndSkipTests(TreeTestCase):
    def prepare(self):
        # Two absolute paths of macOS tools, replaced by names the stubs answer to. Nothing else
        # of the scripts is changed. (They are in the part about the fixture, which e2e.sh shares
        # with the checks of the window.)
        path = os.path.join(self.tree.root, "ci", "fixturelib.sh")
        text = read(path)
        lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        self.assertIn("/usr/libexec/PlistBuddy", text)
        self.assertIn(lsregister, text)
        write(path, text.replace("/usr/libexec/PlistBuddy", "PlistBuddy").replace(lsregister, "lsregister"), 0o755)
        app = os.path.join(self.tree.base, "ZoneCloak.app")
        write(os.path.join(app, "Contents", "Helpers", "ZCProbe.app", "Contents", "MacOS", "zcprobe"), "#!/bin/bash\n", 0o755)
        write(os.path.join(app, "Contents", "Helpers", "ZCProbe.app", "Contents", "Info.plist"), "<plist/>\n")
        write(os.path.join(app, "Contents", "MacOS", "zonecloak"),
              "#!/bin/bash\nprintf 'zonecloak %s\\n' \"$*\" >>\"$STUB_STATE/calls.log\"\n", 0o755)
        return app

    def test_run_that_is_out_of_time_fails(self):
        # Nothing was run: not a scenario, not a browser. In a run that gates a release that is
        # a failure of every one of them, with a verdict to match.
        app = self.prepare()
        done = self.tree.run("bash", "ci/e2e.sh", ZC_APP=app, ZC_BUDGET_SECONDS="0")
        self.assertEqual(done.returncode, 1)
        steps = self.tree.steps()
        self.assertEqual([step for step in steps if step["status"] == "skip"], [])
        failed = [step["name"] for step in steps if step["status"] == "fail"]
        self.assertEqual(len([name for name in failed if "browser" not in name]), 15, failed)
        self.assertEqual(len([name for name in failed if "browser" in name]), 4, failed)
        self.assertEqual(self.tree.verdicts(), {"S6-chrome": "FAIL", "S6-edge": "FAIL", "S6-firefox": "FAIL", "S6-safari": "FAIL"})
        folded = self.tree.run("bash", "-c", ". ci/lib.sh && finish_result")
        self.assertIn("result: fail", folded.stdout)

    def test_part_left_out_by_plan_json_is_not_run(self):
        # An experiment may leave the browsers out; cmd_plan refuses to release from such a plan.
        app = self.prepare()
        plan = self.tree.plan()
        plan["e2e"] = ["fixture"]
        self.tree.set_plan(plan)
        self.tree.run("bash", "ci/e2e.sh", ZC_APP=app, ZC_BUDGET_SECONDS="0")
        names = [step["name"] for step in self.tree.steps()]
        self.assertFalse([name for name in names if "browser" in name], names)

    def test_app_that_had_to_be_killed_fails_the_run(self):
        # The scenario before may have passed, but the app it left would not quit. The functions
        # are the script's own; only what they call on a Mac is replaced.
        self.prepare()
        script = r'''
export ZC_APP="$1"
sed -n '1,/^# --- running them/p' ci/e2e.sh >ci/e2e-definitions.sh    # everything above the part that runs the scenarios
. ci/e2e-definitions.sh
cli() { return 0; }
tool_pid() { echo 4242; }            # the app never goes away
kill() { echo "kill $*"; }
sleep() { :; }
stop_fixture() { :; }
expect() { return 0; }
fresh_tool ask; echo "fresh_tool returned $?"
echo "ZC_FAILED=$ZC_FAILED"
'''
        done = self.tree.run("bash", "-c", script, "bash", os.path.join(self.tree.base, "ZoneCloak.app"))
        self.assertIn("fresh_tool returned 0", done.stdout)
        self.assertIn("ZC_FAILED=1", done.stdout)
        failed = [step["name"] for step in self.tree.steps() if step["status"] == "fail"]
        self.assertEqual(failed, ["e2e: the app of the scenario before quit when it was asked (local)"])

    def test_crash_report_fails_the_run(self):
        reports = os.path.join(self.tree.env["HOME"], "Library", "Logs", "DiagnosticReports")
        os.makedirs(reports)
        script = '. ci/lib.sh; no_crash_reports; echo "returned $?"'
        self.assertIn("returned 0", self.tree.run("bash", "-c", script).stdout)
        write(os.path.join(reports, "Safari-2026-11-29-000000.ips"), "{}\n")
        self.assertIn("returned 0", self.tree.run("bash", "-c", script).stdout, "somebody else's crash is not ours")
        for name in ("zonecloak-2026-11-29-000000.ips", "zcprobe_2026.ips", "zcfixture-x.ips"):
            with self.subTest(report=name):
                write(os.path.join(reports, name), "{}\n")
                done = self.tree.run("bash", "-c", script)
                self.assertIn("returned 1", done.stdout)
                self.assertTrue(os.path.exists(os.path.join(self.tree.results, "logs", name)), "the report is kept with the results")
                os.remove(os.path.join(reports, name))

    def test_page_labels_carry_the_build(self):
        # The waits of the browser part are met by lines of the beacon's log, which is one file
        # per job: with two builds in one job, the first build's lines must not answer for the second.
        text = read(os.path.join(self.tree.root, "ci", "e2e.sh"))
        labels = [line.strip() for line in text.splitlines() if line.strip().startswith('label="s6-')]
        self.assertEqual(len(labels), 5, labels)
        for label in labels:
            self.assertTrue(label.startswith('label="s6-$id-$b-'), label)

    def test_scenario_in_which_the_app_was_started_again_fails(self):
        # The app crashed between two commands and the next command started it again: the
        # scenario's own checks pass, the app's log shows two starts.
        self.prepare()
        script = r'''
export ZC_APP="$1"
sed -n '1,/^# --- running them/p' ci/e2e.sh >ci/e2e-definitions.sh
. ci/e2e-definitions.sh
mkdir -p "$home/logs"
echo "2026-11-29T00:00:00Z started for a command, version 0.1.0, process 1, waited 0.0 s for the state directory" >"$home/logs/2026-11-29.log"
echo "2026-11-29T00:00:01Z process 2, started for a command, leaves after 0.0 s: the app is already running as process 1" >>"$home/logs/2026-11-29.log"
app_starts 1; echo "one start: $?"
echo "2026-11-29T00:00:09Z started for a command, version 0.1.0, process 3, waited 0.0 s for the state directory" >>"$home/logs/2026-11-29.log"
app_starts 1; echo "two starts: $?"
app_starts "$(starts_expected "tool dies mid-restart")"; echo "two starts where two are expected: $?"
'''
        done = self.tree.run("bash", "-c", script, "bash", os.path.join(self.tree.base, "ZoneCloak.app"))
        self.assertIn("one start: 0", done.stdout, done.stderr)
        self.assertIn("two starts: 1", done.stdout)
        self.assertIn("two starts where two are expected: 0", done.stdout)


# ---------------------------------------------------------------------------------------------
# the scripts that drive real apps only run where that is no damage
# ---------------------------------------------------------------------------------------------

class ThrowawayMachineTests(TreeTestCase):
    def test_scripts_that_quit_browsers_and_remove_the_app_refuse_to_run_on_somebodys_own_machine(self):
        app = os.path.join(self.tree.base, "ZoneCloak.app")
        for script in ("ci/smoke.sh", "ci/e2e.sh", "ci/s11.sh", "ci/spike.sh", "ci/z3.sh"):
            with self.subTest(script=script):
                done = self.tree.run("bash", script, ZC_APP=app, ZC_DIST=self.tree.base, ZC_ALLOW_LOCAL_RUN="")
                self.assertEqual(done.returncode, 2)
                self.assertIn("ZC_ALLOW_LOCAL_RUN=1", done.stderr)
                self.assertEqual(self.tree.calls(), [], "nothing was touched")
                self.assertEqual(self.tree.steps(), [])

    def test_ci_job_needs_no_permission(self):
        done = self.tree.run("bash", "-c", '. ci/lib.sh; only_on_a_throwaway_machine; echo went-on',
                             ZC_ALLOW_LOCAL_RUN="", GITHUB_ACTIONS="true")
        self.assertIn("went-on", done.stdout)

    def test_s11_takes_nothing_away_when_it_has_nothing_to_do(self):
        # No installer in the build: the experiment is skipped, and its tidying-up (which removes
        # the installed app) is not set up either.
        text = read(os.path.join(self.tree.root, "ci", "s11.sh"))
        self.assertLess(text.index('skip "s11 ($id)" "the build carries no installer"'), text.index("trap clean_up EXIT"))


# ---------------------------------------------------------------------------------------------
# S11: what the baseline excuses
# ---------------------------------------------------------------------------------------------

class S11BaselineTests(TreeTestCase):
    def test_only_what_was_added_counts_as_left_behind(self):
        script = r'''
set -uo pipefail
data="$1"; id=local
eval "$(sed -n '/^nothing_left() {/,/^}/p' ci/s11.sh)"
state="$data/now.txt"
traces() { cat "$state"; }
printf '%s\n' "preference domain: app.zonecloak.Old" | sort >"$data/s11-traces-baseline-$id.txt"
cp "$data/s11-traces-baseline-$id.txt" "$state"
nothing_left same; echo "same returned $?"
printf '%s\n' "preference domain: app.zonecloak.Old" "~/Library/Caches/app.zonecloak.ZoneCloak" | sort >"$state"
nothing_left more; echo "more returned $?"
'''
        data = os.path.join(self.tree.base, "data")
        os.makedirs(data)
        done = self.tree.run("bash", "-c", script, "bash", data)
        self.assertIn("same returned 0", done.stdout)
        self.assertIn("more returned 1", done.stdout)
        self.assertIn("~/Library/Caches/app.zonecloak.ZoneCloak", done.stdout)

    def test_baseline_that_would_excuse_a_leftover_fails_the_experiment(self):
        # A process, a session variable or an installed copy that survived the clearing would be
        # in the baseline, and every uninstall after it would be excused for leaving the same.
        # (The clearing itself is not run here: it removes things by absolute path.)
        text = read(os.path.join(self.tree.root, "ci", "s11.sh"))
        scrub = text[text.index("\nscrub() {"):text.index("\nt_install() {")]
        guard = "grep -E '^(process:|session variable:|/Applications/|\\(home\\)/Applications/)' \"$data/s11-traces-baseline-$id.txt\""
        self.assertIn(guard, scrub)
        self.assertIn('scrub || failed=1', text)
        for line, counts in (("process: something from ZoneCloak.app is running", True), ("session variable: TZ", True),
                             ("/Applications/ZoneCloak.app", True), ("(home)/Applications/ZoneCloak.app", True),
                             ("preference domain: app.zonecloak.ZCProbe", False)):
            found = subprocess.run(["grep", "-E", r"^(process:|session variable:|/Applications/|\(home\)/Applications/)"],
                                   input=line + "\n", capture_output=True, text=True).returncode == 0
            self.assertEqual(found, counts, line)

    def test_a_neighbours_entry_is_never_taken_for_the_login_item(self):
        # Measured on macOS 26: the entry after ZoneCloak's own belonged to the runner image and
        # was switched on, and a window of lines around the match took it for ZoneCloak's.
        dump = (" #11:\n                 Name: Other\n          Disposition: [enabled, allowed, notified] (0xb)\n\n"
                " #12:\n                 UUID: 8890D9D0\n                 Name: ZoneCloak\n"
                "          Disposition: [disabled, allowed, notified] (0xa)\n"
                "    Bundle Identifier: app.zonecloak.ZoneCloak\n\n"
                " #13:\n                 Name: start_hca.sh\n          Disposition: [enabled, allowed, notified] (0xb)\n")
        script = r'''
set -uo pipefail
data="$1"; id=local
eval "$(sed -n '/^own_entries() {/,/^}/p' ci/s11.sh)"
eval "$(sed -n '/^login_items() {/,/^}/p' ci/s11.sh)"
eval "$(sed -n '/^login_item_is_off() {/,/^}/p' ci/s11.sh)"
sudo() { shift; cat "$data/dump.txt"; }
login_item_is_off first; echo "first returned $?"
sed -e 's/\[disabled, allowed, notified\] (0xa)/[enabled, allowed, notified] (0xb)/' "$data/dump.txt" >"$data/on.txt"
mv "$data/on.txt" "$data/dump.txt"
login_item_is_off second; echo "second returned $?"
'''
        data = os.path.join(self.tree.base, "data")
        os.makedirs(data)
        with open(os.path.join(data, "dump.txt"), "w") as handle:
            handle.write(dump)
        done = self.tree.run("bash", "-c", script, "bash", data)
        self.assertIn("first returned 0", done.stdout, done.stdout + done.stderr)
        self.assertIn("second returned 1", done.stdout, done.stdout + done.stderr)
        kept = read(os.path.join(data, "s11-btm-first-local.txt"))
        self.assertIn("app.zonecloak.ZoneCloak", kept)
        self.assertNotIn("start_hca.sh", kept)
        self.assertNotIn("Other", kept)



# ---------------------------------------------------------------------------------------------
# release-prepare and release
# ---------------------------------------------------------------------------------------------

class ReleaseTests(TreeTestCase):
    def setUp(self):
        super().setUp()
        self.tree.set_version("0.1.0")

    def prepare(self, **changes):
        return self.tree.run("ci/run.sh", "release-prepare", **changes)

    def test_four_assets_and_the_checksums_of_three(self):
        _, name, digest = self.tree.make_artifact()
        done = self.prepare(ZC_PUBLISH="release")
        self.assertEqual(done.returncode, 0, done.stderr)
        release = os.path.join(self.tree.root, "dist", "release")
        self.assertEqual(sorted(os.listdir(release)), ["SHA256SUMS", name, "install.sh", "uninstall.sh"])
        sums = dict(reversed(line.split()) for line in read(os.path.join(release, "SHA256SUMS")).splitlines())
        self.assertEqual(sorted(sums), [name, "install.sh", "uninstall.sh"])
        self.assertEqual(sums[name], digest)
        self.assertIn("zip_sha256='%s'" % digest, read(os.path.join(release, "install.sh")))
        self.assertIn("zip_name='%s'" % name, read(os.path.join(release, "install.sh")))
        # The notes give the install command of this repository and this version, filled in here.
        notes = read(os.path.join(self.tree.root, "dist", "release-notes.md"))
        self.assertIn("curl -fsSL https://github.com/example/zonecloak/releases/download/v0.1.0/install.sh | bash", notes)
        self.assertNotIn("@REPO@", notes)
        self.assertNotIn("@VERSION@", notes)

    def test_files_directly_in_the_download_directory_are_found_too(self):
        self.tree.make_artifact(directory="dist/in")
        done = self.prepare(ZC_PUBLISH="release")
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_installer_of_another_archive_is_refused(self):
        folder, name, _ = self.tree.make_artifact()
        with open(os.path.join(folder, name), "ab") as handle:
            handle.write(b"changed after the installer was made\n")
        done = self.prepare(ZC_PUBLISH="release")
        self.assertEqual(done.returncode, 1)
        self.assertIn("does not carry the checksum", read(os.path.join(self.tree.results, "logs", "installer-names-this-archive.txt")))

    def test_missing_uninstaller_is_refused(self):
        folder, _, _ = self.tree.make_artifact()
        os.remove(os.path.join(folder, "uninstall.sh"))
        self.assertEqual(self.prepare(ZC_PUBLISH="release").returncode, 1)

    def test_release_without_notes_is_refused(self):
        self.tree.make_artifact(version="0.1.1")
        self.tree.set_version("0.1.1")
        self.assertEqual(self.prepare(ZC_PUBLISH="release").returncode, 1)
        self.assertEqual(self.prepare(ZC_PUBLISH="probe").returncode, 0)

    def test_notes_copied_from_an_earlier_release_name_this_one(self):
        # 0.1.1 is released with notes that started as a copy of those of 0.1.0.
        self.tree.make_artifact(version="0.1.1")
        self.tree.set_version("0.1.1")
        shutil.copy(os.path.join(self.tree.root, "docs", "release-notes", "0.1.0.md"),
                    os.path.join(self.tree.root, "docs", "release-notes", "0.1.1.md"))
        done = self.prepare(ZC_PUBLISH="release")
        self.assertEqual(done.returncode, 0, done.stderr)
        notes = read(os.path.join(self.tree.root, "dist", "release-notes.md"))
        self.assertIn("/releases/download/v0.1.1/install.sh | bash", notes)
        self.assertNotIn("v0.1.0", notes)

    def test_notes_that_tell_people_to_install_another_version_are_refused(self):
        self.tree.make_artifact(version="0.1.1")
        self.tree.set_version("0.1.1")
        write(os.path.join(self.tree.root, "docs", "release-notes", "0.1.1.md"),
              "curl -fsSL https://github.com/example/zonecloak/releases/download/v0.1.0/install.sh | bash\n")
        self.assertEqual(self.prepare(ZC_PUBLISH="release").returncode, 1)
        write(os.path.join(self.tree.root, "docs", "release-notes", "0.1.1.md"),
              "curl -fsSL https://github.com/example/zonecloak/releases/download/v0.1.1/install.sh | bash\n"
              "(as before: https://github.com/example/zonecloak/releases/download/v0.1.0/install.sh)\n")
        self.assertEqual(self.prepare(ZC_PUBLISH="release").returncode, 1, "another release is named next to this one")

    def test_notes_or_a_readme_without_the_uninstall_command_are_refused(self):
        # The window sends people to the releases page for the command that uninstalls; the
        # notes shown there have to carry it, and so has the README.
        self.tree.make_artifact()
        install = "curl -fsSL https://github.com/example/zonecloak/releases/download/v0.1.0/install.sh | bash\n"
        notes = os.path.join(self.tree.root, "docs", "release-notes", "0.1.0.md")
        write(notes, install)
        done = self.prepare(ZC_PUBLISH="release")
        self.assertEqual(done.returncode, 1)
        log = read(os.path.join(self.tree.results, "logs", "the-notes-and-the-README-give-this-release-s-install-command.txt"))
        self.assertIn("dist/release-notes.md does not give the command", log)
        self.assertIn("uninstall.sh | bash", log)
        write(notes, NOTES)
        self.assertEqual(self.prepare(ZC_PUBLISH="release").returncode, 0)
        write(os.path.join(self.tree.root, "README.md"), install)
        self.assertEqual(self.prepare(ZC_PUBLISH="release").returncode, 1)

    def test_every_later_release_in_the_repository_says_how_to_uninstall(self):
        folder = os.path.join(ROOT, "docs", "release-notes")
        for name in sorted(os.listdir(folder)):
            if name == "0.1.0.md":      # released before this was asked for
                continue
            text = read(os.path.join(folder, name))
            self.assertIn("releases/download/v@VERSION@/install.sh | bash", text, name)
            self.assertIn("releases/download/v@VERSION@/uninstall.sh | bash", text, name)

    def test_readme_that_still_gives_the_command_of_another_version_is_refused(self):
        self.tree.make_artifact(version="0.1.1")
        self.tree.set_version("0.1.1", readme_version="0.1.0")
        shutil.copy(os.path.join(self.tree.root, "docs", "release-notes", "0.1.0.md"),
                    os.path.join(self.tree.root, "docs", "release-notes", "0.1.1.md"))
        done = self.prepare(ZC_PUBLISH="release")
        self.assertEqual(done.returncode, 1)
        log = read(os.path.join(self.tree.results, "logs", "the-notes-and-the-README-give-this-release-s-install-command.txt"))
        self.assertIn("README.md does not give the command", log)

    def test_probe_does_not_judge_the_readme(self):
        self.tree.make_artifact(version="0.1.1")
        self.tree.set_version("0.1.1", readme_version="0.1.0")
        shutil.copy(os.path.join(self.tree.root, "docs", "release-notes", "0.1.0.md"),
                    os.path.join(self.tree.root, "docs", "release-notes", "0.1.1.md"))
        self.assertEqual(self.prepare(ZC_PUBLISH="probe").returncode, 0)

    def provenance(self, digest, text=None):
        """What the attestation step leaves: the path the release step is handed."""
        path = os.path.join(self.tree.base, "attestation.json")
        write(path, json.dumps(bundle_about(digest)) if text is None else text)
        return path

    def release(self, **changes):
        return self.tree.run("ci/run.sh", "release", ZC_PUBLISH="release", **changes)

    def test_release_is_created_once_with_every_asset(self):
        _, name, digest = self.tree.make_artifact()
        self.assertEqual(self.prepare(ZC_PUBLISH="release").returncode, 0)
        done = self.release(ZC_PROVENANCE=self.provenance(digest))
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.tree.calls("gh "), [
            "gh api repos/example/zonecloak/git/ref/tags/v0.1.0",          # is the tag free?
            "gh release create v0.1.0 --prerelease --target %s --title ZoneCloak 0.1.0 --notes-file dist/release-notes.md "
            "dist/release/SHA256SUMS dist/release/%s dist/release/%s.sigstore.json dist/release/install.sh dist/release/uninstall.sh"
            % (self.tree.env["GITHUB_SHA"], name, name)])
        # What the job that installs the release afterwards goes by.
        self.assertEqual(self.tree.outputs().get("created"), "true")

    def test_provenance_goes_out_next_to_the_archive_and_is_in_the_checksums(self):
        # An installed copy fetches <archive> and <archive>.sigstore.json, and nothing else.
        _, name, digest = self.tree.make_artifact()
        self.prepare(ZC_PUBLISH="release")
        self.assertEqual(self.release(ZC_PROVENANCE=self.provenance(digest)).returncode, 0)
        release = os.path.join(self.tree.root, "dist", "release")
        bundle = json.loads(read(os.path.join(release, name + ".sigstore.json")))
        self.assertEqual(bundle, bundle_about(digest))
        sums = dict(reversed(line.split()) for line in read(os.path.join(release, "SHA256SUMS")).splitlines())
        self.assertEqual(sorted(sums), [name, name + ".sigstore.json", "install.sh", "uninstall.sh"])
        with open(os.path.join(release, name + ".sigstore.json"), "rb") as handle:
            self.assertEqual(sums[name + ".sigstore.json"], hashlib.sha256(handle.read()).hexdigest())
        self.assertEqual(sums[name], digest)

    def test_bundle_written_one_per_line_is_taken_too(self):
        _, name, digest = self.tree.make_artifact()
        self.prepare(ZC_PUBLISH="release")
        done = self.release(ZC_PROVENANCE=self.provenance(digest, json.dumps(bundle_about(digest)) + "\n"))
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertTrue(os.path.exists(os.path.join(self.tree.root, "dist", "release", name + ".sigstore.json")))

    def test_no_release_without_the_provenance_of_its_archive(self):
        # Such a release could never be installed by an update: it is not made.
        _, name, digest = self.tree.make_artifact()
        self.prepare(ZC_PUBLISH="release")
        other = bundle_about("0" * 64)
        not_a_bundle = dict(bundle_about(digest), mediaType="application/json")
        no_envelope = {"mediaType": bundle_about(digest)["mediaType"]}
        two = json.dumps(bundle_about(digest)) + "\n" + json.dumps(bundle_about(digest)) + "\n"
        cases = {
            "nothing handed over": {},
            "a path with nothing there": {"ZC_PROVENANCE": os.path.join(self.tree.base, "none.json")},
            "about another archive": {"ZC_PROVENANCE": self.provenance(digest, json.dumps(other))},
            "not a Sigstore bundle": {"ZC_PROVENANCE": self.provenance(digest, json.dumps(not_a_bundle))},
            "no envelope": {"ZC_PROVENANCE": self.provenance(digest, json.dumps(no_envelope))},
            "two bundles": {"ZC_PROVENANCE": self.provenance(digest, two)},
            "not JSON": {"ZC_PROVENANCE": self.provenance(digest, "<html>")},
            "empty": {"ZC_PROVENANCE": self.provenance(digest, "")},
        }
        for case, changes in cases.items():
            with self.subTest(case=case):
                done = self.release(**changes)
                self.assertEqual(done.returncode, 1, case)
                self.assertEqual([call for call in self.tree.calls("gh ") if call.startswith("gh release")], [], case)
                self.assertFalse(os.path.exists(os.path.join(self.tree.root, "dist", "release", name + ".sigstore.json")), case)

    def test_tag_left_by_a_deleted_release_stops_the_release(self):
        # The new release would point at the old commit while its assets come from this one.
        self.tree.make_artifact()
        self.assertEqual(self.prepare(ZC_PUBLISH="release").returncode, 0)
        done = self.tree.run("ci/run.sh", "release", ZC_PUBLISH="release", GH_TAG="exists")
        self.assertEqual(done.returncode, 1)
        self.assertEqual([call for call in self.tree.calls("gh ") if call.startswith("gh release")], [])
        self.assertNotIn("created", self.tree.outputs() if os.path.exists(self.tree.env["GITHUB_OUTPUT"]) else {})

    def test_tag_lookup_that_cannot_be_answered_stops_the_release(self):
        # Not knowing whether the tag exists is not the same as knowing that it does not.
        self.tree.make_artifact()
        self.assertEqual(self.prepare(ZC_PUBLISH="release").returncode, 0)
        done = self.tree.run("ci/run.sh", "release", ZC_PUBLISH="release", GH_TAG="unreachable")
        self.assertEqual(done.returncode, 1)
        self.assertEqual([call for call in self.tree.calls("gh ") if call.startswith("gh release")], [])
        self.assertIn("cannot tell whether the tag v0.1.0 exists", read(os.path.join(self.tree.results, "logs", "the-tag-v0.1.0-does-not-exist-yet.txt")))

    def test_failed_create_fails_the_job_and_touches_nothing_else(self):
        _, _, digest = self.tree.make_artifact()
        self.prepare(ZC_PUBLISH="release")
        done = self.release(ZC_PROVENANCE=self.provenance(digest), GH_CREATE_EXIT="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(len(self.tree.calls("gh release")), 1)          # no edit, no delete, no upload after it
        self.assertNotIn("created", self.tree.outputs() if os.path.exists(self.tree.env["GITHUB_OUTPUT"]) else {})

    def test_probe_deletes_its_own_tag_only_and_fails_on_a_bad_download(self):
        _, name, _ = self.tree.make_artifact()
        self.prepare(ZC_PUBLISH="probe")
        # The download does not match: the stub serves something else under that name.
        write(os.path.join(self.tree.state, "served", name), "something else\n")
        done = self.tree.run("ci/run.sh", "release", ZC_PUBLISH="probe")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(self.tree.verdicts(), {"S0-release": "FAIL"})
        gh = self.tree.calls("gh ")
        self.assertTrue(gh[0].startswith("gh release create ci-probe-77 --prerelease --target "), gh)
        self.assertEqual(gh[-1], "gh release delete ci-probe-77 --cleanup-tag --yes")
        # The download carried no token.
        self.assertEqual(len(self.tree.calls("curl ")), 1)

    def test_probe_passes_on_a_matching_download(self):
        folder, name, _ = self.tree.make_artifact()
        self.prepare(ZC_PUBLISH="probe")
        shutil.copy(os.path.join(folder, name), os.path.join(self.tree.state, "served", name))
        done = self.tree.run("ci/run.sh", "release", ZC_PUBLISH="probe", GH_TOKEN="secret", GITHUB_TOKEN="secret")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.tree.verdicts(), {"S0-release": "PASS"})

    def test_no_publish_value_creates_nothing(self):
        self.tree.make_artifact()
        self.prepare()
        done = self.tree.run("ci/run.sh", "release")
        self.assertEqual(done.returncode, 0)
        self.assertEqual(self.tree.calls("gh "), [])


# ---------------------------------------------------------------------------------------------
# published: can it pass without having installed anything?
# ---------------------------------------------------------------------------------------------

class PublishedTests(TreeTestCase):
    def setUp(self):
        super().setUp()
        self.tree.set_version("0.1.0")

    def published(self, **changes):
        done = self.tree.run("ci/run.sh", "published", **changes)
        return done, {step["name"]: step["status"] for step in self.tree.steps()}

    def test_failed_download_is_a_failed_step_and_a_failed_job(self):
        done, steps = self.published(CURL_EXIT="22")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["install from the public address"], "fail")
        self.assertEqual(self.tree.verdicts(), {"published": "FAIL"})

    def test_empty_script_passes_its_own_step_but_not_the_job(self):
        # The address answers with nothing: the shell runs nothing and says nothing.
        write(os.path.join(self.tree.state, "served", "install.sh"), "")
        write(os.path.join(self.tree.state, "served", "uninstall.sh"), "")
        done, steps = self.published()
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["install from the public address"], "pass")
        self.assertEqual(steps["the installed version is 0.1.0"], "fail")
        self.assertEqual(steps["the app answers"], "fail")
        self.assertEqual(self.tree.verdicts(), {"published": "FAIL"})

    def test_installer_that_does_not_end_with_the_window_fails_the_job(self):
        # The README's next sentence after the command is that the window opens by itself.
        write(os.path.join(self.tree.state, "served", "install.sh"), "echo 'Installed ZoneCloak 0.1.0: /Applications/ZoneCloak.app'\n")
        write(os.path.join(self.tree.state, "served", "uninstall.sh"), "")
        done, steps = self.published()
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["install from the public address"], "pass")
        self.assertEqual(steps["the window is open after the installation"], "fail")
        log = read(os.path.join(self.tree.results, "logs", "the-window-is-open-after-the-installation.txt"))
        self.assertIn("the installer did not say that the window is open", log)
        # What the installer said is kept with the results.
        self.assertIn("Installed ZoneCloak 0.1.0", read(os.path.join(self.tree.results, "data", "published-install.txt")))

    def test_installer_that_fails_is_a_failed_step_although_its_output_is_kept(self):
        write(os.path.join(self.tree.state, "served", "install.sh"), "echo 'cannot install' >&2\nexit 3\n")
        done, steps = self.published()
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["install from the public address"], "fail")
        self.assertIn("cannot install", read(os.path.join(self.tree.results, "data", "published-install.txt")))

    def test_download_carries_no_token_and_names_the_released_version(self):
        self.published(GH_TOKEN="secret", GITHUB_TOKEN="secret")
        calls = self.tree.calls("curl ")
        base = " https://github.com/example/zonecloak/releases/download/v0.1.0/"
        self.assertTrue(calls[0].endswith(base + "install.sh"), calls)
        self.assertTrue(calls[-1].endswith(base + "uninstall.sh"), calls)
        # In between: what an update would fetch, from the same release.
        self.assertTrue(all(base in call for call in calls), calls)

    def test_published_check_downloads_without_retries(self):
        # curl --retry writes a second attempt into the pipe after what the first one already
        # wrote, and the README's command has no retries either.
        self.published()
        piped = [call for call in self.tree.calls("curl ") if " -o " not in call]
        self.assertEqual(len(piped), 2, piped)
        for call in piped:
            self.assertNotIn("--retry", call)

    # --- what an update rests on, checked with the release itself ---

    def serve_release(self, version="0.1.0", sums=None):
        """The release's archive, its provenance and the checksums, as the public address serves them."""
        name = "ZoneCloak-%s-x27.zip" % version
        served = os.path.join(self.tree.state, "served")
        with open(os.path.join(served, name), "wb") as handle:
            handle.write(b"the released archive\n")
        with open(os.path.join(served, name), "rb") as handle:
            digest = hashlib.sha256(handle.read()).hexdigest()
        write(os.path.join(served, name + ".sigstore.json"), json.dumps(bundle_about(digest)))
        with open(os.path.join(served, name + ".sigstore.json"), "rb") as handle:
            bundle_digest = hashlib.sha256(handle.read()).hexdigest()
        write(os.path.join(served, "SHA256SUMS"), sums if sums is not None else
              "%s  %s\n%s  %s.sigstore.json\n%s  install.sh\n" % (digest, name, bundle_digest, name, "0" * 64))
        return name, digest

    def installed_cli(self, verify_exit=0, manifest=None):
        """The installed app's command line, as far as the published check asks it."""
        path = os.path.join(self.tree.base, "installed", "zonecloak")
        write(path, """#!/bin/bash
printf 'zonecloak %%s\\n' "$*" >>"$STUB_STATE/calls.log"
case "$1" in
  version) echo 0.1.0 ;;
  verify-update) exit %d ;;
  release-manifest) cat "$STUB_STATE/manifest.json" ;;
esac
""" % verify_exit, 0o755)
        if manifest is not None:
            write(os.path.join(self.tree.state, "manifest.json"), manifest)
        return path

    def manifest_for(self, name, digest, version="0.1.0"):
        size = os.path.getsize(os.path.join(self.tree.state, "served", name))
        return json.dumps({"schema": 1, "version": version, "zip": name, "sha256": digest, "size": size, "minimumSystem": "15.0"})

    FETCH = "the released archive and its provenance, from the public address"
    PROOF = "the installed app proves the archive's provenance by itself"
    ENTRY = "the update channel's entry for v0.1.0"

    def test_installed_app_is_asked_to_prove_the_released_archive(self):
        name, digest = self.serve_release()
        cli = self.installed_cli(manifest=self.manifest_for(name, digest))
        done, steps = self.published(ZC_PUBLISHED_CLI=cli, GH_TOKEN="secret", GITHUB_TOKEN="secret")
        self.assertEqual((steps[self.FETCH], steps[self.PROOF], steps[self.ENTRY]), ("pass", "pass", "pass"), done.stderr)
        self.assertIn("zonecloak verify-update dist/channel/%s dist/channel/%s.sigstore.json" % (name, name), self.tree.calls("zonecloak "))
        self.assertIn("zonecloak release-manifest dist/channel/%s" % name, self.tree.calls("zonecloak "))
        # The archive is proven while the app is still installed: before the uninstaller runs.
        calls = self.tree.calls()
        self.assertLess(calls.index("zonecloak release-manifest dist/channel/%s" % name),
                        [i for i, call in enumerate(calls) if call.endswith("/uninstall.sh")][0])

    def test_channel_entry_is_not_left_by_a_check_that_failed(self):
        # The rest of the check cannot pass here (nothing is installed): the entry must be gone,
        # so that the step after it has nothing to publish.
        name, digest = self.serve_release()
        done, steps = self.published(ZC_PUBLISHED_CLI=self.installed_cli(manifest=self.manifest_for(name, digest)))
        self.assertEqual(steps[self.ENTRY], "pass")
        self.assertEqual(done.returncode, 1)
        self.assertFalse(os.path.exists(os.path.join(self.tree.root, "dist", "channel", "stable.json")))
        channel = self.tree.run("ci/run.sh", "channel")
        self.assertEqual(channel.returncode, 1)

    def test_archive_that_the_installed_app_cannot_prove_fails_the_check(self):
        name, digest = self.serve_release()
        done, steps = self.published(ZC_PUBLISHED_CLI=self.installed_cli(verify_exit=1, manifest=self.manifest_for(name, digest)))
        self.assertEqual(steps[self.PROOF], "fail")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(self.tree.verdicts(), {"published": "FAIL"})

    def test_archive_or_provenance_that_differs_from_the_checksums_fails_the_check(self):
        name, digest = self.serve_release()
        for changed in (name, name + ".sigstore.json"):
            with self.subTest(changed=changed):
                served = os.path.join(self.tree.state, "served", changed)
                with open(served, "rb") as handle:
                    kept = handle.read()
                with open(served, "ab") as handle:
                    handle.write(b" ")
                done, steps = self.published(ZC_PUBLISHED_CLI=self.installed_cli(manifest=self.manifest_for(name, digest)))
                self.assertEqual(steps[self.FETCH], "fail")
                with open(served, "wb") as handle:
                    handle.write(kept)
                shutil.rmtree(self.tree.results)

    def test_checksums_that_name_no_archive_of_this_version_fail_the_check(self):
        for sums in ("", "%s  ZoneCloak-0.0.9-x27.zip\n" % ("0" * 64), "%s  ../ZoneCloak-0.1.0-x27.zip\n" % ("0" * 64),
                     "%s  ZoneCloak-0.1.0-x27.zip.sigstore.json\n" % ("0" * 64)):
            with self.subTest(sums=sums):
                self.serve_release(sums=sums)
                done, steps = self.published(ZC_PUBLISHED_CLI=self.installed_cli())
                self.assertEqual(steps[self.FETCH], "fail")
                shutil.rmtree(self.tree.results)

    def test_channel_entry_must_be_about_this_archive(self):
        name, digest = self.serve_release()
        good = json.loads(self.manifest_for(name, digest))
        wrong = {
            "another version": dict(good, version="0.1.1"),
            "another digest": dict(good, sha256="0" * 64),
            "another name": dict(good, zip="ZoneCloak-0.1.0-other.zip"),
            "another size": dict(good, size=good["size"] + 1000),          # the right digits inside a larger number
            "the size as text": dict(good, size=str(good["size"])),
            "a list, not an entry": [good],
            "larger than is read": dict(good, padding="x" * 17000),
        }
        for case, entry in wrong.items():
            with self.subTest(case=case):
                done, steps = self.published(ZC_PUBLISHED_CLI=self.installed_cli(manifest=json.dumps(entry)))
                self.assertEqual(steps[self.ENTRY], "fail", case)
                shutil.rmtree(self.tree.results)
        done, steps = self.published(ZC_PUBLISHED_CLI=self.installed_cli(manifest="not json"))
        self.assertEqual(steps[self.ENTRY], "fail")

    def test_download_that_arrives_with_its_first_part_twice_runs_nothing(self):
        # What a retried download would hand the shell. The scripts are one function called on
        # the last line, so nothing of such a stream may run.
        installer = read(os.path.join(ROOT, "scripts", "install.sh.in"))
        for cut in (500, 3000, 9000, 20000, len(installer) - 10):
            with self.subTest(cut=cut):
                write(os.path.join(self.tree.state, "served", "install.sh"),
                      installer[:cut] + installer + "\necho RAN-SOMETHING\n")
                done = self.tree.run("bash", "-c", 'curl -fsSL "$1/install.sh" | /bin/bash', "bash", "https://example.invalid")
                self.assertNotIn("RAN-SOMETHING", done.stdout)


# ---------------------------------------------------------------------------------------------
# the results branch
# ---------------------------------------------------------------------------------------------

class ReportTests(TreeTestCase):
    def test_results_are_published_without_a_token_in_the_tree_or_the_output(self):
        remote = os.path.join(self.tree.base, "remote.git")
        subprocess.run(["git", "init", "-q", "--bare", remote], check=True)
        os.makedirs(os.path.join(self.tree.results, "logs"))
        write(os.path.join(self.tree.results, "logs", "x.txt"), "a line\n")
        done = self.tree.run("bash", "ci/report.sh", ZC_RESULTS_REMOTE=remote, ZC_JOB="test-mac27", GH_TOKEN="sekrit-token-value")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertNotIn("sekrit", done.stdout + done.stderr)
        listing = subprocess.run(["git", "--git-dir", remote, "ls-tree", "-r", "--name-only", "ci-results"],
                                 capture_output=True, text=True, check=True).stdout.split("\n")
        sha = self.tree.env["GITHUB_SHA"]
        self.assertIn("%s/test-mac27/result.json" % sha, listing)
        self.assertIn("%s/test-mac27/logs/x.txt" % sha, listing)
        self.assertIn("INDEX", listing)
        grep = subprocess.run(["git", "--git-dir", remote, "grep", "-c", "sekrit", "ci-results"], capture_output=True, text=True)
        self.assertEqual(grep.stdout, "")

    def test_pictures_of_the_window_are_kept_for_the_newest_commits_only(self):
        remote = os.path.join(self.tree.base, "remote.git")
        subprocess.run(["git", "init", "-q", "--bare", remote], check=True)
        for number in range(4):
            shutil.rmtree(self.tree.results, ignore_errors=True)
            write(os.path.join(self.tree.results, "logs", "x.txt"), "a line\n")
            write(os.path.join(self.tree.results, "shots", "win", "open-frame.png"), "png\n")
            write(os.path.join(self.tree.results, "shots", "screen.png"), "png\n")
            done = self.tree.run("bash", "ci/report.sh", ZC_JOB="test-mac27", ZC_RESULTS_REMOTE=remote,
                                 ZC_KEEP_PICTURES="2", GITHUB_SHA="%040d" % number)
            self.assertEqual(done.returncode, 0, done.stderr)
        listing = subprocess.run(["git", "--git-dir", remote, "ls-tree", "-r", "--name-only", "ci-results"],
                                 capture_output=True, text=True).stdout.split()
        with_pictures = sorted(name.split("/")[0] for name in listing if name.endswith("shots/win/open-frame.png"))
        self.assertEqual(with_pictures, ["%040d" % 2, "%040d" % 3])
        # Everything else of the older commits is still there.
        self.assertIn("%040d/test-mac27/shots/screen.png" % 0, listing)
        self.assertIn("%040d/test-mac27/logs/x.txt" % 0, listing)

    def test_results_that_cannot_be_pushed_do_not_keep_a_release_from_being_checked(self):
        # In the release job the results are published after the release was created. If that
        # fails the job fails, but the job that installs the release from its public address goes
        # by whether the release was created.
        write(os.path.join(self.tree.bin, "sleep"), "#!/bin/bash\nexit 0\n", 0o755)      # no waiting between the six attempts
        os.makedirs(os.path.join(self.tree.results, "logs"))
        done = self.tree.run("bash", "ci/report.sh", ZC_RESULTS_REMOTE=os.path.join(self.tree.base, "no-such-remote.git"),
                             ZC_JOB="release")
        self.assertEqual(done.returncode, 1)
        self.assertIn("results could not be published after 6 attempts", done.stderr)
        workflow = read(os.path.join(ROOT, ".github", "workflows", "ci.yml"))
        published = workflow[workflow.index("\n  published:"):]
        self.assertIn("needs.plan.outputs.publish == 'release' && needs.release.outputs.created == 'true'", published)
        self.assertNotIn("needs.release.result", published)
        release_job = workflow[workflow.index("\n  release:"):workflow.index("\n  published:")]
        self.assertIn("created: ${{ steps.release.outputs.created }}", release_job)
        self.assertLess(release_job.index("- id: release"), release_job.index("run: ci/run.sh release\n"))

    def test_attestation_is_made_for_a_real_release_only(self):
        # Every attestation is a permanent entry in a public log: none for the throw-away probe.
        workflow = read(os.path.join(ROOT, ".github", "workflows", "ci.yml"))
        release_job = workflow[workflow.index("\n  release:"):workflow.index("\n  published:")]
        attest = release_job[:release_job.index("uses: actions/attest@")]
        self.assertTrue(attest.rstrip().endswith("- if: ${{ needs.plan.outputs.publish == 'release' }}\n        id: attest"), attest[-200:])
        # ... and what it leaves is handed to the step that creates the release.
        self.assertIn("ZC_PROVENANCE: ${{ steps.attest.outputs.bundle-path }}\n        run: ci/run.sh release\n", release_job)


# ---------------------------------------------------------------------------------------------
# the workflow: who may sign, whose code runs
# ---------------------------------------------------------------------------------------------

class WorkflowTests(unittest.TestCase):
    def setUp(self):
        self.workflow = read(os.path.join(ROOT, ".github", "workflows", "ci.yml"))
        self.jobs = {}
        body = self.workflow[self.workflow.index("\njobs:\n") + len("\njobs:\n"):]
        starts = [(match.start(), match.group(1)) for match in re.finditer(r"^  ([a-z]+):\n", body, re.M)]
        for index, (start, name) in enumerate(starts):
            end = starts[index + 1][0] if index + 1 < len(starts) else len(body)
            self.jobs[name] = body[start:end]

    def test_every_action_is_pinned_to_a_commit(self):
        # A tag can be moved to other code; a commit cannot. The tag stays next to it, for people.
        uses = re.findall(r"^\s*(?:- )?uses: (.+)$", self.workflow, re.M)
        self.assertGreaterEqual(len(uses), 5)
        for use in uses:
            self.assertRegex(use, r"^actions/[a-z-]+@[0-9a-f]{40} # v[0-9]+$")

    def test_only_the_release_job_can_ask_for_the_workflows_identity(self):
        # The provenance an installed copy trusts is "signed by this workflow on main": a job that
        # runs tests, or a downloaded installer, must not be able to get that signature.
        top = self.workflow[:self.workflow.index("\njobs:\n")]
        self.assertIn("\npermissions:\n  contents: write\n", top)
        self.assertNotIn("id-token", top)
        self.assertNotIn("attestations", top)
        self.assertEqual(sorted(self.jobs), ["build", "linux", "plan", "published", "release", "test"])
        for name, job in self.jobs.items():
            if name == "release":
                self.assertIn("    permissions:\n      contents: write", job)
                self.assertIn("      id-token: write", job)
                self.assertIn("      attestations: write\n", job)
            else:
                self.assertNotIn("permissions:", job, name)
                self.assertNotIn("id-token", job, name)

    def test_the_release_job_runs_nothing_but_the_repositorys_own_scripts(self):
        # The job that can sign: no build, no test, nothing downloaded is run in it.
        runs = re.findall(r"^\s*(?:- )?run: (.+)$", self.jobs["release"], re.M)
        self.assertEqual(runs, ["ci/run.sh release-prepare", "ci/run.sh release", "ci/report.sh"])
        self.assertNotIn("run: |", self.jobs["release"])

    def test_channel_is_written_after_the_published_check_and_only_that_step_has_the_token(self):
        job = self.jobs["published"]
        check, channel = job.index("- run: ci/run.sh published\n"), job.index("run: ci/run.sh channel\n")
        self.assertLess(check, channel)
        # The step that runs the released installer has no credential.
        self.assertNotIn("GH_TOKEN", job[:check])
        between = job[check:channel]
        self.assertEqual(between.count("GH_TOKEN"), 1)
        # No "if: always()" on it: a check that failed publishes nothing.
        self.assertNotIn("if:", between)

    def test_the_channels_branch_starts_no_run(self):
        head = self.workflow[:self.workflow.index("\njobs:\n")]
        self.assertIn("    branches-ignore:\n      - ci-results\n      - updates\n", head)


# ---------------------------------------------------------------------------------------------
# channel: how installed copies hear of a release
# ---------------------------------------------------------------------------------------------

class ChannelTests(TreeTestCase):
    def setUp(self):
        super().setUp()
        self.remote = os.path.join(self.tree.base, "channel.git")
        subprocess.run(["git", "init", "-q", "--bare", self.remote], check=True)
        write(os.path.join(self.tree.bin, "sleep"), "#!/bin/bash\nexit 0\n", 0o755)

    def entry(self, version):
        return json.dumps({"schema": 1, "version": version, "zip": "ZoneCloak-%s-x27.zip" % version,
                           "sha256": "ab" * 32, "size": 1234}) + "\n"

    def channel(self, version, served=True, **changes):
        self.tree.set_version(version)
        text = self.entry(version)
        write(os.path.join(self.tree.root, "dist", "channel", "stable.json"), text)
        if served is True:
            write(os.path.join(self.tree.state, "served", "stable.json"), text)
        elif served:
            write(os.path.join(self.tree.state, "served", "stable.json"), served)
        return self.tree.run("ci/run.sh", "channel", ZC_CHANNEL_REMOTE=self.remote, **changes)

    def on_the_branch(self):
        shown = subprocess.run(["git", "--git-dir", self.remote, "show", "updates:stable.json"], capture_output=True, text=True)
        return shown.stdout if shown.returncode == 0 else None

    def commits(self):
        log = subprocess.run(["git", "--git-dir", self.remote, "log", "--format=%s", "updates"], capture_output=True, text=True)
        return log.stdout.split("\n")[:-1]

    def test_first_release_starts_the_branch_with_one_file(self):
        done = self.channel("0.4.0")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.on_the_branch(), self.entry("0.4.0"))
        listing = subprocess.run(["git", "--git-dir", self.remote, "ls-tree", "-r", "--name-only", "updates"],
                                 capture_output=True, text=True).stdout.split()
        self.assertEqual(listing, ["stable.json"])
        self.assertEqual(self.tree.verdicts(), {"channel": "PASS"})

    def test_a_later_release_takes_its_place(self):
        self.assertEqual(self.channel("0.4.0").returncode, 0)
        self.assertEqual(self.channel("0.4.1").returncode, 0)
        self.assertEqual(self.channel("0.10.0").returncode, 0)          # by numbers, not as text
        self.assertEqual(self.on_the_branch(), self.entry("0.10.0"))
        self.assertEqual(self.commits(), ["stable: 0.10.0", "stable: 0.4.1", "stable: 0.4.0"])

    def test_the_channel_never_moves_back(self):
        self.assertEqual(self.channel("0.10.0").returncode, 0)
        done = self.channel("0.9.9", served=False)
        self.assertEqual(done.returncode, 1)
        self.assertEqual(self.on_the_branch(), self.entry("0.10.0"))
        log = read(os.path.join(self.tree.results, "logs", "installed-copies-hear-of-v0.9.9.txt"))
        self.assertIn("does not move back", log)
        # Said once: it is not something to try again.
        self.assertEqual(log.count("does not move back"), 1)

    def test_a_version_that_is_not_a_release_is_never_announced(self):
        for version in ("0.4.1-dev", "0.4", "v0.4.0", "0.4.0.1"):
            with self.subTest(version=version):
                self.assertEqual(self.channel(version, served=False).returncode, 1)
                self.assertIsNone(self.on_the_branch())

    def test_running_the_step_again_changes_nothing(self):
        self.assertEqual(self.channel("0.4.0").returncode, 0)
        self.assertEqual(self.channel("0.4.0").returncode, 0)
        self.assertEqual(self.commits(), ["stable: 0.4.0"])

    def test_nothing_is_announced_without_the_entry_the_published_check_left(self):
        self.tree.set_version("0.4.0")
        done = self.tree.run("ci/run.sh", "channel", ZC_CHANNEL_REMOTE=self.remote)
        self.assertEqual(done.returncode, 1)
        self.assertIsNone(self.on_the_branch())
        write(os.path.join(self.tree.root, "dist", "channel", "stable.json"), "")
        self.assertEqual(self.tree.run("ci/run.sh", "channel", ZC_CHANNEL_REMOTE=self.remote).returncode, 1)
        self.assertIsNone(self.on_the_branch())

    def test_a_channel_that_does_not_read_back_fails_the_job(self):
        # Written, but what an installed copy would read is something else (or nothing).
        for served in (False, self.entry("0.3.9"), self.entry("0.4.0").replace("ab", "cd")):
            with self.subTest(served=served):
                shutil.rmtree(os.path.join(self.tree.state, "served"))
                os.makedirs(os.path.join(self.tree.state, "served"))
                done = self.channel("0.4.0", served=served)
                self.assertEqual(done.returncode, 1)
                self.assertEqual(self.tree.verdicts(), {"channel": "FAIL"})
                shutil.rmtree(self.tree.results)

    def test_the_channel_is_read_back_without_the_token(self):
        self.assertEqual(self.channel("0.4.0", GH_TOKEN="secret-token", GITHUB_TOKEN="secret-token").returncode, 0)
        calls = self.tree.calls("curl ")
        self.assertTrue(calls and calls[-1].endswith(" https://raw.githubusercontent.com/example/zonecloak/updates/stable.json"), calls)

    def test_a_remote_over_https_needs_the_token_and_never_shows_it(self):
        self.tree.set_version("0.4.0")
        write(os.path.join(self.tree.root, "dist", "channel", "stable.json"), self.entry("0.4.0"))
        done = self.tree.run("ci/run.sh", "channel")
        self.assertEqual(done.returncode, 1)
        self.assertIn("no GH_TOKEN", read(os.path.join(self.tree.results, "logs", "installed-copies-hear-of-v0.4.0.txt")))
        text = read(os.path.join(ROOT, "ci", "run.sh"))
        push = text[text.index("channel_push() {"):text.index("# channel_read_back VERSION")]
        self.assertIn("http.extraheader=AUTHORIZATION: basic", push)
        self.assertNotIn("@github.com", push)
        self.assertNotIn("set -x", push)


# ---------------------------------------------------------------------------------------------
# smoke: what the step "self-check with session and browsers" goes by
# ---------------------------------------------------------------------------------------------

# A fake app. With FAKE_BROWSERS=unverified its self-check verified no browser at all, and says
# so the way the real report does (Sources/ZCCore/DoctorModel.swift: a report passes when the
# launch check passed and nothing failed; INCONCLUSIVE and SKIPPED do not count against it, so
# the command exits 0).
FAKE_APP_CLI = r"""#!/bin/bash
printf 'zonecloak %s\n' "$*" >>"$STUB_STATE/calls.log"
case "$*" in
  version) echo 0.1.0 ;;
  status) mkdir -p "$ZC_HOME/canary" "$ZC_HOME/logs"; : >"$STUB_STATE/app-running"; echo enabled ;;
  "status --json") echo '{}' ;;
  "zone "*)
    # 0.3 refuses it; with FAKE_ZONE_WORKS an app that still takes it.
    [ -n "${FAKE_ZONE_WORKS:-}" ] && { echo ok; exit 0; }
    echo "Since 0.3, ZoneCloak sets your Mac's time zone from your VPN location instead of giving each app its own, so this command was removed. Use the window instead: zonecloak show"
    exit 4 ;;
  "debug show-menu"*) ;;
  "environment --json")
    # With FAKE_ENVIRONMENT=names the report gives a zone away; with =vpn it finds a tunnel.
    vpn=problem; [ "${FAKE_ENVIRONMENT:-}" = vpn ] && vpn=good
    text="VPN: traffic to the internet goes through Wi-Fi or Ethernet."
    [ "${FAKE_ENVIRONMENT:-}" = names ] && text="VPN: Asia/Tokyo via 192.168.1.1"
    printf '{"items": ['
    printf '{"id": "vpn", "verdict": "%s", "text": "%s"}' "$vpn" "$text"
    for item in ipv6 ipv6Address dns zone city location automaticZone computerName sip; do
      verdict=info
      case "$item" in dns|city) verdict=problem ;; esac
      [ "${FAKE_ENVIRONMENT:-}" = city-missed ] && [ "$item" = city ] && verdict=info
      printf ', {"id": "%s", "verdict": "%s", "text": "fine"}' "$item" "$verdict"
    done
    # 0.4.4: what a runner reads of where it is, and the Find My advice last; 0.4.5 and 0.4.6
    # add theirs before it (0.4.6's Bonjour advice is always there).
    for item in wifiCountry deviceRegion routerMAC dhcp routerPublic raDNS names userRoots bonjour findMy; do
      text=fine
      [ "${FAKE_ENVIRONMENT:-}" = region-value ] && [ "$item" = deviceRegion ] && text="Sales region: LL/A"
      printf ', {"id": "%s", "verdict": "info", "text": "%s"}' "$item" "$text"
    done
    printf '], "os": "27.0.1 (24A1)", "version": "0.1.0"}\n' ;;
  environment)
    echo "ZoneCloak 0.1.0 leak test · macOS 27.0.1 (24A1)"
    echo "[Problem] VPN: traffic to the internet goes through Wi-Fi or Ethernet." ;;
  "probe-listening 18080 18081 18082")
    # With FAKE_LISTENING=mine-only the listener root started is not found.
    echo "18080 listening (socket-list)"
    if [ "${FAKE_LISTENING:-}" = mine-only ]; then echo "18081 closed (socket-list)"; else echo "18081 listening (socket-list)"; fi
    echo "18082 closed (socket-list)" ;;
  quit) rm -f "$STUB_STATE/app-running"; echo quitting ;;
  *) echo "usage: zonecloak <command>" >&2; exit 2 ;;
esac
"""

# netstat as a Mac prints it (only recorded by the smoke test).
SMOKE_NETSTAT = r"""#!/bin/bash
echo "Active Internet connections (including servers)"
echo "Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)"
echo "tcp4       0      0  127.0.0.1.18080        *.*                    LISTEN"
"""

# sudo -n CMD...: runs it as the same user.
SMOKE_SUDO = r"""#!/bin/bash
[ "$1" = -n ] && shift
exec "$@"
"""

SMOKE_OPEN = r"""#!/usr/bin/env python3
# open -n -g APP [--env K=V]... --args hello --out FILE: writes what the real "hello" reports.
import json, sys
args = sys.argv[1:]
env = dict(a.split("=", 1) for i, a in enumerate(args) if i and args[i - 1] == "--env")
out = args[args.index("--out") + 1]
zone = env.get("TZ")
json.dump({"version": "0.1.0", "os": "27.0.1", "environment": env, "foundationZone": zone or "GMT",
           "foundationOffsetSeconds": 32400 if zone else 0, "libc": {"gmtoffSeconds": 32400 if zone else 0},
           "parentPid": 1}, open(out, "w"))
"""

SMOKE_PGREP = r"""#!/bin/bash
case "$1" in
  -f) [ -f "$STUB_STATE/app-running" ] && exit 0 ;;
esac
exit 1
"""


class SmokeTests(TreeTestCase):
    def smoke(self, **changes):
        app = os.path.join(self.tree.base, "ZoneCloak.app")
        write(os.path.join(app, "Contents", "MacOS", "zonecloak"), FAKE_APP_CLI, 0o755)
        write(os.path.join(self.tree.bin, "open"), SMOKE_OPEN, 0o755)
        write(os.path.join(self.tree.bin, "pgrep"), SMOKE_PGREP, 0o755)
        write(os.path.join(self.tree.bin, "netstat"), SMOKE_NETSTAT, 0o755)
        write(os.path.join(self.tree.bin, "sudo"), SMOKE_SUDO, 0o755)
        done = self.tree.run("bash", "ci/smoke.sh", ZC_APP=app, **changes)
        return done, {step["name"]: step["status"] for step in self.tree.steps()}

    def test_an_app_that_behaves_passes(self):
        done, steps = self.smoke()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(set(steps.values()), {"pass"}, steps)
        self.assertIn("0.2's commands are refused and point to the window (local)", steps)
        self.assertNotIn("zonecloak doctor", read(os.path.join(self.tree.state, "calls.log")), "0.3 has no self-check without its helper")

    def test_an_app_that_still_takes_a_zone_fails_the_run(self):
        done, steps = self.smoke(FAKE_ZONE_WORKS="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["0.2's commands are refused and point to the window (local)"], "fail")

    def test_an_environment_report_that_names_a_zone_or_an_address_fails_the_run(self):
        done, steps = self.smoke(FAKE_ENVIRONMENT="names")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["environment check as JSON (local)"], "pass")
        self.assertEqual(steps["the environment check judged this runner and named nothing (local)"], "fail")
        log = read(os.path.join(self.tree.results, "logs", "the-environment-check-judged-this-runner-and-named-nothing-local.txt"))
        self.assertIn("the report names Asia/Tokyo", log)

    def test_an_environment_report_that_gives_the_region_code_away_fails_the_run(self):
        done, steps = self.smoke(FAKE_ENVIRONMENT="region-value")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["the environment check judged this runner and named nothing (local)"], "fail")

    def test_an_environment_check_that_misses_the_stored_city_fails_the_run(self):
        done, steps = self.smoke(FAKE_ENVIRONMENT="city-missed")
        self.assertEqual(done.returncode, 1)
        log = read(os.path.join(self.tree.results, "logs", "the-environment-check-judged-this-runner-and-named-nothing-local.txt"))
        self.assertIn("the stored city of the image was not found", log)

    def test_an_environment_check_that_finds_a_vpn_on_a_runner_fails_the_run(self):
        done, steps = self.smoke(FAKE_ENVIRONMENT="vpn")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["the environment check judged this runner and named nothing (local)"], "fail")

    def test_a_listener_of_root_that_is_not_found_fails_the_run(self):
        done, steps = self.smoke(FAKE_LISTENING="mine-only")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["a proxy port on this Mac is found listening, root's too, and a closed one closed (local)"], "fail")


# ---------------------------------------------------------------------------------------------
# the window: what ci/ui.sh takes for a window that works
# ---------------------------------------------------------------------------------------------

# The app and its command line, as far as ci/ui.sh asks: one "process", a window that is open or
# not, a page, and a question that may be open in front of it.
FAKE_UI_APP = r"""#!/bin/bash
state="$STUB_STATE/ui"; mkdir -p "$state"
if [ ! -f "$state/running" ]; then
  : >"$state/running"; rm -f "$state/open" "$state/question"
  mkdir -p "$ZC_HOME/logs"; echo "window at start: no (started to answer a command)" >>"$ZC_HOME/logs/app.log"
fi
page() { cat "$state/page" 2>/dev/null || echo overview; }
facts() {
  local visible=false policy=accessory pictures='{}'
  [ -f "$state/open" ] && { visible=true; policy=regular; }
  [ -n "${FAKE_UI_INVISIBLE:-}" ] && visible=false
  [ -n "${FAKE_UI_KEEPS_DOCK:-}" ] && policy=regular
  if [ "$visible" = true ] && [ -z "${FAKE_UI_NO_PICTURE:-}" ]; then
    mkdir -p "$ZC_HOME/debug"
    echo png >"$ZC_HOME/debug/shot-content.png"; echo png >"$ZC_HOME/debug/shot-frame.png"
    pictures="{\"content\": \"$ZC_HOME/debug/shot-content.png\", \"frame\": \"$ZC_HOME/debug/shot-frame.png\"}"
  fi
  printf '{"visible": %s, "policy": "%s", "page": "%s", "window": 12, "active": true, "frontmost": "x", "dark": %s, "pictures": %s}\n' \
    "$visible" "$policy" "$(page)" "$1" "$pictures"
}
# What Apps, Time Zone and Settings say of a copy that was never installed, as ci/ui.sh runs it;
# before 0.3.1 they waited for a helper that does not exist (kept behind a switch for the tests).
not_installed() {
  if [ -n "${FAKE_UI_WAITS_FOR_HELPER:-}" ]; then
    echo "! The system helper has not answered yet: $1"
  else
    echo "! This copy of ZoneCloak is not installed, so it has no system helper: the helper keeps the protected list, sets the time zone and switches the protection. The Overview says how to install it."
    echo "  [Open the Overview]"
  fi
}
case "$1 ${2:-}" in
  "probe-routes "*)
    # What the routing-socket lookup and route -n get said, one line per destination.
    echo '{"destination": "default", "lookup": "en0", "meaning": "en0", "route": "en0", "agree": true}'
    [ -n "${FAKE_ROUTES_MISSING:-}" ] || echo '{"destination": "default6", "lookup": "none", "meaning": "none", "route": "none", "agree": true}'
    if [ -n "${FAKE_ROUTES_DISAGREE:-}" ]; then
      echo '{"destination": "192.168.64.1", "lookup": "utun4", "meaning": "utun4", "route": "en0", "agree": false}'
    elif [ -n "${FAKE_ROUTES_UNPARSED:-}" ]; then
      echo '{"destination": "192.168.64.1", "lookup": "en0", "meaning": "en0", "route": null, "agree": null, "routeOutput": "route: odd"}'
    else
      echo '{"destination": "192.168.64.1", "lookup": "en0", "meaning": "en0", "route": "en0", "agree": true}'
    fi
    echo '{"destination": "1.1.1.1", "lookup": "en0", "meaning": "en0", "route": "en0", "agree": true, "connected": "en0"}'
    echo '{"destination": "2606:4700:4700::1111", "lookup": "none", "meaning": "none", "route": "none", "agree": true, "connected": "none"}'
    exit 0 ;;
  "debug about")
    # The About window (0.4.2): its own window, in the language and appearance asked for.
    shift 2; dark=false; close=""; lang=en
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --lang) [ -n "${FAKE_ABOUT_ONE_LANGUAGE:-}" ] || lang="$2"; shift ;;
        --dark) dark=true ;;
        --close) close=1 ;;
      esac
      shift
    done
    visible=true; pictures='{}'
    [ -n "$close" ] && visible=false
    title="About ZoneCloak"; [ "$lang" = zh ] && title="关于 ZoneCloak"
    resizable=false; [ -n "${FAKE_ABOUT_RESIZABLE:-}" ] && resizable=true
    license=true; [ -n "${FAKE_ABOUT_NO_LICENSE:-}" ] && license=false
    if [ "$visible" = true ] && [ -z "${FAKE_ABOUT_NO_PICTURE:-}" ]; then
      mkdir -p "$ZC_HOME/debug"; echo png >"$ZC_HOME/debug/about-frame.png"
      pictures="{\"frame\": \"$ZC_HOME/debug/about-frame.png\"}"
    fi
    printf '{"about": true, "visible": %s, "title": "%s", "dark": %s, "resizable": %s, "license": %s, "window": 14, "pictures": %s}\n' \
      "$visible" "$title" "$dark" "$resizable" "$license" "$pictures"
    exit 0 ;;
  "quit "*) rm -f "$state/running" "$state/open" "$state/question"; exit 0 ;;
  "status "*) echo "enabled"; exit 0 ;;
  "show "*) : >"$state/open"; echo "${2:-overview}" >"$state/page"; exit 0 ;;
  "debug window")
    shift 2; dark=false; close=""; rm -f "$state/question"
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --page) [ -n "${FAKE_UI_ONE_PAGE:-}" ] || echo "$2" >"$state/page"; shift ;;
        --sample) [ "$2" = confirm ] && : >"$state/question"; shift ;;
        --lang) [ -n "${FAKE_UI_ONE_LANGUAGE:-}" ] || echo "$2" >"$state/lang"; shift ;;
        --dark) dark=true ;;
        --close) close=1 ;;
      esac
      shift
    done
    if [ -n "$close" ]; then rm -f "$state/open"; else : >"$state/open"; fi
    facts "$dark"; exit 0 ;;
  "debug press")
    [ -f "$state/open" ] || { echo "the window is not open" >&2; exit 1; }
    if [ -f "$state/question" ] && [ -z "${FAKE_UI_QUESTION_LEAKS:-}" ]; then
      case "$3" in
        confirm.ok)
          rm -f "$state/question"
          # A confirmed quit ends the app.
          [ -f "$state/quitting" ] && rm -f "$state/quitting" "$state/running" "$state/open"
          echo pressed; exit 0 ;;
        confirm.*) rm -f "$state/question" "$state/quitting"; echo pressed; exit 0 ;;
        *) echo "no control '$3' in the window" >&2; exit 1 ;;
      esac
    fi
    case "$3" in
      # Coming to the Privacy Check runs its leak test by itself, as the app does (0.4.0).
      nav.check) echo check >"$state/page"; : >"$state/environment"; echo pressed; exit 0 ;;
      nav.*) echo "${3#nav.}" >"$state/page"; echo pressed; exit 0 ;;
      confirm.*) rm -f "$state/question"; echo pressed; exit 0 ;;
      # What needs the system helper, which is not installed where ci/ui.sh runs.
      apps.other|settings.enabled)
        [ -n "${FAKE_UI_WORKS_WITHOUT_HELPER:-}" ] && { echo pressed; exit 0; }
        echo "control '$3' is disabled" >&2; exit 1 ;;
      check.env.run) : >"$state/environment"; echo pressed; exit 0 ;;
      check.env.copy) : >"$state/copied"; echo pressed; exit 0 ;;
      message.dismiss) rm -f "$state/copied"; echo pressed; exit 0 ;;
      settings.quit) : >"$state/question"; : >"$state/quitting"; echo pressed; exit 0 ;;
      *) echo "no control '$3' in the window" >&2; exit 1 ;;
    esac ;;
  "debug dump")
    case " $* " in *" --sample confirm "*) echo "? Restart Google Chrome?"; exit 0 ;; esac
    echo "Overview | Apps | Time Zone | Privacy Check | Settings"
    case "$(page)-$(cat "$state/lang" 2>/dev/null || echo en)" in
      overview-en) echo "# Overview"; echo
                   echo "~ problem: ZoneCloak Is Not Installed"
                   # A release shows the command that installs it; any other build has none to show.
                   version="$(tr -d '[:space:]' <VERSION 2>/dev/null)"
                   case "$version" in
                     *-*|'') echo "  This copy can't change your time zone or pause apps. Install a release from the releases page."
                             echo; echo "## Finish Installing ZoneCloak"
                             echo "This build has no install command. Run the install.sh published with it, or install a release."
                             [ -n "${FAKE_UI_POINTS_AT_NO_COMMAND:-}" ] && echo "  (i) Copy the install command and run it in Terminal (without sudo)."
                             echo "[View Releases]" ;;
                     *) echo "  This copy can't change your time zone or pause apps. Run the install command in Terminal."
                        echo; echo "## Finish Installing ZoneCloak"
                        echo "Paste it into Terminal without sudo. The installer asks for your password once."
                        echo "| curl -fsSL https://github.com/example/zonecloak/releases/download/v$version/install.sh | bash"
                        echo "[Copy] [Open Terminal] [View Releases]" ;;
                   esac ;;
      overview-zh) echo "# 概览" ;;
      apps-en)     echo "# Apps"; not_installed "it keeps the protected list." ;;
      apps-zh)     echo "# App" ;;
      zone-en)     echo "# Time Zone"; not_installed "it sets the time zone." ;;
      zone-zh)     echo "# 时区" ;;
      check-en)    echo "# Privacy Check"
                   if [ -f "$state/environment" ]; then
                     echo "[Issue] VPN isn't carrying your traffic"
                     echo "  Traffic to the internet goes through Wi-Fi or Ethernet."
                     echo "[Info] System Integrity Protection is on"
                     echo "1 check passed ›"
                     echo "  [Passed] DNS goes through the VPN"
                   fi
                   [ -f "$state/copied" ] && echo "The report is on the clipboard. It is cleared after 60 seconds, so paste it soon." ;;
      check-zh)    echo "# 隐私检查" ;;
      settings-en) echo "# Settings"; not_installed "protection cannot be switched until it does."
                   if [ -n "${FAKE_UI_SETTINGS_AS_INSTALLED:-}" ]; then
                     echo "(on) Freeze the protected apps while the VPN is not verified —"
                     echo "  On: the system helper freezes the protected apps whenever the VPN exit is not verified."
                     echo "Quitting does not stop the protection: the system starts ZoneCloak again by itself within seconds."
                   fi ;;
      settings-zh) echo "# 设置" ;;
    esac
    [ -f "$state/quitting" ] && echo "? Quit ZoneCloak?"
    exit 0 ;;
esac
exit 0
"""

# The clipboard: what the window copied last.
UI_PBPASTE = """#!/bin/bash
[ -f "$STUB_STATE/ui/copied" ] && echo "ZoneCloak 0.3.0 leak test · macOS 27.0.1"
exit 0
"""

# `open`: a start by hand, or a second one; the window comes unless the test says otherwise.
UI_OPEN = r"""#!/bin/bash
printf 'open %s\n' "$*" >>"$STUB_STATE/calls.log"
state="$STUB_STATE/ui"; mkdir -p "$state"
home=''; plain=1
for word in "$@"; do
  case "$word" in
    ZC_HOME=*) home="${word#ZC_HOME=}" ;;
    -n|--env) plain='' ;;
  esac
done
[ -n "$plain" ] && [ -n "${FAKE_UI_REOPEN_IGNORED:-}" ] && exit 0
: >"$state/running"; : >"$state/open"
if [ -n "$home" ]; then mkdir -p "$home/logs"; echo "window at start: yes (opened by a person)" >>"$home/logs/app.log"; fi
exit 0
"""

# What Info.plist says the icon file is called, and a tool that turns it into a picture.
UI_DEFAULTS = """#!/bin/bash
case "$*" in
  *CFBundleIconFile*) [ -n "${FAKE_ICON_NAME-ZoneCloak}" ] || exit 1; echo "${FAKE_ICON_NAME-ZoneCloak}" ;;
  *CFBundleIconName*) [ -n "${FAKE_ICON_LAYERED_NAME:-}" ] || exit 1; echo "$FAKE_ICON_LAYERED_NAME" ;;
  *com.apple.dock*orientation*) [ -n "${FAKE_DOCK_SIDE:-}" ] || exit 1; echo "$FAKE_DOCK_SIDE" ;;
esac
exit 0
"""

UI_SIPS = """#!/bin/bash
printf 'sips %s\\n' "$*" >>"$STUB_STATE/calls.log"
[ -n "${FAKE_ICON_UNREADABLE:-}" ] && exit 1
case "$1" in
  -g) printf '%s\\n  pixelHeight: 1800\\n  pixelWidth: 2880\\n' "${@: -1}"; exit 0 ;;
esac
while [ "$#" -gt 0 ]; do
  [ "$1" = --out ] && { echo png >"$2"; exit 0; }
  shift
done
exit 0
"""

# A screen capture that leaves a picture where it is asked to.
UI_SCREENCAPTURE = """#!/bin/bash
echo png >"${@: -1}"
"""

UI_PGREP = """#!/bin/bash
[ -f "$STUB_STATE/ui/running" ] && { echo 4242; exit 0; }
exit 1
"""


class WindowChecksTests(TreeTestCase):
    def ui(self, parts=None, **changes):
        """Runs ci/ui.sh against the fake app. `parts` narrows it as ci/plan.json can, for a test
        that is about one part only (every picture of the gallery is a few processes)."""
        if parts is not None:
            plan = self.tree.plan()
            plan["ui"] = parts
            self.tree.set_plan(plan)
        app = os.path.join(self.tree.base, "ZoneCloak.app")
        write(os.path.join(app, "Contents", "MacOS", "zonecloak"), FAKE_UI_APP, 0o755)
        write(os.path.join(app, "Contents", "Resources", "ZoneCloak.icns"), "icns\n")
        write(os.path.join(self.tree.bin, "open"), UI_OPEN, 0o755)
        write(os.path.join(self.tree.bin, "pgrep"), UI_PGREP, 0o755)
        write(os.path.join(self.tree.bin, "defaults"), UI_DEFAULTS, 0o755)
        write(os.path.join(self.tree.bin, "sips"), UI_SIPS, 0o755)
        write(os.path.join(self.tree.bin, "pbpaste"), UI_PBPASTE, 0o755)
        done = self.tree.run("bash", "ci/ui.sh", ZC_APP=app, **changes)
        return done, {step["name"]: step["status"] for step in self.tree.steps()}

    def test_window_that_behaves_passes(self):
        # Without the scenes: they drive a real app through a real fixture, which no stand-in
        # here can be (see the test below for what happens when they cannot run).
        done, steps = self.ui(parts=["shell", "gallery"])
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(set(steps.values()), {"pass"}, steps)
        self.assertIn("ui: every page in both languages (local)", steps)
        self.assertIn("ui: started for a command, it does not (local)", steps)
        # The pictures the app drew are kept where the report leaves them at their size.
        shots = os.listdir(os.path.join(self.tree.results, "shots", "win"))
        self.assertIn("open-local-frame.png", shots)
        self.assertIn("configured-settings-zh-local-frame.png", shots)
        self.assertIn("confirm-en-dark-local-frame.png", shots)
        # One picture per page: the content alone is kept for the first window only.
        self.assertIn("open-local-content.png", shots)
        self.assertEqual([name for name in shots if name.endswith("-content.png")], ["open-local-content.png"])
        self.assertEqual(self.tree.verdicts()["UI-own-picture"], "PASS")

    def test_window_that_is_not_on_the_screen_fails(self):
        done, steps = self.ui(parts=["shell"], FAKE_UI_INVISIBLE="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: the window opens and the app gets a Dock icon (local)"], "fail")

    def test_after_a_window_that_does_not_open_nothing_else_is_waited_for(self):
        # Every later step would wait for an app that does not answer; a job that runs into its
        # limit that way publishes nothing. They are not run, and what is not run has not passed.
        import time
        began = time.time()
        done, steps = self.ui(parts=["shell", "gallery"], FAKE_UI_INVISIBLE="1")
        self.assertLess(time.time() - began, 30)
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: the window opens and the app gets a Dock icon (local)"], "fail")
        for name in ("ui: controls are pressed by name (local)", "ui: every page in both languages (local)"):
            self.assertEqual(steps[name], "fail", name)
        log = read(os.path.join(self.tree.results, "logs", "ui-every-page-in-both-languages-local.txt"))
        self.assertIn("not run: the window does not open", log)
        self.assertTrue(os.path.exists(os.path.join(self.tree.results, "logs", "ui-look-local.txt")),
                        "what the app was doing is written down for whoever reads the results")

    def test_run_that_is_out_of_time_does_not_start_another_step(self):
        done, steps = self.ui(parts=["shell", "gallery"], ZC_UI_BUDGET="0")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: the window opens and the app gets a Dock icon (local)"], "pass", "the first look is always taken")
        self.assertEqual(steps["ui: every page in both languages (local)"], "fail")
        log = read(os.path.join(self.tree.results, "logs", "ui-every-page-in-both-languages-local.txt"))
        self.assertIn("out of time", log)

    def test_dock_icon_that_stays_after_closing_fails(self):
        done, steps = self.ui(parts=["shell"], FAKE_UI_KEEPS_DOCK="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: closing the window leaves the app in the menu bar (local)"], "fail")
        self.assertEqual(steps["ui: the window opens and the app gets a Dock icon (local)"], "pass")

    def test_app_that_ignores_being_opened_again_fails(self):
        done, steps = self.ui(parts=["shell"], FAKE_UI_REOPEN_IGNORED="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: opening the app again shows the window (local)"], "fail")
        self.assertEqual(steps["ui: a second process hands over and leaves (local)"], "pass")

    def test_no_picture_of_the_window_fails(self):
        done, steps = self.ui(parts=["shell"], FAKE_UI_NO_PICTURE="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: a picture of the window can be had (local)"], "fail")
        self.assertEqual(self.tree.verdicts()["UI-own-picture"], "FAIL")

    def test_control_that_can_be_used_behind_an_open_question_fails(self):
        done, steps = self.ui(parts=["gallery"], FAKE_UI_QUESTION_LEAKS="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: every page in both languages (local)"], "fail")

    def test_bundle_without_an_icon_fails(self):
        app = os.path.join(self.tree.base, "ZoneCloak.app")
        write(os.path.join(app, "Contents", "MacOS", "zonecloak"), FAKE_UI_APP, 0o755)
        write(os.path.join(self.tree.bin, "open"), UI_OPEN, 0o755)
        write(os.path.join(self.tree.bin, "pgrep"), UI_PGREP, 0o755)
        write(os.path.join(self.tree.bin, "defaults"), UI_DEFAULTS, 0o755)
        write(os.path.join(self.tree.bin, "sips"), UI_SIPS, 0o755)
        done = self.tree.run("bash", "ci/ui.sh", ZC_APP=app)
        steps = {step["name"]: step["status"] for step in self.tree.steps()}
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: the bundle has its icon (local)"], "fail")

    def icon_facts(self):
        path = os.path.join(self.tree.results, "data", "ui-local-icon.txt")
        return dict(line.split("=", 1) for line in read(path).splitlines())

    def test_the_icon_step_records_whether_the_bundle_has_the_layered_icon(self):
        app = os.path.join(self.tree.base, "ZoneCloak.app")
        write(os.path.join(app, "Contents", "Resources", "Assets.car"), "car\n")
        done, steps = self.ui(parts=["shell"], FAKE_ICON_LAYERED_NAME="ZoneCloak")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(steps["ui: the bundle has its icon (local)"], "pass")
        facts = self.icon_facts()
        self.assertEqual(facts["assets_car"], "yes")
        self.assertEqual(facts["icon_name"], "ZoneCloak")
        self.assertEqual(facts["icon_file"], "ZoneCloak")
        self.assertEqual(self.tree.verdicts()["UI-layered-icon"], "PASS")

    def test_a_bundle_with_the_plain_icns_only_passes_and_says_so(self):
        # What a build whose actool failed makes: no Assets.car and no CFBundleIconName. The
        # bundle works (every system shows the .icns); the verdict tells that it fell back.
        done, steps = self.ui(parts=["shell"])
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(steps["ui: the bundle has its icon (local)"], "pass")
        facts = self.icon_facts()
        self.assertEqual(facts["assets_car"], "no")
        self.assertEqual(facts["icon_name"], "")
        self.assertEqual(self.tree.verdicts()["UI-layered-icon"], "FAIL")

    def test_assets_car_and_its_name_go_together(self):
        app = os.path.join(self.tree.base, "ZoneCloak.app")
        for has_car, layered_name in ((True, ""), (False, "ZoneCloak"), (True, "AppIcon")):
            with self.subTest(car=has_car, name=layered_name):
                car = os.path.join(app, "Contents", "Resources", "Assets.car")
                if has_car:
                    write(car, "car\n")
                elif os.path.exists(car):
                    os.remove(car)
                done, steps = self.ui(parts=["shell"], FAKE_ICON_LAYERED_NAME=layered_name)
                self.assertEqual(done.returncode, 1)
                self.assertEqual(steps["ui: the bundle has its icon (local)"], "fail")

    def test_the_dock_with_the_app_in_it_is_cut_out_of_the_open_window_picture(self):
        write(os.path.join(self.tree.bin, "screencapture"), UI_SCREENCAPTURE, 0o755)
        done, steps = self.ui(parts=["shell"])
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertTrue(os.path.isfile(os.path.join(self.tree.results, "shots", "icon", "dock-local.png")))
        crop = [line for line in self.tree.calls("sips ") if "dock-local.png" in line]
        self.assertEqual(len(crop), 1)
        # The strip along the bottom of a 2880 x 1800 screen, a seventh of it high.
        self.assertIn("-c 257 2880 --cropOffset 1543 0", crop[0])
        self.assertIn("ui-open-local.png", crop[0])
        # The icon step comes after the window opened, so the picture is there to be cut.
        order = [step["name"] for step in self.tree.steps()]
        self.assertLess(order.index("ui: the window opens and the app gets a Dock icon (local)"),
                        order.index("ui: the bundle has its icon (local)"))

    def test_a_dock_on_the_left_or_the_right_is_cut_out_there(self):
        write(os.path.join(self.tree.bin, "screencapture"), UI_SCREENCAPTURE, 0o755)
        for side, expected in (("left", "-c 1800 411 --cropOffset 0 0"), ("right", "-c 1800 411 --cropOffset 0 2469")):
            with self.subTest(side=side):
                done, steps = self.ui(parts=["shell"], FAKE_DOCK_SIDE=side)
                self.assertEqual(done.returncode, 0, done.stderr)
                crop = [line for line in self.tree.calls("sips ") if "dock-local.png" in line]
                self.assertIn(expected, crop[-1])

    def test_without_a_picture_of_the_screen_the_icon_step_still_passes(self):
        # The crop is for a person to look at; the screen picture is not always to be had.
        done, steps = self.ui(parts=["shell"])
        self.assertEqual(steps["ui: the bundle has its icon (local)"], "pass")
        self.assertFalse(os.path.exists(os.path.join(self.tree.results, "shots", "icon", "dock-local.png")))

    def test_icon_file_that_is_not_the_one_the_bundle_names_fails(self):
        # The file is there, and Info.plist names another: the Finder shows the generic icon.
        for change in ({"FAKE_ICON_NAME": "AppIcon"}, {"FAKE_ICON_NAME": ""}, {"FAKE_ICON_UNREADABLE": "1"}):
            with self.subTest(change=change):
                done, steps = self.ui(parts=["shell"], **change)
                self.assertEqual(done.returncode, 1)
                self.assertEqual(steps["ui: the bundle has its icon (local)"], "fail")

    def test_part_left_out_by_plan_json_is_not_run(self):
        done, steps = self.ui(parts=["shell"])
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("ui: the window opens and the app gets a Dock icon (local)", steps)
        self.assertNotIn("ui: every page in both languages (local)", steps)

    def test_scenes_that_behave_pass(self):
        done, steps = self.ui(parts=["scenes"])
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(steps["ui: scene, the window without the system helper (local)"], "pass")
        self.assertEqual(steps["ui: scene, the environment check and its report (local)"], "pass")
        self.assertEqual(steps["ui: scene, quit from the window (local)"], "pass")
        plan = self.tree.plan()
        self.assertEqual(plan["ui"], ["scenes"])

    def test_a_control_that_works_without_the_helper_fails_the_scene(self):
        # Adding a protected app or switching the protection needs the system helper; a window
        # that lets them be pressed without one has a bug the scenes must not pass.
        done, steps = self.ui(parts=["scenes"], FAKE_UI_WORKS_WITHOUT_HELPER="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: scene, the window without the system helper (local)"], "fail")
        log = read(os.path.join(self.tree.results, "logs", "ui-scene-the-window-without-the-system-helper-local.txt"))
        self.assertIn("adding an app could be pressed without the system helper", log)

    def test_a_copy_that_is_not_installed_waiting_for_its_helper_fails_the_scene(self):
        # Review WINDOW-5: the scene used to require "The system helper has not answered yet" of
        # a copy that has no helper at all, which locked the misleading text in.
        done, steps = self.ui(parts=["scenes"], FAKE_UI_WAITS_FOR_HELPER="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: scene, the window without the system helper (local)"], "fail")
        log = read(os.path.join(self.tree.results, "logs", "ui-scene-the-window-without-the-system-helper-local.txt"))
        self.assertIn("the page does not show: This copy of ZoneCloak is not installed", log)

    def test_settings_of_a_copy_that_is_not_installed_showing_an_installed_ones_fail_the_scene(self):
        # No helper freezes anything and no launchd job starts the app again: saying so is wrong.
        done, steps = self.ui(parts=["scenes"], FAKE_UI_SETTINGS_AS_INSTALLED="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: scene, the window without the system helper (local)"], "fail")
        log = read(os.path.join(self.tree.results, "logs", "ui-scene-the-window-without-the-system-helper-local.txt"))
        self.assertIn("show what only an installed copy has", log)

    def test_a_release_that_is_not_installed_shows_its_install_command(self):
        # The day VERSION loses its -dev, the Overview has to show the command of that release.
        self.tree.set_version("0.3.1")
        done, steps = self.ui(parts=["scenes"])
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(steps["ui: scene, the window without the system helper (local)"], "pass")

    def test_a_build_without_an_install_command_pointing_at_one_fails_the_scene(self):
        # Review WINDOW-6: a -dev build is no release, and the window has no command for it.
        self.tree.set_version("0.3.1-dev")
        done, steps = self.ui(parts=["scenes"])
        self.assertEqual(steps["ui: scene, the window without the system helper (local)"], "pass")
        done, steps = self.ui(parts=["scenes"], FAKE_UI_POINTS_AT_NO_COMMAND="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: scene, the window without the system helper (local)"], "fail")
        log = read(os.path.join(self.tree.results, "logs", "ui-scene-the-window-without-the-system-helper-local.txt"))
        self.assertIn("a build without an install command speaks of one", log)

    def test_all_three_parts_run_when_the_plan_names_none(self):
        text = read(os.path.join(self.tree.root, "ci", "ui.sh"))
        self.assertIn('.get("ui", ["shell", "gallery", "scenes"])', text)
        self.assertNotIn("ui", self.tree.plan(), "the plan in the tree is not narrowed")

    def routes_log(self):
        return read(os.path.join(self.tree.results, "logs", "ui-route-lookups-agree-with-route-n-get-local.txt"))

    def test_route_lookups_that_agree_with_route_get_pass(self):
        done, steps = self.ui(parts=["scenes"])
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(steps["ui: route lookups agree with route -n get (local)"], "pass")
        log = self.routes_log()
        self.assertIn("default: lookup en0, route -n get en0: agree", log)
        self.assertIn("1.1.1.1: lookup en0, route -n get en0, connected socket en0: agree", log)
        # What the app said is kept with the results.
        self.assertTrue(os.path.exists(os.path.join(self.tree.results, "data", "ui-local-routes.jsonl")))

    def test_a_route_lookup_that_disagrees_with_route_get_fails(self):
        done, steps = self.ui(parts=["scenes"], FAKE_ROUTES_DISAGREE="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: route lookups agree with route -n get (local)"], "fail")
        self.assertIn("192.168.64.1: lookup utun4, route -n get en0: DISAGREE", self.routes_log())

    def test_route_get_output_that_cannot_be_read_is_recorded_only(self):
        done, steps = self.ui(parts=["scenes"], FAKE_ROUTES_UNPARSED="1")
        self.assertEqual(steps["ui: route lookups agree with route -n get (local)"], "pass")
        self.assertIn("192.168.64.1: lookup en0, route -n get None: recorded only, route -n get said: 'route: odd'", self.routes_log())

    def test_route_lookups_without_a_default_route_line_fail(self):
        done, steps = self.ui(parts=["scenes"], FAKE_ROUTES_MISSING="1")
        self.assertEqual(steps["ui: route lookups agree with route -n get (local)"], "fail")
        self.assertIn("no lookup for default6", self.routes_log())

    def test_the_route_lookups_never_connect_a_socket_to_a_dns_server(self):
        # 0.4.1's connected UDP socket set off the Local Network prompt: the comparison command
        # may use that way for the two internet addresses only, and the lookup itself never does.
        probe = read(os.path.join(ROOT, "Sources", "zonecloak", "ProbeRoutes.swift"))
        self.assertIn('guard internet.contains(address) else { return "not asked" }', probe)
        lookup = read(os.path.join(ROOT, "Sources", "ZCMac", "EnvironmentProbe.swift"))
        start = lookup.index("static func routeInterface(")
        body = lookup[start:lookup.index("// MARK: The computer's names")]
        self.assertNotIn("connect(", body)
        self.assertIn("RouteSocket.lookup(", body)
        self.assertNotIn("SOCK_DGRAM", read(os.path.join(ROOT, "Sources", "ZCMac", "RouteSocket.swift")))

    def test_gallery_that_shows_one_page_under_every_name_fails(self):
        done, steps = self.ui(parts=["gallery"], FAKE_UI_ONE_PAGE="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: every page in both languages (local)"], "fail")
        log = read(os.path.join(self.tree.results, "logs", "ui-every-page-in-both-languages-local.txt"))
        self.assertIn("configured-apps-en", log)

    def test_gallery_in_one_language_only_fails(self):
        done, steps = self.ui(parts=["gallery"], FAKE_UI_ONE_LANGUAGE="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: every page in both languages (local)"], "fail")
        log = read(os.path.join(self.tree.results, "logs", "ui-every-page-in-both-languages-local.txt"))
        self.assertIn("configured-overview-zh does not show the page 'overview' in 'zh'", log)

    def test_gallery_without_a_picture_fails(self):
        done, steps = self.ui(parts=["gallery"], FAKE_UI_NO_PICTURE="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps["ui: every page in both languages (local)"], "fail")

    # About ZoneCloak (0.4.2): four pictures in the gallery, about-<lang>[-dark].
    ABOUT = "ui: About ZoneCloak in both languages, light and dark (local)"

    def about_log(self):
        return read(os.path.join(self.tree.results, "logs", "ui-About-ZoneCloak-in-both-languages-light-and-dark-local.txt"))

    def test_about_window_in_both_languages_and_appearances_passes(self):
        done, steps = self.ui(parts=["gallery"])
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(steps[self.ABOUT], "pass")
        shots = os.listdir(os.path.join(self.tree.results, "shots", "win"))
        for name in ["about-en", "about-zh", "about-en-dark", "about-zh-dark"]:
            self.assertIn(name + "-local-frame.png", shots)
        self.assertNotIn("about-en-local-content.png", shots, "the frame is the picture of the About window")
        calls = read(os.path.join(self.tree.state, "calls.log")) if os.path.exists(os.path.join(self.tree.state, "calls.log")) else ""
        self.assertNotIn("debug about --page", calls)

    def test_about_window_without_a_picture_fails(self):
        done, steps = self.ui(parts=["gallery"], FAKE_ABOUT_NO_PICTURE="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps[self.ABOUT], "fail")
        self.assertIn("no picture of about-en", self.about_log())

    def test_about_window_in_one_language_only_fails(self):
        done, steps = self.ui(parts=["gallery"], FAKE_ABOUT_ONE_LANGUAGE="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps[self.ABOUT], "fail")
        self.assertIn("title is About ZoneCloak, expected 关于 ZoneCloak (about-zh)", self.about_log())

    def test_about_window_that_can_be_resized_fails(self):
        done, steps = self.ui(parts=["gallery"], FAKE_ABOUT_RESIZABLE="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps[self.ABOUT], "fail")
        self.assertIn("resizable is true, expected false", self.about_log())

    def test_about_window_without_the_bundled_licence_fails(self):
        done, steps = self.ui(parts=["gallery"], FAKE_ABOUT_NO_LICENSE="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(steps[self.ABOUT], "fail")
        self.assertIn("license is false, expected true", self.about_log())


# ---------------------------------------------------------------------------------------------
# the system-zone experiments of 0.3.0 (ci/spike/zone.sh, ci/spike/zonelab.py): what holds them
# in spike.sh, and verdicts that never rest on readings that are not there
# ---------------------------------------------------------------------------------------------

# ---------------------------------------------------------------------------------------------
# z3: the 0.3 end to end run
# ---------------------------------------------------------------------------------------------

def load_z3lib():
    import importlib.util
    spec = importlib.util.spec_from_file_location("z3lib", os.path.join(ROOT, "ci", "z3lib.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Z3LibTests(unittest.TestCase):
    """What z3 measures with its own clock: driven here by a process table that changes at given
    times and a clock that moves only when the sampler sleeps."""

    def setUp(self):
        self.z3 = load_z3lib()

    def scripted(self, frames, found=None):
        moment = [0.0]

        def clock():
            return moment[0]

        def sleep(seconds):
            moment[0] = round(moment[0] + seconds, 6)

        def read(pids):
            table = {}
            for at, frame in frames:
                if moment[0] >= at:
                    table = frame
            return {pid: stat for pid, stat in table.items() if pid in pids}

        def find(name, before):
            hits = []
            for at, pids in (found or []):
                if moment[0] >= at:
                    hits = [pid for pid in pids if pid not in before]
            return hits
        return read, clock, sleep, find

    def test_processes_are_timed_each_until_all_are_stopped(self):
        read, clock, sleep, _ = self.scripted([(0, {1: "S", 2: "R"}), (0.3, {1: "T", 2: "S"}), (0.7, {1: "T", 2: "T+"})])
        outcome = self.z3.wait_states([1, 2], "stopped", 5, interval=0.1, read=read, clock=clock, sleep=sleep)
        self.assertAlmostEqual(outcome["seconds"]["1"], 0.3)
        self.assertAlmostEqual(outcome["seconds"]["2"], 0.7)
        self.assertAlmostEqual(outcome["all"], 0.7)

    def test_a_process_that_is_gone_never_counts_as_stopped(self):
        # A killed app is no frozen app: the freeze did not hold it.
        read, clock, sleep, _ = self.scripted([(0, {1: "S", 2: "S"}), (0.2, {1: "T"})])
        outcome = self.z3.wait_states([1, 2], "stopped", 1, interval=0.1, read=read, clock=clock, sleep=sleep)
        self.assertIsNone(outcome["all"])
        self.assertIsNone(outcome["seconds"]["2"])
        self.assertEqual(outcome["gone"], [2])

    def test_a_helper_that_quits_does_not_hold_up_a_wait_with_main_processes(self):
        # Safari's XPC services quit when idle: gone, they are neither running nor stopped, and
        # neither the thaw nor the freeze has anything left to do for them.
        read, clock, sleep, _ = self.scripted([(0, {1: "T", 2: "T", 3: "T"}), (0.2, {1: "T", 2: "T"}), (0.4, {1: "S", 2: "S"})])
        outcome = self.z3.wait_states([1, 2, 3], "running", 5, interval=0.1, read=read, clock=clock, sleep=sleep, must=[1])
        self.assertAlmostEqual(outcome["all"], 0.4)
        self.assertEqual(outcome["gone"], [3])
        read, clock, sleep, _ = self.scripted([(0, {1: "S", 2: "S", 3: "S"}), (0.2, {1: "T", 3: "T"})])
        outcome = self.z3.wait_states([1, 2, 3], "stopped", 5, interval=0.1, read=read, clock=clock, sleep=sleep, must=[1])
        self.assertAlmostEqual(outcome["all"], 0.2)
        self.assertEqual(outcome["gone"], [2])

    def test_a_main_process_that_is_gone_fails_the_wait(self):
        # An app that died was neither frozen nor let go on.
        for want, frames in (("stopped", [(0, {1: "S", 2: "S"}), (0.2, {2: "T"})]),
                             ("running", [(0, {1: "T", 2: "T"}), (0.2, {2: "S"})])):
            with self.subTest(want=want):
                read, clock, sleep, _ = self.scripted(frames)
                outcome = self.z3.wait_states([1, 2], want, 1, interval=0.1, read=read, clock=clock, sleep=sleep, must=[1])
                self.assertIsNone(outcome["all"])
                self.assertEqual(outcome["gone"], [1])

    def test_a_main_process_is_waited_for_even_when_it_was_not_listed(self):
        read, clock, sleep, _ = self.scripted([(0, {1: "S", 2: "T"}), (0.3, {1: "T", 2: "T"})])
        outcome = self.z3.wait_states([2], "stopped", 5, interval=0.1, read=read, clock=clock, sleep=sleep, must=[1])
        self.assertAlmostEqual(outcome["all"], 0.3)
        self.assertIn("1", outcome["seconds"])

    def test_running_means_all_running_at_once(self):
        read, clock, sleep, _ = self.scripted([(0, {1: "S", 2: "T"}), (0.2, {1: "T", 2: "S"}), (0.5, {1: "S", 2: "S"})])
        outcome = self.z3.wait_states([1, 2], "running", 5, interval=0.1, read=read, clock=clock, sleep=sleep)
        self.assertAlmostEqual(outcome["all"], 0.5)

    def test_what_did_not_happen_in_time_says_how_far_it_got(self):
        read, clock, sleep, _ = self.scripted([(0, {1: "T", 2: "S"})])
        outcome = self.z3.wait_states([1, 2], "stopped", 0.5, interval=0.1, read=read, clock=clock, sleep=sleep)
        self.assertIsNone(outcome["all"])
        self.assertEqual(outcome["seconds"]["1"], 0)
        self.assertIsNone(outcome["seconds"]["2"])

    def test_launch_stop_measures_how_long_a_new_process_ran(self):
        read, clock, sleep, find = self.scripted([(0, {9: "S"}), (0.6, {9: "T"})], found=[(0.4, [5, 9])])
        outcome = self.z3.launch_stop("zcz3fixture", {5}, 5, interval=0.1, find=find, read=read, clock=clock, sleep=sleep)
        self.assertEqual(outcome["pid"], 9)
        self.assertAlmostEqual(outcome["appearedAfter"], 0.4)
        self.assertAlmostEqual(outcome["stoppedAfter"], 0.6)
        self.assertAlmostEqual(outcome["ranFor"], 0.2)

    def test_launch_stop_that_never_stops_says_so(self):
        read, clock, sleep, find = self.scripted([(0, {9: "S"})], found=[(0.1, [9])])
        outcome = self.z3.launch_stop("zcz3fixture", set(), 1, interval=0.1, find=find, read=read, clock=clock, sleep=sleep)
        self.assertEqual(outcome["pid"], 9)
        self.assertIsNone(outcome["stoppedAfter"])

    def test_ps_output_and_links_are_read(self):
        self.assertEqual(self.z3.ps_states("  12 S\n 345 T+\nnonsense\n"), {12: "S", 345: "T+"})
        self.assertEqual(self.z3.zone_of("/var/db/timezone/zoneinfo/Asia/Tokyo"), "Asia/Tokyo")
        self.assertEqual(self.z3.zone_of("GMT"), "GMT")

    @staticmethod
    def dns_query(name, kind=1, ident=b"\xab\xcd"):
        labels = b"".join(bytes([len(part)]) + part.encode() for part in name.split(".")) + b"\x00"
        return ident + b"\x01\x00" + b"\x00\x01" + b"\x00\x00" * 3 + labels + kind.to_bytes(2, "big") + b"\x00\x01"

    def test_the_real_dns_server_answers_every_name_with_one_address(self):
        query = self.dns_query("k2f8.a1b2.qwertyuiop")
        reply = self.z3.dns_reply(query, "203.0.113.9")
        self.assertEqual(reply[0:2], b"\xab\xcd", "the query's id")
        self.assertEqual(reply[2:4], b"\x81\x80", "a response, recursion desired and available, no error")
        self.assertEqual(reply[4:8], b"\x00\x01\x00\x01", "one question, one answer")
        self.assertEqual(reply[12:len(query)], query[12:], "the question as asked")
        self.assertEqual(reply[-4:], bytes([203, 0, 113, 9]))
        self.assertEqual(reply[len(query):len(query) + 2], b"\xc0\x0c", "the name by a pointer to the question's")
        # AAAA and anything else: no record, no error.
        reply = self.z3.dns_reply(self.dns_query("a.b", kind=28), "203.0.113.9")
        self.assertEqual(reply[4:8], b"\x00\x01\x00\x00")
        # Not a query with one question: nothing is answered.
        for broken in [b"", b"\x00" * 11, self.dns_query("a.b")[:-3], b"\xab\xcd\x81\x00" + self.dns_query("a.b")[4:],
                       b"\xab\xcd\x01\x00\x00\x02" + self.dns_query("a.b")[6:], b"\xab\xcd\x01\x00\x00\x01" + b"\x00" * 6 + b"\xc0\x0c"]:
            self.assertIsNone(self.z3.dns_reply(broken, "203.0.113.9"), broken)

    def test_the_real_dns_server_serves_until_told_to_stop(self):
        import socket
        import threading
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        stop = os.path.join(folder.name, "dns.stop")
        probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
        probe.close()
        served = []
        server = threading.Thread(target=lambda: served.append(self.z3.dns_answer("127.0.0.1", "203.0.113.9", stop, 20, port=port)))
        server.start()
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
                client.settimeout(2)
                reply = None
                for _ in range(20):
                    client.sendto(self.dns_query("x.invalid"), ("127.0.0.1", port))
                    try:
                        reply, _ = client.recvfrom(4096)
                        break
                    except socket.timeout:
                        continue
            self.assertIsNotNone(reply)
            self.assertEqual(reply[-4:], bytes([203, 0, 113, 9]))
            # What the script asks it with.
            self.assertEqual(self.z3.dns_ask("127.0.0.1", "z3probe.invalid", timeout=2, port=port), ["203.0.113.9"])
        finally:
            open(stop, "w").close()
            server.join(5)
        self.assertFalse(server.is_alive(), "it stops once the file is there")
        self.assertGreaterEqual(served[0], 1)

    def test_asking_a_dns_server_reads_only_a_reply_to_its_own_question(self):
        query = self.dns_query("a.b")
        reply = self.z3.dns_reply(query, "198.18.0.7")
        self.assertEqual(self.z3.dns_addresses(reply, b"\xab\xcd"), ["198.18.0.7"])
        self.assertIsNone(self.z3.dns_addresses(reply, b"\x00\x01"), "another question's id")
        self.assertIsNone(self.z3.dns_addresses(query, b"\xab\xcd"), "the question itself")
        self.assertEqual(self.z3.dns_addresses(self.z3.dns_reply(self.dns_query("a.b", kind=28), "198.18.0.7"), b"\xab\xcd"), [])
        for cut in range(12, len(reply)):
            self.assertIn(self.z3.dns_addresses(reply[:cut], b"\xab\xcd"), (None, []), cut)
        # Nobody listens: no answer, in time.
        self.assertIsNone(self.z3.dns_ask("127.0.0.1", "a.b", timeout=0.3, port=1))

    def test_summary_gathers_every_measurement_and_fact(self):
        data = tempfile.mkdtemp(prefix="zc-z3-")
        self.addCleanup(shutil.rmtree, data)
        write(os.path.join(data, "z3-freeze.json"), '{"all": 0.4}\n')
        write(os.path.join(data, "z3-broken.json"), '{"all": \n')
        write(os.path.join(data, "z3-summary.json"), '{"old": true}\n')
        write(os.path.join(data, "z3-facts.jsonl"), '{"key": "auth", "status": "0"}\n{"key": "auth", "status": "-60005"}\nnot json\n')
        write(os.path.join(data, "other.json"), "{}\n")
        summary = self.z3.summary(data)
        self.assertEqual(sorted(summary["measurements"]), ["broken", "freeze"])
        self.assertEqual(summary["measurements"]["freeze"], {"all": 0.4})
        self.assertIn("unreadable", summary["measurements"]["broken"])
        self.assertEqual(summary["facts"]["auth"], [{"status": "0"}, {"status": "-60005"}])

    def test_the_link_watcher_writes_each_change_and_keeps_the_last_log(self):
        work = tempfile.mkdtemp(prefix="zc-z3-")
        self.addCleanup(shutil.rmtree, work)
        logs = os.path.join(work, "log")
        os.mkdir(logs)
        write(os.path.join(logs, "2026-12-01.log"), "old\n")
        write(os.path.join(logs, "2026-12-02.log"), "restored: zone link back (link)\n")
        out, stop, copy = (os.path.join(work, name) for name in ("watch.jsonl", "stop", "helper.log"))
        moment = [100.0]
        states = iter(["/var/db/timezone/zoneinfo/America/New_York"] * 3 + ["(absent)"] * 2
                      + ["/var/db/timezone/zoneinfo/UTC"] * 1000)

        def sleep(seconds):
            moment[0] = round(moment[0] + seconds, 6)
            if moment[0] >= 100.2:
                # The uninstaller removed the helper's data: the last copy stays.
                shutil.rmtree(logs, ignore_errors=True)
            if moment[0] >= 100.5:
                write(stop, "")

        changes = self.z3.watch_link(out, stop, 60, logs, copy, interval=0.05, state=lambda: next(states),
                                     clock=lambda: moment[0], sleep=sleep)
        self.assertEqual([change["link"] for change in changes],
                         ["/var/db/timezone/zoneinfo/America/New_York", "(absent)", "/var/db/timezone/zoneinfo/UTC"])
        self.assertEqual([change["t"] for change in changes], [100.0, 100.15, 100.25])
        with open(out, encoding="utf-8") as handle:
            self.assertEqual([json.loads(line)["link"] for line in handle], [change["link"] for change in changes])
        with open(copy, encoding="utf-8") as handle:
            self.assertEqual(handle.read(), "restored: zone link back (link)\n")

    def test_the_link_watcher_ends_at_its_timeout(self):
        work = tempfile.mkdtemp(prefix="zc-z3-")
        self.addCleanup(shutil.rmtree, work)
        moment = [0.0]

        def sleep(seconds):
            moment[0] += seconds

        changes = self.z3.watch_link(os.path.join(work, "w.jsonl"), os.path.join(work, "never"), 1.0, interval=0.25,
                                     state=lambda: "(not a link)", clock=lambda: moment[0], sleep=sleep)
        self.assertEqual(changes, [{"t": 0.0, "link": "(not a link)"}])
        self.assertGreater(moment[0], 1.0)

    def test_command_line_says_whether_it_held(self):
        out = os.path.join(tempfile.mkdtemp(prefix="zc-z3-"), "x.json")
        self.addCleanup(shutil.rmtree, os.path.dirname(out))
        done = subprocess.run([sys.executable, os.path.join(ROOT, "ci", "z3lib.py"), "wait", "--want", "stopped", "--pids", "999999",
                               "--timeout", "0.1", "--out", out], capture_output=True, text=True, timeout=30)
        self.assertEqual(done.returncode, 1)
        with open(out, encoding="utf-8") as handle:
            self.assertIsNone(json.load(handle)["all"])
        done = subprocess.run([sys.executable, os.path.join(ROOT, "ci", "z3lib.py"), "wait", "--want", "sideways"],
                              capture_output=True, text=True, timeout=30)
        self.assertEqual(done.returncode, 2)


class Z3DNSFollowLibTests(unittest.TestCase):
    """0.4.4, the system DNS following the VPN: how z3 reads the services' DNS as the helper picks
    them, and waits for them, with networksetup and the clock played here."""

    ORDER = ("An asterisk (*) denotes that a network service is disabled.\n"
             "(1) Ethernet\n(Hardware Port: Ethernet, Device: en0)\n\n"
             "(2) Thunderbolt Bridge\n(Hardware Port: Thunderbolt Bridge, Device: bridge0)\n\n"
             "(*) Wi-Fi\n(Hardware Port: Wi-Fi, Device: en1)\n\n"
             "(3) iPhone USB\n(Hardware Port: iPhone USB, Device: en5)\n\n"
             "(4) Mullvad VPN\n(Hardware Port: com.wireguard, Device: )\n\n"
             "(5) Clash TUN\n(Hardware Port: Clash, Device: utun4)\n")

    def setUp(self):
        self.z3 = load_z3lib()

    def test_the_physical_services_are_the_enabled_ones_of_en_and_bridge_devices_in_order(self):
        # As the helper picks them: EnvironmentParse.path(ofInterface:) is physical for en<n> and
        # bridge<n>; a disabled service ("(*)") and one without a device are not.
        self.assertEqual(self.z3.physical_services(self.ORDER), ["Ethernet", "Thunderbolt Bridge", "iPhone USB"])
        self.assertEqual(self.z3.physical_services(""), [])

    def test_a_services_dns_reads_as_automatic_a_list_or_nothing(self):
        self.assertEqual(self.z3.dns_setting("There aren't any DNS Servers set on Ethernet.\n"), "automatic")
        self.assertEqual(self.z3.dns_setting("192.0.2.53\n127.0.0.1\n"), "192.0.2.53 127.0.0.1")
        self.assertEqual(self.z3.dns_setting("127.0.0.1\n"), "127.0.0.1")
        for output in ("", "** Error: The parameters were not valid.\n", "192.0.2.53\nnot an address\n",
                       "There aren't any DNS Servers set on Ethernet.\n192.0.2.53\n"):
            self.assertIsNone(self.z3.dns_setting(output), output)

    def test_the_readings_take_each_physical_service_and_say_unreadable_for_one_that_cannot_be_read(self):
        def run(*arguments):
            if arguments == ("-listnetworkserviceorder",):
                return self.ORDER
            return {"Ethernet": "127.0.0.1\n", "Thunderbolt Bridge": "There aren't any DNS Servers set on Thunderbolt Bridge.\n"}.get(
                arguments[1], "** Error\n")
        self.assertEqual(self.z3.read_dns(run), {"Ethernet": "127.0.0.1", "Thunderbolt Bridge": "automatic", "iPhone USB": "unreadable"})

    def test_what_each_service_should_read(self):
        readings = {"Ethernet": "automatic", "Wi-Fi": "127.0.0.1"}
        self.assertEqual(self.z3.dns_expected(readings, every="127.0.0.1"), {"Ethernet": "127.0.0.1", "Wi-Fi": "127.0.0.1"})
        # A snapshot holds every service it was taken of, also one that is gone since.
        snapshot = {"Ethernet": "automatic", "Gone": "automatic"}
        self.assertEqual(self.z3.dns_expected(readings, same=snapshot), snapshot)
        self.assertEqual(self.z3.dns_expected(readings, same=snapshot, service="Ethernet", value="192.0.2.77"),
                         {"Ethernet": "192.0.2.77", "Gone": "automatic"})

    def scripted(self, frames):
        moment = [0.0]

        def read():
            table = {}
            for at, frame in frames:
                if moment[0] >= at:
                    table = frame
            return dict(table)

        def sleep(seconds):
            moment[0] = round(moment[0] + seconds, 6)
        return read, (lambda: moment[0]), sleep

    def test_waiting_ends_when_every_service_reads_as_expected_and_says_how_long_without_naming_any(self):
        read, clock, sleep = self.scripted([(0, {"Ethernet": "automatic", "Wi-Fi": "automatic"}),
                                            (1.0, {"Ethernet": "127.0.0.1", "Wi-Fi": "automatic"}),
                                            (2.5, {"Ethernet": "127.0.0.1", "Wi-Fi": "127.0.0.1"})])
        outcome = self.z3.wait_dns(lambda readings: self.z3.dns_expected(readings, every="127.0.0.1"), 10, read=read, clock=clock, sleep=sleep)
        self.assertEqual(outcome, {"ok": True, "seconds": 2.5, "services": 2, "mismatched": 0})
        self.assertNotIn("Ethernet", json.dumps(outcome))
        self.assertNotIn("127.0.0.1", json.dumps(outcome))

    def test_waiting_fails_at_the_limit_with_how_many_did_not_read_as_expected(self):
        read, clock, sleep = self.scripted([(0, {"Ethernet": "127.0.0.1", "Wi-Fi": "automatic"})])
        outcome = self.z3.wait_dns(lambda readings: self.z3.dns_expected(readings, every="127.0.0.1"), 3, read=read, clock=clock, sleep=sleep)
        self.assertEqual(outcome, {"ok": False, "seconds": 3.0, "services": 2, "mismatched": 1})

    def test_no_physical_service_at_all_never_passes(self):
        read, clock, sleep = self.scripted([(0, {})])
        outcome = self.z3.wait_dns(lambda readings: self.z3.dns_expected(readings, every="127.0.0.1"), 2, read=read, clock=clock, sleep=sleep)
        self.assertFalse(outcome["ok"])

    def test_a_service_gone_since_the_snapshot_does_not_read_as_it_was(self):
        read, clock, sleep = self.scripted([(0, {"Ethernet": "automatic"})])
        snapshot = {"Ethernet": "automatic", "Wi-Fi": "automatic"}
        outcome = self.z3.wait_dns(lambda readings: self.z3.dns_expected(readings, same=snapshot), 1, read=read, clock=clock, sleep=sleep)
        self.assertEqual(outcome["mismatched"], 1)

    def test_the_commands_refuse_what_they_cannot_wait_for(self):
        out = os.path.join(tempfile.mkdtemp(prefix="zc-z3-"), "x.json")
        script = os.path.join(ROOT, "ci", "z3lib.py")
        for arguments in (["dns-wait", "--out", out], ["dns-wait", "--all", "127.0.0.1", "--same", out, "--out", out],
                          ["dns-wait", "--all", "127.0.0.1", "--service", "Ethernet", "--out", out], ["dns-snapshot"]):
            done = subprocess.run([sys.executable, script] + arguments, capture_output=True, text=True)
            self.assertEqual(done.returncode, 2, arguments)


class Z3DNSFollowScenarioTests(unittest.TestCase):
    """0.4.4: z3_dns_follow, the system DNS fix measured on a Mac, and the uninstaller with it in
    effect."""

    def setUp(self):
        self.text = read(os.path.join(ROOT, "ci", "z3.sh"))

    def body(self, name):
        start = self.text.index("\n%s() {" % name)
        return self.text[start:self.text.index("\n}\n", start)]

    def test_it_runs_once_right_after_the_loopback_dns_and_before_the_update(self):
        run = re.findall(r'(?m)^\s*(?:\[ [^]]*\] \|\| )?check "[^"]+" (z3_\w+)', self.text)
        self.assertEqual(run.count("z3_dns_follow"), 1)
        self.assertEqual(run[run.index("z3_loopback_dns") + 1], "z3_dns_follow")
        self.assertEqual(run[run.index("z3_dns_follow") + 1], "z3_update_prepare")
        self.assertIn("#   dns follow   ", self.text[:self.text.index("\n\n")])
        self.assertIn('dns_follow_limit="${ZC_Z3_DNS_FOLLOW_LIMIT:-10}"', self.text)

    def test_a_fix_applied_again_is_waited_for_beyond_the_helpers_minute(self):
        # The helper applies at most DNSFollow.maxAppliesPerMinute times a minute and settles first:
        # after an apply and a drop, the next client start can be minutes' work for the scenario but
        # up to 60 s and the settle for the helper. A shorter wait races the helper's apply with the
        # scenario's own writes (seen on macOS 27: the user's setting taken as the original).
        with open(os.path.join(ROOT, "Sources", "ZCCore", "DNSFollow.swift"), encoding="utf-8") as f:
            swift = f.read()
        self.assertIn("public static let maxAppliesPerMinute = 2", swift)
        limit = re.search(r'dns_follow_on_limit="\$\{ZC_Z3_DNS_FOLLOW_ON_LIMIT:-(\d+)\}"', self.text)
        self.assertIsNotNone(limit)
        self.assertGreaterEqual(int(limit.group(1)), 90)
        scenario = self.body("z3_dns_follow")
        self.assertNotIn("wait_dns 30 ", scenario)
        for label in ("on", "manual-on", "user-on", "user-on-again", "restart-on"):
            self.assertIn(f'wait_dns "$dns_follow_on_limit" {label} --all 127.0.0.1', scenario)
        # The user's change comes only once the helper says the fix is applied again.
        for label in ("dns-follow-user-on", "dns-follow-user-on-again"):
            wait = scenario.index(f"== 'applied'\" 60 {label}")
            self.assertLess(wait, scenario.index('-setdnsservers "$dns_service" 192.0.2.77', wait))

    def test_the_scenario_measures_off_on_the_drop_a_list_the_users_change_and_a_restart(self):
        scenario = self.body("z3_dns_follow")
        # Off by default: not in the status, and nothing changes while off.
        off = scenario.index("'systemDNSFollowsVPN' in s.get('fixes', {})")
        on = scenario.index("set_fixes $fixes_before systemDNSFollowsVPN")
        self.assertLess(off, on)
        self.assertLess(scenario.index('wait_dns 1 off --same "$work/dns-orig.json"'), on)
        after = scenario[on:]
        steps = ['wait_dns "$dns_follow_on_limit" on --all 127.0.0.1',
                 "get('systemDNSFollowsVPN') == 'applied'",
                 r"'^  \[In Effect\] System DNS follows the VPN'",
                 "stop_client",
                 'wait_dns "$dns_follow_limit" dropped --same "$work/dns-orig.json"',
                 r"'^  \[Restored\] System DNS follows the VPN'",
                 "-setdnsservers \"$dns_service\" 192.0.2.53 127.0.0.1",
                 'wait_dns "$dns_follow_limit" manual-back --same "$work/dns-orig2.json"',
                 "-setdnsservers \"$dns_service\" 192.0.2.77",
                 # The user's change is noted and left alone through the drop and the client's
                 # return; turning the fix off forgets it and leaves the setting as the user made it.
                 "setting.s. changed by someone else",
                 # Holding the fix's value again, it is the fix's again: put back at the drop.
                 '-setdnsservers "$dns_service" 127.0.0.1',
                 "setting.s. left alone hold the fix.s value again",
                 'wait_dns "$dns_follow_limit" own-again-back --same "$work/dns-orig2.json"',
                 '--service "$dns_service" --value 192.0.2.77',
                 'start_client "Z3 Node A"',
                 "written over once the client was back",
                 'user-back-again --same "$work/dns-orig2.json" --service "$dns_service" --value 192.0.2.77',
                 "set_fixes $fixes_before || bad=1",
                 "'systemDNSFollowsVPN' not in s.get('fixes', {})",
                 "turning the fix off changed the user's own setting",
                 "set_fixes $fixes_before systemDNSFollowsVPN || bad=1",
                 'launchctl kill SIGTERM "system/$label"',
                 "dns-follow: restored reason=helperStopping",
                 'kill -9 "$old_pid"',
                 'wait_dns "$dns_follow_limit" kill-back --same "$work/dns-orig.json"',
                 'dns_follow_put_back "$fixes_before" || bad=1']
        at = 0
        for needle in steps:
            found = after.find(needle, at)
            self.assertGreaterEqual(found, 0, "not in order: " + needle)
            at = found
        # The drop is timed and recorded.
        self.assertIn('z3_fact dnsFollow "restoredAfter:=$took"', scenario)
        # Every early return after the first change puts back first.
        for line in scenario[scenario.index("# 1. Off"):].splitlines():
            if "return 1" in line:
                self.assertIn("dns_follow_put_back", line.split("return 1")[0], line.strip())

    def test_the_helpers_log_and_the_windows_text_are_checked_for_addresses_and_names(self):
        scenario = self.body("z3_dns_follow")
        privacy = scenario[scenario.index("# 8. Privacy"):]
        self.assertIn("grep 'dns-follow'", privacy)
        self.assertIn('grep -q -F "$dns_service"', privacy)
        self.assertIn("[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+", privacy)
        self.assertIn("helper_log_count '192\\.0\\.2\\.'", privacy)
        self.assertIn('"$data"/z3-agent-overview-dns-follow-*.txt', privacy)
        # Only TEST-NET-1, loopback and the fake-IP range are set by the scenario.
        for address in re.findall(r"\b\d+\.\d+\.\d+\.\d+\b", scenario):
            self.assertRegex(address, r"^(192\.0\.2\.|127\.0\.0\.1$|198\.18\.)", address)

    def test_putting_back_leaves_the_fix_off_and_the_tunnel_as_the_next_checks_expect(self):
        back = self.body("dns_follow_put_back")
        self.assertLess(back.index("set_fixes $1"), back.index("'systemDNSFollowsVPN' not in s.get('fixes', {})"))
        self.assertIn('start_client "Z3 Node A"', back)
        self.assertIn('-setdnsservers "$dns_service" 198.18.0.2', back)
        self.assertIn("s.get('exit', {}).get('state') == 'confirmed'", back)
        # The fixes wanted before: an empty list would turn every fix off.
        self.assertIn('[ -n "$fixes_before" ] ||', self.body("z3_dns_follow"))

    def test_the_uninstaller_runs_with_the_fix_in_effect_and_must_put_the_dns_back_itself(self):
        uninstall = self.body("z3_uninstall")
        turned_on = uninstall.index("set_fixes $fixes_now systemDNSFollowsVPN")
        self.assertLess(uninstall.index('dns_snapshot "$work/dns-before-uninstall.json"'), turned_on)
        self.assertLess(turned_on, uninstall.index('cat "$dist/uninstall.sh"'))
        self.assertIn("not run: no tunnel before uninstall", uninstall)
        checked = uninstall.index('wait_dns 10 after-uninstall --same "$work/dns-before-uninstall.json"')
        self.assertLess(uninstall.index("sleep 5"), checked)
        self.assertIn("the uninstaller left the DNS changed", uninstall)
        # The clean-up's restore_dns comes later, on exit: it cannot have put it back first.
        self.assertIsNone(re.search(r"(?m)^[^#\n]*\brestore_dns\b", uninstall))

    def test_the_wanted_fixes_are_read_from_the_status_as_set_fixes_takes_them(self):
        body = self.text[self.text.index("\nwanted_fixes() {"):]
        body = body[:body.index("\nPY\n")]
        program = body[body.index("<<'PY'\n") + len("<<'PY'\n"):]
        status = {"running": True, "status": {"fixes": {"locationServicesOff": "applied", "ipv6OffOnPhysical": "notWanted",
                                                        "cityKeysRemoved": "pending", "genericComputerName": "cannotOnThisMac"}}}
        path = os.path.join(tempfile.mkdtemp(prefix="zc-z3-"), "status.json")
        write(path, json.dumps(status))
        done = subprocess.run([sys.executable, "-c", program, path], capture_output=True, text=True)
        self.assertEqual(done.stdout.split(), ["cityKeysRemoved", "genericComputerName", "locationServicesOff"])


# z3.sh and what it sources (the update and Mullvad), and the scripts the Mac runs next to it.
Z3_FILES = ("z3.sh", "z3update.sh", "z3mullvad.sh", "z3self.sh", "z3lan.sh", "z3priv.sh", "realchain.sh", "e2e-builds.sh")


class Z3ScriptTests(TreeTestCase):
    def test_z3_uses_nothing_newer_than_bash_3_2(self):
        import re
        import test_scripts
        for name in Z3_FILES:
            path = os.path.join(ROOT, "ci", name)
            for number, line in test_scripts.code_lines(path):
                # Here-documents are a rule for the installers (bash 3.2 writes them into a temporary
                # file of its own); a CI script may use them.
                rules = [rule for rule in test_scripts.NOT_FOR_BASH_3_2 if not rule[1].startswith("here-document")]
                for pattern, what in rules + test_scripts.NOT_ON_MACOS:
                    self.assertIsNone(re.search(pattern, line), "%s:%d uses %s: %s" % (name, number, what, line.strip()))
                self.assertIsNone(re.search(r"\$[A-Za-z_][A-Za-z0-9_]*[^\x00-\x7f]", line), "%s:%d" % (name, number))

    def test_no_script_global_shares_a_name_with_a_local_of_step_or_check(self):
        # bash's scope is dynamic: a function that step() (ci/lib.sh) or check() (ci/z3.sh) runs
        # sees their locals instead of the script's global of the same name. Measured: the real
        # chain's download address ended in the step's title ("name"), on all three runners.
        import glob
        import re
        def locals_of(path, function):
            text = read(path)
            body = text[text.index(function + "() {"):]
            body = body[:body.index("\n}\n")]
            found = set()
            for line in body.splitlines():
                match = re.match(r"\s*local\s+(.*)", line)
                if match:
                    found.update(re.findall(r"([A-Za-z_][A-Za-z0-9_]*)(?:=|\s|$)", match.group(1)))
            return found
        shadowed = locals_of(os.path.join(ROOT, "ci", "lib.sh"), "step") | locals_of(os.path.join(ROOT, "ci", "z3.sh"), "check")
        self.assertIn("name", shadowed)
        for path in sorted(glob.glob(os.path.join(ROOT, "ci", "*.sh"))):
            for number, line in enumerate(read(path).splitlines(), 1):
                match = re.match(r"([A-Za-z_][A-Za-z0-9_]*)=", line)
                if match:
                    self.assertNotIn(match.group(1), shadowed, "%s:%d: %s" % (os.path.basename(path), number, line.strip()))

    def test_one_throw_away_authority_is_trusted_per_run(self):
        # A second `security add-trusted-cert` in the same run waits for an approval nobody
        # gives (0.4.1's second run): the self-update keeps its authority, the update scenario
        # takes it over, and only the clean-up at the end removes it.
        with open(os.path.join(ROOT, "ci", "z3self.sh"), encoding="utf-8") as handle:
            own = handle.read()
        with open(os.path.join(ROOT, "ci", "z3update.sh"), encoding="utf-8") as handle:
            update = handle.read()
        down = own[own.index("self_down() {"):]
        down = down[:down.index("\n}\n")]
        self.assertIn("update_clean_up keep-authority", down)
        self.assertNotIn('rm -rf "$upd"', down)
        prepare = update[update.index("z3_update_prepare() {"):]
        prepare = prepare[:prepare.index("\n}\n")]
        self.assertLess(prepare.index('[ -n "$upd_ca_trusted" ]'), prepare.index("upd_trust_authority"))
        clean = update[update.index("update_clean_up() {"):]
        clean = clean[:clean.index("\n}\n")]
        self.assertIn('[ "${1:-}" = keep-authority ] || upd_remove_authority', clean)

    def test_no_ci_script_changes_ifs_for_the_rest_of_the_run(self):
        # `IFS=, list=($x)` is two assignments, not a prefix: IFS stays a comma for every later
        # word split (0.4.1's first run: the openssl candidates came out as one word).
        pattern = re.compile(r"^\s*(?:export\s+)?IFS=\S*\s*(?:$|;|[A-Za-z_][A-Za-z0-9_]*=)")
        names = sorted(set(Z3_FILES) | {"lib.sh", "run.sh", "ui.sh", "e2e.sh", "s11.sh"})
        for name in names:
            path = os.path.join(ROOT, "ci", name)
            if not os.path.exists(path):
                continue
            with open(path, encoding="utf-8") as handle:
                for number, line in enumerate(handle, 1):
                    self.assertIsNone(pattern.search(line), "%s:%d: %s" % (name, number, line.strip()))

    def test_every_loop_of_z3_has_a_bound(self):
        # A runner that never answers must not take the job's half hour: every loop counts or
        # watches a deadline, in its condition or in its first lines.
        import re
        for name in Z3_FILES:
            lines = read(os.path.join(ROOT, "ci", name)).splitlines()
            for number, line in enumerate(lines):
                code = line.split("#", 1)[0]
                if not re.search(r"(^|[;&|]|\bdo\b|\bthen\b)\s*(while|until)\b", code):
                    continue
                window = " ".join(lines[number:number + 3])
                self.assertRegex(window, r"\$SECONDS|deadline|\[ \"\$\w+\" -(lt|ge) ", "%s:%d: %s" % (name, number + 1, line.strip()))

    def test_cleanup_is_set_before_the_first_check_and_takes_everything_away(self):
        import re
        text = read(os.path.join(ROOT, "ci", "z3.sh"))
        self.assertLess(text.index("trap clean_up EXIT"), text.index('check "prepare'))
        cleanup = text[text.index("\nclean_up() {"):]
        cleanup = cleanup[:cleanup.index("\n}\n")]
        # Stopped processes are continued before they are ended; the helper puts things back before
        # it goes; the throw-away administrator goes; the zone link is put back to its own text.
        self.assertLess(cleanup.index("kill -CONT"), cleanup.index("stop_fixture"))
        self.assertLess(cleanup.index("admin restore-all"), cleanup.index("launchctl bootout \"system/$label\""))
        for needle in ('security authorizationdb remove "$right"', 'sysadminctl -deleteUser "$admin_user"', '"$pristine_link"',
                       'pkill -f "$work/bin/mihomo"', 'launchctl bootout "gui/$uid/$agent"'):
            self.assertIn(needle, cleanup)
        # Every check this script and the files it sources define is run, as a recorded step.
        sourced = "".join(read(os.path.join(ROOT, "ci", name)) for name in ("z3update.sh", "z3mullvad.sh", "z3self.sh", "z3lan.sh", "z3priv.sh"))
        defined = set(re.findall(r"(?m)^(z3_\w+)\(\) \{", text + sourced))
        run = set(re.findall(r'(?m)^\s*(?:\[ [^]]*\] \|\| )?check "[^"]+" (z3_\w+)', text))
        self.assertEqual(defined - {"z3_fact"}, run)

    def test_cleanup_puts_the_link_back_and_takes_the_helper_away_whatever_the_run_got_to(self):
        # The helper may move the zone from the moment it is installed, and an uninstallation that
        # failed half-way leaves parts of it: neither waits for a check that sets a flag.
        import re
        text = read(os.path.join(ROOT, "ci", "z3.sh"))
        cleanup = text[text.index("\nclean_up() {"):]
        cleanup = cleanup[:cleanup.index("\n}\n")]
        self.assertRegex(cleanup, r'\n  if \[ "\$\(readlink /etc/localtime\)" != "\$pristine_link" \]; then\n')
        for line in ('  sudo -n launchctl bootout "system/$label" >/dev/null 2>&1',
                     '  sudo -n rm -rf "$helper" "$daemon_plist" "$helper_data" "$helper_pub"',
                     '  sudo -n security authorizationdb remove "$right" >/dev/null 2>&1'):
            self.assertIn("\n" + line + "\n", cleanup, "not at the top level of the cleanup: " + line)
        self.assertIsNone(re.search(r"\bzone_touched\b", text))

    def test_each_measurement_is_a_step_of_its_own(self):
        # H1-auth is measured whatever the agent's admin path can do, and the lock is measured
        # whatever the update handed over: the protected list is made sure of after z3_migrated.
        text = read(os.path.join(ROOT, "ci", "z3.sh"))

        def body(name):
            start = text.index("\n%s() {" % name)
            return text[start:text.index("\n}\n", start)]
        self.assertNotIn("z3_admin_control", body("z3_auth"))
        self.assertIn("z3_admin_control", body("z3_admin"))
        self.assertLess(text.index('" z3_auth\n'), text.index('" z3_admin\n'))
        self.assertNotIn("set-protected", body("z3_install"))
        running = body("z3_running")
        self.assertLess(running.index("admin set-protected"), running.index("start_protected"))
        self.assertLess(text.index('" z3_migrated\n'), text.index('" z3_running\n'))

    def test_z3_without_an_installer_fails_and_touches_nothing(self):
        app = os.path.join(self.tree.base, "ZoneCloak.app")
        dist = os.path.join(self.tree.base, "dist")
        os.makedirs(dist)
        done = self.tree.run("bash", "ci/z3.sh", ZC_APP=app, ZC_DIST=dist)
        self.assertEqual(done.returncode, 1)
        self.assertEqual(self.tree.verdicts(), {"Z3": "FAIL"})
        self.assertEqual([step["status"] for step in self.tree.steps()], ["fail"])
        self.assertEqual(self.tree.calls(), [], "nothing was run")

    def test_the_mihomo_it_runs_is_the_one_k1_pinned(self):
        z3 = read(os.path.join(ROOT, "ci", "z3.sh"))
        k1 = read(os.path.join(ROOT, "ci", "spike", "k1.sh"))
        for name in ("version", "sha256"):
            value = __import__("re").search(r'k1_%s="([^"]+)"' % name, k1).group(1)
            self.assertIn('mihomo_%s="%s"' % (name, value), z3)
        self.assertIn('[ "$got" = "$mihomo_sha256" ] ||', z3)

    def test_the_job_file_scenario_runs_right_after_the_login_item_one(self):
        # 0.4.2: the job's file. It needs launchd's job as the login item scenario leaves it, and
        # runs before anything else is changed.
        text = read(os.path.join(ROOT, "ci", "z3.sh"))
        run = re.findall(r'(?m)^\s*(?:\[ [^]]*\] \|\| )?check "[^"]+" (z3_\w+)', text)
        self.assertEqual(run.count("z3_job_file"), 1)
        self.assertEqual(run[run.index("z3_login_item_again") + 1], "z3_job_file")
        self.assertLess(run.index("z3_install"), run.index("z3_job_file"))
        self.assertIn("#   job file     ", text[:text.index("\n\n")])

    def test_the_job_file_scenario_controls_restores_and_puts_back(self):
        text = read(os.path.join(ROOT, "ci", "z3.sh"))

        def body(name):
            start = text.index("\n%s() {" % name)
            return text[start:text.index("\n}\n", start)]
        # The installer's file is kept right after the install, to compare the restored one with.
        self.assertIn('cp "$agent_plist" "$job_copy"', body("z3_install"))
        self.assertIn('job_copy="$work/', text)
        scenario = body("z3_job_file")
        # (a) the file moved away while launchd's job runs, opened by hand: nothing said;
        # (b) the job loaded from the moved file: no advice, launchd's job takes over;
        # then the restore with the window's own control, as a click does it.
        moved = scenario.index('mv "$agent_plist" "$job_moved"')
        first_open = scenario.index('open -g -a "$installed"', moved)
        self.assertLess(first_open, scenario.index("job_missing_not_said job-file-moved"))
        loaded = scenario.index('launchctl bootstrap "gui/$uid" "$job_moved"')
        self.assertLess(scenario.index("job_missing_said job-gone-moved"), loaded)
        self.assertLess(loaded, scenario.index("job_missing_not_said job-loaded-moved"))
        press = scenario.index('"$zc" debug press overview.todo.agentjobmissing.restore')
        self.assertLess(scenario.index('rm -f "$job_moved" "$agent_plist"'), press)
        self.assertLess(scenario.index("job_missing_said job-missing"), press)
        after = scenario[press:]
        self.assertIn('cmp -s "$job_copy" "$agent_plist"', after)
        self.assertIn('job_taken_over "$by_hand" 90', after)
        self.assertIn("no_agent_advice job-restored", after)
        # The control is the window's own: the id the Swift tests hold.
        swift = read(os.path.join(ROOT, "Tests", "ZCCoreTests", "WindowPages03Tests.swift"))
        self.assertIn('"overview.todo.agentjobmissing.restore"', swift)
        # launchd's own agent: the pid launchctl prints, whose parent is launchd; an agent opened
        # by hand has launchd for its parent too, so the pid is what tells them apart.
        taken = body("job_taken_over")
        self.assertIn('[ "$job" != "$1" ]', taken)
        self.assertIn('[ "$(agent_pids)" = "$job" ]', taken)
        self.assertIn('ps -o ppid= -p "$job"', taken)
        # Whatever happens, the installer's file and job are put back: every early return after the
        # first change puts back first, and so does the end.
        for line in scenario[moved:].splitlines():
            if "return 1" in line:
                self.assertIn("job_file_put_back", line.split("return 1")[0], line.strip())
        self.assertTrue(scenario.rstrip().endswith('job_file_put_back\n  [ "$bad" -eq 0 ]'))
        back = body("job_file_put_back")
        self.assertIn('cp "$job_copy" "$agent_plist"', back)
        self.assertIn("login_item_put_back", back)
        self.assertLess(back.index('launchctl bootout "gui/$uid/$agent"'), back.index("login_item_put_back"))

    def test_the_self_update_looks_at_an_agent_opened_by_hand(self):
        own = read(os.path.join(ROOT, "ci", "z3self.sh"))
        update = own[own.index("z3_self_update() {"):]
        update = update[:update.index("\n}\n")]
        self.assertLess(update.index("no_agent_advice self-updated"), update.index("self_hand_opened"))
        self.assertLess(update.index("self_hand_opened"), update.index("  self_down\n"))
        hand = own[own.index("self_hand_opened() {"):]
        hand = hand[:hand.index("\n}\n")]
        # The job booted out first: an agent opened by hand next to launchd's would only hand its
        # window over. It is not launchd's, says nothing of a missing job, and launchd's job runs
        # the agent again before the step ends.
        self.assertLess(hand.index('launchctl bootout "gui/$uid/$agent"'), hand.index('open -g -a "$installed"'))
        self.assertIn('[ "$by_hand" != "$(agent_job_pid)" ]', hand)
        self.assertIn("job_missing_not_said self-hand-opened", hand)
        self.assertIn('job_taken_over "$by_hand"', hand)
        self.assertIn("login_item_put_back", hand)


class JobFilePutBackTests(unittest.TestCase):
    """Review (review/job-fix-tests): ci/z3.sh's job_file_put_back run for real, with launchd
    played by stubs: what it leaves for the steps after z3_job_file."""

    @staticmethod
    def function(text, name):
        start = text.index("\n%s() {" % name) + 1
        return text[start:text.index("\n}\n", start) + 2]

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="zc-putback-")
        self.addCleanup(shutil.rmtree, self.dir)
        self.agents = os.path.join(self.dir, "home", "Library", "LaunchAgents")
        os.makedirs(self.agents)
        self.agent_plist = os.path.join(self.agents, "dev.lumen.agent.plist")
        self.job_copy = os.path.join(self.dir, "work", "agent-job-installed.plist")
        os.makedirs(os.path.dirname(self.job_copy))
        write(self.job_copy, "the installer's file\n")
        self.calls = os.path.join(self.dir, "calls.log")

    def put_back(self):
        """job_file_put_back as z3.sh has it, after a z3_job_file whose restore wrote a file and
        whose job launchd runs from the usual place."""
        z3 = read(os.path.join(ROOT, "ci", "z3.sh"))
        script = "\n".join([
            # As z3.sh starts: no override of launchd's made yet (z3_login_item_again sets this
            # only once its own `launchctl disable` went through).
            'uid=501 agent=dev.lumen.agent agent_override_made=""',
            'agent_plist="$1" job_copy="$2" job_moved="$3" calls="$4"',
            # launchd: it has the job, loaded from the usual place, and runs its agent.
            'launchctl() { printf "launchctl %s\\n" "$*" >>"$calls"; }',
            'agent_job_path() { echo "$agent_plist"; }',
            'agent_job_pid() { echo 4242; }',
            'wait_no_agent() { return 0; }',
            'wait_agent() { echo 4242; }',
            self.function(z3, "login_item_put_back"),
            self.function(z3, "job_file_put_back"),
            "job_file_put_back",
            'echo "override made: ${agent_override_made:-no}" >>"$calls"',
        ])
        moved = os.path.join(self.dir, "work", "job-moved", "dev.lumen.agent.plist")
        done = subprocess.run(["bash", "-c", script, "put-back", self.agent_plist, self.job_copy, moved, self.calls],
                              capture_output=True, text=True, timeout=60)
        self.assertEqual(done.returncode, 0, done.stderr)
        return read(self.calls) if os.path.exists(self.calls) else ""

    def test_a_restored_file_that_is_not_the_installers_is_put_back(self):
        # The restore wrote a file that differs from the installer's (the failure z3_job_file's cmp
        # reports): "whatever z3_job_file got to", the installer's file is to be back for the steps
        # after it. It is left in place, and launchd keeps the job from it.
        write(self.agent_plist, "the app's rendering, not the installer's\n")
        self.put_back()
        self.assertEqual(read(self.agent_plist), "the installer's file\n")

    def test_putting_back_leaves_no_override_the_uninstall_step_does_not_know_of(self):
        # z3_job_file never switches the job off, yet its put-back runs `launchctl enable`, which
        # writes an override launchd keeps for good. The uninstall step allows that override only
        # when agent_override_made is set, which only z3_login_item_again does, after its own
        # disable went through: when that step stopped before it, this one leaves "left: an
        # override in launchd" behind for the uninstall step.
        write(self.agent_plist, "the installer's file\n")
        calls = self.put_back()
        if "launchctl enable" in calls:
            self.assertIn("override made: 1", calls)


class JobFileStepsTests(unittest.TestCase):
    """ci/z3.sh's launchd helpers run for real with a launchd of stubs that keeps a state: the
    job's path, whether launchd has it, and every call made of it (review fixes of 0.4.2)."""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="zc-jobsteps-")
        self.addCleanup(shutil.rmtree, self.dir)
        self.agents = os.path.join(self.dir, "home dir", "Library", "LaunchAgents")
        os.makedirs(self.agents)
        self.agent_plist = os.path.join(self.agents, "dev.lumen.agent.plist")
        self.job_copy = os.path.join(self.dir, "work", "agent-job-installed.plist")
        os.makedirs(os.path.dirname(self.job_copy))
        write(self.job_copy, "the installer's file\n")
        self.state = os.path.join(self.dir, "launchd")
        os.makedirs(self.state)
        self.calls = os.path.join(self.dir, "calls.log")

    def run_z3(self, body, override_made="", loaded_from=None):
        """BODY after z3.sh's own launchd helpers, with launchd played by stubs: `launchctl print`
        names the file the job was loaded from (LOADED_FROM; none: launchd does not have the job)."""
        if loaded_from is not None:
            write(os.path.join(self.state, "path"), loaded_from + "\n")
        z3 = read(os.path.join(ROOT, "ci", "z3.sh"))

        def function(text, name):
            # A function on one line, or one that ends with a line of its own.
            start = text.index("\n%s() {" % name) + 1
            line = text[start:text.index("\n", start)]
            if line.rstrip().endswith("}"):
                return line + "\n"
            return JobFilePutBackTests.function(text, name)

        launchctl = "\n".join([
            'launchctl() {',
            '  printf "launchctl %s\\n" "$*" >>"$calls"',
            '  case "$1" in',
            '    print)',
            '      [ -f "$launchd/path" ] || return 113',
            '      printf "gui/501/dev.lumen.agent = {\\n\\tpath = %s\\n\\tstate = running\\n\\tpid = 4242\\n\\tprogram = /x\\n}\\n" '
            '"$(cat "$launchd/path")" ;;',
            '    bootout) rm -f "$launchd/path" ;;',
            '    bootstrap) printf "%s\\n" "$3" >"$launchd/path" ;;',
            '  esac',
            '}',
        ])
        script = "\n".join([
            'uid=501 agent=dev.lumen.agent agent_override_made="%s"' % override_made,
            'agent_plist="$1" job_copy="$2" job_moved="$3" calls="$4" launchd="$5"',
            launchctl,
            'agent_pids() { [ -f "$launchd/path" ] && echo 4242; }',
            'wait_no_agent() { return 0; }',
            'wait_agent() { echo 4242; }',
            function(z3, "agent_job_pid"),
            function(z3, "agent_job_path"),
            function(z3, "login_item_put_back"),
            function(z3, "job_file_put_back"),
            body,
        ])
        moved = os.path.join(self.dir, "work", "job-moved", "dev.lumen.agent.plist")
        done = subprocess.run(["bash", "-c", script, "z3", self.agent_plist, self.job_copy, moved, self.calls, self.state],
                              capture_output=True, text=True, timeout=60)
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout, (read(self.calls) if os.path.exists(self.calls) else "")

    def test_the_jobs_path_is_read_whole_with_its_spaces(self):
        out, _ = self.run_z3('agent_job_path', loaded_from=self.agent_plist)
        self.assertEqual(out, self.agent_plist + "\n")
        self.assertIn(" ", self.agent_plist)
        out, _ = self.run_z3('agent_job_path; echo "pid=$(agent_job_pid)"', loaded_from="/Volumes/My Disk/a  b/dev.lumen.agent.plist")
        self.assertEqual(out, "/Volumes/My Disk/a  b/dev.lumen.agent.plist\npid=4242\n")
        os.remove(os.path.join(self.state, "path"))
        out, _ = self.run_z3('agent_job_path; echo "end"')
        self.assertEqual(out, "end\n")

    def test_putting_the_login_item_back_switches_on_only_what_this_run_switched_off(self):
        # Nothing switched off by this run: no `launchctl enable`, which leaves an override for good.
        _, calls = self.run_z3("login_item_put_back")
        self.assertNotIn("launchctl enable", calls)
        self.assertIn("launchctl bootstrap gui/501 %s" % self.agent_plist, calls)
        os.remove(self.calls)
        os.remove(os.path.join(self.state, "path"))
        # The Login Items step switched it off: switched on again.
        _, calls = self.run_z3("login_item_put_back", override_made="1")
        self.assertIn("launchctl enable gui/501/dev.lumen.agent", calls)

    def test_the_self_update_steps_failure_path_switches_nothing_on(self):
        # z3self.sh's self_hand_opened only boots the job out: its way back makes no override.
        z3self = read(os.path.join(ROOT, "ci", "z3self.sh"))
        hand = JobFilePutBackTests.function(z3self, "self_hand_opened")
        self.assertNotIn("launchctl enable", hand)
        self.assertIn("login_item_put_back", hand)

    def test_a_job_loaded_from_a_file_that_is_not_the_installers_is_loaded_again_from_the_installers(self):
        write(self.agent_plist, "the app's rendering, not the installer's\n")
        _, calls = self.run_z3("job_file_put_back", loaded_from=self.agent_plist)
        self.assertEqual(read(self.agent_plist), "the installer's file\n")
        self.assertEqual(os.stat(self.agent_plist).st_mode & 0o777, 0o644)
        # launchd holds what it loaded: it is booted out and loads the installer's file.
        self.assertIn("launchctl bootout gui/501/dev.lumen.agent", calls)
        self.assertTrue(calls.rstrip().endswith("launchctl bootstrap gui/501 %s" % self.agent_plist), calls)
        self.assertNotIn("launchctl enable", calls)

    def test_the_installers_file_in_place_and_loaded_is_left_alone(self):
        write(self.agent_plist, "the installer's file\n")
        _, calls = self.run_z3("job_file_put_back", loaded_from=self.agent_plist)
        self.assertNotIn("bootout", calls)
        self.assertNotIn("bootstrap", calls)
        self.assertNotIn("enable", calls)

    def test_a_missing_file_is_put_back_and_loaded(self):
        _, calls = self.run_z3("job_file_put_back")
        self.assertEqual(read(self.agent_plist), "the installer's file\n")
        self.assertIn("launchctl bootstrap gui/501 %s" % self.agent_plist, calls)


class RunModeTests(TreeTestCase):
    def test_z3_mode_runs_the_end_to_end_with_the_builds_own_installer(self):
        folder, name, _ = self.tree.make_artifact(version="0.1.0")
        # What cmd_test needs of a Mac to unpack the build: a ditto that leaves an app.
        write(os.path.join(self.tree.bin, "ditto"),
              '#!/bin/bash\nmkdir -p "$4/ZoneCloak.app/Contents/MacOS" && printf "#!/bin/bash\\n" >"$4/ZoneCloak.app/Contents/MacOS/zonecloak" '
              '&& chmod 755 "$4/ZoneCloak.app/Contents/MacOS/zonecloak"\n', 0o755)
        write(os.path.join(self.tree.root, "ci", "z3.sh"),
              '#!/bin/bash\nprintf "z3 app=%s dist=%s id=%s\\n" "$ZC_APP" "$ZC_DIST" "$ZC_BUILD_ID" >>"$STUB_STATE/calls.log"\n', 0o755)
        write(os.path.join(self.tree.root, "ci", "realchain.sh"), "#!/bin/bash\nexit 0\n", 0o755)
        done = self.tree.run("ci/run.sh", "test", ZC_MODE="z3")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.tree.calls("z3 "), ["z3 app=%s/dist/apps/x27/ZoneCloak.app dist=%s id=x27" % (self.tree.root, folder)])

    def test_full_mode_runs_z3_in_place_of_the_0_2_end_to_end(self):
        text = read(os.path.join(ROOT, "ci", "run.sh"))
        full = text[text.index("      full)"):text.index("      *)     ZC_APP")]
        self.assertIn("ci/z3.sh", full)
        self.assertNotIn("ci/e2e.sh", full)
        self.assertNotIn("ci/s11.sh", full)
        self.assertLess(full.index("test_scripts.py"), full.index("ci/z3.sh"), "the fake Mac before the real one")

    def test_published_check_asks_the_system_helper_and_finds_none_of_it_afterwards(self):
        text = read(os.path.join(ROOT, "ci", "run.sh"))
        self.assertIn('step "the system helper answers" published_helper', text)
        left = text[text.index("published_nothing_left() {"):]
        left = left[:left.index("\n}\n")]
        for path in ("/Library/PrivilegedHelperTools/dev.lumen.helper", "/Library/LaunchDaemons/dev.lumen.helper.plist",
                     '"/Library/Application Support/dev.lumen.helper"', "dev.lumen.agent.plist", "dev.lumen.helper.manage"):
            self.assertIn(path, left)


    def test_published_check_measures_a_fresh_installs_default_fixes(self):
        # z3 updates from the last release, which keeps that release's choice of fixes; the one
        # fresh install CI makes is this one, so it is where 0.4.5's defaults are measured: the
        # router block applied (pf on a real Mac) and the neutral time server wanted.
        text = read(os.path.join(ROOT, "ci", "run.sh"))
        step = 'step "a fresh install turns its default fixes on" published_fresh_fixes'
        self.assertIn(step, text)
        self.assertLess(text.index('step "the system helper answers" published_helper'), text.index(step))
        self.assertLess(text.index(step), text.index('step "uninstall with the released uninstaller"'))
        body = text[text.index("published_fresh_fixes() {"):]
        body = body[:body.index("\n}\n")]
        self.assertIn("admin status --json", body)
        self.assertIn("routerAddressQueriesBlocked", body)
        self.assertIn("neutralTimeServer", body)
        self.assertIn("'applied'", body)

ZONELAB = os.path.join(ROOT, "ci", "spike", "zonelab.py")


class SystemZoneScriptTests(unittest.TestCase):
    def test_spike_runs_the_system_zone_experiments_and_puts_the_link_back_last(self):
        text = read(os.path.join(ROOT, "ci", "spike.sh"))
        self.assertLess(text.index('. "$ZC_ROOT/ci/pagelib.sh"'), text.index('. "$ZC_ROOT/ci/spike/zone.sh"'))
        trap = [line for line in text.splitlines() if line.startswith("trap ") and line.rstrip().endswith(" EXIT")]
        self.assertEqual(len(trap), 1)
        # After restore_system_zone, which can only put back a name systemsetup takes (GMT for UTC).
        self.assertIn("restore_system_zone; zs_cleanup;", trap[0])
        loop = text[text.index("for experiment in $experiments; do"):]
        # The lab records E2 and E3 at the place of the first: a later "budget used up" must not overwrite them.
        self.assertLess(loop.index('case " $zs_done " in *" $experiment "*) continue ;; esac'), loop.index("if out_of_time; then"))
        for entry in ("E1) zs_e1 ;;", "E2|E3) zs_lab ;;", "E5) zs_e5 ;;"):
            self.assertIn(entry, loop)

    def test_zone_script_uses_nothing_newer_than_bash_3_2(self):
        import re
        import test_scripts
        path = os.path.join(ROOT, "ci", "spike", "zone.sh")
        for number, line in test_scripts.code_lines(path):
            for pattern, what in test_scripts.NOT_FOR_BASH_3_2 + test_scripts.NOT_ON_MACOS:
                self.assertIsNone(re.search(pattern, line), "zone.sh:%d uses %s: %s" % (number, what, line.strip()))
            self.assertIsNone(re.search(r"\$[A-Za-z_][A-Za-z0-9_]*[^\x00-\x7f]", line), "zone.sh:%d" % number)

    def test_every_wait_of_the_zone_script_has_a_bound(self):
        # `wait` blocks for as long as the child runs; only zs_reap may call it, after its own bounded loop.
        path = os.path.join(ROOT, "ci", "spike", "zone.sh")
        text = read(path)
        reap = text[text.index("zs_reap() {"):]
        reap = reap[:reap.index("\n}\n")]
        waits = [line for line in text.splitlines() if not line.lstrip().startswith("#")
                 and __import__("re").search(r"(^|[;&|]|\bthen\b|\bdo\b)\s*wait\b", line)]
        self.assertEqual(waits, ['  wait "$pid" 2>/dev/null'])
        self.assertIn('wait "$pid" 2>/dev/null', reap)

    def test_every_process_stopped_here_is_continued_by_zs_thaw_first_thing_at_exit(self):
        # A job cut off between SIGSTOP and SIGCONT must not leave a frozen app or a frozen Safari behind.
        import re
        text = read(os.path.join(ROOT, "ci", "spike", "zone.sh"))
        functions = dict(re.findall(r"(?ms)^(zs_\w+)\(\) \{\n(.*?)^\}\n", text))
        thaw = functions["zs_thaw"]
        stopping = sorted(name for name, body in functions.items() if "kill -STOP" in body)
        self.assertEqual(stopping, ["zs_stop_targets", "zs_webkit_freeze"])
        # zs_stop_targets writes into the file zs_freeze gives it: frozen-pids.txt.
        self.assertIn('>>"$file"', functions["zs_stop_targets"])
        self.assertIn('>>"$zs_work/webkit-pids.txt"', functions["zs_webkit_freeze"])
        self.assertIn('"$zs_work/frozen-pids.txt" "$zs_work/webkit-pids.txt"', thaw)
        cleanup = functions["zs_cleanup"].strip().splitlines()
        self.assertEqual(cleanup[1].strip(), "zs_thaw")
        # The stop of Safari is written down before its signal can leave it stopped.
        webkit = functions["zs_webkit_freeze"]
        self.assertLess(webkit.index(': >"$zs_work/webkit-pids.txt"'), webkit.index("kill -STOP"))
        self.assertLess(webkit.index("kill -STOP"), webkit.index("kill -CONT"))
        self.assertIn(functions["zs_stop_targets"].count("kill -STOP"), (1,))
        self.assertIn('zs_stop_targets "$zs_work/frozen-pids.txt"', functions["zs_freeze"])

    def test_spike_with_nothing_planned_cleans_up_quietly(self):
        tree = Tree()
        self.addCleanup(tree.destroy)
        plan = tree.plan()
        plan["experiments"] = []
        tree.set_plan(plan)
        done = tree.run("bash", "ci/spike.sh", ZC_APP=os.path.join(tree.base, "NoApp.app"))
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertNotIn("unbound variable", done.stderr)
        self.assertFalse(os.path.exists(os.path.join(tree.results, "data", "zone-restore-exact.txt")),
                         "the zone was not touched, so it is not put back either")


class SystemZoneAnalysisTests(unittest.TestCase):
    def setUp(self):
        import zonedata
        self.data = zonedata
        self.folder = os.path.realpath(tempfile.mkdtemp(prefix="zc-zonelab-"))
        self.addCleanup(shutil.rmtree, self.folder)

    def analyse(self, kind, env=None):
        done = subprocess.run(["python3", ZONELAB, kind, self.folder], capture_output=True, text=True, timeout=120,
                              env=dict(os.environ, **(env or {})))
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stderr, "")
        verdicts = {}
        for line in done.stdout.splitlines():
            identifier, value, text = line.split("|", 2)
            verdicts[identifier] = (value, text)
        return verdicts

    def lab(self, **knobs):
        self.data.make_lab(self.folder, **knobs)
        return self.analyse("lab")

    def test_daemon_change_that_moves_every_observer_passes(self):
        verdicts = self.lab()
        for identifier in ("E2", "E2a", "E2b", "E2c", "E2-layers", "E2-freeze", "E2-freeze-webkit", "E3", "E3-B1", "E3-B2",
                           "E3-C", "E3-D"):
            self.assertEqual(verdicts[identifier][0], "PASS", (identifier, verdicts[identifier]))
        self.assertIn("session control E2-0 PASS, E3A PASS", verdicts["E2"][1])

    def test_slowness_that_hits_every_writer_is_like_the_session_and_reported_by_layer(self):
        # Chrome needs 12 s for every change, the session's own as well: no writer does worse than the
        # session, so the variants pass and say so; that Chrome is late for every writer is E2-layers' finding.
        verdicts = self.lab(slow={"chrome-main": 12, "chrome-worker": 12})
        for identifier in ("E2", "E2a", "E2b", "E2c", "E3", "E3-B1", "E3-B2"):
            self.assertEqual(verdicts[identifier][0], "PASS", (identifier, verdicts[identifier]))
        self.assertIn("like the session's own changes", verdicts["E2a"][1])
        self.assertIn("not within 10s here either: Chrome[page,worker] (late)", verdicts["E2a"][1])
        self.assertEqual(verdicts["E2-layers"][0], "FAIL")
        self.assertIn("late for every writer (10-30s): Chrome[page,worker]", verdicts["E2-layers"][1])
        self.assertNotIn("follow no writer", verdicts["E2-layers"][1])

    def test_layer_that_follows_no_writer_does_not_make_every_variant_inconclusive(self):
        # A long-lived worker that never re-reads the zone, after nobody's change: E2 can still decide the
        # writing method, and the worker gets a line of its own.
        steps = {"E2-0", "E2a", "E2b", "E2c", "E3A", "E3B", "E3B1", "E3B2"}
        verdicts = self.lab(never={"safari-worker": steps})
        for identifier in ("E2", "E2a", "E2b", "E2c", "E3", "E3-B1", "E3-B2"):
            self.assertEqual(verdicts[identifier][0], "PASS", (identifier, verdicts[identifier]))
            self.assertIn("Safari[worker] (not-followed)", verdicts[identifier][1])
        self.assertEqual(verdicts["E2-layers"][0], "FAIL")
        self.assertIn("follow no writer within 30s: Safari[worker]", verdicts["E2-layers"][1])

    def test_daemon_change_missed_by_a_layer_that_follows_the_session_still_fails(self):
        # Like the session is no excuse for doing worse: the worker follows every session change, not E2a.
        verdicts = self.lab(never={"safari-worker": {"E2a"}})
        self.assertEqual(verdicts["E2a"][0], "FAIL")
        self.assertIn("not this one within 10s: Safari[worker]", verdicts["E2a"][1])
        self.assertEqual(verdicts["E2-layers"][0], "PASS")

    def test_slower_than_a_session_that_was_late_itself_is_no_failure(self):
        # Late after the session's changes, not followed within the window after the daemon's: a later turn
        # of the same delay cannot be told from "never", so this is no reading, not a FAIL.
        verdicts = self.lab(slow={"firefox-main": 14}, never={"firefox-main": {"E2a"}})
        self.assertEqual(verdicts["E2a"][0], "INCONCLUSIVE")
        self.assertIn("no clear reading from Firefox[page]", verdicts["E2a"][1])
        self.assertEqual(verdicts["E2b"][0], "PASS")

    def test_one_stale_reading_and_then_silence_is_not_a_failure(self):
        verdicts = self.lab(thin="app-foundation")
        self.assertEqual(verdicts["E2a"][0], "INCONCLUSIVE")
        self.assertIn("no clear reading from Foundation[app]", verdicts["E2a"][1])

    def test_browsers_that_never_report_never_pass(self):
        verdicts = self.lab(notick=True)
        for identifier in ("E2", "E2a", "E2b", "E2c", "E2-freeze", "E3", "E3-B1", "E3-B2"):
            self.assertEqual(verdicts[identifier][0], "INCONCLUSIVE", (identifier, verdicts[identifier]))

    def test_apps_that_miss_only_the_daemons_change_fail_and_are_named_by_layer(self):
        names = ("app-foundation", "cli-foundation", "chrome-main", "chrome-worker", "firefox-main", "firefox-worker",
                 "safari-main", "safari-worker")
        verdicts = self.lab(never={name: {"E2a"} for name in names})
        self.assertEqual(verdicts["E2a"][0], "FAIL")
        self.assertEqual(verdicts["E2"][0], "FAIL")
        self.assertIn("not this one within 10s: Foundation[app,cli] Chrome[page,worker] Firefox[page,worker] Safari[page,worker]",
                      verdicts["E2a"][1])
        self.assertIn("followed: libc[app,runloop,no-runloop] new process[date]", verdicts["E2a"][1])
        self.assertEqual(verdicts["E2b"][0], "PASS")

    def test_frozen_apps_that_stay_behind_after_the_thaw_fail_the_freeze_check(self):
        verdicts = self.lab(frozen_never=True)
        self.assertEqual(verdicts["E2"][0], "PASS")
        self.assertEqual(verdicts["E2-freeze"][0], "FAIL")
        self.assertIn("SIGSTOP checked", verdicts["E2-freeze"][1])

    def test_freeze_that_stopped_nothing_proves_nothing(self):
        # Nothing was stopped, and the "frozen" observers simply ran on and followed: not a PASS.
        verdicts = self.lab(unfrozen=True)
        self.assertEqual(verdicts["E2-freeze"][0], "INCONCLUSIVE", verdicts["E2-freeze"])
        self.assertIn("frozen[app-Foundation,app-libc,Chrome-page,Chrome-worker] in E2-0, E2a, E2b, E2c, E3A: nothing was stopped",
                      verdicts["E2-freeze"][1])

    def test_frozen_observers_that_kept_reporting_were_not_frozen(self):
        # The record says stopped, the observers say otherwise: they reported until the thaw.
        verdicts = self.lab(frozen_keep_reporting=True)
        self.assertEqual(verdicts["E2-freeze"][0], "INCONCLUSIVE", verdicts["E2-freeze"])
        self.assertIn("reported", verdicts["E2-freeze"][1])
        self.assertIn("while it should have been stopped", verdicts["E2-freeze"][1])

    def test_browser_stopped_without_its_renderer_is_not_frozen(self):
        verdicts = self.lab(partial_freeze=True)
        self.assertEqual(verdicts["E2-freeze"][0], "INCONCLUSIVE", verdicts["E2-freeze"])
        self.assertIn("frozen[Chrome-page,Chrome-worker] in E2-0, E2a, E2b, E2c, E3A: 1 of its processes still ran after SIGSTOP",
                      verdicts["E2-freeze"][1])
        self.assertNotIn("app-Foundation", verdicts["E2-freeze"][1].split("not covered")[0])

    def test_page_that_ran_while_its_reports_waited_for_the_thaw_was_not_frozen(self):
        # Its reports arrive after SIGCONT, but by the page's own clock they were read during the stop.
        verdicts = self.lab(frozen_queued=True)
        self.assertEqual(verdicts["E2-freeze"][0], "INCONCLUSIVE", verdicts["E2-freeze"])
        self.assertIn("frozen[Chrome-page,Chrome-worker]", verdicts["E2-freeze"][1])

    def test_freeze_check_says_webkit_is_not_covered(self):
        self.data.make_lab(self.folder)
        verdicts = self.analyse("lab")
        self.assertIn("not covered: WebKit (Safari, WKWebView apps)", verdicts["E2-freeze"][1])
        summary = json.loads(read(os.path.join(self.folder, "e2-summary.json")))
        self.assertTrue(any(entry.startswith("WebKit (Safari, WKWebView apps)") for entry in summary["notCovered"]))

    def test_webkit_page_that_runs_while_safari_is_stopped_fails(self):
        verdicts = self.lab(webkit_runs=True)
        self.assertEqual(verdicts["E2-freeze-webkit"][0], "FAIL")
        self.assertIn("leaves WebKit's page processes running", verdicts["E2-freeze-webkit"][1])
        self.assertIn("2 of them outside Safari's process tree", verdicts["E2-freeze-webkit"][1])

    def test_webkit_page_without_readings_around_the_stop_is_inconclusive(self):
        for knobs, words in (({"webkit_silent_before": True}, "did not report in the 3 s before the stop"),
                             ({"webkit_skip": True}, "not run: Safari is not installed"),
                             ({"notick": True}, "did not report in the 3 s before the stop")):
            with self.subTest(**knobs):
                verdicts = self.lab(**knobs)
                self.assertEqual(verdicts["E2-freeze-webkit"][0], "INCONCLUSIVE", verdicts["E2-freeze-webkit"])
                self.assertIn(words, verdicts["E2-freeze-webkit"][1])
                shutil.rmtree(self.folder)
                os.makedirs(self.folder)

    def test_freeze_record_tells_stopped_from_running_and_finds_what_was_missed(self):
        stopped = subprocess.Popen(["sleep", "30"])
        running = subprocess.Popen(["sleep", "30"])
        for process in (stopped, running):
            self.addCleanup(process.wait, 10)
            self.addCleanup(process.kill)
        os.kill(stopped.pid, signal.SIGSTOP)
        self.addCleanup(os.kill, stopped.pid, signal.SIGCONT)
        listed = os.path.join(self.folder, "stopped.txt")
        scan = os.path.join(self.folder, "scan.txt")
        with open(listed, "w", encoding="utf-8") as handle:
            handle.write("%d\tprobe-frozen\t1\n" % stopped.pid)
        with open(scan, "w", encoding="utf-8") as handle:
            handle.write("%d\tprobe-frozen\n%d\tchrome-frozen\n" % (stopped.pid, running.pid))
        deadline = time.time() + 5
        while time.time() < deadline:
            done = subprocess.run(["python3", ZONELAB, "freeze-record", listed, scan, "100.5", "101.0"], capture_output=True,
                                  text=True, timeout=30)
            record = json.loads(done.stdout)
            if record["pids"] and record["pids"][0]["state"].startswith("T"):
                break
            time.sleep(0.1)
        self.assertEqual(record["count"], 1)
        self.assertEqual(record["tDone"], 101.0)
        self.assertEqual([entry["pid"] for entry in record["pids"]], [stopped.pid])
        self.assertTrue(record["pids"][0]["state"].startswith("T"), record)
        self.assertEqual(record["pids"][0]["name"], "sleep")
        self.assertEqual([(entry["pid"], entry["group"]) for entry in record["missed"]], [(running.pid, "chrome-frozen")])

    def test_tick_server_keeps_the_pages_own_clock(self):
        import urllib.request
        state = os.path.join(self.folder, "state.json")
        log = os.path.join(self.folder, "ticks.jsonl")
        server = subprocess.Popen(["python3", os.path.join(ROOT, "ci", "spike", "tickserver.py"), "serve", "--state", state,
                                   "--log", log, "--seconds", "20"])
        self.addCleanup(server.wait, 30)
        self.addCleanup(server.terminate)
        deadline = time.time() + 15
        while not os.path.exists(state) and time.time() < deadline:
            time.sleep(0.1)
        page = subprocess.run(["python3", os.path.join(ROOT, "ci", "spike", "tickserver.py"), "url", state, "e23-safari"],
                              capture_output=True, text=True, timeout=30).stdout.strip()
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        self.assertIn("&c=\" + Date.now()", opener.open(page, timeout=10).read().decode("utf-8"))
        base = page.split("?")[0]
        for clock in ("1796100000123", "junk"):
            opener.open(base + "t?run=e23-safari&src=main&seq=1&zone=Asia%2FTokyo&off=-540&vis=visible&c=" + clock, timeout=10)
        rows = [json.loads(line) for line in read(log).splitlines()]
        self.assertEqual([row["c"] for row in rows], [1796100000.123, None])

    def test_watcher_that_could_not_be_built_drops_its_rows_only(self):
        verdicts = self.lab(notzwatch=True)
        self.assertEqual(verdicts["E2"][0], "PASS")
        self.assertIn("tzwatch left out: zcspike-tzwatch was not built", verdicts["E2"][1])
        self.assertIn("not observable", verdicts["E3-C"][1])

    def test_trick_watcher_whose_tz_came_too_late_is_inconclusive(self):
        self.assertEqual(self.lab(trick_late=True)["E3-C"][0], "INCONCLUSIVE")

    def test_trick_that_an_explicit_reset_does_not_show_is_inconclusive(self):
        verdicts = self.lab(trick_blind=True)
        self.assertEqual(verdicts["E3-C"][0], "INCONCLUSIVE")
        self.assertIn("resetSystemTimeZone", verdicts["E3-C"][1])

    def test_a_post_that_did_not_happen_is_no_reading(self):
        verdicts = self.lab(post_failed=True)
        self.assertEqual(verdicts["E3-C"][0], "INCONCLUSIVE")
        self.assertIn("the post itself failed", verdicts["E3-C"][1])

    def test_direct_write_that_foundation_misses_fails_and_the_post_is_measured_apart(self):
        verdicts = self.lab(never={"app-foundation": {"E3B"}, "cli-foundation": {"E3B"}})
        self.assertEqual(verdicts["E3"][0], "FAIL")
        self.assertEqual(verdicts["E3-B1"][0], "PASS")

    def test_asuser_that_did_not_reach_the_gui_session_answers_nothing(self):
        verdicts = self.lab(context={"E2b": {"asuserManagername": "Background"}})
        self.assertEqual(verdicts["E2b"][0], "INCONCLUSIVE")
        self.assertIn("did not reach the Aqua session", verdicts["E2b"][1])

    def test_daemon_that_cannot_move_the_link_fails(self):
        verdicts = self.lab(link_fails={"E2a"})
        self.assertEqual(verdicts["E2a"][0], "FAIL")
        self.assertIn("the link did not change", verdicts["E2a"][1])

    def test_watching_ends_once_everybody_follows_and_runs_its_length_for_a_straggler(self):
        import time
        for slow, expected in (({}, "settled"), ({"chrome-main": 40, "chrome-worker": 40}, "window")):
            with self.subTest(slow=slow):
                self.data.make_lab(self.folder, slow=slow)
                steps = [json.loads(line) for line in read(os.path.join(self.folder, "e23-steps.jsonl")).splitlines()]
                step = [entry for entry in steps if entry["id"] == "E2a"][0]
                cut = step["tLink"] + 15            # what the files hold 15 s after the change, as they would live
                for name, when in (("e23-probes.jsonl", lambda line: json.loads(line)["t"]),
                                   ("e23-watch.jsonl", lambda line: json.loads(line)["t"]),
                                   ("e23-ticks.jsonl", lambda line: json.loads(line)["t"]),
                                   ("e23-cloop.txt", lambda line: float(line.split()[0])),
                                   ("e23-date.txt", lambda line: float(line.split()[0]))):
                    path = os.path.join(self.folder, name)
                    rows = [line for line in read(path).splitlines() if line.strip() and when(line) < cut]
                    with open(path, "w", encoding="utf-8") as handle:
                        handle.write("\n".join(rows) + "\n")
                thaw = os.path.join(self.folder, "thaw.txt")
                with open(thaw, "w", encoding="utf-8") as handle:
                    handle.write("%.3f\n" % step["tThaw"])
                started = time.time()
                done = subprocess.run(["python3", ZONELAB, "settle", self.folder, step["target"], str(step["t0"]), str(step["tLink"]),
                                       thaw, "%.3f" % (time.time() + 3)], capture_output=True, text=True, timeout=60)
                self.assertEqual(done.stdout.strip(), expected)
                self.assertLess(time.time() - started, 10)

    def e1(self, **knobs):
        self.data.make_e1(self.folder, **knobs)
        zones = os.path.join(self.folder, "zones")
        os.makedirs(os.path.join(zones, "Asia"))
        for name in ("Asia/Tokyo", "Asia/Kolkata", "Asia/Calcutta", "GMT", "UTC"):
            with open(os.path.join(zones, name), "wb") as handle:
                handle.write(b"TZif2" + name.encode())
        with open(os.path.join(zones, "zone1970.tab"), "w", encoding="utf-8") as handle:
            handle.write("JP\t+3541+13946\tAsia/Tokyo\nIN\t+2232+08822\tAsia/Kolkata\n")
        return self.analyse("e1", {"ZC_ZONE_FILES_FOR_TESTS": zones})["E1"]

    def test_e1_rests_on_what_tzlinkd_did_not_on_who_holds_the_entitlement(self):
        value, text = self.e1(entitled=False)
        self.assertEqual(value, "PASS", text)
        self.assertIn("systemsetup=False", text)

    def test_e1_fails_when_somebody_else_writes_the_link_or_the_preboot_copy_stays(self):
        self.assertEqual(self.e1(entitled=False, runs=(2, 2), writers=("systemsetup",))[0], "FAIL")
        shutil.rmtree(self.folder)
        self.assertEqual(self.e1(preboot_follows=False)[0], "FAIL")

    def test_e1_that_saw_no_mechanism_is_inconclusive(self):
        self.assertEqual(self.e1(runs=(3, 3), fs_ran=False)[0], "INCONCLUSIVE")

    def e5(self, **knobs):
        self.data.make_e5(self.folder, **knobs)
        return self.analyse("e5")["E5"]

    def test_e5_passes_only_when_what_root_sees_is_denied_to_the_sandbox(self):
        self.assertEqual(self.e5()[0], "PASS")

    def test_e5_tests_the_log_on_its_own_line_when_systemsetup_leaves_none(self):
        value, text = self.e5(root_lines=0, marker_lines=1)
        self.assertEqual(value, "PASS", text)
        self.assertIn("root 0+1", text)

    def test_e5_without_anything_to_read_is_inconclusive(self):
        for knobs in ({"marker": False}, {"root_lines": 0, "marker_lines": 0}, {"running": False}):
            with self.subTest(**knobs):
                value, text = self.e5(**knobs)
                self.assertEqual(value, "INCONCLUSIVE", text)
                shutil.rmtree(self.folder)
                os.makedirs(self.folder)

    def test_e5_fails_on_what_the_sandbox_can_read(self):
        value, text = self.e5(boxed_log=2)
        self.assertEqual(value, "FAIL")
        self.assertIn("unified log (log show)", text)

    def test_published_e5_reports_name_no_volume_and_no_address(self):
        self.data.make_e5(self.folder)
        path = os.path.join(self.folder, "e5-traces-sandboxed.json")
        report = json.loads(read(path))
        report["preboot"]["error"] = "/System/Volumes/Preboot/0A1B2C3D-0000-1111-2222-333344445555 from 192.0.2.7"
        with open(path, "w", encoding="utf-8") as handle:
            json.dump(report, handle)
        self.analyse("e5")
        summary = read(os.path.join(self.folder, "e5-summary.json"))
        self.assertNotIn("0A1B2C3D-0000-1111-2222-333344445555", summary)
        self.assertNotIn("192.0.2.7", summary)


# ---------------------------------------------------------------------------------------------
# 0.4.0: the update scenario's archives, the stand-in for GitHub, Mullvad, the real chain
# ---------------------------------------------------------------------------------------------

# What ci/package.sh needs of a Mac, enough for it to run through on Linux: a build folder with
# three programs, a codesign that reports a code hash made of the file's bytes, a ditto that zips.
PACKAGE_STUBS = {
    "swift": '#!/bin/bash\ncase "$*" in *--show-bin-path*) echo "$FAKE_BIN" ;; *) echo "Swift version 6.x" ;; esac\n',
    "codesign": """#!/bin/bash
last="${@: -1}"
case " $* " in
  *" -dvvv "*) printf 'Executable=%s\\nCodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1\\n' "$last" >&2
     printf 'CDHash=%s\\n' "$(cat "$last" "$last/Contents/MacOS/zonecloak" "$last/Contents/Info.plist" 2>/dev/null | shasum | cut -c1-40)" >&2 ;;
  *" --entitlements - "*) case "$last" in *ZoneCloak.app) echo "[Key] com.apple.security.automation.apple-events" ;; esac ;;
esac
exit 0
""",
    "plutil": "#!/bin/bash\nexit 0\n",
    "iconutil": '#!/bin/bash\nwhile [ "$#" -gt 1 ]; do [ "$1" = -o ] && { echo icns >"$2"; exit 0; }; shift; done\n',
    "ditto": """#!/bin/bash
python3 - "${@: -2}" <<'PY'
import os, sys, zipfile
src, dst = sys.argv[1:3]
parent = os.path.dirname(os.path.abspath(src))
with zipfile.ZipFile(dst, "w") as z:
    for d, _, files in os.walk(src):
        for f in sorted(files):
            p = os.path.join(d, f)
            z.write(p, os.path.relpath(p, parent))
PY
""",
}
PACKAGE_BINARIES = {
    # make-icon: the icon set and the Icon Composer document, as the app writes them.
    "zonecloak": '#!/bin/bash\n[ "$1" = make-icon ] && { mkdir -p "$3/ZoneCloak.iconset" "$3/ZoneCloak.icon/Assets"; '
                 'for n in 16x16 32x32 128x128 512x512; do echo png >"$3/ZoneCloak.iconset/icon_$n.png"; done; '
                 'echo "{\\"appearance\\": \\"dark\\"}" >"$3/ZoneCloak.icon/icon.json"; echo png >"$3/ZoneCloak.icon/Assets/layer-1.png"; '
                 'echo png >"$3/ZoneCloak.icon/Assets/background.png"; '
                 'mkdir -p "$3/plain/ZoneCloak.icon/Assets"; echo "{}" >"$3/plain/ZoneCloak.icon/icon.json"; '
                 'echo png >"$3/plain/ZoneCloak.icon/Assets/layer-1.png"; }\nexit 0\n',
    "zonecloakd": "#!/bin/bash\necho helper\n",
    "zcprobe": "#!/bin/bash\necho probe\n",
}
Z3040 = os.path.join(ROOT, "ci", "z3040.py")


def blob(path):
    with open(path, "rb") as handle:
        return handle.read()


def statement_of(bundle_path):
    bundle = json.loads(read(bundle_path))
    statement = json.loads(base64.b64decode(bundle["dsseEnvelope"]["payload"]))
    subject = statement["subject"][0]
    return subject["name"], subject["digest"]["sha256"]


class PackageTreeTestCase(TreeTestCase):
    """The tree with what ci/package.sh reads, and a Mac's tools stubbed for it."""

    def setUp(self):
        super().setUp()
        shutil.copytree(os.path.join(ROOT, "packaging"), os.path.join(self.tree.root, "packaging"))
        # The licence text the app shows in About ZoneCloak (ci/package.sh copies it in).
        shutil.copy(os.path.join(ROOT, "LICENSE"), os.path.join(self.tree.root, "LICENSE"))
        shutil.copy(os.path.join(ROOT, "THIRD-PARTY-NOTICES.txt"), os.path.join(self.tree.root, "THIRD-PARTY-NOTICES.txt"))
        self.stubs = os.path.join(self.tree.base, "package-stubs")
        self.binaries = os.path.join(self.tree.base, "package-bin")
        for folder, table in ((self.stubs, PACKAGE_STUBS), (self.binaries, PACKAGE_BINARIES)):
            for name, text in table.items():
                write(os.path.join(folder, name), text, 0o755)

    def package_run(self, *command, **changes):
        changes.setdefault("PATH", self.stubs + ":" + self.tree.env["PATH"])
        changes.setdefault("FAKE_BIN", self.binaries)
        return self.tree.run(*command, **changes)

    def path(self, *parts):
        return os.path.join(self.tree.root, *parts)


class PackageForTheUpdateTests(PackageTreeTestCase):
    def test_the_release_archive_is_made_as_before(self):
        done = self.package_run("bash", "ci/package.sh", "x27")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        version = read(self.path("VERSION")).strip()
        self.assertTrue(os.path.isfile(self.path("dist", "out", "ZoneCloak-%s-x27.zip" % version)))
        self.assertTrue(os.path.isfile(self.path("dist", "out", "install.sh")))

    def test_another_version_goes_to_a_folder_of_its_own_and_never_to_dist_out(self):
        for out in ("", "dist/out", "dist/out/", "./dist/out", self.path("dist", "out")):
            done = self.package_run("bash", "ci/package.sh", "x27", ZC_PACKAGE_VERSION="9.0.0", ZC_PACKAGE_OUT=out)
            self.assertEqual(done.returncode, 2, out)
            self.assertIn("never to dist/out", done.stderr)
        self.assertFalse(os.path.exists(self.path("dist", "out")))
        for version in ("9.0", "9.0.0;rm", "x.y.z"):
            done = self.package_run("bash", "ci/package.sh", "x27", ZC_PACKAGE_VERSION=version, ZC_PACKAGE_OUT="dist/e2e-work/x")
            self.assertEqual(done.returncode, 2, version)
        done = self.package_run("bash", "ci/package.sh", "x27", ZC_PACKAGE_VERSION="9.0.0", ZC_PACKAGE_OUT="dist/e2e-work/x",
                                ZC_PACKAGE_HELPER="/nonexistent/helper")
        self.assertEqual(done.returncode, 2)

    def test_another_version_and_another_helper(self):
        done = self.package_run("bash", "ci/package.sh", "x27", ZC_PACKAGE_VERSION="9.0.1", ZC_PACKAGE_OUT="dist/e2e-work/9.0.1",
                                ZC_PACKAGE_HELPER="/bin/false")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        import zipfile
        with zipfile.ZipFile(self.path("dist", "e2e-work", "9.0.1", "ZoneCloak-9.0.1-x27.zip")) as archive:
            helper = archive.read("ZoneCloak.app/Contents/Library/Helpers/dev.lumen.helper")
            info = archive.read("ZoneCloak.app/Contents/Info.plist").decode()
        self.assertEqual(helper, blob("/bin/false"))
        self.assertRegex(info, r"<key>ZCVersion</key>\s*<string>9\.0\.1</string>")
        self.assertFalse(os.path.exists(self.path("dist", "out")))


# xcrun actool as the build could meet it: one that compiles the document (and, as actool does for
# a deployment target below 26, leaves an .icns beside the Assets.car), one that fails with a
# message, and one that says nothing went wrong but writes no Assets.car.
ACTOOL = {
    "compiles": """#!/bin/bash
printf 'xcrun %s\\n' "$*" >>"$STUB_STATE/calls.log"
[ "$1" = actool ] || exit 64
out=''; plist=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --compile) out="$2"; shift ;;
    --output-partial-info-plist) plist="$2"; shift ;;
  esac
  shift
done
echo "/* com.apple.actool.compilation-results */"
echo "$out/Assets.car"
echo car >"$out/Assets.car"
echo actool-icns >"$out/ZoneCloak.icns"
[ -z "$plist" ] || echo '<plist><dict><key>CFBundleIconName</key><string>ZoneCloak</string></dict></plist>' >"$plist"
exit 0
""",
    "fails": """#!/bin/bash
printf 'xcrun %s\\n' "$*" >>"$STUB_STATE/calls.log"
echo "/* com.apple.actool.errors */" >&2
echo "ZoneCloak.icon: error: The document could not be read: unknown key in icon.json" >&2
exit 1
""",
    # One that refuses the document with the dark appearance and compiles the plain one.
    "refuses appearances": """#!/bin/bash
printf 'xcrun %s\\n' "$*" >>"$STUB_STATE/calls.log"
if grep -q appearance "$2/icon.json"; then
  echo "/* com.apple.actool.errors */" >&2
  echo "ZoneCloak.icon: error: unknown key fill-specializations" >&2
  exit 1
fi
out=''
while [ "$#" -gt 0 ]; do
  [ "$1" = --compile ] && { out="$2"; shift; }
  shift
done
echo car >"$out/Assets.car"
exit 0
""",
    "writes nothing": """#!/bin/bash
printf 'xcrun %s\\n' "$*" >>"$STUB_STATE/calls.log"
echo "/* com.apple.actool.compilation-results */"
exit 0
""",
}


class LayeredIconPackageTests(PackageTreeTestCase):
    """ci/package.sh compiles the Icon Composer document with actool into Assets.car and names it in
    Info.plist (CFBundleIconName) only when that worked; otherwise the bundle has the plain .icns
    alone, as before. Either way the .icns for macOS 15 is there, the build goes on, the whole of
    what actool said is in the build's log, and the results say which way it went."""

    def package(self, actool=None, **changes):
        if actool is not None:
            write(os.path.join(self.stubs, "xcrun"), ACTOOL[actool], 0o755)
        done = self.package_run("bash", "ci/package.sh", "x27", **changes)
        self.assertEqual(done.returncode, 0, done.stdout[-3000:] + done.stderr[-3000:])
        import zipfile
        version = read(self.path("VERSION")).strip()
        with zipfile.ZipFile(self.path("dist", "out", "ZoneCloak-%s-x27.zip" % version)) as archive:
            names = set(archive.namelist())
            info = archive.read("ZoneCloak.app/Contents/Info.plist").decode()
            icns = archive.read("ZoneCloak.app/Contents/Resources/ZoneCloak.icns").decode()
        facts = os.path.join(self.tree.results, "data", "icon-format.txt")
        record = dict(line.split("=", 1) for line in read(facts).splitlines()) if os.path.exists(facts) else {}
        return done, names, info, icns, record

    def assertPlainIcns(self, names, info, icns, record):
        self.assertNotIn("ZoneCloak.app/Contents/Resources/Assets.car", names)
        self.assertRegex(info, r"<key>CFBundleIconFile</key>\s*<string>ZoneCloak</string>")
        self.assertNotIn("CFBundleIconName", info)
        self.assertEqual(icns.strip(), "icns", "the .icns iconutil made from the plate drawings")
        self.assertEqual(record["format"], "icns")

    def test_when_actool_compiles_the_document_the_bundle_has_assets_car_and_names_it(self):
        done, names, info, icns, record = self.package("compiles")
        self.assertIn("ZoneCloak.app/Contents/Resources/Assets.car", names)
        self.assertRegex(info, r"<key>CFBundleIconName</key>\s*<string>ZoneCloak</string>")
        # macOS 15 still reads the .icns, and it is the one drawn on the plate, not actool's.
        self.assertRegex(info, r"<key>CFBundleIconFile</key>\s*<string>ZoneCloak</string>")
        self.assertEqual(icns.strip(), "icns")
        self.assertEqual(record["format"], "assets-car")
        self.assertEqual(record["actool_icns"], "yes")
        # What actool was asked, and everything it answered, is in the build's log.
        call = self.tree.calls("xcrun actool")
        self.assertEqual(len(call), 1)
        for word in ("actool", "ZoneCloak.icon", "--compile", "--app-icon ZoneCloak", "--platform macosx",
                     "--minimum-deployment-target 15.0", "--output-partial-info-plist"):
            self.assertIn(word, call[0])
        self.assertIn("com.apple.actool.compilation-results", done.stdout)
        self.assertIn("<key>CFBundleIconName</key><string>ZoneCloak</string>", done.stdout, "its partial Info.plist")
        self.assertIn("icon: assets-car", done.stdout)

    def test_when_actool_fails_the_bundle_has_the_plain_icns_and_the_build_goes_on(self):
        done, names, info, icns, record = self.package("fails")
        self.assertPlainIcns(names, info, icns, record)
        self.assertIn("unknown key in icon.json", done.stdout, "actool's own words, in the build's log")
        self.assertIn("actool exited with 1", record["note"])
        self.assertEqual(record["actool_icns"], "no")
        self.assertIn("icon: icns", done.stdout)

    def test_when_actool_refuses_the_appearances_the_plain_document_is_compiled(self):
        done, names, info, icns, record = self.package("refuses appearances")
        self.assertIn("ZoneCloak.app/Contents/Resources/Assets.car", names)
        self.assertRegex(info, r"<key>CFBundleIconName</key>\s*<string>ZoneCloak</string>")
        self.assertEqual(record["format"], "assets-car")
        self.assertIn("plain/ZoneCloak.icon", record["note"])
        self.assertIn("the document with appearances: actool exited with 1", record["note"], "why the first was refused")
        calls = self.tree.calls("xcrun actool")
        self.assertEqual(len(calls), 2, "the full document, then the plain one")
        self.assertIn("plain/ZoneCloak.icon", calls[1])
        self.assertNotIn("plain/", calls[0])
        self.assertIn("unknown key fill-specializations", done.stdout, "what actool said of the first, in the log")

    def test_an_actool_that_writes_no_assets_car_counts_as_failed(self):
        done, names, info, icns, record = self.package("writes nothing")
        self.assertPlainIcns(names, info, icns, record)
        self.assertIn("no Assets.car", record["note"])

    def test_without_xcrun_at_all_it_is_the_plain_icns(self):
        done, names, info, icns, record = self.package()
        self.assertPlainIcns(names, info, icns, record)

    def test_without_the_document_actool_is_not_asked(self):
        write(os.path.join(self.binaries, "zonecloak"),
              '#!/bin/bash\n[ "$1" = make-icon ] && { mkdir -p "$3/ZoneCloak.iconset"; echo png >"$3/ZoneCloak.iconset/icon_16x16.png"; }\nexit 0\n', 0o755)
        done, names, info, icns, record = self.package("compiles")
        self.assertPlainIcns(names, info, icns, record)
        self.assertEqual(self.tree.calls("xcrun actool"), [])
        self.assertIn("no Icon Composer document", record["note"])

    def test_an_archive_for_the_update_scenario_leaves_the_record_alone(self):
        write(os.path.join(self.stubs, "xcrun"), ACTOOL["compiles"], 0o755)
        done = self.package_run("bash", "ci/package.sh", "x27", ZC_PACKAGE_VERSION="9.0.0", ZC_PACKAGE_OUT="dist/e2e-work/9.0.0")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertFalse(os.path.exists(os.path.join(self.tree.results, "data", "icon-format.txt")))

    def test_the_icon_has_one_name_everywhere(self):
        # Info.plist's template, actool's --app-icon and the document make-icon writes.
        template = read(os.path.join(ROOT, "packaging", "Info.plist.in"))
        self.assertRegex(template, r"<key>CFBundleIconFile</key>\s*<string>ZoneCloak</string>")
        self.assertRegex(template, r"<key>CFBundleIconName</key>\s*<string>ZoneCloak</string>")
        swift = read(os.path.join(ROOT, "Sources", "ZCCore", "IconComposer.swift"))
        self.assertIn('public static let iconName = "ZoneCloak"', swift)
        script = read(os.path.join(ROOT, "ci", "package.sh"))
        self.assertIn("--app-icon ZoneCloak", script)
        self.assertIn('"$icons/ZoneCloak.icon"', script)


# xcrun as the region kext's build could meet it (0.4.5): an SDK with Kernel.framework whose
# compilers and linker work, one without Kernel.framework, and one whose compiler fails.
KEXT_XCRUN = {
    "builds": """#!/bin/bash
printf 'xcrun %s\\n' "$*" >>"$STUB_STATE/calls.log"
case "$*" in
  *--show-sdk-path*) echo "$KEXT_SDK"; exit 0 ;;
  *--show-sdk-version*) echo 26.0; exit 0 ;;
esac
[ "$1" = clang++ ] || [ "$1" = clang ] || exit 64
out=''
while [ "$#" -gt 0 ]; do
  [ "$1" = -o ] && { out="$2"; shift; }
  shift
done
echo object >"$out"
exit 0
""",
    "no kernel framework": """#!/bin/bash
printf 'xcrun %s\\n' "$*" >>"$STUB_STATE/calls.log"
case "$*" in
  *--show-sdk-path*) echo "$KEXT_SDK-bare"; exit 0 ;;
esac
exit 64
""",
    "compile fails": """#!/bin/bash
printf 'xcrun %s\\n' "$*" >>"$STUB_STATE/calls.log"
case "$*" in
  *--show-sdk-path*) echo "$KEXT_SDK"; exit 0 ;;
esac
echo "ZoneCloakRegion.cpp:1:10: fatal error: 'IOKit/IOService.h' file not found" >&2
exit 1
""",
}


class RegionKextPackageTests(PackageTreeTestCase):
    """ci/package.sh builds the region kext (kext/ZoneCloakRegion) against the selected SDK and puts
    it, signed first, at Contents/Library/Extensions/ZoneCloakRegion.kext; without Kernel.framework,
    or when a step fails, the app is built without it and the results say why (0.4.5)."""

    def setUp(self):
        super().setUp()
        shutil.copytree(os.path.join(ROOT, "kext"), os.path.join(self.tree.root, "kext"))
        self.sdk = os.path.join(self.tree.base, "MacOSX.sdk")
        os.makedirs(os.path.join(self.sdk, "System", "Library", "Frameworks", "Kernel.framework", "Headers"))
        os.makedirs(self.sdk + "-bare")
        # A codesign that says what it was asked, in order.
        stub = PACKAGE_STUBS["codesign"].replace("#!/bin/bash\n", "#!/bin/bash\nprintf 'codesign %s\\n' \"$*\" >>\"$STUB_STATE/calls.log\"\n", 1)
        write(os.path.join(self.stubs, "codesign"), stub, 0o755)

    def package(self, xcrun):
        if xcrun is not None:
            write(os.path.join(self.stubs, "xcrun"), KEXT_XCRUN[xcrun], 0o755)
        done = self.package_run("bash", "ci/package.sh", "x27", KEXT_SDK=self.sdk)
        self.assertEqual(done.returncode, 0, done.stdout[-3000:] + done.stderr[-3000:])
        import zipfile
        version = read(self.path("VERSION")).strip()
        with zipfile.ZipFile(self.path("dist", "out", "ZoneCloak-%s-x27.zip" % version)) as archive:
            names = set(archive.namelist())
            plist = archive.read("ZoneCloak.app/Contents/Library/Extensions/ZoneCloakRegion.kext/Contents/Info.plist").decode() \
                if "ZoneCloak.app/Contents/Library/Extensions/ZoneCloakRegion.kext/Contents/Info.plist" in names else None
        facts = os.path.join(self.tree.results, "data", "kext-build.txt")
        record = dict(line.split("=", 1) for line in read(facts).splitlines()) if os.path.exists(facts) else {}
        return done, names, plist, record

    def test_the_kext_is_built_for_arm64e_against_the_sdk_and_signed_before_the_helper_and_the_app(self):
        done, names, plist, record = self.package("builds")
        self.assertIn("ZoneCloak.app/Contents/Library/Extensions/ZoneCloakRegion.kext/Contents/MacOS/ZoneCloakRegion", names)
        self.assertIn("<string>dev.lumen.region</string>", plist)
        self.assertIn("<string>IOPlatformExpertDevice</string>", plist)
        self.assertEqual(record["built"], "yes")
        self.assertIn("MacOSX.sdk", record["note"])
        compiles = self.tree.calls("xcrun clang")
        self.assertEqual(len(compiles), 3, "two files compiled, one link")
        for call in compiles:
            self.assertIn("-arch arm64e", call)
            self.assertIn("-isysroot " + self.sdk, call)
            self.assertIn("-fapple-kext", call)
        self.assertIn("Kernel.framework/Headers", compiles[0])
        self.assertIn("-mkernel", compiles[0])
        self.assertIn("-Xlinker -kext -lkmod -lkmodc++ -lcc_kext", compiles[2])
        signed = [call for call in self.tree.calls("codesign") if "--sign" in call]
        self.assertIn("ZoneCloakRegion.kext", signed[0], "the innermost code first")
        self.assertNotIn("runtime", signed[0], "a kext is never hardened")
        self.assertTrue(signed[-1].endswith("ZoneCloak.app"), "the app last")
        self.assertIn("region kext: yes", done.stdout)

    def test_without_kernel_framework_the_app_is_built_without_the_kext_and_says_why(self):
        done, names, plist, record = self.package("no kernel framework")
        self.assertFalse(any("ZoneCloakRegion.kext" in name for name in names))
        self.assertEqual(record["built"], "no")
        self.assertIn("no Kernel.framework", record["note"])
        self.assertEqual(self.tree.calls("xcrun clang"), [])
        self.assertFalse(any("ZoneCloakRegion.kext" in call for call in self.tree.calls("codesign")))

    def test_a_compiler_that_fails_leaves_no_kext_and_its_words_are_in_the_log(self):
        done, names, plist, record = self.package("compile fails")
        self.assertFalse(any("ZoneCloakRegion.kext" in name for name in names))
        self.assertEqual(record["built"], "no")
        self.assertIn("clang++ exited with 1", record["note"])
        self.assertIn("'IOKit/IOService.h' file not found", done.stdout)

    def test_without_xcrun_there_is_no_kext(self):
        done, names, plist, record = self.package(None)
        self.assertFalse(any("ZoneCloakRegion.kext" in name for name in names))
        self.assertEqual(record["note"], "no xcrun")

    def test_the_kext_has_one_identity_everywhere(self):
        # The bundle identifier and class the helper looks for (DeviceRegion), the kext's own.
        swift = read(os.path.join(ROOT, "Sources", "ZCCore", "DeviceRegion.swift"))
        self.assertIn('public static let bundleID = "dev.lumen.region"', swift)
        self.assertIn('public static let serviceClass = "dev_lumen_region_ZoneCloakRegion"', swift)
        self.assertIn('HelperNames.appBundle + "/Contents/Library/Extensions/" + kextName', swift)
        source = read(os.path.join(ROOT, "kext", "ZoneCloakRegion", "ZoneCloakRegion.cpp"))
        self.assertIn("OSDefineMetaClassAndStructors(dev_lumen_region_ZoneCloakRegion, IOService)", source)
        for key in ('"ZCRegion"', '"ZCCountry"', '"ZCRestore"', '"region-info"', '"country-of-origin"'):
            self.assertIn(key, source)
        self.assertIn("kIOClientPrivilegeAdministrator", source, "only an administrator's task may set it")
        info = read(os.path.join(ROOT, "kext", "ZoneCloakRegion", "Info.plist"))
        self.assertIn("<string>dev_lumen_region_ZoneCloakRegion</string>", info)
        self.assertIn("KMOD_EXPLICIT_DECL(dev.lumen.region,", read(os.path.join(ROOT, "kext", "ZoneCloakRegion", "kmod_info.c")))
        self.assertIn("Contents/Library/Extensions/ZoneCloakRegion.kext", read(os.path.join(ROOT, "ci", "package.sh")))


class E2EBuildsTests(PackageTreeTestCase):
    def build(self, **changes):
        done = self.package_run("bash", "ci/e2e-builds.sh", "x27", **changes)
        facts = json.loads(read(self.path("dist", "e2e", "e2e.json"))) if os.path.exists(self.path("dist", "e2e", "e2e.json")) else None
        return done, facts

    def test_every_archive_and_bundle_of_the_scenario(self):
        if not shutil.which("openssl"):
            self.skipTest("no openssl here")
        done, facts = self.build()
        self.assertEqual(done.returncode, 0, done.stdout[-3000:] + done.stderr[-3000:])
        self.assertEqual(facts["status"], "ok")
        self.assertEqual(facts["builder"], "x27")
        e2e = lambda *parts: self.path("dist", "e2e", *parts)
        # And this build as the release it is to become, for the released updater (z3_self_update).
        own = read(os.path.join(ROOT, "VERSION")).strip()
        own = own[:-len("-dev")] if own.endswith("-dev") else own
        self.assertEqual(facts["self"], own)
        self.assertEqual(sorted(facts["archives"]), sorted(["8.9.9", "9.0.0", "9.0.1", "9.1.0-dev", own]))
        self.assertTrue(facts["archives"][own]["bundle"])
        digests = {}
        for version, record in facts["archives"].items():
            data = blob(e2e(record["zip"]))
            self.assertEqual(record["sha256"], hashlib.sha256(data).hexdigest())
            self.assertTrue(record["bundle"])
            self.assertRegex(record["cdhash"]["app"], r"^[0-9a-f]{40}$")
            # Each bundle is about its own archive, under its own name.
            self.assertEqual(statement_of(e2e(record["zip"] + ".sigstore.json")), (record["zip"], record["sha256"]))
            digests[version] = record["sha256"]
        zero = blob(e2e("ZoneCloak-9.0.0-x27.zip"))
        self.assertEqual(blob(e2e("tampered.zip")), zero + b"x")
        self.assertEqual(blob(e2e("other-bytes.zip")), zero + b"zc")
        self.assertEqual(statement_of(e2e("wrong-subject.sigstore.json")), ("ZoneCloak-8.9.9-x27.zip", digests["8.9.9"]))
        self.assertEqual(statement_of(e2e("older-as-newer.sigstore.json")), ("ZoneCloak-9.0.5-x27.zip", digests["8.9.9"]))
        self.assertEqual(statement_of(e2e("dev-as-release.sigstore.json")), ("ZoneCloak-9.1.0-x27.zip", digests["9.1.0-dev"]))
        # One signature broken, all else right: a whole archive with a comment of its own, and its
        # bundle about exactly those bytes under 9.0.0's name.
        import zipfile
        with zipfile.ZipFile(e2e("ZoneCloak-9.0.0-x27.zip")) as archive:
            names = sorted(archive.namelist())
        for case in ("other-key", "other-payload", "forged-cert"):
            variant = e2e("sig-%s.zip" % case)
            with zipfile.ZipFile(variant) as archive:
                self.assertEqual(sorted(archive.namelist()), names, case)
                self.assertIsNone(archive.testzip(), case)
                self.assertEqual(archive.comment, ("zonecloak-ci " + case).encode())
            self.assertEqual(statement_of(e2e("sig-%s.sigstore.json" % case)),
                             ("ZoneCloak-9.0.0-x27.zip", hashlib.sha256(blob(variant)).hexdigest()), case)
        # Every refusal has bytes of its own: the agent remembers a refused archive by its digest.
        served = [hashlib.sha256(blob(e2e(name))).hexdigest()
                  for name in ("tampered.zip", "other-bytes.zip", "sig-other-key.zip", "sig-other-payload.zip", "sig-forged-cert.zip")]
        self.assertEqual(len(set(served + list(digests.values()))), 5 + len(digests))
        self.assertTrue(os.path.isfile(e2e("trust.json")))
        # The trust's private keys never leave the job's temporary folder.
        for name in os.listdir(e2e()):
            self.assertNotIn(b"PRIVATE KEY", blob(e2e(name)), name)
        self.assertEqual(os.listdir(self.tree.env["RUNNER_TEMP"]), [])
        # Nothing of it is the release's.
        self.assertFalse(os.path.exists(self.path("dist", "out")))
        self.assertFalse(os.path.exists(self.path("dist", "e2e-work")))

    def test_without_an_openssl_that_can_sign_it_says_not_run_and_the_build_goes_on(self):
        write(self.path("ci", "mkattest.py"), "import sys\nsys.exit(1)\n")
        done, facts = self.build()
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(facts["status"], "not run: no usable openssl")
        self.assertEqual(facts["bundles"], [])
        self.assertTrue(os.path.isfile(self.path("dist", "e2e", "ZoneCloak-9.0.0-x27.zip")))

    def test_an_archive_that_cannot_be_made_fails_it(self):
        write(self.path("ci", "package.sh"), "#!/bin/bash\nexit 1\n", 0o755)
        done, facts = self.build()
        self.assertEqual(done.returncode, 1)
        self.assertTrue(facts["status"].startswith("not run: the archive of 9.0.0"))


class BuildRunsTheE2EArchivesTests(TreeTestCase):
    def test_the_build_makes_them_in_the_z3_modes_only_and_is_not_failed_by_them(self):
        text = read(os.path.join(ROOT, "ci", "run.sh"))
        build = text[text.index("\ncmd_build() {"):]
        build = build[:build.index("\n}\n")]
        self.assertLess(build.index('step "package" ci/package.sh'), build.index("ci/e2e-builds.sh"))
        self.assertIn("    full | z3)\n", build)
        self.assertIn('|| ZC_FAILED="$failed_before"', build)

    def test_the_workflow_uploads_them_apart_from_the_app_and_the_release_never_downloads_them(self):
        workflow = read(os.path.join(ROOT, ".github", "workflows", "ci.yml"))
        jobs = workflow[workflow.index("\njobs:\n"):]
        build = jobs[jobs.index("\n  build:\n"):jobs.index("\n  test:\n")]
        test = jobs[jobs.index("\n  test:\n"):jobs.index("\n  release:\n")]
        release = jobs[jobs.index("\n  release:\n"):jobs.index("\n  published:\n")]
        self.assertIn("name: e2e-${{ matrix.builder.id }}\n          path: dist/e2e/\n", build)
        self.assertIn("pattern: e2e-*\n          path: dist/e2e-in\n", test)
        self.assertNotIn("e2e", release)
        self.assertIn("pattern: app-*", release)
        self.assertFalse(re.match(r"app-", "e2e-x27"))

    def test_test_finds_the_builders_e2e_artifact_and_runs_the_real_chain(self):
        folder, name, _ = self.tree.make_artifact(version="0.1.0")
        write(os.path.join(self.tree.bin, "ditto"),
              '#!/bin/bash\nmkdir -p "$4/ZoneCloak.app/Contents/MacOS" && printf "#!/bin/bash\\n" >"$4/ZoneCloak.app/Contents/MacOS/zonecloak" '
              '&& chmod 755 "$4/ZoneCloak.app/Contents/MacOS/zonecloak"\n', 0o755)
        for script in ("z3.sh", "realchain.sh"):
            write(os.path.join(self.tree.root, "ci", script),
                  '#!/bin/bash\nprintf "%s app=%%s e2e=%%s id=%%s\\n" "$ZC_APP" "${ZC_E2E:-}" "$ZC_BUILD_ID" >>"$STUB_STATE/calls.log"\n'
                  % script[:-3], 0o755)
        for layout in ("dist/e2e-in/e2e-x27", "dist/e2e-in"):
            shutil.rmtree(os.path.join(self.tree.root, "dist", "e2e-in"), ignore_errors=True)
            write(os.path.join(self.tree.root, layout, "e2e.json"), json.dumps({"builder": "x27", "status": "ok"}))
            os.remove(os.path.join(self.tree.state, "calls.log")) if os.path.exists(os.path.join(self.tree.state, "calls.log")) else None
            done = self.tree.run("ci/run.sh", "test", ZC_MODE="z3")
            self.assertEqual(done.returncode, 0, done.stderr)
            app = "%s/dist/apps/x27/ZoneCloak.app" % self.tree.root
            self.assertEqual(self.tree.calls("realchain "), ["realchain app=%s e2e= id=x27" % app])
            self.assertEqual(self.tree.calls("z3 "), ["z3 app=%s e2e=%s id=x27" % (app, os.path.join(self.tree.root, layout))])
        # Another builder's artifact is not this one's.
        shutil.rmtree(os.path.join(self.tree.root, "dist", "e2e-in"))
        write(os.path.join(self.tree.root, "dist", "e2e-in", "e2e.json"), json.dumps({"builder": "x26", "status": "ok"}))
        os.remove(os.path.join(self.tree.state, "calls.log"))
        self.tree.run("ci/run.sh", "test", ZC_MODE="z3")
        self.assertEqual(self.tree.calls("z3 "), ["z3 app=%s/dist/apps/x27/ZoneCloak.app e2e= id=x27" % self.tree.root])

    def test_full_mode_runs_the_real_chain_before_z3(self):
        text = read(os.path.join(ROOT, "ci", "run.sh"))
        full = text[text.index("      full)"):text.index("      *)     ZC_APP")]
        self.assertLess(full.index("ci/realchain.sh"), full.index("ci/z3.sh"))
        self.assertIn('ZC_E2E="$e2e"', full)


class RealChainScriptTests(TreeTestCase):
    def test_without_the_repository_it_is_not_run_and_fails(self):
        app = os.path.join(self.tree.base, "ZoneCloak.app")
        write(os.path.join(app, "Contents", "MacOS", "zonecloak"), "#!/bin/bash\necho verified\n", 0o755)
        env = dict(ZC_APP=app, ZC_BUILD_ID="x27")
        env["GITHUB_REPOSITORY"] = ""
        done = self.tree.run("bash", "ci/realchain.sh", **env)
        self.assertEqual(done.returncode, 1)
        self.assertEqual(self.tree.verdicts(), {"REALCHAIN": "FAIL"})
        self.assertEqual([step["status"] for step in self.tree.steps()], ["fail", "fail", "fail"])

    def test_the_download_asks_for_the_published_archive_by_its_own_address(self):
        # Run, not read: a global of the script shadowed by a local of step() (bash's scope is
        # dynamic) turned the address into ".../v0.3.1/real chain: the published ..." on CI.
        app = os.path.join(self.tree.base, "ZoneCloak.app")
        write(os.path.join(app, "Contents", "MacOS", "zonecloak"), "#!/bin/bash\nexit 1\n", 0o755)
        fixtures = os.path.join(self.tree.root, "Tests", "ZCCoreTests", "Fixtures")
        os.makedirs(fixtures)
        shutil.copy(os.path.join(ROOT, "Tests", "ZCCoreTests", "Fixtures", "release-0.3.1.sigstore.json"), fixtures)
        write(os.path.join(self.tree.bin, "curl"),
              "#!/bin/bash\nfor a in \"$@\"; do case \"$a\" in https://*) printf '%s\\n' \"$a\" >>\"$STUB_STATE/curl-urls\" ;; esac; done\nexit 22\n", 0o755)
        self.tree.run("bash", "ci/realchain.sh", ZC_APP=app, ZC_BUILD_ID="x27")
        urls = read(os.path.join(self.tree.state, "curl-urls")).splitlines()
        self.assertTrue(urls)
        for url in urls:
            self.assertEqual(url, "https://github.com/example/zonecloak/releases/download/v0.3.1/ZoneCloak-0.3.1-x27.zip")
        self.assertEqual(self.tree.verdicts(), {"REALCHAIN": "FAIL"})

    def test_it_judges_the_verifiers_exit_and_names_the_published_archive(self):
        text = read(os.path.join(ROOT, "ci", "realchain.sh"))
        self.assertIn('sha256="9bd2549c6c6975b50dc63784c636fd961dfc840d6828cea58aced3b19b2c280d"', text)
        self.assertIn("env -u GH_TOKEN -u GITHUB_TOKEN curl", text)
        self.assertIn('verify genuine "$work/genuine" "$archive" 0', text)
        self.assertIn('verify one-byte "$work/byte" "$archive" 1', text)
        self.assertIn('verify renamed "$work/renamed" "ZoneCloak-0.3.2-x27.zip" 1', text)
        # A broken signature is judged by the verifier's reason: with a check that said yes to
        # everything, the exit would still be 1 (for the log's record).
        signatures = text[text.index("\nrealchain_signatures() {"):]
        for change in ("envelope-key", "envelope-payload", "certificate-signature"):
            self.assertIn(change, signatures)
        self.assertIn('certificate-signature) reason=chainSignature ;; *) reason=envelopeSignature ;;', signatures)
        self.assertIn('"refused: $reason"', signatures)
        fixture = json.loads(read(os.path.join(ROOT, "Tests", "ZCCoreTests", "Fixtures", "release-0.3.1.sigstore.json")))
        statement = json.loads(base64.b64decode(fixture["dsseEnvelope"]["payload"]))
        self.assertEqual(statement["subject"][0]["name"], "ZoneCloak-0.3.1-x27.zip")
        self.assertEqual(statement["subject"][0]["digest"]["sha256"], "9bd2549c6c6975b50dc63784c636fd961dfc840d6828cea58aced3b19b2c280d")


class MkattestBrokenSignatureTests(unittest.TestCase):
    """The bundles that break one signature and nothing else, checked with openssl itself: the
    signature that should hold holds in the genuine bundle, and does not in the broken one."""
    TOOL = os.path.join(ROOT, "ci", "mkattest.py")
    FIXTURE = os.path.join(ROOT, "Tests", "ZCCoreTests", "Fixtures", "release-0.3.1.sigstore.json")

    def setUp(self):
        self.openssl = shutil.which("openssl")
        if not self.openssl:
            self.skipTest("no openssl here")
        self.dir = tempfile.mkdtemp(prefix="zc-mkattest-")
        self.addCleanup(shutil.rmtree, self.dir)
        sys.path.insert(0, os.path.join(ROOT, "ci"))
        try:
            import mkattest
        finally:
            sys.path.pop(0)
        self.mk = mkattest

    def at(self, *parts):
        return os.path.join(self.dir, *parts)

    def tool(self, *arguments):
        done = subprocess.run([sys.executable, self.TOOL] + list(arguments), capture_output=True, text=True, timeout=120,
                              env=dict(os.environ, ZC_OPENSSL=self.openssl))
        self.assertEqual(done.returncode, 0, done.stderr)

    def holds(self, public_der, digest, message, signature):
        """Whether openssl says the signature holds."""
        for name, data in (("key.der", public_der), ("message", message), ("signature", signature)):
            with open(self.at(name), "wb") as handle:
                handle.write(data)
        done = subprocess.run([self.openssl, "dgst", "-" + digest, "-verify", self.at("key.der"), "-keyform", "DER",
                               "-signature", self.at("signature"), self.at("message")], capture_output=True, timeout=60)
        return done.returncode == 0

    def certificate_parts(self, der):
        """(to-be-signed bytes, signature, the subject public key info) of a certificate."""
        def whole(start, end):
            """Each item between these offsets, from its tag to its end."""
            items = self.mk.der_children(der, start, end)
            return [(der[at:item[2]], item) for at, item in zip([start] + [item[2] for item in items[:-1]], items)]
        _, start, end = self.mk.der_item(der, 0)
        (tbs, tbs_item), _, (_, signature) = whole(start, end)
        # version, serial, algorithm, issuer, validity, subject, the key
        spki = whole(tbs_item[1], tbs_item[2])[6][0]
        return tbs, der[signature[1] + 1:signature[2]], spki

    def envelope(self, path):
        bundle = json.loads(read(path))
        envelope = bundle["dsseEnvelope"]
        return (base64.b64decode(envelope["payload"]), envelope["payloadType"], base64.b64decode(envelope["signatures"][0]["sig"]),
                base64.b64decode(bundle["verificationMaterial"]["certificate"]["rawBytes"]), bundle)

    def test_each_knob_breaks_its_signature_and_only_that(self):
        self.tool("init", self.at("trust"))
        write(self.at("ZoneCloak-9.0.0-x27.zip"), "archive bytes")
        intermediate = read_bytes(self.at("trust", "intermediate.der"))
        _, _, intermediate_key = self.certificate_parts(intermediate)
        bundles = {}
        for knob in ("", "--sign-with-other-key", "--sign-other-payload", "--forge-certificate-signature"):
            out = self.at("bundle%s.json" % knob)
            self.tool("sign", self.at("trust"), self.at("ZoneCloak-9.0.0-x27.zip"), "--out", out, *([knob] if knob else []))
            bundles[knob] = self.envelope(out)
        for knob, (payload, kind, signature, certificate, bundle) in bundles.items():
            tbs, certificate_signature, leaf_key = self.certificate_parts(certificate)
            message = self.mk.pae(kind, payload)
            # What is stated is right in every bundle: the archive's digest under its name.
            statement = json.loads(payload)
            self.assertEqual(statement["subject"][0], {"name": "ZoneCloak-9.0.0-x27.zip",
                                                       "digest": {"sha256": hashlib.sha256(b"archive bytes").hexdigest()}}, knob)
            # The log's record is of this envelope.
            body = json.loads(base64.b64decode(bundle["verificationMaterial"]["tlogEntries"][0]["canonicalizedBody"]))
            self.assertEqual(body["spec"]["payloadHash"]["value"], hashlib.sha256(payload).hexdigest(), knob)
            self.assertEqual(base64.b64decode(body["spec"]["signatures"][0]["signature"]), signature, knob)
            self.assertEqual(self.holds(leaf_key, "sha256", message, signature), knob not in ("--sign-with-other-key", "--sign-other-payload"), knob)
            self.assertEqual(self.holds(intermediate_key, "sha384", tbs, certificate_signature), knob != "--forge-certificate-signature", knob)
        # The other payload is the same statement about another file, signed by the certificate's own key.
        payload, kind, signature, certificate, _ = bundles["--sign-other-payload"]
        other = payload.replace(hashlib.sha256(b"archive bytes").hexdigest().encode(), hashlib.sha256(b"another file").hexdigest().encode())
        self.assertTrue(self.holds(self.certificate_parts(certificate)[2], "sha256", self.mk.pae(kind, other), signature))

    def test_alter_breaks_one_signature_of_a_real_bundle(self):
        payload, kind, signature, certificate, _ = self.envelope(self.FIXTURE)
        leaf_key = self.certificate_parts(certificate)[2]
        self.assertTrue(self.holds(leaf_key, "sha256", self.mk.pae(kind, payload), signature))
        for change in ("envelope-key", "envelope-payload", "certificate-signature"):
            self.tool("alter", self.FIXTURE, "--out", self.at(change + ".json"), "--change", change)
            new_payload, new_kind, new_signature, new_certificate, bundle = self.envelope(self.at(change + ".json"))
            original = json.loads(read(self.FIXTURE))
            self.assertEqual(bundle["verificationMaterial"]["tlogEntries"], original["verificationMaterial"]["tlogEntries"], change)
            self.assertEqual(new_kind, kind)
            self.assertEqual(json.loads(new_payload), json.loads(payload), change)
            if change == "envelope-key":
                self.assertEqual((new_payload, new_certificate), (payload, certificate))
                self.assertNotEqual(new_signature, signature)
            elif change == "envelope-payload":
                self.assertEqual((new_signature, new_certificate), (signature, certificate))
                self.assertNotEqual(new_payload, payload)
            else:
                self.assertEqual((new_payload, new_signature), (payload, signature))
                self.assertEqual(len(new_certificate), len(certificate))
                differ = [index for index in range(len(certificate)) if certificate[index] != new_certificate[index]]
                self.assertEqual(len(differ), 1)
                self.assertEqual(certificate[differ[0]] ^ new_certificate[differ[0]], 1)
                # In the signature, not in what was signed.
                self.assertEqual(self.certificate_parts(new_certificate)[0], self.certificate_parts(certificate)[0])
            self.assertEqual(self.holds(leaf_key, "sha256", self.mk.pae(new_kind, new_payload), new_signature), change == "certificate-signature", change)


def read_bytes(path):
    with open(path, "rb") as handle:
        return handle.read()


class Z3040Tests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="zc-z3040-")
        self.addCleanup(shutil.rmtree, self.dir)

    def tool(self, *arguments, stdin=None):
        return subprocess.run([sys.executable, Z3040] + list(arguments), capture_output=True, input=stdin, timeout=120)

    def at(self, *parts):
        return os.path.join(self.dir, *parts)

    def test_the_manifest_is_the_channels_format_for_the_file(self):
        write(self.at("a.zip"), "archive bytes")
        done = self.tool("manifest", "--zip", self.at("a.zip"), "--name", "ZoneCloak-9.0.0-x27.zip", "--version", "9.0.0", "--out", self.at("stable.json"))
        self.assertEqual(done.returncode, 0)
        manifest = json.loads(read(self.at("stable.json")))
        self.assertEqual(manifest, {"schema": 1, "version": "9.0.0", "zip": "ZoneCloak-9.0.0-x27.zip", "size": 13,
                                    "sha256": hashlib.sha256(b"archive bytes").hexdigest(), "minimumSystem": "15.0"})

    def test_routes_and_facts(self):
        write(self.at("e2e.json"), json.dumps({"builder": "x27", "archives": {"9.0.0": {"cdhash": {"app": "ab" * 20}}}, "ok": True}))
        done = self.tool("fact", "--file", self.at("e2e.json"), "--key", "archives/9.0.0/cdhash/app")
        self.assertEqual(done.stdout.decode().strip(), "ab" * 20)
        self.assertEqual(self.tool("fact", "--file", self.at("e2e.json"), "--key", "ok").stdout.decode().strip(), "true")
        self.assertEqual(self.tool("fact", "--file", self.at("e2e.json"), "--key", "archives/9.0.1").returncode, 1)
        self.assertEqual(self.tool("routes", self.at("r.json"), "stable.json=" + self.at("e2e.json")).returncode, 0)
        self.assertEqual(json.loads(read(self.at("r.json"))), {"files": {"stable.json": self.at("e2e.json")}})
        self.assertEqual(self.tool("routes", self.at("r.json"), "../x=" + self.at("e2e.json")).returncode, 2)
        # A stall, for the scenario to change the downloaded files meanwhile.
        done = self.tool("routes", self.at("r.json"), "--stall", "a.zip", "--reached", self.at("reached"), "--go", self.at("go"),
                         "--seconds", "120", "a.zip=" + self.at("e2e.json"))
        self.assertEqual(done.returncode, 0)
        self.assertEqual(json.loads(read(self.at("r.json")))["stall"],
                         {"name": "a.zip", "reached": self.at("reached"), "go": self.at("go"), "seconds": 120.0})
        self.assertEqual(self.tool("routes", self.at("r.json"), "--stall", "a.zip", "a.zip=" + self.at("e2e.json")).returncode, 2)
        # Where github.com redirects to: one of GitHub's stores, or the decoy; nothing else.
        for host in ("objects.githubusercontent.com", "codeload.github.com"):
            self.assertEqual(self.tool("routes", self.at("r.json"), "--redirect", host, "a.zip=" + self.at("e2e.json")).returncode, 0)
            self.assertEqual(json.loads(read(self.at("r.json")))["redirect"], host)
        for host in ("example.org", "github.com.example.org", ""):
            self.assertEqual(self.tool("routes", self.at("r.json"), "--redirect", host, "a.zip=" + self.at("e2e.json")).returncode, 2)

    def test_the_stand_in_serves_its_routes_to_githubs_names_only_and_stalls_on_request(self):
        openssl = shutil.which("openssl")
        if not openssl:
            self.skipTest("no openssl here")
        import socket
        import ssl
        import threading
        self.assertEqual(self.tool("certs", "--dir", self.at("tls"), "--openssl", openssl).returncode, 0)
        payload = os.urandom(200000)
        with open(self.at("payload.bin"), "wb") as handle:
            handle.write(payload)
        write(self.at("routes.json"), json.dumps({"files": {"stable.json": self.at("payload.bin"), "a.zip": self.at("payload.bin")},
                                                  "stall": {"name": "a.zip", "reached": self.at("reached"), "go": self.at("go"), "seconds": 20}}))
        probe = socket.socket()
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
        probe.close()
        server = subprocess.Popen([sys.executable, Z3040, "serve", "--routes", self.at("routes.json"), "--cert", self.at("tls", "leaf.pem"),
                                   "--key", self.at("tls", "leaf.key"), "--log", self.at("log.jsonl"), "--stop", self.at("stop"),
                                   "--port", str(port), "--timeout", "60"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(lambda: (write(self.at("stop"), ""), server.wait(10), server.stdout.close(), server.stderr.close()))
        self.assertIn('"port": %d' % port, server.stdout.readline())
        context = ssl.create_default_context(cafile=self.at("tls", "ca.pem"))

        def get(host, path):
            with socket.create_connection(("127.0.0.1", port), timeout=30) as raw, context.wrap_socket(raw, server_hostname=host) as tls:
                tls.sendall(("GET %s HTTP/1.1\r\nHost: %s\r\nUser-Agent: ZoneCloak\r\nConnection: close\r\n\r\n" % (path, host)).encode())
                data = b""
                while True:
                    chunk = tls.recv(65536)
                    if not chunk:
                        break
                    data += chunk
            head, _, body = data.partition(b"\r\n\r\n")
            lines = head.split(b"\r\n")
            location = [line.split(b":", 1)[1].strip().decode() for line in lines[1:] if line.lower().startswith(b"location:")]
            return lines[0], body, (location or [None])[0]

        def split(address):
            self.assertTrue(address.startswith("https://"), address)
            host, _, rest = address[len("https://"):].partition("/")
            return host, "/" + rest

        status, body, _ = get("raw.githubusercontent.com", "/o/r/updates/stable.json")
        self.assertIn(b" 200 ", status)
        self.assertEqual(body, payload)
        self.assertIn(b" 404 ", get("release-assets.githubusercontent.com", "/o/r/missing.zip")[0])
        # The certificate is for GitHub's names: another name does not get past TLS.
        with self.assertRaises(ssl.SSLError):
            get("example.org", "/o/r/updates/stable.json")
        # As GitHub does: github.com answers a release download with 302 to a store, with a signed
        # query, and sends nothing itself.
        status, body, location = get("github.com", "/o/r/releases/download/v9.0.0/a.zip")
        self.assertIn(b" 302 ", status)
        self.assertEqual(body, b"")
        store, path = split(location)
        self.assertEqual(store, "release-assets.githubusercontent.com")
        self.assertIn("/a.zip?", path)
        self.assertIn("sig=", path)
        result = {}
        thread = threading.Thread(target=lambda: result.update(answer=get(store, path)))
        thread.start()
        deadline = time.time() + 15
        while not os.path.exists(self.at("reached")) and time.time() < deadline:
            time.sleep(0.1)
        self.assertTrue(os.path.exists(self.at("reached")))
        self.assertTrue(thread.is_alive(), "the stalled download did not wait")
        open(self.at("go"), "w").close()
        thread.join(30)
        self.assertEqual(result["answer"][1], payload)
        # The other store, and the decoy (not on the updater's list), when the routes say so; the
        # decoy answers like a store, so that a client that followed the redirect there is seen.
        for host in ("objects.githubusercontent.com", "codeload.github.com"):
            write(self.at("routes.json"), json.dumps({"files": {"b.zip": self.at("payload.bin")}, "redirect": host}))
            status, _, location = get("github.com", "/o/r/releases/download/v9.0.2/b.zip")
            self.assertIn(b" 302 ", status)
            self.assertEqual(split(location)[0], host)
            self.assertEqual(get(host, split(location)[1])[1], payload)
        log = [json.loads(line) for line in read(self.at("log.jsonl")).splitlines()]
        self.assertEqual([(entry["host"], entry["file"], entry["status"]) for entry in log],
                         [("raw.githubusercontent.com", "stable.json", 200), ("release-assets.githubusercontent.com", "missing.zip", 404),
                          ("github.com", "a.zip", 302), ("release-assets.githubusercontent.com", "a.zip", 200),
                          ("github.com", "b.zip", 302), ("objects.githubusercontent.com", "b.zip", 200),
                          ("github.com", "b.zip", 302), ("codeload.github.com", "b.zip", 200)])
        self.assertFalse(any(entry["cookie"] or entry["authorization"] for entry in log))

    def test_the_timeline_judge(self):
        helper = "/Library/PrivilegedHelperTools/dev.lumen.helper"
        sample = [json.loads(json.dumps(line)) for line in []]
        table = ("  10 Ss   /usr/libexec/launchd\n  20 T    /tmp/zc/ZCFixture.app/Contents/MacOS/ZCFixture stay\n"
                 "  30 Ss   %s\n  40 S    /Applications/ZoneCloak.app/Contents/MacOS/zonecloak\n"
                 "  41 S    /Applications/ZoneCloak.app/Contents/MacOS/zonecloak update status\n"
                 "  50 S    /bin/bash /Library/Application Support/x/update-root.sh\n" % helper)
        sys.path.insert(0, os.path.join(ROOT, "ci"))
        try:
            import z3040
        finally:
            sys.path.pop(0)
        seen = z3040.sample(table, "ZCFixture")
        self.assertEqual(seen, {"fixture": [[20, "T"]], "helpers": [30], "job": True, "agents": [40]})
        frozen = {"t": 1, "fixture": [[20, "T"]], "helpers": [30], "job": False, "agents": [40]}
        alone = {"t": 2, "fixture": [[20, "T"]], "helpers": [], "job": True, "agents": []}
        running_alone = {"t": 3, "fixture": [[20, "R"]], "helpers": [], "job": True, "agents": []}
        running = {"t": 4, "fixture": [[20, "S"]], "helpers": [31], "job": False, "agents": [42]}
        lines = lambda *samples: [json.dumps(s) for s in samples] + sample
        self.assertTrue(z3040.judge_timeline(lines(frozen, alone, frozen), frozen_throughout=True)["ok"])
        self.assertFalse(z3040.judge_timeline(lines(frozen, running_alone, frozen))["ok"])
        self.assertTrue(z3040.judge_timeline(lines(frozen, alone, running))["ok"])
        self.assertFalse(z3040.judge_timeline(lines(frozen, alone, running), frozen_throughout=True)["ok"])
        self.assertFalse(z3040.judge_timeline(lines(frozen, {"t": 5, "fixture": [], "helpers": [30], "job": False, "agents": []}))["ok"])
        self.assertFalse(z3040.judge_timeline([])["ok"])

    def test_mullvads_status_is_kept_without_the_macs_address(self):
        raw = ('Warning: something at 192.0.2.44\n{"state":"disconnected","details":{"location":{"ipv4":"192.0.2.44","ipv6":"2001:db8::44",'
               '"country":"Example Land","city":"Example City","latitude":1.5,"longitude":2.5,"mullvad_exit_ip":false,"hostname":null},'
               '"locked_down":false}}\n').encode()
        done = self.tool("mullvad-status", "--out", self.at("status.json"), stdin=raw)
        self.assertEqual(done.returncode, 0)
        self.assertEqual(done.stdout.decode().strip(), "disconnected")
        text = read(self.at("status.json"))
        for secret in ("192.0.2.44", "2001:db8::44", "Example Land", "Example City", "1.5", "2.5"):
            self.assertNotIn(secret, text)
        kept = json.loads(text)
        self.assertEqual(kept["state"], "disconnected")
        self.assertIs(kept["details"]["locked_down"], False)
        self.assertIs(kept["details"]["location"]["mullvad_exit_ip"], False)
        error = b'{"state":"error","details":{"cause":{"reason":"tunnel_parameter_error","details":"no_matching_relay"},"block_failure":null}}\n'
        done = self.tool("mullvad-status", "--out", self.at("error.json"), stdin=error)
        self.assertEqual((done.returncode, done.stdout.decode().strip()), (0, "error"))
        self.assertEqual(json.loads(read(self.at("error.json")))["details"]["cause"]["details"], "no_matching_relay")
        # An address under a key nobody expected is not let through.
        sneaky = b'{"state":"connected","details":{"cause":{"reason":"192.0.2.45"}}}\n'
        self.tool("mullvad-status", "--out", self.at("sneaky.json"), stdin=sneaky)
        self.assertNotIn("192.0.2.45", read(self.at("sneaky.json")))
        done = self.tool("mullvad-status", "--out", self.at("none.json"), stdin=b"Error: the daemon is not running\n")
        self.assertEqual(done.returncode, 1)


class MullvadPackageTests(unittest.TestCase):
    TOOL = os.path.join(ROOT, "ci", "mullvadpkg.py")

    def run_tool(self, *arguments):
        return subprocess.run([sys.executable, self.TOOL] + list(arguments), capture_output=True, text=True, timeout=60)

    def test_the_direct_address_and_the_pick_from_the_releases(self):
        self.assertEqual(self.run_tool("direct", "--version", "2026.6").stdout.strip(),
                         "https://github.com/mullvad/mullvadvpn-app/releases/download/2026.6/MullvadVPN-2026.6.pkg")
        self.assertEqual(self.run_tool("direct", "--version", "2026.6; rm").returncode, 2)
        base = "https://github.com/mullvad/mullvadvpn-app/releases/download/"
        releases = [
            {"tag_name": "android/2026.9", "assets": [{"name": "app.apk", "browser_download_url": base + "android/app.apk"}]},
            {"tag_name": "2026.7-beta1", "prerelease": True,
             "assets": [{"name": "MullvadVPN-2026.7-beta1.pkg", "browser_download_url": base + "2026.7-beta1/MullvadVPN-2026.7-beta1.pkg"}]},
            {"tag_name": "2026.7", "assets": [{"name": "MullvadVPN-2026.7.pkg", "browser_download_url": base + "2026.7/MullvadVPN-2026.7.pkg"}]},
            {"tag_name": "2026.6", "assets": [{"name": "MullvadVPN-2026.6.pkg", "browser_download_url": "https://elsewhere.example/MullvadVPN-2026.6.pkg"},
                                              {"name": "MullvadVPN-2026.6_universal.pkg", "browser_download_url": base + "2026.6/MullvadVPN-2026.6_universal.pkg"}]},
        ]
        path = os.path.join(tempfile.mkdtemp(prefix="zc-mullvad-"), "releases.json")
        self.addCleanup(shutil.rmtree, os.path.dirname(path))
        write(path, json.dumps(releases))
        # The one asked for; an address that is not the project's own is never taken.
        self.assertEqual(self.run_tool("pick", "--releases", path, "--version", "2026.6").stdout.strip(), base + "2026.6/MullvadVPN-2026.6_universal.pkg")
        self.assertEqual(self.run_tool("pick", "--releases", path).stdout.strip(), base + "2026.7/MullvadVPN-2026.7.pkg")
        self.assertEqual(self.run_tool("pick", "--releases", path, "--version", "2025.1").returncode, 1)


class UpdateAndMullvadScriptTests(unittest.TestCase):
    def setUp(self):
        self.z3 = read(os.path.join(ROOT, "ci", "z3.sh"))
        self.update = read(os.path.join(ROOT, "ci", "z3update.sh"))
        self.mullvad = read(os.path.join(ROOT, "ci", "z3mullvad.sh"))

    def body(self, text, name):
        start = text.index("\n%s() {" % name)
        return text[start:text.index("\n}\n", start)]

    def test_z3_sources_them_before_its_cleanup_and_the_cleanup_takes_them_away_first(self):
        self.assertLess(self.z3.index('. "$ZC_ROOT/ci/z3update.sh"'), self.z3.index("trap clean_up EXIT"))
        self.assertLess(self.z3.index('. "$ZC_ROOT/ci/z3mullvad.sh"'), self.z3.index("trap clean_up EXIT"))
        cleanup = self.body(self.z3, "clean_up")
        self.assertLess(cleanup.index("update_clean_up"), cleanup.index('sudo -n rm -rf "$installed" "$fixture" "$work"'))
        self.assertLess(cleanup.index("mullvad_clean_up"), cleanup.index('sudo -n rm -rf "$installed" "$fixture" "$work"'))
        update = self.body(self.update, "update_clean_up")
        for needle in ("upd_stop_server", "upd_restore_hosts", "upd_restore_rule", "upd_remove_authority", 'test-trust.json'):
            self.assertIn(needle, update)
        self.assertIn("mv_uninstall", self.body(self.mullvad, "mullvad_clean_up"))
        # The uninstaller leaves no update job behind.
        self.assertIn('launchctl print "system/$label.update"', self.body(self.z3, "z3_uninstall"))

    def test_the_update_runs_after_the_lock_checks_and_mullvad_after_the_update(self):
        order = re.findall(r'(?m)^check "[^"]+" (z3_\w+)', self.z3)
        self.assertLess(order.index("z3_loopback_dns"), order.index("z3_update_prepare"))
        self.assertEqual(order[order.index("z3_update_prepare"):order.index("z3_update_done") + 1],
                         ["z3_update_prepare", "z3_update_tampered", "z3_update_other_artifact", "z3_update_lying_names",
                          "z3_update_signatures", "z3_update_staging", "z3_update_swap", "z3_update_not_applicable", "z3_update_rollback",
                          "z3_update_redirect_refused", "z3_update_done"])
        self.assertLess(order.index("z3_update_done"), order.index("z3_mullvad_install"))
        self.assertLess(order.index("z3_mullvad_gone"), order.index("z3_uninstall"))

    def test_every_refusal_uses_bytes_of_its_own_and_never_those_still_to_be_installed(self):
        calls = re.findall(r'(?m)^\s+upd_refused ([\w-]+) ("\$\(upd_zip [^)]*\)"|\S+) ', self.update)
        self.assertEqual([name for name, _ in calls], ["tampered", "other-artifact", "older-as-newer", "dev-as-release",
                                                       "sig-other-key", "sig-other-payload", "sig-forged-cert"])
        archives = [archive for _, archive in calls]
        self.assertEqual(len(set(archives)), len(archives))
        for archive in archives:
            self.assertNotIn("9.0.0)", archive)
            self.assertNotIn("9.0.1)", archive)

    def test_a_broken_signature_is_refused_for_that_signature(self):
        signatures = self.body(self.update, "z3_update_signatures")
        for case, reason in (("sig-other-key", "envelopeSignature"), ("sig-other-payload", "envelopeSignature"),
                             ("sig-forged-cert", "chainSignature")):
            self.assertRegex(signatures, r'upd_refused %s "\$e2e/%s\.zip" "\$served" 9\.0\.0 "\$e2e/%s\.sigstore\.json" "provenance: provenance" %s '
                             % (case, case, case, reason))
        refused = self.body(self.update, "upd_refused")
        self.assertIn('upd_helper_said "the provenance check refused ($why)"', refused)

    def test_staging_refusals_change_the_folder_under_a_stalled_download_and_are_refused_before_provenance(self):
        staging = self.body(self.update, "z3_update_staging")
        self.assertIn("for cname in link owner hardlink folder; do", staging)
        change = self.body(self.update, "upd_staging_change")
        self.assertIn('sudo -n install -o root -g wheel -m 644 "$dir/$bn" "$upd/root-bundle.json"', change)
        self.assertIn('ln -s "$upd/root-bundle.json" "$dir/$bn"', change)
        self.assertIn('sudo -n chown root:wheel "$dir/$bn"', change)
        self.assertIn('ln "$dir/$zn" "$dir/zc-ci-second-name"', change)
        self.assertIn('mv "$dir" "$dir.zc-ci" && ln -s "$dir.zc-ci" "$dir"', change)
        refused = self.body(self.update, "upd_staged_refusal")
        # Bytes of its own each time, never 9.0.0's, which is still to be installed.
        self.assertIn('cp "$(upd_zip 9.0.0)" "$zip" && printf \'staging %s\' "$cname" >>"$zip"', refused)
        # The change is made while the stand-in holds the archive, and only then is it let go.
        self.assertLess(refused.index("--stall"), refused.index('until [ -e "$upd/stall.reached" ]'))
        self.assertLess(refused.index('until [ -e "$upd/stall.reached" ]'), refused.index("upd_staging_change"))
        self.assertLess(refused.index("upd_staging_change"), refused.rindex('touch "$upd/stall.go"'))
        for needle in ('"an update was submitted"', '"update refused (local: unreadable)"', '"the provenance check refused"',
                       "the updates folder cannot be opened as the owner's without a link", "upd_unchanged", "upd_staging_undo"):
            self.assertIn(needle, refused)
        # Nothing of it stays behind on any exit.
        self.assertIn("upd_staging_undo folder", self.body(self.update, "update_clean_up"))
        self.assertIn('touch "$upd/stall.go"', self.body(self.update, "update_clean_up"))

    def test_downloads_come_by_githubs_redirect_and_a_redirect_off_the_list_is_not_followed(self):
        # The decoy has the stand-in's name too, so that a request there would be seen.
        self.assertIn("codeload.github.com", re.search(r'(?m)^upd_names="([^"]*)"', self.update).group(1))
        swap = self.body(self.update, "z3_update_swap")
        self.assertLess(swap.index("upd_wait swap"), swap.index("upd_redirected swap \"$name\" release-assets.githubusercontent.com"))
        rollback = self.body(self.update, "z3_update_rollback")
        self.assertIn("--redirect objects.githubusercontent.com", rollback)
        self.assertIn('upd_redirected rollback "$name" objects.githubusercontent.com', rollback)
        refused = self.body(self.update, "z3_update_redirect_refused")
        # Bytes and a version of its own: a failed download makes the agent wait an hour.
        self.assertIn("cp \"$(upd_zip 9.0.0)\" \"$zip\" && printf 'redirect' >>\"$zip\"", refused)
        self.assertIn('upd_serve "$zip" "$name" 9.0.2 "$(upd_zip 9.0.0).sigstore.json" --redirect codeload.github.com', refused)
        self.assertIn("'^Couldn.t download 9\\.0\\.2'", refused)
        for needle in ('upd_answers "" github.com 302', 'upd_answers "" codeload.github.com ""', 'upd_requests "$name"',
                       'upd_requests "$name.sigstore.json"', '"an update was submitted"', "upd_unchanged redirect-refused"):
            self.assertIn(needle, refused)
        order = re.findall(r'(?m)^check "[^"]+" (z3_\w+)', self.z3)
        self.assertEqual(order.index("z3_update_redirect_refused") + 1, order.index("z3_update_done"))

    def test_the_stand_ins_log_is_counted_by_file_host_and_status(self):
        folder = tempfile.mkdtemp(prefix="zc-upd-")
        self.addCleanup(shutil.rmtree, folder)
        os.mkdir(os.path.join(folder, "update"))
        entries = [("github.com", "a.zip", 302), ("release-assets.githubusercontent.com", "a.zip", 200),
                   ("github.com", "a.zip.sigstore.json", 302), ("codeload.github.com", "b.zip", 200)]
        write(os.path.join(folder, "update", "server.log"),
              "".join(json.dumps({"host": host, "file": name, "status": status}) + "\n" for host, name, status in entries) + "not json\n")

        def run(*arguments):
            script = 'work="$1"; shift; . ci/z3update.sh; "$@"'
            done = subprocess.run(["bash", "-c", script, "bash", folder] + list(arguments), cwd=ROOT, capture_output=True, text=True, timeout=60)
            return done.returncode, done.stdout.strip()

        self.assertEqual(run("upd_answers", "a.zip", "github.com", "302"), (0, "1"))
        self.assertEqual(run("upd_answers", "", "github.com", "302"), (0, "2"))
        self.assertEqual(run("upd_answers", "", "codeload.github.com", ""), (0, "1"))
        self.assertEqual(run("upd_requests", "a.zip"), (0, "1"))
        self.assertEqual(run("upd_requests", "a.zip.sigstore.json"), (0, "0"))
        self.assertEqual(run("upd_redirected", "swap", "a.zip", "release-assets.githubusercontent.com", "0", "0")[0], 0)
        # No new 302, or the file from another host: not what GitHub does.
        self.assertEqual(run("upd_redirected", "swap", "a.zip", "release-assets.githubusercontent.com", "1", "0")[0], 1)
        self.assertEqual(run("upd_redirected", "swap", "a.zip", "objects.githubusercontent.com", "0", "0")[0], 1)

    def test_the_swap_starts_frozen_and_is_judged_frozen_throughout(self):
        swap = self.body(self.update, "z3_update_swap")
        # Checked and downloaded through the VPN (0.4.1's DNS gate asks for that without a click in
        # the window); held while the archive is half sent; frozen by the DNS that answers for real;
        # only then the rest of the archive.
        self.assertIn('--stall "$name" --reached "$upd/swap.reached" --go "$upd/swap.go" --seconds 25', swap)
        check = swap.index('said="$("$zc" update check 2>&1)"')
        reached = swap.index('until [ -e "$upd/swap.reached" ]')
        switch = swap.index('networksetup -setdnsservers "$dns_service" 127.0.0.2')
        frozen = swap.index("'dnsUnknown' in s.get('lock', {}).get('reasons', [])")
        go = swap.rindex('touch "$upd/swap.go"')
        self.assertLess(swap.index("start_real_dns"), switch)
        self.assertLess(check, reached)
        self.assertLess(reached, switch)
        self.assertLess(switch, frozen)
        self.assertLess(frozen, swap.index("z3040.py\" timeline"))
        self.assertLess(swap.index("z3040.py\" timeline"), go)
        self.assertLess(go, swap.index("upd_wait swap"))
        self.assertIn("timeline-judge", swap)
        self.assertIn("--frozen-throughout", swap)
        for needle in ("outcome=installed", "update.marker", "$label.update", "sfltool dumpbtm", "upd_protected_ids", "wait_agent"):
            self.assertIn(needle, swap)

    def test_with_dns_outside_the_vpn_a_plain_check_is_refused_and_the_status_names_the_wait(self):
        swap = self.body(self.update, "z3_update_swap")
        gate = swap[swap.index("before_manifest="):swap.index("upd_swapped=1")]
        self.assertLess(swap.index("upd_wait swap"), swap.index("before_manifest="))
        self.assertLess(swap.index("before_manifest="), swap.index('networksetup -setdnsservers "$dns_service" 198.18.0.2'))
        for needle in ('[ "$gate_exit" -eq 4 ]', "can't confirm that your DNS goes through the VPN",
                       '"$zc" update status', "Automatic checks and downloads wait until it can",
                       '[ "$(upd_requests stable.json)" -eq "$before_manifest" ]'):
            self.assertIn(needle, gate)
        # The words looked for are the agent's own (StringsUpdate.swift, English).
        strings = open(os.path.join(ROOT, "Sources", "ZCCore", "StringsUpdate.swift"), encoding="utf-8").read()
        for words in ("can't confirm that your DNS goes through the VPN", "Automatic checks and downloads wait until it can"):
            self.assertIn(words, strings)
        self.assertIn("public static let refused: Int32 = 4",
                      open(os.path.join(ROOT, "Sources", "ZCCore", "Protocol.swift"), encoding="utf-8").read())

    def test_no_command_after_a_refusal_on_provenance_and_the_command_after_a_rollback(self):
        tampered = self.body(self.update, "z3_update_tampered")
        self.assertIn('grep -n -F "/install.sh | bash"', tampered)
        rollback = self.body(self.update, "z3_update_rollback")
        self.assertIn("releases/download/v9.0.1/install.sh | bash", rollback)
        self.assertIn("outcome=rolled-back", rollback)
        self.assertIn("^reason=helper-start", rollback)

    def test_the_test_trust_is_roots_alone_and_goes_again(self):
        prepare = self.body(self.update, "z3_update_prepare")
        self.assertIn('install -o root -g wheel -m 600 "$e2e/trust.json" "$helper_data/test-trust.json"', prepare)
        self.assertIn("s.get('testTrust') is True", prepare)
        done = self.body(self.update, "z3_update_done")
        self.assertIn("not s.get('testTrust')", done)

    def test_mullvads_status_is_never_stored_raw(self):
        for line in self.mullvad.splitlines():
            if "status -j" in line and not line.lstrip().startswith("#"):
                self.assertIn("z3040.py mullvad-status", line)
        self.assertNotIn("/usr/local/bin/mullvad", self.mullvad)
        self.assertIn('Developer ID Installer: Mullvad VPN AB', self.mullvad)
        self.assertIn('mv_version="${ZC_MULLVAD_VERSION:-2026.6}"', self.mullvad)
        # The spike's captures too (the round that first looked at Mullvad).
        spike = read(os.path.join(ROOT, "ci", "spike", "u1.sh"))
        lines = [line for line in spike.splitlines() if "status -j" in line and not line.lstrip().startswith("#")]
        self.assertEqual(len(lines), 1)
        self.assertIn('| python3 ci/z3040.py mullvad-status --out "$data/u2-$1.json"', lines[0])
        self.assertIn("u2_status_json status-json\n", spike)
        self.assertIn("u2_status_json status-json-after-connect\n", spike)
        self.assertNotIn("u2-status-json.out", spike)

    def mullvad_shell(self, script, folder):
        """Runs SCRIPT after sourcing z3mullvad.sh, with stand-ins in FOLDER/bin first on the PATH."""
        os.makedirs(os.path.join(folder, "data"), exist_ok=True)
        prelude = ('work="$1"; data="$1/data"; zc="$1/bin/zc"; PATH="$1/bin:$PATH"; '
                   '. ci/z3mullvad.sh; sudo() { [ "$1" = -n ] && shift; "$@"; }; ')
        return subprocess.run(["bash", "-c", prelude + script, "bash", folder], cwd=ROOT, capture_output=True, text=True, timeout=60)

    def test_who_holds_port_53_is_kept_as_counts_without_an_address(self):
        folder = tempfile.mkdtemp(prefix="zc-mv-")
        self.addCleanup(shutil.rmtree, folder)
        os.makedirs(os.path.join(folder, "bin"))
        write(os.path.join(folder, "bin", "lsof"),
              "#!/bin/sh\ncat <<'EOF'\n"
              "COMMAND     PID USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME\n"
              "mullvad-d   812 root   23u  IPv4 0x1234567890abcdef      0t0  UDP 127.0.0.100:53\n"
              "mullvad-d   812 root   24u  IPv6 0x1234567890abcdee      0t0  UDP [::1]:53\n"
              "mDNSRespo   190 _mdnsresponder 8u IPv4 0x1234567890abcdec 0t0 UDP 192.0.2.7:53\n"
              "EOF\necho 'lsof: WARNING: cannot stat() /Users/someone/thing' >&2\n")
        os.chmod(os.path.join(folder, "bin", "lsof"), 0o755)
        done = self.mullvad_shell('mv_port53 "$work/port53.txt"; '
                                  "awk '$1 ~ /^mullvad/ && $8 == \"UDP\" { print $9 }' \"$work/port53.txt\" "
                                  "| sed -n 's/^\\(127\\.[0-9.]*\\):53$/\\1/p' | sed -n 1p", folder)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stdout.strip(), "127.0.0.100")
        kept = read(os.path.join(folder, "data", "z3-mullvad-port53.txt"))
        self.assertEqual(kept, "port 53 held by mDNSRespo: 1 sockets\nport 53 held by mullvad-d: 2 sockets\n")
        dns = self.body(self.mullvad, "z3_mullvad_dns")
        self.assertIn('mv_port53 "$mv_dir/port53.txt"', dns)
        self.assertNotIn("lsof", dns)
        self.assertNotRegex(self.mullvad, r'sudo -n lsof[^\n]*>"\$data/')

    def test_a_press_is_refused_only_for_want_of_a_real_click(self):
        folder = tempfile.mkdtemp(prefix="zc-mv-")
        self.addCleanup(shutil.rmtree, folder)
        os.makedirs(os.path.join(folder, "bin"))
        write(os.path.join(folder, "bin", "zc"),
              "#!/bin/sh\ncase \"$3\" in\n"
              "  overview.todo.daemonconnect.connect) echo \"control '$3' needs a real click: only a click in the window can use it\" >&2; exit 1 ;;\n"
              "  settings.enabled) echo \"control '$3' is disabled\" >&2; exit 1 ;;\n"
              "  *) exit 0 ;;\nesac\n")
        os.chmod(os.path.join(folder, "bin", "zc"), 0o755)
        for control, code, said in (("overview.todo.daemonconnect.connect", 0, ""), ("settings.enabled", 1, "not for want of a real click"),
                                    ("confirm.ok", 1, "was taken")):
            done = self.mullvad_shell('mv_real_click_only case "%s"' % control, folder)
            self.assertEqual(done.returncode, code, done.stdout + done.stderr)
            self.assertIn(said, done.stdout)

    def test_the_window_is_read_whole_before_what_it_must_not_say_counts(self):
        window = self.body(self.mullvad, "mv_window")
        self.assertEqual(window.count("|| mv_dump_exit=$?"), 2)
        self.assertIn('[ "$mv_dump_exit" -eq 0 ] && grep -q -F', self.body(self.mullvad, "mv_window_says"))
        disconnected = self.body(self.mullvad, "z3_mullvad_disconnected")
        self.assertLess(disconnected.index('"DNS answered by the daemon: "'), disconnected.index('"DNS answered by the daemon: yes"'))
        dns = self.body(self.mullvad, "z3_mullvad_dns")
        for positive in ('mv_window_says dns 30 overview "Connect Mullvad VPN"', '"VPN with its own daemon: Mullvad VPN"', '"DNS answered by the daemon: "'):
            self.assertLess(dns.index(positive), dns.index('"Forwarded into the tunnel by Mullvad VPN"'))
        # Connect, and the "yes" to an update check that goes out without the VPN, only by a real click.
        presses = self.body(self.mullvad, "mv_presses_need_a_real_click")
        self.assertIn("mv_real_click_only connect overview.todo.daemonconnect.connect", presses)
        self.assertLess(presses.index("debug press settings.update.check"), presses.index("grep -q '^? '"))
        self.assertLess(presses.index("grep -q '^? '"), presses.index("mv_real_click_only update-confirm confirm.ok"))
        self.assertLess(presses.index("mv_real_click_only update-confirm confirm.ok"), presses.index("debug press confirm.cancel"))
        self.assertIn("debug window --close", presses)
        self.assertIn("mv_presses_need_a_real_click", disconnected)

    def test_the_background_items_are_read_whole_or_the_step_is_not_checkable(self):
        swap = self.body(self.update, "z3_update_swap")
        self.assertIn('sudo -n sfltool dumpbtm >"$work/upd-btm.txt" 2>&1', swap)
        self.assertLess(swap.index("btm_exit=$?"), swap.index('grep -q -F "$label.update" "$work/upd-btm.txt"'))
        self.assertLess(swap.index('echo "not checkable: sfltool dumpbtm'), swap.index('grep -q -F "$label.update" "$work/upd-btm.txt"'))
        self.assertNotIn("sfltool dumpbtm 2>/dev/null |", swap)

    def test_the_scripts_hold_no_real_address(self):
        for name in ("z3update.sh", "z3mullvad.sh", "z3040.py", "realchain.sh", "e2e-builds.sh", "mullvadpkg.py"):
            text = read(os.path.join(ROOT, "ci", name))
            for address in re.findall(r"\b\d{1,3}(?:\.\d{1,3}){3}\b", text):
                self.assertRegex(address, r"^(127\.|198\.18\.|192\.0\.2\.|203\.0\.113\.|0\.0\.0\.0)", "%s: %s" % (name, address))


class AboutOwnershipReviewTests(PackageTreeTestCase):
    """Review of 0.4.2 (UI, About and ownership text): what the packaged app tells people beyond
    the window's own texts."""

    def packaged(self):
        done = self.package_run("bash", "ci/package.sh", "x27")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        version = read(self.path("VERSION")).strip()
        import zipfile
        return zipfile.ZipFile(self.path("dist", "out", "ZoneCloak-%s-x27.zip" % version))

    def test_the_local_network_prompt_speaks_chinese_where_the_app_does(self):
        # Info.plist declares zh-Hans (CFBundleLocalizations) and every window text has a Chinese
        # version, but NSLocalNetworkUsageDescription (new in 0.4.2) exists only in English: with
        # Chinese as the Mac's language, the system's Local Network prompt shows the English text.
        with self.packaged() as archive:
            names = archive.namelist()
            info = archive.read("ZoneCloak.app/Contents/Info.plist").decode()
            self.assertIn("NSLocalNetworkUsageDescription", info)
            self.assertIn("<string>zh-Hans</string>", info)
            strings = "ZoneCloak.app/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
            self.assertIn(strings, names, "no Chinese InfoPlist.strings in the bundle")
            self.assertIn("NSLocalNetworkUsageDescription", archive.read(strings).decode("utf-8", "replace"))

    def test_the_unicode_licence_notice_ships_with_the_cldr_data(self):
        # About ZoneCloak says the time zone tables come from Unicode CLDR under the Unicode License
        # (Sources/ZCCore/ZoneLinks.swift is generated from CLDR's timezone.xml). That licence
        # grants use only if its copyright and permission notice appear with the copies or in the
        # associated documentation; the bundle carries the MIT LICENSE.txt alone.
        with self.packaged() as archive:
            texts = [archive.read(name).decode("utf-8", "replace") for name in archive.namelist()
                     if name.startswith("ZoneCloak.app/Contents/Resources/") and name.endswith((".txt", ".md", ".html", ".rtf"))]
        self.assertTrue(any("Unicode" in text and "Permission is hereby granted" in text for text in texts),
                        "the bundle carries no Unicode copyright and permission notice")


class Z3LanInstallKindTests(unittest.TestCase):
    """ci/z3lan.sh follows the install kind (0.4.5 review CI-1): a Mac updated from 0.4.4 keeps
    0.4.4's choice, wants none of the new fixes and is offered them; the checks turn on what the
    offer turns on before they measure. A fresh install keeps its own assertions."""

    def setUp(self):
        self.lan = read(os.path.join(ROOT, "ci", "z3lan.sh"))
        self.z3 = read(os.path.join(ROOT, "ci", "z3.sh"))

    def function(self, text, name):
        start = text.index("\n%s() {" % name)
        return text[start + 1:text.index("\n}\n", start) + 3]

    def run_offer(self, status, dump, calls=1):
        work = tempfile.mkdtemp(prefix="zc-z3lan-")
        self.addCleanup(shutil.rmtree, work, True)
        write(os.path.join(work, "status.json"), json.dumps({"running": True, "status": status}))
        write(os.path.join(work, "dump.txt"), dump)
        script = "\n".join([
            "set -u",
            'data="%s"; released=0.4.4; log="%s/calls"; : >"$log"' % (work, work),
            'helper_status() { cp "%s/status.json" "$1"; }' % work,
            self.function(self.z3, "status_says"),
            self.function(self.z3, "wanted_fixes"),
            'dump_says() { echo "dump $2" >>"$log"; grep -q -e "$2" "%s/dump.txt"; }' % work,
            'set_fixes() { echo "set $*" >>"$log"; }',
            'z3_fact() { echo "fact $*" >>"$log"; }',
            'lan_offer_looked=""',
            self.function(self.lan, "lan_new_fixes_on"),
            "code=0",
        ] + ["lan_new_fixes_on n%d || code=1" % i for i in range(calls)] + ['exit "$code"'])
        done = subprocess.run(["bash", "-c", script], capture_output=True, text=True)
        return done.returncode, read(os.path.join(work, "calls")).splitlines(), done.stdout

    def test_an_updated_mac_is_offered_the_new_fixes_then_turns_on_the_two_the_offer_does(self):
        title = re.search(r'case \.todoNewFixesTitle: return \("[^"]*", "([^"]*)"\)',
                          read(os.path.join(ROOT, "Sources", "ZCCore", "StringsLAN045.swift"))).group(1)
        kept = {"fixes": {"locationServicesOff": "applied", "cityKeysRemoved": "pending", "ipv6OffOnPhysical": "notWanted"}}
        code, calls, out = self.run_offer(kept, "# Overview\n%s\n" % title, calls=2)
        self.assertEqual(code, 0, out)
        self.assertEqual([c for c in calls if c.startswith("dump ")], ["dump " + title], "the Overview is looked at once")
        sets = [c.split()[1:] for c in calls if c.startswith("set ")]
        self.assertEqual(len(sets), 2)
        for fixes in sets:
            self.assertEqual(sorted(fixes), ["cityKeysRemoved", "locationServicesOff", "neutralTimeServer", "routerAddressQueriesBlocked"])
        self.assertIn("fact lanUpdate from=0.4.4 offered:=true", calls)
        # No offer on the Overview: the check fails, and still turns them on to measure them.
        code, calls, out = self.run_offer(kept, "# Overview\n")
        self.assertNotEqual(code, 0)
        self.assertIn("does not offer the new fixes", out)
        # A new fix wanted by itself after the update: the updated Mac's rule is broken.
        for fix in ("neutralTimeServer", "routerAddressQueriesBlocked", "localNetworkDetailsHidden"):
            wanting = {"fixes": dict(kept["fixes"], **{fix: "pending"})}
            code, _, out = self.run_offer(wanting, title)
            self.assertNotEqual(code, 0, fix)
            self.assertIn("wants a new fix by itself", out)

    def test_the_checks_follow_the_install_kind(self):
        time = self.function(self.lan, "z3_lan_time_server")
        router = self.function(self.lan, "z3_lan_router_block")
        for body, first in ((time, 'helper_status "$data/z3-status-lan-time-0.json"'),
                            (router, "wait_status \"s.get('fixes', {}).get('routerAddressQueriesBlocked') == 'applied'\"")):
            gate = re.search(r'\n  if \[ -n "\$released" \]; then\n(?:    .*\n)*?    lan_new_fixes_on \w+ \|\| bad=1\n  fi\n', body)
            self.assertIsNotNone(gate, body)
            self.assertLess(gate.start(), body.index(first), "turned on before it is measured")
        # The fresh install's assertion stays, for a run without update_from only.
        fresh = re.search(r'\n  if \[ -z "\$released" \]; then\n    status_says "\$data/z3-status-lan-time-0.json" '
                          r'"s.get\(\'fixes\', \{\}\).get\(\'neutralTimeServer\'\) in \(\'applied\', \'pending\'\)"', time)
        self.assertIsNotNone(fresh)
        self.assertIn("a fresh install does not want the neutral time server", time)
        # The ntp.conf byte-for-byte comparison stays.
        self.assertIn('lan_wait 60 "$regional_sum" lan_ntp_sum', time)
        # The lease pin is opt-in: the offer never turns it on, so nothing here does.
        self.assertNotIn("localNetworkDetailsHidden", self.function(self.lan, "lan_new_fixes_on").split("set_fixes")[0].split("fixes=")[1])



class Z3PrivTests(unittest.TestCase):
    """ci/z3priv.sh, the privacy fixes of 0.4.6 on the hosted Mac: where its checks run, that what
    it changes is put back on every exit, that it records labels, counts and booleans only, and its
    readers (the NetBIOS form, the take-back's SMB expectation, pf's counters, Chrome's Local State)."""

    def setUp(self):
        self.priv = read(os.path.join(ROOT, "ci", "z3priv.sh"))
        self.z3 = read(os.path.join(ROOT, "ci", "z3.sh"))

    def function(self, text, name):
        start = text.index("\n%s() {" % name)
        return text[start + 1:text.index("\n}\n", start) + 3]

    def bash(self, *lines):
        done = subprocess.run(["bash", "-c", "\n".join(("set -u",) + lines)], capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout

    def scratch(self):
        work = tempfile.mkdtemp(prefix="zc-z3priv-")
        self.addCleanup(shutil.rmtree, work, True)
        return work

    def test_the_netbios_form_is_the_helpers(self):
        swift = read(os.path.join(ROOT, "Tests", "ZCCoreTests", "SMBNames046Tests.swift"))
        cases = re.findall(r'XCTAssertEqual\(FixPlan\.netBIOSName\(fromGeneric: "([^"]*)"\), "([^"]*)"\)', swift)
        self.assertGreaterEqual(len(cases), 5)
        cases += [("Jane Appleseed's MacBook Pro", "JANE-APPLESEEDS"), ("", "MAC")]
        form = self.function(self.priv, "priv_netbios_form")
        for name, want in cases:
            quoted = "'" + name.replace("'", "'\\''") + "'"
            self.assertEqual(self.bash(form, "priv_netbios_form " + quoted).strip(), want, name)

    def smb_reader(self, mode):
        """priv_smb as one of its readings comes back: sudo stands for root's defaults read."""
        work = self.scratch()
        answers = {
            "value": 'echo "MACBOOK-PRO"',
            "absent": 'echo "The domain/default pair of (x, $5) does not exist" >&2; return 1',
            "refused": 'echo "sudo: a password is required" >&2; return 1',
            "corrupt": 'echo "Could not read the property list" >&2; return 1',
            "dictionary": 'printf "{\\n    a = 1;\\n}\\n"',
        }
        return ('work="%s"' % work, "priv_smb_domain=x", self.function(self.z3, "bounded"),
                "sudo() { %s; }" % answers[mode], self.function(self.priv, "priv_smb"))

    def test_an_smb_key_is_absent_only_when_defaults_says_so(self):
        # As the helper tells them apart (HelperExec046.defaultsString): anything but "does not
        # exist" is unreadable, never absent.
        for mode, want in (("value", "value:MACBOOK-PRO"), ("absent", "absent"), ("refused", "unreadable"),
                           ("corrupt", "unreadable"), ("dictionary", "unreadable")):
            self.assertEqual(self.bash(*self.smb_reader(mode) + ("priv_smb NetBIOSName",)).strip(), want, mode)
        helper = read(os.path.join(ROOT, "Sources", "ZCCore", "HelperExec046.swift"))
        self.assertIn('errors.contains("does not exist")', helper)

    def test_the_smb_forms_are_the_ones_the_helper_takes_for_its_own(self):
        form = self.function(self.priv, "priv_smb_form")

        def judge(name, key, found):
            quoted = "'" + found.replace("'", "'\\''") + "'"
            name = "'" + name.replace("'", "'\\''") + "'"
            return self.bash(form, "priv_smb_form %s %s %s" % (name, key, quoted)).strip()
        cases = [
            # What the helper writes (FixPlan.netBIOSName, the generic name for the description).
            ("MacBook Pro", "NetBIOSName", "value:MACBOOK-PRO", "helperForm"),
            ("MacBook Pro", "ServerDescription", "value:MacBook Pro", "helperForm"),
            # Other values of FixPlan.smbOurs: what netbiosd may derive itself, in any key.
            ("MacBook Pro", "NetBIOSName", "value:MacBook-Pro", "netbiosdForm"),
            ("MacBook Pro", "NetBIOSName", "value:macbook-pro", "netbiosdForm"),
            ("MacBook Pro", "NetBIOSName", "value:MacBook Pro", "netbiosdForm"),
            ("MacBook Pro", "ServerDescription", "value:MACBOOK-PRO", "netbiosdForm"),
            ("Mac mini", "NetBIOSName", "value:Mac-mini", "netbiosdForm"),
            # Numbered as macOS numbers a name in use (FixPlan.isSMBOurs).
            ("MacBook Pro", "NetBIOSName", "value:MACBOOK-PRO-2", "numbered"),
            ("MacBook Pro", "ServerDescription", "value:MacBook Pro (2)", "numbered"),
            ("MacBook Pro", "NetBIOSName", "value:MACBOOK-PRO-02", "no"),
            ("MacBook Pro", "NetBIOSName", "value:MACBOOK-PRO-12345", "no"),
            ("MacBook Pro", "ServerDescription", "value:Anna's MacBook Pro", "no"),
            # A computer name macOS numbered: the generic name is the one without the number,
            # and that is what the helper writes.
            ("Mac mini (2)", "NetBIOSName", "value:MAC-MINI", "helperForm"),
            ("Mac mini (2)", "ServerDescription", "value:Mac mini", "helperForm"),
            ("Mac mini (2)", "ServerDescription", "value:Mac mini (2)", "numbered"),
            ("Mac mini (2)", "NetBIOSName", "value:MAC-MINI-2", "numbered"),
            # The field's name, cut to 15 as it is.
            ("Jane Appleseed's MacBook Pro", "NetBIOSName", "value:JANE-APPLESEEDS", "helperForm"),
            ("Jane Appleseed's MacBook Pro", "NetBIOSName", "value:jane-appleseeds", "netbiosdForm"),
            ("Jane Appleseed's MacBook Pro", "NetBIOSName", "value:MACBOOK-PRO", "no"),
            # Nothing read is nobody's.
            ("MacBook Pro", "NetBIOSName", "absent", "no"),
            ("MacBook Pro", "NetBIOSName", "unreadable", "no"),
        ]
        for name, key, found, want in cases:
            self.assertEqual(judge(name, key, found), want, (name, key, found))
        # The Swift tests' cases of isSMBOurs, the same way.
        swift = read(os.path.join(ROOT, "Tests", "ZCCoreTests", "SMBNames046Tests.swift"))
        ours = re.findall(r'XCTAssert(True|False)\(FixPlan\.isSMBOurs\("([^"]*)", generic: "([^"]*)"\)', swift)
        self.assertGreaterEqual(len(ours), 4)
        for truth, value, generic in ours:
            self.assertEqual(judge(generic, "NetBIOSName", "value:" + value) != "no", truth == "True", value)
        # And the sets the helper builds (FixPlan.smbOurs: the name, its NetBIOS form, the local
        # host name cut to 15 as it is, upper and lower).
        plan = read(os.path.join(ROOT, "Sources", "ZCCore", "FixPlan.swift"))
        self.assertIn("return [name, netBIOSName(fromGeneric: name), local, local.uppercased(), local.lowercased()]", plan)
        self.assertIn("let local = String(localHostName(from: name).prefix(15))", plan)

    def test_the_smb_checks_compare_only_what_the_smb_check_wrote(self):
        work = self.scratch()
        # Checkable once z3_priv_smb wrote both keys, whatever was there before install (it
        # writes them itself, also where a key was not set).
        body = self.function(self.priv, "z3_priv_smb")
        self.assertNotIn("is not set on this runner", body)
        checkable = self.function(self.priv, "priv_smb_checkable")
        for nb, sd, want in (("value:A", "value:B", "yes"), ("absent", "value:B", "no"), ("value:A", "absent", "no"),
                             ("absent", "absent", "no")):
            write(os.path.join(work, "priv-smb-written-NetBIOSName"), nb + "\n")
            write(os.path.join(work, "priv-smb-written-ServerDescription"), sd + "\n")
            self.assertEqual(self.bash('work="%s"' % work, "priv_smb_written=1", checkable,
                                       "priv_smb_checkable && echo yes || echo no").strip(), want, (nb, sd))
        self.assertEqual(self.bash('work="%s"' % work, 'priv_smb_written=""', checkable, "priv_smb_checkable && echo yes || echo no").strip(), "no")
        # What was read before install no longer decides it.
        write(os.path.join(work, "priv-smb-NetBIOSName"), "value:A\n")
        write(os.path.join(work, "priv-smb-ServerDescription"), "value:B\n")
        self.assertEqual(self.bash('work="%s"' % work, "priv_smb_read=1", 'priv_smb_written=""', checkable,
                                   "priv_smb_checkable && echo yes || echo no").strip(), "no")
        # The take-back compares only what is checkable, and never an unreadable key: absent
        # against absent, or unreadable against unreadable, shows nothing.
        takeback = self.function(self.priv, "z3_priv_takeback")
        self.assertIn("priv_smb_checkable ||", takeback)
        self.assertLess(takeback.index("if priv_smb_checkable; then"), takeback.index("priv_smb_back 15"))
        compare = self.function(self.priv, "priv_smb_as")
        for found, want in (("value:A", "ok"), ("unreadable", "no"), ("absent", "ok")):
            write(os.path.join(work, "priv-smb-x-NetBIOSName"), found + "\n")
            write(os.path.join(work, "priv-smb-x-ServerDescription"), found + "\n")
            self.assertEqual(self.bash('work="%s"' % work, 'priv_smb() { echo "%s"; }' % found, compare, "priv_smb_as priv-smb-x-").strip(),
                             want, found)
        # A key unreadable before install fails the check before it.
        before = self.function(self.priv, "z3_priv_smb_before")
        self.assertIn('[ "$nb" = unreadable ] || [ "$sd" = unreadable ]', before)
        self.assertLess(before.index("unreadable ]"), before.index("priv_smb_read=1"))
        # Nothing of the SMB checks asks which version the Mac was updated from.
        self.assertNotIn("$released", self.priv)
        self.assertNotIn("${released", self.priv)

    def test_the_smb_names_settle_before_install(self):
        # Settled once NetBIOSName reflects the field's name, or once both read the same for 15
        # s (netbiosd's follow), never after two readings 5 s apart.
        before = self.function(self.priv, "z3_priv_smb_before")
        self.assertIn("priv_smb_settle ||", before)
        settle = self.function(self.priv, "priv_smb_settle")
        self.assertIn("priv_smb_follows_field", settle)
        self.assertIn('-ge "$priv_settle_seconds"', settle)
        self.assertNotIn("sleep 5", settle)
        self.assertRegex(self.priv, r"(?m)^priv_settle_seconds=(1[5-9]|[2-9][0-9])$")
        self.assertRegex(self.priv, r"(?m)^priv_settle_limit=45$")
        self.assertIn('priv_smb_form "$field_computer" NetBIOSName', self.function(self.priv, "priv_smb_follows_field"))
        self.assertIn('priv_smb_form "$field_computer" ServerDescription', self.function(self.priv, "priv_smb_follows_field"))
        self.assertNotIn("sleep 5", before)

    def settle(self, description_follows_at, netbios="value:JANE-APPLESEEDS"):
        """z3_priv_smb_before against a netbiosd whose NetBIOSName reads `netbios` from the start and
        whose ServerDescription follows the field's name `description_follows_at` seconds in (None:
        never). Returns the saved readings and the facts."""
        work = self.scratch()
        world = ('n=0', 'sleep() { n=$((n + 1)); SECONDS=$((SECONDS + 1)); }',
                 'priv_smb() { case "$1" in NetBIOSName) echo "%s" ;; '
                 '*) if [ %d -ge 0 ] && [ "$n" -ge %d ]; then echo "value:$field_computer"; else echo "value:Runner Mac"; fi ;; esac; }'
                 % (netbios, -1 if description_follows_at is None else description_follows_at,
                    -1 if description_follows_at is None else description_follows_at),
                 'z3_fact() { echo "FACT $*"; }')
        out = self.bash('work="%s"' % work, "field_computer=\"Jane Appleseed's MacBook Pro\"", "priv_smb_read=''",
                        "priv_settle_seconds=15", "priv_settle_limit=45", *world,
                        self.function(self.priv, "priv_smb_both"), self.function(self.priv, "priv_smb_form"),
                        self.function(self.priv, "priv_smb_follows_field"), self.function(self.priv, "priv_smb_settle"),
                        self.function(self.priv, "z3_priv_smb_before"),
                        "z3_priv_smb_before")
        return read(os.path.join(work, "priv-smb-NetBIOSName")).strip(), read(os.path.join(work, "priv-smb-ServerDescription")).strip(), out

    def test_the_smb_names_are_judged_against_the_generic_name_once_it_is_applied(self):
        work = self.scratch()
        write(os.path.join(work, "priv-smb-NetBIOSName"), "value:JANE-APPLESEEDS\n")
        write(os.path.join(work, "priv-smb-ServerDescription"), "value:Jane Appleseed's MacBook Pro\n")
        ok = self.function(self.priv, "priv_smb_generic_ok")

        def judge(computer, nb, sd):
            return self.bash('work="%s"' % work, "field_computer=\"Jane Appleseed's MacBook Pro\"",
                             "name_value() { printf '%%s\\n' %s; }" % json.dumps(computer),
                             'priv_smb() { case "$1" in NetBIOSName) echo %s ;; *) echo %s ;; esac; }' % (json.dumps(nb), json.dumps(sd)),
                             self.function(self.priv, "priv_smb_form"), ok, "priv_smb_generic_ok").strip()
        # The name fix did nothing: netbiosd's forms of the field's name are not the generic name's.
        self.assertEqual(judge("Jane Appleseed's MacBook Pro", "value:JANE-APPLESEEDS", "value:Jane Appleseed's MacBook Pro"), "no")
        self.assertEqual(judge("Jane Appleseed's MacBook Pro (2)", "value:JANE-APPLESEEDS", "value:Jane Appleseed's MacBook Pro"), "no")
        # The generic name, and whatever form of it netbiosd derived (after an update from 0.4.4).
        self.assertEqual(judge("MacBook Pro", "value:MacBook-Pro", "value:MacBook Pro"), "ok")
        self.assertEqual(judge("MacBook Pro", "value:MACBOOK-PRO", "value:MacBook Pro"), "ok")
        self.assertEqual(judge("MacBook Pro", "value:JANE-APPLESEEDS", "value:MacBook Pro"), "no")
        self.assertEqual(judge("MacBook Pro", "absent", "value:MacBook Pro"), "no")
        # The check waits for the name fix before it judges, and keeps what it read while protected.
        body = self.function(self.priv, "z3_priv_smb")
        applied = body.index("wait_status \"s.get('fixes', {}).get('genericComputerName') == 'applied'\"")
        self.assertLess(applied, body.index("lan_wait 30 ok priv_smb_generic_ok"))
        self.assertLess(body.index("lan_wait 30 ok priv_smb_generic_ok"), body.index("priv_smb_during_save"))
        save = self.function(self.priv, "priv_smb_during_save")
        self.assertIn('name_value ComputerName >"$work/priv-generic-name"', save)
        self.assertIn('priv_smb "$key" >"$work/priv-smb-during-$key"', save)

    def test_the_description_settles_too_before_the_names_are_kept(self):
        # NetBIOSName follows the field's name at once, ServerDescription 3 s later: what is kept
        # as before install is the description that followed, never the runner's old one.
        nb, sd, out = self.settle(3)
        self.assertEqual((nb, sd), ("value:JANE-APPLESEEDS", "value:Jane Appleseed's MacBook Pro"))
        self.assertIn("settled=fieldName", out)
        # Never following: both stable for 15 s, and kept as they read then.
        nb, sd, out = self.settle(None)
        self.assertEqual(sd, "value:Runner Mac")
        self.assertIn("settled=stable", out)

    def test_the_wifi_check_reads_the_record(self):
        body = self.function(self.priv, "z3_priv_wifi")
        self.assertNotIn("&& recorded=true", body)
        self.assertIn("priv_record_says \"bool(o.get('wifiPower'))\" || status=$?", body)
        record = os.path.join(self.scratch(), "record.json")
        says = self.function(self.priv, "priv_record_says")
        cut = body[body.index("  status=0\n"):body.index("  # shellcheck disable=SC2086\n  set_fixes $without")]
        for text, want in (('{"originals": {"wifiPower": {"on": true}}}', "true 1"), ('{"originals": {}}', "false 0"),
                           ("not json", "unread 1")):
            write(record, text)
            self.assertEqual(self.bash('priv_record="%s"' % record, 'sudo() { [ "$1" = -n ] && shift; "$@"; }', says,
                                       "bad=0; recorded=false", cut, 'echo "$recorded $bad"').strip().splitlines()[-1], want, text)

    def test_the_takeback_proves_the_stop_flushes_the_anchor_and_gets_the_helper_back(self):
        body = self.function(self.priv, "z3_priv_takeback")
        # A rule in the anchor before the bootout, checked there, and checked gone after it.
        probe = body.index('printf \'%s\\n\' "$priv_anchor_probe" | sudo -n pfctl -a "$priv_anchor" -f -')
        self.assertLess(probe, body.index('launchctl bootout "system/$label"'))
        self.assertLess(body.index('[ "$(priv_anchor_lines)" -gt 0 ]'), body.index('launchctl bootout "system/$label"'))
        self.assertIn("anchorLoaded:=$loaded", body)
        self.assertRegex(self.priv, r'(?m)^priv_anchor_probe="block drop out quick on lo0 inet proto udp from any to 127\.0\.0\.254 port 9"$')
        # Bootstrapped again with retries (the old helper's pid never taken for a new one), loudly
        # when it does not come back or does not answer: every later check is then not run.
        self.assertNotIn("launchctl bootstrap system", body)
        self.assertIn('old_pid="$(helper_pid)"', body)
        self.assertIn('if priv_bootstrap "$old_pid"; then\n    booted=true\n  else', body)
        lost = body.index('  if [ "$booted" != true ] || [ "$back" != true ]; then')
        self.assertIn("priv_helper_lost=1", body[lost:lost + 200])
        self.assertLess(body.index('wait_status "isinstance(s.get(\'fixes\'), dict)" 90 priv-takeback-back'), lost)
        self.assertIn('check() {', self.z3)
        self.assertIn('[ -n "${priv_helper_lost:-}" ]', self.function(self.z3, "check"))
        cleanup = self.function(self.z3, "clean_up")
        self.assertLess(cleanup.index("priv_bootstrap"), cleanup.index("admin restore-all"))

    def test_the_bootstrap_is_retried_until_launchd_shows_a_pid(self):
        work = self.scratch()
        log = os.path.join(work, "log")
        bootstrap = "".join(self.function(self.priv, name) for name in ("priv_switched_off", "priv_bootstrap", "priv_bootstrap_once"))

        def run(fail_first, limit):
            # launchd refuses the first bootstraps (error 5 right after a bootout), then lists the
            # job and starts it.
            write(os.path.join(work, "tries"), "0")
            stub = ('sudo() { [ "$1" = -n ] && shift; echo "$*" >>"%s"; case "$2" in '
                    'print) [ -f "%s/listed" ] ;; '
                    'bootstrap) n=$(cat "%s/tries"); echo $((n + 1)) >"%s/tries"; [ "$n" -ge %d ] || return 5; : >"%s/listed" ;; '
                    '*) return 0 ;; esac; }') % (log, work, work, work, fail_first, work)
            pid = 'helper_pid() { [ -f "%s/listed" ] && echo 42; }' % work
            for name in ("listed",):
                if os.path.exists(os.path.join(work, name)):
                    os.remove(os.path.join(work, name))
            if os.path.exists(log):
                os.remove(log)
            done = subprocess.run(["bash", "-c", "\n".join(("set -u", "label=dev.lumen.helper", "daemon_plist=/x.plist",
                                                             "priv_bootstrap_limit=%d" % limit, "sleep() { :; }", stub, pid, bootstrap,
                                                             "priv_bootstrap"))], capture_output=True, text=True, timeout=60)
            return done.returncode, read(log).splitlines()
        code, calls = run(2, 30)
        self.assertEqual(code, 0)
        self.assertEqual(sum(1 for call in calls if call.startswith("launchctl bootstrap system")), 3)
        # launchd lists no override for the job (print-disabled prints nothing here): never
        # switched on, which would write one of its own.
        self.assertEqual(sum(1 for call in calls if call == "launchctl print-disabled system"), 3)
        self.assertFalse([call for call in calls if call.startswith("launchctl enable")])
        # Never back within the limit: it says so (exit 1), and stops trying.
        code, calls = run(10 ** 6, 0)
        self.assertEqual(code, 1)

    def test_the_old_helpers_pid_is_no_helper_back(self):
        # The bootout's helper did not exit in time and launchd still lists the job with its pid
        # (42): not back. It is ended, launchd lets the job go, and the next try bootstraps a new
        # helper (43).
        work = self.scratch()
        log = os.path.join(work, "log")
        bootstrap = "".join(self.function(self.priv, name) for name in ("priv_switched_off", "priv_bootstrap", "priv_bootstrap_once"))

        def run(killable, limit, old="42"):
            write(os.path.join(work, "pid"), "42")
            if os.path.exists(log):
                os.remove(log)
            stub = ('sudo() { [ "$1" = -n ] && shift; echo "$*" >>"%(log)s"; case "$1 $2" in '
                    '"launchctl print") [ -s "%(w)s/pid" ] ;; '
                    '"launchctl bootstrap") echo 43 >"%(w)s/pid" ;; '
                    '"kill -9") [ %(k)s = yes ] && : >"%(w)s/pid" ;; '
                    '*) return 0 ;; esac; }') % {"log": log, "w": work, "k": "yes" if killable else "no"}
            pid = 'helper_pid() { cat "%s/pid"; }' % work
            done = subprocess.run(["bash", "-c", "\n".join(("set -u", "label=dev.lumen.helper", "daemon_plist=/x.plist",
                                                             "priv_bootstrap_limit=%d" % limit, "sleep() { :; }", stub, pid, bootstrap,
                                                             "priv_bootstrap %s" % old))], capture_output=True, text=True, timeout=60)
            return done.returncode, read(log).splitlines(), read(os.path.join(work, "pid")).strip()
        code, calls, now = run(True, 30)
        self.assertEqual((code, now), (0, "43"))
        self.assertIn("kill -9 42", calls)
        self.assertLess(calls.index("kill -9 42"), calls.index("launchctl bootstrap system /x.plist"))
        # One that cannot be ended stays the old helper: never counted as back.
        code, calls, now = run(False, 0)
        self.assertEqual((code, now), (1, "42"))
        self.assertNotIn("launchctl bootstrap system /x.plist", calls)
        # Without an old pid (the clean-up's try), a listed pid is a helper, and nothing is killed.
        code, calls, now = run(False, 0, old="")
        self.assertEqual((code, now), (0, "42"))
        self.assertFalse([call for call in calls if call.startswith("kill")])

    def bootstrap_calls(self, listing, listed=False, readable=True):
        """priv_bootstrap_once against a launchd whose `print-disabled system` prints `listing` (or
        fails, without `readable`), and which lists the job (`listed`) or not. Returns the calls."""
        work = self.scratch()
        log = os.path.join(work, "log")
        write(os.path.join(work, "listing"), listing)
        stub = ('sudo() { [ "$1" = -n ] && shift; echo "$*" >>"%(log)s"; case "$1 $2" in '
                '"launchctl print-disabled") %(disabled)s ;; '
                '"launchctl print") %(listed)s ;; '
                '*) return 0 ;; esac; }') % {"log": log, "listed": "return 0" if listed else "return 113",
                                              "disabled": 'cat "%s/listing"' % work if readable else "return 1"}
        self.bash("label=dev.lumen.helper", "daemon_plist=/x.plist", stub, "helper_pid() { echo 42; }",
                  self.function(self.priv, "priv_switched_off"), self.function(self.priv, "priv_bootstrap_once"),
                  "priv_bootstrap_once")
        return read(log).splitlines()

    def test_the_bootstrap_switches_the_job_on_only_when_launchd_keeps_it_off(self):
        # "launchctl enable" writes an override ('=> enabled') that no command takes away and that
        # outlasts the uninstaller: the run of 8392880c failed its uninstall check for that alone.
        enable = "launchctl enable system/dev.lumen.helper"
        listings = {
            "none": "disabled services = {\n}\n",
            "other": 'disabled services = {\n\t"com.openssh.sshd" => disabled\n\t"dev.lumen.helper.update" => disabled\n}\n',
            "enabled": 'disabled services = {\n\t"dev.lumen.helper" => enabled\n}\n',
            "false": 'disabled services = {\n\t"dev.lumen.helper" => false\n}\n',
            "disabled": 'disabled services = {\n\t"com.openssh.sshd" => enabled\n\t"dev.lumen.helper" => disabled\n}\n',
            "true": 'disabled services = {\n\t"dev.lumen.helper" => true\n}\n',
        }
        for name, listing in listings.items():
            for listed in (False, True):
                calls = self.bootstrap_calls(listing, listed)
                self.assertIn("launchctl print-disabled system", calls, name)
                self.assertEqual(enable in calls, name in ("disabled", "true"), (name, listed, calls))
                if enable in calls:
                    # Switched on before launchd is asked to load or start it.
                    self.assertLess(calls.index(enable), calls.index("launchctl print system/dev.lumen.helper"))
        # A listing that cannot be read writes nothing.
        self.assertNotIn(enable, self.bootstrap_calls("", readable=False))
        # Nowhere else in the scripts is the helper's job switched on.
        for name in Z3_FILES:
            text = read(os.path.join(ROOT, "ci", name))
            for line in text.splitlines():
                if re.search(r"launchctl enable \"?system/", line):
                    self.assertTrue(line.strip().startswith("! priv_switched_off || "), (name, line))

    def test_the_checks_run_in_their_places(self):
        run = re.findall(r'(?m)^\s*(?:\[ [^]]*\] \|\| )?check "[^"]+" (z3_\w+)', self.z3)
        for name in set(re.findall(r"(?m)^(z3_priv_\w+)\(\) \{", self.priv)):
            self.assertEqual(run.count(name), 1, name)
        # Before the install (and the released version), right after the field's names.
        self.assertEqual(run[run.index("z3_field") + 1], "z3_priv_smb_before")
        self.assertLess(run.index("z3_priv_smb_before"), run.index("z3_released"))
        self.assertEqual(run[run.index("z3_fixes") + 1], "z3_priv_smb")
        # The policies and Chrome's reset before the take-back, all before the run's VPN.
        order = ["z3_lan_lease_pin", "z3_priv_webrtc", "z3_priv_chrome_country", "z3_priv_takeback", "z3_priv_wifi", "z3_vpn"]
        self.assertEqual(order, sorted(order, key=run.index))
        # The guard after the follow, before the freeze checks.
        for earlier in ("z3_vpn", "z3_follow", "z3_region_fix"):
            self.assertLess(run.index(earlier), run.index("z3_priv_tunnel_guard"))
        for later in ("z3_running", "z3_freeze"):
            self.assertLess(run.index("z3_priv_tunnel_guard"), run.index(later))
        # The headers list the file and every check of its own.
        self.assertIn("(ci/z3priv.sh)", self.z3[:self.z3.index("\n\n")])
        header = self.priv[:self.priv.index("\n\n")]
        for label in ("smb before", "smb names", "webrtc", "chrome", "take-back", "wifi", "tunnel guard", "uninstall"):
            self.assertIn("#   " + label + " ", header)

    def test_what_it_changes_is_put_back_on_every_exit(self):
        cleanup = self.function(self.z3, "clean_up")
        self.assertIn("\n  priv_clean_up\n", cleanup)
        self.assertLess(cleanup.index('launchctl bootout "system/$label"'), cleanup.index("priv_clean_up"))
        self.assertLess(cleanup.index("lan_clean_up"), cleanup.index("priv_clean_up"))
        self.assertLess(cleanup.index("priv_clean_up"), cleanup.index('"$work"'))
        own = self.function(self.priv, "priv_clean_up")
        for needle in ('pfctl -a "$priv_anchor" -F all', "priv_route_remove", "priv_chrome_put_back", "priv_domains_put_back"):
            self.assertIn(needle, own)
        self.assertIn("route -n delete -host", self.function(self.priv, "priv_route_remove"))
        self.assertIn("priv_left_after_uninstall || bad=1", self.function(self.z3, "z3_uninstall"))
        # The runner's Local State and domains are kept before anything is written into them.
        prepare = self.function(self.priv, "priv_chrome_prepare")
        self.assertLess(prepare.index('cp -p "$priv_chrome_state" "$work/priv-local-state-runner"'),
                        prepare.index('cp "$work/priv-local-state-prepared" "$priv_chrome_state"'))
        webrtc = self.function(self.priv, "z3_priv_webrtc")
        self.assertLess(webrtc.index("priv_domains_save"), webrtc.index("set_fixes $with ||"))

    def test_the_tunnel_guard_is_taken_away_on_every_path_once_wanted(self):
        body = self.function(self.priv, "z3_priv_tunnel_guard")
        after = body[body.index("priv_route_added=1"):]
        self.assertNotIn("return", after, "no way out between the host route and the end")
        end = after[after.index("# (d)"):]
        for needle in ("set_fixes $without", "lan_wait 10 0 priv_anchor_lines", 'lan_wait 15 "$refs_before" lan_references',
                       "priv_route_remove", "s.get('exit', {}).get('state') == 'confirmed'"):
            self.assertIn(needle, end)
        # The revoke is given the confirmation window and its slack.
        self.assertIn('lan_wait "$((priv_confirm_window + priv_look_slack))" 0 priv_anchor_lines', body)
        guard = read(os.path.join(ROOT, "Sources", "ZCCore", "TunnelGuard.swift"))
        window = re.search(r"(?m)^priv_confirm_window=(\d+)$", self.priv)
        self.assertIsNotNone(window)
        self.assertIn("public static let confirmWindow: Timestamp = %s" % window.group(1), guard)
        self.assertIn('public static let anchor = "com.apple/251.ZoneCloakTunnel"', guard)
        self.assertIn('priv_anchor="com.apple/251.ZoneCloakTunnel"', self.priv)

    def test_the_drop_and_the_unconfirmed_apply_are_counted_and_held_as_the_helper_does_it(self):
        body = self.function(self.priv, "z3_priv_tunnel_guard")
        drop = body[body.index("# (b)"):body.index("# (c)")]
        unconfirmed = body[body.index("# (c)"):body.index("# (d)")]
        # (b) and (c) both end on a guard counted as unconfirmed and held: pending, "holding".
        self.assertIn("priv_guard_held=\"s.get('fixes', {}).get('tunnelOutsideBlocked') == 'pending' and s.get('tunnelGuard') == 'holding'\"",
                      self.priv)
        self.assertIn('wait_status "$priv_guard_held" 30 priv-guard-tunnel-back', drop)
        self.assertLess(drop.index("start_client"), drop.index('sleep "$priv_look_seconds"'))
        self.assertLess(drop.index('sleep "$priv_look_seconds"'), drop.index('wait_status "$priv_guard_held"'))
        self.assertIn('wait_status "$priv_guard_held" 15 priv-guard-revoked', unconfirmed)
        self.assertIn('wait_status "$priv_guard_held" 5 priv-guard-held', unconfirmed)
        self.assertLess(unconfirmed.index("set_fixes $without"), unconfirmed.index("set_fixes $with "))
        # Off with nothing of the guard on record ((b)'s revoke cleared it): nothing waits any more.
        self.assertIn("wait_status \"'tunnelOutsideBlocked' not in s.get('fixes', {}) and not s.get('tunnelGuard')\" 30 priv-guard-reset",
                      unconfirmed)
        # No talk of a confirmation carried over in a heartbeat: the helper has none any more.
        self.assertNotIn("noteAgentExit", self.priv)
        # What the script relies on, as the helper decides it now.
        guard = read(os.path.join(ROOT, "Sources", "ZCCore", "TunnelGuard.swift"))
        fix = read(os.path.join(ROOT, "Sources", "zonecloakd", "TunnelGuardFix.swift"))
        requests = read(os.path.join(ROOT, "Sources", "zonecloakd", "Requests.swift"))
        # The tunnel gone while an apply waits: revoked as unconfirmed, counted, held. The helper
        # hands every decision to TunnelGuard.noteDecided, whose .restore(.notConfirmed) arm
        # counts the failure (noteFailed).
        self.assertIn("if input.tunnelCarriesDefault != true && stands && input.confirmation == .waiting { return .restore(.notConfirmed) }", guard)
        decide = self.swift_function(fix, "func decideTunnelGuard(")
        self.assertIn("TunnelGuard.noteDecided(decision, &tunnelGuardMemory, now: now)", decide)
        self.assertLess(decide.index("let decision = TunnelGuard.decide(input)"),
                        decide.index("TunnelGuard.noteDecided(decision, &tunnelGuardMemory, now: now)"))
        noted = self.swift_function(guard, "public static func noteDecided(")
        self.assertRegex(noted, r"case \.restore\(\.notConfirmed\):\s*\n\s*noteFailed\(&memory, now: now\)")
        failed = self.swift_function(guard, "public static func noteFailed(")
        self.assertIn("memory.failures += 1", failed)
        self.assertIn("memory.holdUntil = now + hold", failed)
        self.assertIn("case .restore(.notConfirmed): return .holding", guard)
        self.assertIn("if failures >= failuresBeforeCannot { return .cannotOnThisMac }", guard)
        self.assertIn("guard !input.holding else { return .wait(.holding) }", guard)
        # Only a submission the agent sent with the apply in hand confirms; a heartbeat's state never.
        self.assertIn("memory.appliedAt != nil && memory.agentHasIt && verdictShowsTunnel(verdict)", guard)
        self.assertIn("guard TunnelGuard.submissionConfirms(tunnelGuardMemory, verdict: verdict) else { return }", fix)
        self.assertNotIn("noteAgentExit", fix + requests)
        # Off forgets the failure and the hold (noteNotWanted), also on considerTunnelGuard's way
        # out with nothing of the guard on record, which (b)'s revoke leaves and (c) relies on.
        self.assertIn("memory = TunnelGuardMemory()", self.swift_function(guard, "public static func noteNotWanted("))
        self.assertTrue(self.forgets_when_not_concerned(fix, guard), "considerTunnelGuard's not-concerned way out keeps the hold")
        # The hold outlasts what the script waits for after a revoke; the window is what it gives.
        hold = re.search(r"public static let hold: Timestamp = (\d+)", guard)
        look = re.search(r"(?m)^priv_look_seconds=(\d+)$", self.priv)
        slack = re.search(r"(?m)^priv_look_slack=(\d+)$", self.priv)
        self.assertGreater(int(hold.group(1)), 2 * (int(look.group(1)) + 30) + int(slack.group(1)) + 90)
        # Readings come every 10 s: the wait past a change covers one.
        helper = read(os.path.join(ROOT, "Sources", "zonecloakd", "Helper.swift"))
        self.assertIn('timers.append(repeating(every: 10) { [weak self] in self?.refreshFacts("timer") })', helper)
        self.assertGreater(int(look.group(1)), 10)
        self.assertGreater(int(slack.group(1)), int(look.group(1)))

    @staticmethod
    def swift_function(text, head):
        """The Swift function whose declaration starts with `head`, through its closing brace."""
        start = text.index(head)
        depth, i = 0, text.index("{", start)
        while True:
            if text[i] == "{":
                depth += 1
            elif text[i] == "}":
                depth -= 1
                if depth == 0:
                    return text[start:i + 1]
            i += 1

    def forgets_when_not_concerned(self, fix, guard):
        """Whether considerTunnelGuard forgets the guard's memory on its way out when nothing
        concerns it: the part of it up to the end of the `guard tunnelGuardConcerned else { ... }`
        branch calls TunnelGuard.noteNotWanted(&tunnelGuardMemory) itself, or a TunnelGuard
        function given the memory (such as a noteLook called before the guard) whose body calls
        noteNotWanted or starts the memory afresh."""
        consider = self.swift_function(fix, "func considerTunnelGuard(")
        branch_head = "guard tunnelGuardConcerned else {"
        if branch_head not in consider:
            return False
        branch = self.swift_function(consider, branch_head)
        way_out = consider[:consider.index(branch_head)] + branch
        if "TunnelGuard.noteNotWanted(&tunnelGuardMemory)" in way_out:
            return True
        for name in set(re.findall(r"TunnelGuard\.(\w+)\(&tunnelGuardMemory", way_out)):
            heads = re.findall(r"(?:public )?static func %s\([^)]*\)" % re.escape(name), guard)
            for head in heads:
                body = self.swift_function(guard, head)
                if re.search(r"\bnoteNotWanted\(&memory\)", body) or "memory = TunnelGuardMemory()" in body:
                    return True
        return False

    def test_the_not_concerned_pin_accepts_a_zccore_function_and_refuses_a_missing_call(self):
        guard = ("public static func noteNotWanted(_ memory: inout TunnelGuardMemory) {\n    memory = TunnelGuardMemory()\n}\n"
                 "public static func noteLook(_ memory: inout TunnelGuardMemory, wanted: Bool) {\n"
                 "    if !wanted { noteNotWanted(&memory) }\n}\n"
                 "public static func noteOther(_ memory: inout TunnelGuardMemory) {\n    memory.failures = 0\n}\n")

        def consider(before, inside):
            return ("func considerTunnelGuard(_ why: String) {\n    guard mode == .daemon else { return }\n" + before +
                    "    guard tunnelGuardConcerned else {\n" + inside + "        return\n    }\n"
                    "    guard !tunnelGuardRunning else { return }\n"
                    "    TunnelGuard.noteNotWanted(&tunnelGuardMemory)\n}\n"
                    "func decideTunnelGuard() {\n    if !wanted { TunnelGuard.noteNotWanted(&tunnelGuardMemory) }\n}\n")
        direct = "        if !fixState.isWanted(.tunnelOutsideBlocked) { TunnelGuard.noteNotWanted(&tunnelGuardMemory) }\n"
        self.assertTrue(self.forgets_when_not_concerned(consider("", direct), guard))
        look = "    TunnelGuard.noteLook(&tunnelGuardMemory, wanted: fixState.isWanted(.tunnelOutsideBlocked))\n"
        self.assertTrue(self.forgets_when_not_concerned(consider(look, ""), guard))
        self.assertTrue(self.forgets_when_not_concerned(consider("", "        " + look.strip() + "\n"), guard))
        # A call after the branch, or in decideTunnelGuard only, or a function that does not
        # forget, is no forgetting on that way out.
        self.assertFalse(self.forgets_when_not_concerned(consider("", ""), guard))
        self.assertFalse(self.forgets_when_not_concerned(consider("    TunnelGuard.noteOther(&tunnelGuardMemory)\n", ""), guard))

    def test_the_facts_hold_labels_counts_and_booleans_only(self):
        # The values compared (names, codes, the router, the interface) stay in the work folder.
        allowed = {"nb", "sd", "chrome", "firefox", "on", "off", "priv_policy_on", "gone", "rest", "recorded", "policy", "smb",
                   "before", "anchor", "back", "again", "word", "wired", "dropped", "passed", "refs_before", "refs_on",
                   "word_paused", "word_down", "word_back", "took", "word_revoked", "bad", "settled", "loaded", "priv_helper_lost",
                   "held_back", "held", "kept", "restores", "smb_again", "booted", "written", "generic", "recorded_again",
                   "forgotten", "nb_seen", "sd_seen"}
        lines = self.priv.replace("\\\n", " ").splitlines()
        facts = [line for line in lines if re.match(r"\s*z3_fact ", line)]
        self.assertGreaterEqual(len(facts), 8)
        for line in facts:
            used = set(re.findall(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)", line))
            self.assertLessEqual(used, allowed, line)
            for call in re.findall(r"\$\((\w+)", line):
                self.assertIn(call, ("priv_smb_label",), line)

    def test_the_take_back_expects_the_records_smb_original(self):
        expected = self.function(self.priv, "priv_smb_expected")
        record = os.path.join(self.scratch(), "record.json")

        def run(text):
            write(record, text)
            return self.bash('priv_record="%s"' % record, 'sudo() { [ "$1" = -n ] && shift; "$@"; }',
                             'priv_smb() { echo "value:NOW-$1"; }', expected, "priv_smb_expected NetBIOSName").strip()
        self.assertEqual(run(json.dumps({"originals": {"smbNetBIOSName": {"value": "OLD", "at": 1}}})), "value:OLD")
        self.assertEqual(run(json.dumps({"originals": {"smbNetBIOSName": {"at": 1}}})), "absent")
        self.assertEqual(run(json.dumps({"originals": {"smbServerDescription": {"value": "x", "at": 1}}})), "value:NOW-NetBIOSName")
        self.assertEqual(run("not json"), "unreadable")

    def test_the_written_description_is_one_netbiosd_never_derives(self):
        # netbiosd follows a restored computer name (run 8392880c): a description written as the
        # field computer name would read the same whether the uninstaller put the original back
        # or netbiosd derived it. The written one is a personal value in no form of a name: not
        # the generic name's (the helper takes it for the user's), not the field name's.
        write_at = self.function(self.priv, "priv_smb_write")
        self.assertNotIn('"$field_computer" >"$work/priv-smb-written-ServerDescription"', write_at)
        self.assertIn('priv_netbios_form "$field_computer"', write_at)
        self.assertRegex(self.priv, r"(?m)^priv_smb_personal_description=\"Jane Appleseed's Files\"$")
        self.assertEqual(self.WRITTEN[1], "value:Jane Appleseed's Files")
        form = self.function(self.priv, "priv_smb_form")
        for name in ("MacBook Pro", "Mac mini", "Jane Appleseed's MacBook Pro", "Jane Appleseed's MacBook Pro (2)"):
            for key in ("NetBIOSName", "ServerDescription"):
                quoted = "'" + self.WRITTEN[1].replace("'", "'\\''") + "'"
                self.assertEqual(self.bash(form, "priv_smb_form %s %s %s" % ("'" + name.replace("'", "'\\''") + "'", key, quoted)).strip(),
                                 "no", (name, key))
        # Nothing of it in the logs or the facts: compared only through the work folder.
        self.assertEqual(self.priv.count("$priv_smb_personal_description"), 1)
        self.assertIn('printf \'value:%s\\n\' "$priv_smb_personal_description" >"$work/priv-smb-written-ServerDescription"', write_at)

    # The values z3_priv_smb writes while the generic name is off: the field computer name's
    # NetBIOS form and a personal description netbiosd never derives of a name; and the generic
    # name's forms the helper and netbiosd use.
    WRITTEN = ("value:JANE-APPLESEEDS", "value:Jane Appleseed's Files")
    HELPER_FORMS = ("value:MACBOOK-PRO", "value:MacBook Pro")
    NETBIOSD_FORMS = ("value:MacBook-Pro", "value:MacBook Pro")

    # A stand-in Mac for the SMB checks: the keys are files in `world` (smb-<key>, "value:<text>";
    # none: absent), the computer name world/computer, the helper's record world/record.json. Each
    # sleep is a second (SECONDS) and a tick: a file world/at-<n>-<key> is what the key reads from
    # the n-th tick on ("absent": deleted), counted in world/n across subshells.
    WORLD = (
        'sleep() { SECONDS=$((SECONDS + 1)); tick; }',
        'tick() { local n key; n=$(( $(cat "$world/n" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$world/n"; '
        'for key in NetBIOSName ServerDescription; do [ -f "$world/at-$n-$key" ] || continue; '
        'if [ "$(cat "$world/at-$n-$key")" = absent ]; then rm -f "$world/smb-$key"; else cp "$world/at-$n-$key" "$world/smb-$key"; fi; done; }',
        'later() { local n; n=$(( $(cat "$world/n" 2>/dev/null || echo 0) + $1 )); echo "$3" >"$world/at-$n-$2"; }',
        'priv_smb() { cat "$world/smb-$1" 2>/dev/null || echo absent; }',
        'name_value() { cat "$world/computer"; }',
        'z3_fact() { echo "FACT $*"; }',
    )

    def lan_wait(self):
        lan = read(os.path.join(ROOT, "ci", "z3lan.sh"))
        return lan[lan.index("\nlan_wait() {") + 1:].split("\n}\n")[0] + "\n}"

    def world(self, keys, computer="MacBook Pro", originals=None, written=True):
        """A work folder and a stand-in Mac (WORLD) with the SMB keys as `keys`, the computer name,
        the record's originals, and (with `written`) what z3_priv_smb wrote kept in the work folder."""
        work = self.scratch()
        world = os.path.join(work, "world")
        os.makedirs(world)
        write(os.path.join(work, "priv-smb-NetBIOSName"), "value:JANE-APPLESEEDS\n")
        write(os.path.join(work, "priv-smb-ServerDescription"), "value:Jane Appleseed's MacBook Pro\n")
        if written:
            for key, value in zip(("NetBIOSName", "ServerDescription"), self.WRITTEN):
                write(os.path.join(work, "priv-smb-written-" + key), value + "\n")
        for key, value in zip(("NetBIOSName", "ServerDescription"), keys):
            if value != "absent":
                write(os.path.join(world, "smb-" + key), value + "\n")
        write(os.path.join(world, "computer"), computer + "\n")
        write(os.path.join(world, "record.json"), json.dumps({"originals": originals or {}}))
        return work, world

    def keys(self, world):
        return tuple(read(os.path.join(world, "smb-" + key)).strip() if os.path.exists(os.path.join(world, "smb-" + key)) else "absent"
                     for key in ("NetBIOSName", "ServerDescription"))

    def written_originals(self):
        return {"computerName": {"value": "Jane Appleseed's MacBook Pro", "at": 1},
                "smbNetBIOSName": {"value": self.WRITTEN[0][len("value:"):], "at": 2},
                "smbServerDescription": {"value": self.WRITTEN[1][len("value:"):], "at": 2}}

    def takeback(self, originals, keys=None, stop="back", reapply="generic", rerecord=True, silent=False, written=True, exits_after=0):
        """z3_priv_takeback against the stand-in Mac: the SMB keys as `keys` (the helper's forms of
        the generic name by default) before the bootout, the record holding `originals`. The stop
        (`stop`): "back" puts back what the record says and forgets it (deleting a key on record as
        not set), "delete" deletes both keys, "blip" deletes NetBIOSName and has netbiosd fill it
        with the record's value two seconds later, "netbiosd" has netbiosd derive both keys of the
        field computer name while the computer name stays the generic one (the stop does not put
        the names back) and the helper write the record's values two seconds later, "namesBack"
        does the same with the computer name put back to the field's first ("namesBackOnly": the
        derivation stays), "inbootout" deletes NetBIOSName and fills it with
        the record's value again before launchctl bootout returns, the old pid gone with the
        bootout (exits_after 0), "refused" fails the bootout and leaves the old helper running.
        The new helper's first run (when its status says
        the fixes apply): "generic" writes the helper's forms (and the generic computer name), "flip" writes them and changes
        NetBIOSName to another value 5 s later, "none" writes nothing; with `rerecord` it records the
        keys it found as originals; with `silent` it does not answer. The policies and Chrome's
        keys behave. The old helper exits `exits_after` seconds after the bootout (its stop runs at
        the bootout). Returns the output, the keys after it and the files it kept while protected."""
        work, world = self.world(keys or self.HELPER_FORMS, originals=originals, written=written)
        for flag, on in (("silent", silent), ("rerecord", rerecord)):
            if on:
                write(os.path.join(world, flag), "")
        write(os.path.join(world, "stop"), stop)
        write(os.path.join(world, "reapply"), reapply)
        write(os.path.join(world, "exits-after"), str(exits_after))
        stop_helper = '''stop_helper() {
  : >"$world/stopped"
  echo $(( $(cat "$world/n" 2>/dev/null || echo 0) + $(cat "$world/exits-after") )) >"$world/exit-at"
  python3 - "$world" <<'PY'
import json, os, sys
w = sys.argv[1]
def put(path, text):
    # The check reads the keys while this runs (the bootout runs in the background): a key reads
    # whole or as it was, never half written.
    open(path + ".new", "w").write(text)
    os.replace(path + ".new", path)
record = json.load(open(os.path.join(w, "record.json")))
o = record.get("originals", {})
mode = open(os.path.join(w, "stop")).read()
# netbiosd's own forms of the field computer name (Jane Appleseed's MacBook Pro).
derived = {"NetBIOSName": "value:Jane-Appleseeds", "ServerDescription": "value:Jane Appleseed's MacBook Pro"}
if mode in ("namesBack", "namesBackOnly"):
    put(os.path.join(w, "computer"), "Jane Appleseed's MacBook Pro\\n")
for key in ("NetBIOSName", "ServerDescription"):
    e = o.pop("smb" + key, None)
    path = os.path.join(w, "smb-" + key)
    deleted = mode in ("blip", "inbootout") and key == "NetBIOSName"
    if mode == "delete" or deleted or (isinstance(e, dict) and not isinstance(e.get("value"), str)):
        if os.path.exists(path):
            os.remove(path)
    elif mode in ("netbiosd", "namesBack", "namesBackOnly"):
        put(path, derived[key] + "\\n")
    elif isinstance(e, dict):
        put(path, "value:" + e["value"] + "\\n")
    if isinstance(e, dict) and isinstance(e.get("value"), str) and (deleted or mode in ("netbiosd", "namesBack")):
        put(os.path.join(w, "refill-" + key), "value:" + e["value"] + "\\n")
put(os.path.join(w, "record.json"), json.dumps(record))
PY
  if [ "$(cat "$world/stop")" = inbootout ]; then
    # launchctl bootout returns once the job is gone: the key is filled again before it does,
    # after two readings of the check's (or 2 s, where nothing reads while the bootout runs).
    local n0 tries=0
    n0="$(cat "$world/n" 2>/dev/null || echo 0)"
    while [ "$(cat "$world/n" 2>/dev/null || echo 0)" -lt $((n0 + 2)) ] && [ "$tries" -lt 40 ]; do
      command sleep 0.05
      tries=$((tries + 1))
    done
    cp "$world/refill-NetBIOSName" "$world/smb-NetBIOSName.new" && mv "$world/smb-NetBIOSName.new" "$world/smb-NetBIOSName"
    return 0
  fi
  local key
  for key in NetBIOSName ServerDescription; do
    [ ! -f "$world/refill-$key" ] || later 2 "$key" "$(cat "$world/refill-$key")"
  done
}'''
        first_run = '''first_run() {
  [ ! -f "$world/ran" ] || return 0
  : >"$world/ran"
  if [ -f "$world/rerecord" ]; then
    python3 - "$world" <<'PY'
import json, os, sys
w = sys.argv[1]
record = json.load(open(os.path.join(w, "record.json")))
for key in ("NetBIOSName", "ServerDescription"):
    path = os.path.join(w, "smb-" + key)
    if os.path.exists(path):
        record.setdefault("originals", {})["smb" + key] = {"value": open(path).read().rstrip("\\n")[len("value:"):], "at": 3}
json.dump(record, open(os.path.join(w, "record.json"), "w"))
PY
  fi
  case "$(cat "$world/reapply")" in
    generic | flip) echo value:MACBOOK-PRO >"$world/smb-NetBIOSName"; echo "value:MacBook Pro" >"$world/smb-ServerDescription"
      echo "MacBook Pro" >"$world/computer" ;;
  esac
  [ "$(cat "$world/reapply")" != flip ] || later 5 NetBIOSName value:SOMEONE-ELSE
}'''
        stubs = self.WORLD + (
            'work="%s"' % work, 'world="%s"' % world, 'priv_record="$world/record.json"',
            "field_computer=\"Jane Appleseed's MacBook Pro\"", "priv_smb_read=1", "priv_smb_written=%s" % ("1" if written else '""'),
            "priv_smb_on_record=1", "priv_policy_read=1", "priv_policy_on=1",
            "priv_chrome_reset=1", "priv_anchor=x", "priv_anchor_probe=x", "label=x", "helper=/h", "priv_bootstrap_limit=30",
            'priv_helper_lost=""', "priv_smb_follow=15", stop_helper, first_run,
            # "refused": launchctl bootout fails, and the old helper runs on.
            'sudo() { [ "$1" = -n ] && shift; case "$1" in cat) cat "$2" ;; launchctl) [ "$2" != bootout ] || '
            '{ if [ "$(cat "$world/stop")" = refused ]; then echo 1000000 >"$world/exit-at"; return 1; fi; stop_helper; } ;; '
            'kill) [ -f "$world/exit-at" ] && [ "$(cat "$world/n" 2>/dev/null || echo 0)" -lt "$(cat "$world/exit-at")" ] ;; '
            '*) return 0 ;; esac; }',
            'helper_pid() { if [ -f "$world/stopped" ]; then echo 43; else echo 42; fi; }',
            "priv_bootstrap() { return 0; }",
            'wait_status() { case "$3" in priv-takeback-back) [ ! -f "$world/silent" ] ;; '
            'priv-takeback-again) first_run ;; *) return 0 ;; esac; }',
            'priv_anchor_lines() { if [ -f "$world/stopped" ]; then echo 0; else echo 1; fi; }',
            'priv_policy_same() { [ "$1" != "$work/priv-policy-on.json" ] || first_run; echo yes; }', "priv_local_state() { echo yes; }",
            self.lan_wait(),
        )
        names = ("priv_smb_as", "priv_smb_expected", "priv_smb_checkable", "priv_smb_generic_ok", "priv_smb_form", "priv_smb_label",
                 "priv_smb_during_save", "priv_smb_on_record_now", "priv_steady", "priv_smb_once", "priv_smb_back", "z3_priv_takeback")
        out = self.bash(*stubs + tuple(self.function(self.priv, name) for name in names) +
                        ('z3_priv_takeback; echo "RC=$?"; echo "LOST=$priv_helper_lost"; echo "ONRECORD=$priv_smb_on_record"',))
        during = tuple(read(os.path.join(work, "priv-smb-during-" + key)).strip() if os.path.exists(os.path.join(work, "priv-smb-during-" + key))
                       else None for key in ("NetBIOSName", "ServerDescription"))
        return out, self.keys(world), during

    def test_the_take_back_puts_the_written_names_back_and_the_new_helper_records_them_again(self):
        out, after, during = self.takeback(self.written_originals())
        self.assertIn("RC=0", out, out)
        for fact in ("smbRestored=yes", "smbAfterBootstrap=generic", "smbOriginalsAsWritten:=true", "smbKept:=true", "smb:=true",
                     "smbOnRecordAgain=true", "appliedAgain:=true"):
            self.assertIn(fact, out)
        self.assertIn("ONRECORD=1", out)
        self.assertEqual(after, self.HELPER_FORMS)
        self.assertEqual(during, after)
        # Nothing of the values in the facts, whatever happened.
        for line in out.splitlines():
            if line.startswith("FACT"):
                self.assertNotIn("JANE", line.upper())
                self.assertNotIn("MACBOOK", line.upper())

    def test_the_take_back_fails_when_the_record_does_not_hold_the_written_names(self):
        # Nothing of the SMB keys on record (a helper without SMB code, or one that took the
        # generic name's forms for the user's): the take-back leaves the keys, and that fails.
        out, after, _ = self.takeback({"computerName": {"value": "x", "at": 1}})
        self.assertIn("RC=1", out)
        self.assertIn("the record's SMB originals are not the names written while the fix was off", out)
        self.assertIn("smbOriginalsAsWritten:=false", out)
        # A record holding a key as not set: the stop deletes a key that exists.
        out, after, _ = self.takeback({"smbNetBIOSName": {"at": 1}, "smbServerDescription": self.written_originals()["smbServerDescription"]})
        self.assertIn("RC=1", out)
        self.assertIn("the record holds NetBIOSName as not set: the take-back would delete a key that exists", out)
        self.assertIn("smbKept:=false", out)
        # Without anything written, nothing of it is checkable.
        out, _, _ = self.takeback(self.written_originals(), written=False)
        self.assertIn("RC=1", out)
        self.assertIn("not checkable in full: the SMB check wrote no personal SMB names", out)

    def test_a_key_deleted_by_the_take_back_fails_even_when_netbiosd_fills_it_again(self):
        # NetBIOSName deleted at the stop and filled with the written value two seconds later: the
        # window's first reading is absent, which ends it at once.
        out, after, _ = self.takeback(self.written_originals(), stop="blip")
        self.assertIn("RC=1", out)
        self.assertIn("after the bootout the SMB key NetBIOSName read absent", out)
        self.assertIn("smbKept:=false", out)
        self.assertIn("smb:=false", out)
        # Both deleted and never filled: the same.
        out, after, _ = self.takeback(self.written_originals(), stop="delete")
        self.assertIn("RC=1", out)
        self.assertIn("read absent", out)
        # The window itself, against a key that reads another value, or as before for a while.
        work, world = self.world(self.HELPER_FORMS)
        for key, value in zip(("NetBIOSName", "ServerDescription"), self.WRITTEN):
            write(os.path.join(work, "priv-smb-expected-" + key), value + "\n")
        for key, value in zip(("NetBIOSName", "ServerDescription"), self.HELPER_FORMS):
            write(os.path.join(work, "priv-smb-prebootout-" + key), value + "\n")
        back = self.smb_window(work, world)
        self.assertEqual(self.bash(*back + ('later 3 NetBIOSName "%s"' % self.WRITTEN[0], 'later 4 ServerDescription "%s"' % self.WRITTEN[1],
                                            "priv_smb_back 15",)).strip(), "ok")
        write(os.path.join(world, "n"), "0")
        for name in os.listdir(world):
            if name.startswith("at-"):
                os.remove(os.path.join(world, name))
        write(os.path.join(world, "smb-NetBIOSName"), self.HELPER_FORMS[0] + "\n")
        write(os.path.join(world, "smb-ServerDescription"), self.HELPER_FORMS[1] + "\n")
        self.assertEqual(self.bash(*back + ("later 2 ServerDescription value:SOMEONE-ELSE", "priv_smb_back 15")).strip(),
                         "other ServerDescription")
        write(os.path.join(world, "n"), "0")
        os.remove(os.path.join(world, "at-2-ServerDescription"))
        write(os.path.join(world, "smb-ServerDescription"), self.HELPER_FORMS[1] + "\n")
        self.assertEqual(self.bash(*back + ("priv_smb_back 5",)).strip(), "late")

    def test_the_smb_keys_are_sampled_from_the_bootout_on(self):
        # The stop runs while the old helper exits: a key it deletes, and netbiosd fills again two
        # seconds later, before the helper is gone (four seconds), was still deleted. Read from the
        # bootout on, inside the wait for the exit, it fails at once.
        out, _, _ = self.takeback(self.written_originals(), stop="blip", exits_after=4)
        self.assertIn("RC=1", out, out)
        self.assertIn("after the bootout the SMB key NetBIOSName read absent", out)
        self.assertIn("smbKept:=false", out)
        self.assertIn("smb:=false", out)
        # A stop that puts the originals back while the helper still exits: as expected.
        out, after, _ = self.takeback(self.written_originals(), exits_after=4)
        self.assertIn("RC=0", out, out)
        self.assertIn("smb:=true", out)
        # The SMB verdict comes straight after the wait for the exit, before the policies and
        # Chrome's keys are looked at.
        body = self.function(self.priv, "z3_priv_takeback")
        wait = body.index("  while :; do\n", body.index('launchctl bootout "system/$label"'))
        loop = body[wait:body.index("\n  done\n", wait)]
        self.assertIn("priv_smb_once", loop)
        self.assertIn('sudo -n kill -0 "$old_pid" 2>/dev/null || break', loop)
        self.assertLess(body.index("\n  done\n", wait), body.index("priv_smb_back 15"))
        self.assertLess(body.index("priv_smb_back 15"), body.index('priv_policy_same "$work/priv-policy-pristine.json"'))
        self.assertLess(body.index("priv_smb_back 15"), body.index("priv_local_state back"))

    def smb_window(self, work, world, computer=None):
        """priv_smb_once and priv_smb_back against the stand-in Mac, the computer name as `computer`
        (as the stand-in has it by default: the generic one, as at a stop)."""
        if computer is not None:
            write(os.path.join(world, "computer"), computer + "\n")
        return self.WORLD + ('work="%s"' % work, 'world="%s"' % world, "field_computer=\"Jane Appleseed's MacBook Pro\"",
                             self.function(self.priv, "priv_smb_form"), self.function(self.priv, "priv_smb_once"),
                             self.function(self.priv, "priv_smb_back"))

    def smb_once(self, computer):
        """priv_smb_once for two readings of the keys, the take-back window's files in place."""
        work, world = self.world(self.HELPER_FORMS)
        for key, value in zip(("NetBIOSName", "ServerDescription"), self.WRITTEN):
            write(os.path.join(work, "priv-smb-expected-" + key), value + "\n")
        for key, value in zip(("NetBIOSName", "ServerDescription"), self.HELPER_FORMS):
            write(os.path.join(work, "priv-smb-prebootout-" + key), value + "\n")
        window = self.smb_window(work, world, computer)

        def once(netbios, description):
            for key, value in (("NetBIOSName", netbios), ("ServerDescription", description)):
                path = os.path.join(world, "smb-" + key)
                if value == "absent":
                    if os.path.exists(path):
                        os.remove(path)
                else:
                    write(path, value + "\n")
            return self.bash(*window + ("priv_smb_once",)).strip()
        return once, window, world

    DERIVED = ("value:Jane Appleseed's MacBook Pro", "value:Jane Appleseed's MacBook Pro (2)", "value:Jane-Appleseeds", "value:JANE-APPLESEEDS-2")

    def test_netbiosds_derivation_of_the_field_name_is_a_wait_only_while_the_computer_name_is_the_fields(self):
        # Where something put the computer name back to the field's, netbiosd follows it, and the
        # record's SMB originals are written over its derivation: a reading of that derivation is
        # on the way, like the key as before the bootout; absent, unreadable or anything else
        # still ends the window at once.
        once, window, world = self.smb_once("Jane Appleseed's MacBook Pro")
        for derived in self.DERIVED:
            self.assertEqual(once(self.WRITTEN[0], derived), "wait", derived)
        self.assertEqual(once("value:Jane-Appleseeds", self.WRITTEN[1]), "wait")
        self.assertEqual(once("value:jane-appleseeds", "value:Jane Appleseed's MacBook Pro"), "wait")
        self.assertEqual(once(self.WRITTEN[0], self.WRITTEN[1]), "ok")
        # Not a form of the field's name: still a change made by the take-back.
        self.assertEqual(once(self.WRITTEN[0], "value:Someone Else's Files"), "other ServerDescription")
        self.assertEqual(once("value:JANE-APPLESEED", self.WRITTEN[1]), "other NetBIOSName")
        self.assertEqual(once("absent", "value:Jane Appleseed's MacBook Pro"), "absent NetBIOSName")
        self.assertEqual(once("value:Jane-Appleseeds", "absent"), "absent ServerDescription")
        # The window: netbiosd's derivation, then the record's values within it.
        once("value:Jane-Appleseeds", "value:Jane Appleseed's MacBook Pro")
        self.assertEqual(self.bash(*window + ('later 3 NetBIOSName "%s"' % self.WRITTEN[0], 'later 4 ServerDescription "%s"' % self.WRITTEN[1],
                                              "priv_smb_back 15")).strip(), "ok")
        # The derivation that stays is late: the helper never wrote the record's values.
        write(os.path.join(world, "n"), "0")
        for name in os.listdir(world):
            if name.startswith("at-"):
                os.remove(os.path.join(world, name))
        once("value:Jane-Appleseeds", "value:Jane Appleseed's MacBook Pro")
        self.assertEqual(self.bash(*window + ("priv_smb_back 5",)).strip(), "late")
        # The whole take-back, the names put back first: netbiosd's derivation, the record's values
        # two seconds later.
        out, after, _ = self.takeback(self.written_originals(), stop="namesBack")
        self.assertIn("RC=0", out, out)
        self.assertIn("smb:=true", out)
        self.assertIn("smbKept:=true", out)
        out, after, _ = self.takeback(self.written_originals(), stop="namesBack", exits_after=4)
        self.assertIn("RC=0", out, out)
        self.assertIn("smb:=true", out)
        # The derivation stays: late, not a deletion.
        out, after, _ = self.takeback(self.written_originals(), stop="namesBackOnly")
        self.assertIn("RC=1", out, out)
        self.assertIn("after the bootout the SMB names are not as the record's originals say within 15 s", out)
        self.assertIn("smbKept:=true", out)

    def test_the_field_names_derivation_while_the_name_is_generic_is_a_change_at_a_stop(self):
        # The stop's take-back does not put the computer names back: at a stop the keys go from the
        # generic name's forms straight to the record's originals. A form of the field's name while
        # the computer name still reads as the generic one is no netbiosd following a restore, and
        # ends the window at once.
        once, window, world = self.smb_once("MacBook Pro")
        for derived in self.DERIVED:
            self.assertEqual(once(self.WRITTEN[0], derived), "other ServerDescription", derived)
        self.assertEqual(once("value:Jane-Appleseeds", self.WRITTEN[1]), "other NetBIOSName")
        self.assertEqual(once("value:jane-appleseeds", "value:Jane Appleseed's MacBook Pro"), "other NetBIOSName")
        # As before the bootout, or as expected: unchanged.
        self.assertEqual(once(self.HELPER_FORMS[0], self.WRITTEN[1]), "wait")
        self.assertEqual(once(self.WRITTEN[0], self.WRITTEN[1]), "ok")
        # Judged by the computer name at each reading: the same keys wait once it reads the field's.
        once(self.WRITTEN[0], "value:Jane Appleseed's MacBook Pro")
        write(os.path.join(world, "computer"), "Jane Appleseed's MacBook Pro\n")
        self.assertEqual(self.bash(*window + ("priv_smb_once",)).strip(), "wait")
        write(os.path.join(world, "computer"), "MacBook Pro\n")
        self.assertEqual(self.bash(*window + ("priv_smb_once",)).strip(), "other ServerDescription")
        # A computer name that cannot be read is not the field's.
        os.remove(os.path.join(world, "computer"))
        self.assertEqual(self.bash(*window + ("priv_smb_once",)).strip(), "other ServerDescription")
        # The whole take-back: the derivation of the field's name with the generic name in place
        # fails it at once, even with the record's values written two seconds later.
        out, after, _ = self.takeback(self.written_originals(), stop="netbiosd")
        self.assertIn("RC=1", out, out)
        self.assertIn("smb:=false", out)
        self.assertIn("smbKept:=false", out)
        self.assertIn("neither as before the bootout nor as the record's original", out)
        # The stop as it is: straight from the generic name's forms to the record's originals.
        out, after, _ = self.takeback(self.written_originals(), stop="back")
        self.assertIn("RC=0", out, out)
        self.assertIn("smb:=true", out)
        # The script's own words: the allowance only while the computer name is the field's.
        body = self.function(self.priv, "priv_smb_once")
        self.assertIn('&& { [ "$(name_value ComputerName)" != "$field_computer" ] \\\n'
                      '              || [ "$(priv_smb_form "$field_computer" "$key" "$found")" = no ]; }; then', body)
        # Read after the key: a derivation follows the name, never the other way round.
        self.assertLess(body.index('found="$(priv_smb "$key")"'), body.index("name_value ComputerName"))
        self.assertIn("the stop does not put the names back", self.priv[:self.priv.index("\npriv_anchor=")])

    def test_the_smb_keys_are_sampled_during_the_bootout_itself(self):
        # launchctl bootout returns only once the job is gone, and the stop runs while it waits: a
        # key deleted and filled again before the bootout returns (the old pid already gone) is
        # seen deleted only by readings taken during the bootout.
        out, _, _ = self.takeback(self.written_originals(), stop="inbootout")
        self.assertIn("RC=1", out, out)
        self.assertIn("after the bootout the SMB key NetBIOSName read absent", out)
        self.assertIn("smbKept:=false", out)
        self.assertIn("smb:=false", out)
        # The bootout in the background, its status read in the loop, reaped once it returned.
        body = self.function(self.priv, "z3_priv_takeback")
        self.assertIn('{ sudo -n launchctl bootout "system/$label" >/dev/null 2>&1; echo "$?" >"$work/priv-bootout-status"; } &\n'
                      "  booting=$!\n", body)
        self.assertIn('rm -f "$work/priv-bootout-status"', body)
        self.assertLess(body.index('rm -f "$work/priv-bootout-status"'), body.index('launchctl bootout "system/$label"'))
        loop = body[body.index("  while :; do\n"):]
        loop = loop[:loop.index("\n  done\n")]
        self.assertLess(loop.index('bootout_status="$(cat "$work/priv-bootout-status" 2>/dev/null)"'), loop.index("priv_smb_once"))
        self.assertIn('[ "$SECONDS" -lt "$deadline" ]', loop)
        self.assertIn("deadline=$((SECONDS + 60))", body)
        self.assertIn('    wait "$booting" 2>/dev/null\n', body)

    def test_a_bootout_that_fails_is_told_and_not_waited_for(self):
        # launchctl bootout refused: the helper keeps running, so the wait ends at once (not after
        # 60 s) and the failure is told.
        out, _, _ = self.takeback(self.written_originals(), stop="refused")
        self.assertIn("launchctl bootout failed", out)
        self.assertNotIn("did not exit within 60 s", out)
        self.assertIn("RC=1", out)

    def test_after_the_bootstrap_the_smb_names_are_judged_after_the_new_helpers_first_run_and_on_end(self):
        # The new helper's first run sets the policy keys again (the take-back removed them): the
        # SMB names are judged only after that, and for priv_smb_follow seconds on end.
        body = self.function(self.priv, "z3_priv_takeback")
        policy = body.index('lan_wait 30 yes priv_policy_same "$work/priv-policy-on.json"')
        steady = body.index('priv_steady 30 "$priv_smb_follow" ok priv_smb_generic_ok')
        self.assertLess(body.index("120 priv-takeback-again"), policy)
        self.assertLess(policy, steady)
        self.assertNotIn("lan_wait 30 ok priv_smb_generic_ok", body)
        self.assertRegex(self.priv, r"(?m)^priv_smb_follow=15$")
        self.assertIn("public static let netbiosdFollow: Double = 10", read(os.path.join(ROOT, "Sources", "ZCCore", "HelperFixes.swift")))
        # A second run that changes a key within those 15 s fails it.
        out, _, _ = self.takeback(self.written_originals(), reapply="flip")
        self.assertIn("RC=1", out)
        self.assertIn("the wanted fixes did not apply again after the bootstrap, or did not stay", out)
        self.assertIn("appliedAgain:=false", out)
        # No run at all: the written values stay, which are not the generic name's.
        out, _, _ = self.takeback(self.written_originals(), reapply="none")
        self.assertIn("RC=1", out)
        # A new helper that does not record the values it found: the uninstaller would not put
        # them back, and the uninstall check is told so.
        out, _, _ = self.takeback(self.written_originals(), rerecord=False)
        self.assertIn("RC=1", out)
        self.assertIn("after the bootstrap the helper's record does not hold the written SMB names as their originals", out)
        self.assertIn("smbOnRecordAgain=false", out)
        self.assertIn("ONRECORD=\n", out + "\n")

    def test_priv_steady_wants_every_reading_for_the_whole_hold(self):
        work, world = self.world(self.HELPER_FORMS)
        steady = self.WORLD + ('work="%s"' % work, 'world="%s"' % world, self.lan_wait(), self.function(self.priv, "priv_steady"),
                               'reads() { cat "$world/smb-NetBIOSName"; }')
        self.assertEqual(self.bash(*steady + ('priv_steady 5 15 value:MACBOOK-PRO reads && echo yes || echo no',)).strip(), "yes")
        write(os.path.join(world, "n"), "0")
        self.assertEqual(self.bash(*steady + ('later 9 NetBIOSName value:OTHER', 'priv_steady 5 15 value:MACBOOK-PRO reads && echo yes || echo no')).strip(),
                         "no")
        write(os.path.join(world, "n"), "0")
        os.remove(os.path.join(world, "at-9-NetBIOSName"))
        write(os.path.join(world, "smb-NetBIOSName"), "value:OTHER\n")
        self.assertEqual(self.bash(*steady + ('later 3 NetBIOSName value:MACBOOK-PRO', 'priv_steady 5 15 value:MACBOOK-PRO reads && echo yes || echo no')).strip(),
                         "yes")

    def test_a_helper_that_does_not_answer_after_the_bootstrap_ends_the_run(self):
        out, _, _ = self.takeback(self.written_originals(), silent=True)
        self.assertIn("RC=1", out)
        self.assertIn("LOST=1", out)
        self.assertIn("bootstrapped:=true", out)
        self.assertIn("answeredAgain:=false", out)

    def uninstalled(self, keys, on_record=True, released="0.4.4", read_before=True, events=(), started=False):
        """priv_left_after_uninstall against the stand-in Mac, the keys as `keys`; with `started` the
        readings were started in the background at the uninstaller's end (priv_smb_seen_start)."""
        work, world = self.world(keys, computer="Jane Appleseed's MacBook Pro")
        write(os.path.join(work, "priv-generic-name"), "MacBook Pro\n")
        for key, value in zip(("NetBIOSName", "ServerDescription"), self.HELPER_FORMS):
            write(os.path.join(work, "priv-smb-during-" + key), value + "\n")
        stubs = self.WORLD + (
            'work="%s"' % work, 'world="%s"' % world, 'released="%s"' % released, "priv_smb_read=%s" % ("1" if read_before else '""'),
            "field_computer=\"Jane Appleseed's MacBook Pro\"", "priv_smb_written=1", "priv_smb_on_record=%s" % ("1" if on_record else '""'), 'priv_policy_read=""',
            'priv_chrome_reset=""', "priv_undo=/nowhere", "priv_anchor_lines() { echo 0; }",
            'sudo() { [ "$1" = -n ] && shift; "$@"; }', self.lan_wait(),
            re.search(r"(?m)^priv_smb_seen_readings=.*$", self.priv).group(0),
            re.search(r"(?m)^priv_smb_seen_pid=.*$", self.priv).group(0))
        names = ("priv_smb_as", "priv_smb_checkable", "priv_smb_form", "priv_smb_label", "priv_smb_after_uninstall",
                 "priv_smb_seen_after_uninstall", "priv_smb_seen_now", "priv_smb_seen_start", "priv_smb_seen_last",
                 "priv_left_after_uninstall")
        return self.bash(*stubs + tuple(self.function(self.priv, name) for name in names) + tuple(events) +
                         (("priv_smb_seen_start",) if started else ()) + ('priv_left_after_uninstall; echo "RC=$?"',))

    def test_after_the_uninstaller_the_smb_labels_are_read_every_2_s_for_20_s_and_the_last_judged(self):
        # Run f4256be5: the uninstaller left both keys as netbiosd's derivation of the restored
        # field name. Read once, "never written" and "written, then overwritten later" look the
        # same: both keys' labels are read every 2 s for 20 s (11 readings), the sequence of each
        # recorded in the fact (labels only), and the last reading judged.
        def seen(out, key):
            line = [one for one in out.splitlines() if one.startswith("FACT privSMB phase=uninstalled")][-1]
            return line.split(key + "Seen=")[1].split(" ")[0].split(",")
        # Written, then overwritten by netbiosd's derivation of the field name 6 readings in: the
        # last reading fails it, and the sequence shows it was written first.
        out = self.uninstalled(self.WRITTEN, events=('later 6 NetBIOSName "value:Jane-Appleseeds"',
                                                     'later 6 ServerDescription "value:Jane Appleseed\'s MacBook Pro (2)"'))
        self.assertIn("FACT privSMB phase=uninstalled netBIOSName=fieldName serverDescription=fieldName onRecord:=true", out)
        self.assertEqual(seen(out, "netBIOSName"), ["written"] * 6 + ["fieldName"] * 6)
        self.assertEqual(seen(out, "serverDescription"), ["written"] * 6 + ["fieldName"] * 6)
        self.assertIn("RC=1", out)
        self.assertIn("left: the SMB names are not the originals on record", out)
        # Never written: netbiosd's derivation throughout.
        out = self.uninstalled(("value:Jane-Appleseeds", "value:Jane Appleseed's MacBook Pro (2)"))
        self.assertEqual(seen(out, "netBIOSName"), ["fieldName"] * 12)
        self.assertIn("RC=1", out)
        # Written late, and staying: the last reading passes, the sequence shows the way there.
        out = self.uninstalled(self.HELPER_FORMS, events=('later 3 NetBIOSName "%s"' % self.WRITTEN[0],
                                                         'later 4 ServerDescription "%s"' % self.WRITTEN[1]))
        self.assertIn("netBIOSName=written serverDescription=written onRecord:=true", out)
        self.assertEqual(seen(out, "netBIOSName"), ["unchanged"] * 3 + ["written"] * 9)
        self.assertEqual(seen(out, "serverDescription"), ["unchanged"] * 4 + ["written"] * 8)
        self.assertIn("RC=0", out)
        # Review of round 7: overwritten after the sampler's last reading, before this check: the
        # reading taken at the check is the one judged.
        out = self.uninstalled(self.WRITTEN, events=(
            'eval "orig_$(declare -f priv_smb_seen_after_uninstall)"',
            'priv_smb_seen_after_uninstall() { orig_priv_smb_seen_after_uninstall; echo "value:Jane-Appleseeds" >"$world/smb-NetBIOSName"; }'))
        self.assertEqual(seen(out, "netBIOSName"), ["written"] * 11 + ["fieldName"])
        self.assertIn("netBIOSName=fieldName serverDescription=written onRecord:=true", out)
        self.assertIn("RC=1", out)
        # Nothing on record: the sequence is recorded all the same, and it is not checkable.
        out = self.uninstalled(self.WRITTEN, on_record=False)
        self.assertEqual(seen(out, "netBIOSName"), ["written"] * 12)
        self.assertIn("onRecord:=false", out)
        self.assertIn("RC=1", out)
        # Labels only: nothing of the values in the facts.
        for line in out.splitlines():
            if line.startswith("FACT"):
                self.assertNotIn("JANE", line.upper())
                self.assertNotIn("MACBOOK", line.upper())
        # 2 s apart, 11 readings: 20 s; the last reading is what is judged, not a wait for "written".
        body = self.function(self.priv, "priv_smb_seen_after_uninstall")
        self.assertIn("    [ \"$readings\" -eq 0 ] || sleep 2\n", body)
        self.assertIn("priv_smb_seen_readings=11\n", self.priv)
        left = self.function(self.priv, "priv_left_after_uninstall")
        self.assertNotIn("lan_wait 15 ok priv_smb_as", left)
        self.assertLess(left.index("priv_smb_seen_after_uninstall"), left.index('[ "$nb $sd" = "written written" ]'))

    def test_the_smb_readings_start_in_the_background_at_the_uninstallers_end(self):
        # Between the uninstaller's end and priv_left_after_uninstall come a 5 s pause, the DNS
        # wait, the zone and launchd checks and the wait for the protected apps (tens of seconds):
        # a key written and overwritten by netbiosd within them would read as never written. The
        # readings start straight after the uninstaller returned, in the background, and
        # priv_left_after_uninstall waits for them.
        z3 = read(os.path.join(ROOT, "ci", "z3.sh"))
        body = z3[z3.index("\nz3_uninstall() {"):]
        body = body[:body.index("\n}\n")]
        self.assertIn('  code=$?\n', body)
        after = body[body.index('  code=$?\n'):]
        self.assertLess(after.index("  priv_smb_seen_start\n"), after.index("  sleep 5\n"))
        self.assertLess(after.index("  priv_smb_seen_start\n"), after.index("wait_dns 10 after-uninstall"))
        self.assertLess(after.index("  priv_smb_seen_start\n"), after.index("  priv_left_after_uninstall || bad=1"))
        start = self.function(self.priv, "priv_smb_seen_start")
        self.assertIn("  priv_smb_seen_after_uninstall &\n  priv_smb_seen_pid=$!\n", start)
        left = self.function(self.priv, "priv_left_after_uninstall")
        self.assertIn('wait "$priv_smb_seen_pid"', left)
        # Started at the uninstaller's end and overwritten 3 readings in: the sequence shows the
        # written values first, and the last reading fails it.
        out = self.uninstalled(self.WRITTEN, started=True, events=('later 3 NetBIOSName "value:Jane-Appleseeds"',
                                                                  'later 3 ServerDescription "value:Jane Appleseed\'s MacBook Pro"'))
        self.assertIn("netBIOSNameSeen=" + ",".join(["written"] * 3 + ["fieldName"] * 9) + " ", out)
        self.assertIn("serverDescriptionSeen=" + ",".join(["written"] * 3 + ["pristine"] * 9), out)
        self.assertIn("netBIOSName=fieldName serverDescription=pristine onRecord:=true", out)
        self.assertIn("RC=1", out)
        # Started, written late and staying: passes; the sampler's readings are not taken twice
        # (11 of them, plus the one at the check).
        out = self.uninstalled(self.HELPER_FORMS, started=True, events=('later 2 NetBIOSName "%s"' % self.WRITTEN[0],
                                                                       'later 2 ServerDescription "%s"' % self.WRITTEN[1]))
        self.assertIn("netBIOSNameSeen=" + ",".join(["unchanged"] * 2 + ["written"] * 10) + " ", out)
        self.assertIn("RC=0", out)
        # No SMB check ran: nothing started.
        self.assertIn('[ -n "$priv_smb_on_record$priv_smb_read$priv_smb_written" ] || return 0', start)

    def test_the_uninstaller_puts_back_the_smb_names_on_record_whichever_version_came_before(self):
        # On record: the written values, exactly, after an update from 0.4.4 as after a fresh
        # install; the generic name's forms, or anything else, or a key deleted, fail it.
        for released in ("0.4.4", ""):
            for keys, labels, rc in (
                    (self.WRITTEN, "netBIOSName=written serverDescription=written", 0),
                    (self.HELPER_FORMS, "netBIOSName=unchanged serverDescription=unchanged", 1),
                    (("value:MacBook-Pro", "value:MacBook Pro"), "netBIOSName=generic serverDescription=unchanged", 1),
                    (("absent", self.WRITTEN[1]), "netBIOSName=absent serverDescription=written", 1),
                    (("value:SOMEONE-ELSE", self.WRITTEN[1]), "netBIOSName=other serverDescription=written", 1),
                    ((self.WRITTEN[0], "absent"), "netBIOSName=written serverDescription=absent", 1)):
                out = self.uninstalled(keys, released=released)
                self.assertIn("FACT privSMB phase=uninstalled " + labels + " onRecord:=true", out, (released, keys))
                self.assertIn("RC=%d" % rc, out, (released, keys))
        # netbiosd is given its time: the written values put back a few seconds late pass.
        out = self.uninstalled(self.HELPER_FORMS, events=('later 3 NetBIOSName "%s"' % self.WRITTEN[0],
                                                         'later 4 ServerDescription "%s"' % self.WRITTEN[1]))
        self.assertIn("netBIOSName=written serverDescription=written", out)
        self.assertIn("RC=0", out)
        # netbiosd follows the names the uninstaller restores (run 8392880c): its derivation of the
        # field's computer name left in a key, not overwritten by the recorded original, is told
        # apart as such (the label seen is what the run records), and fails it.
        out = self.uninstalled(("value:jane-appleseeds", "value:Jane Appleseed's MacBook Pro (2)"))
        self.assertIn("FACT privSMB phase=uninstalled netBIOSName=fieldName serverDescription=fieldName onRecord:=true", out)
        self.assertIn("RC=1", out)
        # The field's name as it read before install is still "pristine".
        out = self.uninstalled((self.WRITTEN[0], "value:Jane Appleseed's MacBook Pro"))
        self.assertIn("netBIOSName=written serverDescription=pristine", out)
        self.assertIn("RC=1", out)
        # Nothing on record: not checkable, and failed, also with the keys as written.
        out = self.uninstalled(self.WRITTEN, on_record=False)
        self.assertIn("not checkable: no SMB originals were on record", out)
        self.assertIn("onRecord:=false", out)
        self.assertIn("RC=1", out)
        # No SMB check ran at all: nothing said of the SMB names.
        body = self.function(self.priv, "priv_left_after_uninstall")
        self.assertIn('if [ -n "$priv_smb_on_record" ]; then', body)
        self.assertNotIn("released", body)

    def exercise(self, mode="smb", keys=None, stuck=False, computer="MacBook Pro", forget=None):
        """z3_priv_smb against the stand-in Mac as an update from 0.4.4 leaves it (the names and the
        keys the generic name's, nothing of the keys on record) and a stand-in helper: admin
        set-fixes without genericComputerName puts the field's computer name back (not with
        `stuck`); with it, the generic name, and per `mode` "smb" records each key that is not one
        of the generic name's as its original and writes its own forms (0.4.6), "netbiosd" records
        nothing and leaves the keys to a netbiosd that writes its own forms of the generic name (a
        helper without SMB code), "none" records and writes nothing. With `forget` the record holds
        SMB originals of an earlier fix-on, which the helper's own restore with the fix off forgets
        `forget` seconds after the fix went off ("never": it never does). Every write of a key as
        root is logged with the second it came at (world/writes). Returns the output, the work
        folder and the stand-in Mac."""
        originals = {"computerName": {"value": "Jane Appleseed's MacBook Pro", "at": 1}}
        if forget is not None:
            originals.update({"smbNetBIOSName": {"value": "OLD-ORIGINAL", "at": 1},
                              "smbServerDescription": {"value": "Old original", "at": 1}})
        work, world = self.world(keys or self.NETBIOSD_FORMS, computer=computer, originals=originals, written=False)
        write(os.path.join(world, "mode"), mode)
        if stuck:
            write(os.path.join(world, "stuck"), "")
        if forget not in (None, "never"):
            write(os.path.join(world, "forget-after"), str(forget))
        forget_fn = '''forget() {
  [ -f "$world/forget-at" ] && [ "$(cat "$world/n" 2>/dev/null || echo 0)" -ge "$(cat "$world/forget-at")" ] || return 0
  python3 - "$world/record.json" <<'PY'
import json, sys
record = json.load(open(sys.argv[1]))
for key in ("smbNetBIOSName", "smbServerDescription"):
    record["originals"].pop(key, None)
json.dump(record, open(sys.argv[1], "w"))
PY
  rm -f "$world/forget-at"
}'''
        helper_on = '''helper_on() {
  python3 - "$world" <<'PY'
import json, os, sys
w = sys.argv[1]
mode = open(os.path.join(w, "mode")).read()
ours = {"MacBook Pro", "MACBOOK-PRO", "MacBook-Pro", "macbook-pro"}
record = json.load(open(os.path.join(w, "record.json")))
for key, form, derived in (("NetBIOSName", "MACBOOK-PRO", "MacBook-Pro"), ("ServerDescription", "MacBook Pro", "MacBook Pro")):
    path = os.path.join(w, "smb-" + key)
    found = open(path).read().rstrip("\\n")[len("value:"):] if os.path.exists(path) else None
    if mode == "smb" and found is not None and found not in ours:
        record["originals"]["smb" + key] = {"value": found, "at": 2}
    if mode in ("smb", "netbiosd") and found is not None:
        open(path, "w").write("value:" + (form if mode == "smb" else derived) + "\\n")
json.dump(record, open(os.path.join(w, "record.json"), "w"))
open(os.path.join(w, "computer"), "w").write("MacBook Pro\\n")
PY
}'''
        stubs = self.WORLD + (
            'work="%s"' % work, 'world="%s"' % world, 'data="%s"' % work, 'priv_record="$world/record.json"', "priv_smb_domain=smb",
            "field_computer=\"Jane Appleseed's MacBook Pro\"", "priv_settle_seconds=15", "priv_settle_limit=45", helper_on,
            re.search(r"(?m)^priv_smb_personal_description=.*$", self.priv).group(0),
            'helper_off() { [ -f "$world/stuck" ] || printf "%s\\n" "$field_computer" >"$world/computer"; '
            '[ ! -f "$world/forget-after" ] || echo $(( $(cat "$world/n" 2>/dev/null || echo 0) + $(cat "$world/forget-after") )) >"$world/forget-at"; }',
            forget_fn,
            'set_fixes() { echo "$*" >>"$world/set"; case " $* " in *" genericComputerName "*) helper_on ;; *) helper_off ;; esac; }',
            'lan_fixes_with() { echo "locationServicesOff genericComputerName"; }', 'lan_fixes_without() { echo "locationServicesOff"; }',
            'wait_status() { :; }',
            'sudo() { [ "$1" = -n ] && shift; case "$1 $2" in "cat "*) forget; cat "$2" ;; '
            '"/usr/bin/defaults write") [ "$3" = smb ] && [ "$5" = -string ] && printf "value:%s\\n" "$6" >"$world/smb-$4" '
            '&& echo "$(cat "$world/n" 2>/dev/null || echo 0) $4" >>"$world/writes" ;; '
            '"/usr/bin/defaults delete") rm -f "$world/smb-$4" ;; *) return 1 ;; esac; }',
            self.lan_wait(),
        )
        names = ("priv_netbios_form", "priv_smb_both", "priv_smb_form", "priv_smb_follows_field", "priv_smb_settle", "priv_names_field",
                 "priv_smb_write", "priv_steady", "priv_smb_as", "priv_smb_label", "priv_smb_generic_ok", "priv_smb_during_save",
                 "priv_smb_on_record_now", "priv_smb_put_back", "priv_record_says", "priv_smb_record_clear", "z3_priv_smb")
        out = self.bash(*stubs + tuple(self.function(self.priv, name) for name in names) +
                        ('priv_smb_saved=""; priv_smb_written=""; priv_smb_on_record=""',
                         'z3_priv_smb; echo "RC=$?"; echo "SAVED=$priv_smb_saved WRITTEN=$priv_smb_written ONRECORD=$priv_smb_on_record"',
                         'cp "$world/smb-NetBIOSName" "$world/protected-NetBIOSName" 2>/dev/null; '
                         'cp "$world/smb-ServerDescription" "$world/protected-ServerDescription" 2>/dev/null',
                         'priv_smb_put_back; echo "PUTBACK=$priv_smb_saved"'))
        return out, work, world

    def test_the_smb_check_exercises_0_4_6s_own_smb_handling_after_an_update(self):
        out, work, world = self.exercise()
        self.assertIn("RC=0", out, out)
        self.assertIn("SAVED=1 WRITTEN=1 ONRECORD=1", out)
        self.assertIn("FACT privSMB phase=fixes namesBack:=true originalsForgotten:=true written:=true recorded:=true generic:=true "
                      "netBIOSName=helperForm serverDescription=helperForm", out)
        # Off first, then on again: the generic name wanted again at the end.
        calls = read(os.path.join(world, "set")).splitlines()
        self.assertEqual(calls, ["locationServicesOff", "locationServicesOff genericComputerName"])
        # What was written: the field computer name's NetBIOS form and the name, as root, kept;
        # what was there before, kept for the clean-up, which puts it back.
        self.assertEqual(tuple(read(os.path.join(work, "priv-smb-written-" + k)).strip() for k in ("NetBIOSName", "ServerDescription")),
                         self.WRITTEN)
        self.assertEqual(tuple(read(os.path.join(work, "priv-smb-pristine-" + k)).strip() for k in ("NetBIOSName", "ServerDescription")),
                         self.NETBIOSD_FORMS)
        record = json.loads(read(os.path.join(world, "record.json")))["originals"]
        self.assertEqual(("value:" + record["smbNetBIOSName"]["value"], "value:" + record["smbServerDescription"]["value"]), self.WRITTEN)
        self.assertEqual(self.keys(world), self.NETBIOSD_FORMS)
        self.assertIn("PUTBACK=\n", out + "\n")
        # Neither written value is one of the generic name's: the helper takes them for the user's.
        form = self.function(self.priv, "priv_smb_form")
        for key, value in zip(("NetBIOSName", "ServerDescription"), self.WRITTEN):
            quoted = "'" + value.replace("'", "'\\''") + "'"
            self.assertEqual(self.bash(form, "priv_smb_form 'MacBook Pro' %s %s" % (key, quoted)).strip(), "no")
        # Labels only in the facts.
        for line in out.splitlines():
            if line.startswith("FACT"):
                self.assertNotIn("JANE", line.upper())
                self.assertNotIn("APPLESEED", line.upper())

    def test_the_smb_check_fails_a_helper_that_records_nothing_of_the_smb_keys(self):
        # A helper without SMB code, whose keys netbiosd sets to its forms of the generic name:
        # the keys pass for the generic name's, and nothing is on record. That fails now.
        out, _, world = self.exercise("netbiosd")
        self.assertIn("RC=1", out)
        self.assertIn("the helper's record does not hold the written SMB names as their originals (no)", out)
        self.assertIn("written:=true recorded:=false generic:=true", out)
        self.assertIn("SAVED=1 WRITTEN=1 ONRECORD=\n", out)
        out, _, _ = self.exercise("none")
        self.assertIn("RC=1", out)
        self.assertIn("generic:=false", out)

    def test_the_smb_check_turns_the_generic_name_on_again_whatever_happened(self):
        # The names never come back: nothing is written, the fix is wanted again all the same.
        out, work, world = self.exercise(stuck=True)
        self.assertIn("RC=1", out)
        self.assertIn("with the generic name off the computer name is not the field's again", out)
        self.assertIn("namesBack:=false originalsForgotten:=false written:=false", out)
        self.assertEqual(read(os.path.join(world, "set")).splitlines()[-1], "locationServicesOff genericComputerName")
        self.assertFalse(os.path.exists(os.path.join(work, "priv-smb-written-NetBIOSName")))
        self.assertIn("SAVED= WRITTEN=", out)
        body = self.function(self.priv, "z3_priv_smb")
        off = body.index('set_fixes $without || { echo "the fixes could not be chosen"; return 1; }\n')
        after = body[body.index("\n", off):body.index("set_fixes $with ")]
        self.assertNotIn("return", after, "no way out between the fix off and on again")

    def test_the_personal_names_are_written_only_once_the_helpers_own_restore_is_done(self):
        # With SMB originals on record, the fix off has the helper write them back after the names
        # and forget them: a value written before that would be overwritten, or taken for the
        # helper's. The check waits (60 s at most) until the record holds none, then settles.
        out, work, world = self.exercise(forget=20)
        self.assertIn("RC=0", out, out)
        self.assertIn("originalsForgotten:=true written:=true recorded:=true", out)
        # The check's own two writes (the clean-up's put-back after it writes too).
        writes = read(os.path.join(world, "writes")).split()[:4]
        self.assertEqual(writes[1::2], ["NetBIOSName", "ServerDescription"])
        # Written after the forgetting (second 20) and netbiosd's settle after it.
        self.assertTrue(all(int(at) > 20 + 10 for at in writes[0::2]), writes)
        # Never forgotten: nothing written, said so, and the fix on again all the same.
        out, work, world = self.exercise(forget="never")
        self.assertIn("RC=1", out)
        self.assertIn("the helper's record still holds SMB originals 60 s after the generic name went off (no)", out)
        self.assertIn("namesBack:=true originalsForgotten:=false written:=false", out)
        self.assertFalse(os.path.exists(os.path.join(world, "writes")))
        self.assertEqual(read(os.path.join(world, "set")).splitlines()[-1], "locationServicesOff genericComputerName")
        # Nothing on record from the start (an update from 0.4.4): written without waiting.
        out, work, world = self.exercise()
        self.assertTrue(all(int(at) < 20 for at in read(os.path.join(world, "writes")).split()[:4][0::2]))
        # The order in the check itself: the record, then netbiosd's settle, then the write.
        body = self.function(self.priv, "z3_priv_smb")
        self.assertLess(body.index("lan_wait 60 yes priv_smb_record_clear"), body.index("priv_smb_settle stable"))
        self.assertLess(body.index("priv_smb_settle stable"), body.index("priv_smb_write"))
        clear = self.function(self.priv, "priv_smb_record_clear")
        record = os.path.join(self.scratch(), "record.json")
        for text, want in (('{"originals": {"computerName": {"value": "x", "at": 1}}}', "yes"),
                           ('{"originals": {"smbNetBIOSName": {"value": "x", "at": 1}}}', "no"),
                           ('{"originals": {"smbServerDescription": {"at": 1}}}', "no"), ("not json", "unreadable")):
            write(record, text)
            self.assertEqual(self.bash('priv_record="%s"' % record, 'sudo() { [ "$1" = -n ] && shift; "$@"; }',
                                       self.function(self.priv, "priv_record_says"), clear, "priv_smb_record_clear").strip(), want, text)

    def test_the_smb_keys_are_put_back_as_they_were_before_they_were_written(self):
        # A key that was not set before the write is deleted again; one that was is written back;
        # one that reads so already is left alone. Each exit goes through it.
        out, work, world = self.exercise(keys=("absent", "value:MacBook Pro"))
        self.assertIn("SAVED=1 WRITTEN=1", out)
        self.assertEqual(read(os.path.join(work, "priv-smb-pristine-NetBIOSName")).strip(), "absent")
        self.assertEqual(self.keys(world), ("absent", "value:MacBook Pro"))
        self.assertIn("\n  priv_smb_put_back\n", self.function(self.priv, "priv_clean_up"))
        write_at = self.function(self.priv, "priv_smb_write")
        self.assertLess(write_at.index('>"$work/priv-smb-pristine-$key"'), write_at.index("defaults write"))
        self.assertIn('sudo -n /usr/bin/defaults write "$priv_smb_domain" "$key" -string', write_at)

    def test_the_helper_is_still_pinned_as_on_round_three(self):
        # considerTunnelGuard notes the look (forgetting a fix not wanted) before its
        # not-concerned way out; every decision goes through noteDecided; only a heartbeat's
        # answer names the apply that waits (statusAnswer).
        fix = read(os.path.join(ROOT, "Sources", "zonecloakd", "TunnelGuardFix.swift"))
        guard = read(os.path.join(ROOT, "Sources", "ZCCore", "TunnelGuard.swift"))
        consider = self.swift_function(fix, "func considerTunnelGuard(")
        look = "TunnelGuard.noteLook(&tunnelGuardMemory, wanted: fixState.isWanted(.tunnelOutsideBlocked))"
        self.assertIn(look, consider)
        self.assertLess(consider.index(look), consider.index("guard tunnelGuardConcerned else {"))
        self.assertIn("TunnelGuard.noteDecided(decision, &tunnelGuardMemory, now: now)", self.swift_function(fix, "func decideTunnelGuard("))
        answer = self.swift_function(guard, "public static func statusAnswer(")
        self.assertRegex(answer, r"case \.heartbeat:\s*\n\s*noteNamed\(&memory, sent: status\.tunnelGuardApplied\)\s*\n\s*return status")
        self.assertIn("out.tunnelGuardApplied = nil", answer)
        self.assertEqual(answer.count("noteNamed("), 1)
        requests = read(os.path.join(ROOT, "Sources", "zonecloakd", "Requests.swift"))
        self.assertIn("let answer = TunnelGuard.statusAnswer(status(), to: request, &tunnelGuardMemory)", requests)

    def test_pf_counters_are_read_per_rule(self):
        listing = "\n".join([
            "pass out quick on en0 inet proto udp from any port = 68 to any port = 67 keep state",
            "  [ Evaluations: 9         Packets: 4         Bytes: 1312        States: 0     ]",
            "pass out quick on en0 inet from any to 192.0.2.10 flags S/SA keep state",
            "  [ Evaluations: 9         Packets: 2         Bytes: 168         States: 1     ]",
            "block drop out quick on en0 all",
            "  [ Evaluations: 7         Packets: 3         Bytes: 252         States: 0     ]",
            "block drop out quick on en1 all",
            "  [ Evaluations: 7         Packets: 50        Bytes: 252         States: 0     ]",
        ])
        rules = os.path.join(self.scratch(), "rules.txt")
        write(rules, listing + "\n")
        common = ("priv_anchor=x", "priv_node=192.0.2.10", 'sudo() { cat "%s"; }' % rules, self.function(self.priv, "priv_packets"))
        self.assertEqual(self.bash(*common + ("priv_packets en0 block",)).strip(), "3")
        self.assertEqual(self.bash(*common + ("priv_packets en0 node",)).strip(), "2")
        self.assertEqual(self.bash(*common + ("priv_packets en2 block",)).strip(), "unread")
        grew = self.function(self.priv, "priv_grew")
        self.assertEqual(self.bash(grew, "priv_grew 2 3 && echo yes; priv_grew 3 3 || echo no; priv_grew unread 3 || echo no").split(),
                         ["yes", "no", "no"])

    def test_chromes_local_state_is_judged_against_what_was_written_and_put_back(self):
        work = self.scratch()
        home = os.path.join(work, "home")
        state = os.path.join(home, "Library", "Application Support", "Google", "Chrome", "Local State")
        os.makedirs(os.path.dirname(state))
        runner = '{"browser": {"x": 1}, "variations_country": "us", "profile": {"info_cache": {}}}'
        write(state, runner)
        head = ('work="%s"' % work, 'priv_chrome_state="%s"' % state, 'HOME="%s"' % home,
                self.function(self.priv, "priv_chrome_prepare"), self.function(self.priv, "priv_local_state"),
                self.function(self.priv, "priv_chrome_put_back"))
        self.assertEqual(self.bash(*head + ('priv_chrome_saved=""', 'priv_chrome_made=""', "priv_chrome_prepare", "priv_local_state back")).strip(),
                         "yes")
        written = json.loads(read(state))
        self.assertEqual(written["browser"], {"x": 1})
        self.assertEqual(len(written["variations_permanent_consistency_country"]), 2)
        # The reset as the helper's subcommand makes it: the three keys gone, the rest kept.
        cut = {k: v for k, v in written.items() if not k.startswith("variations_")}
        write(state, json.dumps(cut))
        self.assertEqual(self.bash(*head + ("priv_local_state gone; priv_local_state rest; priv_local_state back",)).split(),
                         ["yes", "yes", "no"])
        cut["browser"] = {"x": 2}
        write(state, json.dumps(cut))
        self.assertEqual(self.bash(*head + ("priv_local_state rest",)).strip(), "no")
        # Put back: the runner's own bytes (kept by priv_chrome_prepare).
        self.bash(*head + ("priv_chrome_saved=file", "priv_chrome_put_back"))
        self.assertEqual(read(state), runner)
        # A runner without Local State: none afterwards, and no folder this run made.
        shutil.rmtree(os.path.join(home, "Library"))
        self.bash(*head + ('priv_chrome_saved=""', 'priv_chrome_made=""', "priv_chrome_prepare", "priv_chrome_put_back"))
        self.assertFalse(os.path.exists(os.path.join(home, "Library", "Application Support", "Google")))


if __name__ == "__main__":
    unittest.main(verbosity=2)
