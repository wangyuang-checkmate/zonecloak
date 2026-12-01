#!/usr/bin/env python3
"""Experiments H1 and H2 (ci/spike/h1.sh): folds the records of one run into a summary and prints the
verdicts, one per line:

    ID <tab> PASS|FAIL|INCONCLUSIVE <tab> one-line summary <tab> data files (space separated) or -

Usage: summary.py h1|h2 RECORDS_DIR SUMMARY_JSON RESULTS_ROOT

RECORDS_DIR holds facts.jsonl (h1_fact), runs.tsv (h1_index: label, case, service, user, build, expect)
with runs/LABEL.{json,err,rc}, and for H1 the helper's journal (helper-log.txt). A call counts as
answered by the helper only when the helper's journal has its ACCEPT line and the client got the reply
carrying its tag; as refused only when the client ran and neither happened. A call that left no record
proves nothing either way: what is missing makes a verdict INCONCLUSIVE, never PASS or FAIL. Each
verdict in SUMMARY_JSON carries the design consequence of its outcome for 0.3.0.

The hosted runners have SIP off. What AMFI, launch constraints, dyld or app-bundle protection let through
there may be refused on a Mac with SIP on, so such outcomes do not carry over (refusals do): with SIP not
on, a verdict that rests on one says so in its summary and consequence, and SUMMARY_JSON lists it under
sip.repeatWithSipOn, for U2 (the user's Mac, SIP on) to repeat before 0.3.0 relies on it."""
import json
import os
import re
import sys

GENUINE_MARK = "zcspike-h1-client-first-build"
PEER_EVENTS = {"CONNECT", "HOLD", "HELD", "REJECT-UID", "REJECT-NO-UID", "REJECT-NO-PIN", "REQUIRE", "ACCEPT",
               "REFUSE-AT-CALL", "INVALIDATED", "INTERRUPTED"}
JOURNAL_LINE = re.compile(r"^(?P<time>\d+(?:\.\d+)?) (?P<event>[A-Z][A-Z-]*)(?P<rest>.*)$")
# What dyld writes when it refuses to load an inserted library into a process (library validation).
DYLD_REFUSAL = re.compile(r"dyld.*(not valid for use in process|library load disallowed|Library not loaded|"
                          r"code signature|Team ID)", re.IGNORECASE)
SERVICES = {"conn": "zcspike.h1.conn", "lsnr": "zcspike.h1.lsnr", "open": "zcspike.h1.open"}

ANSWERED = ("accepted", "helper-accepted", "answered-without-record")

# The marks the two builds of the H2 agent write when they start (agent/main.swift).
AGENT_FIRST = "zcspike-h2-agent-first-build"
AGENT_UPDATE = "zcspike-h2-agent-second-build"

# Outcomes a runner with SIP off cannot settle for a Mac with SIP on: what they rest on was let through
# here (research h1-research-b, "results that do not carry over from SIP-off runners": anything about AMFI,
# launch constraints or notarization that works, app-bundle protection and App Management, dyld
# restrictions on hardened processes). {verdict ID: {outcome: what was let through}}.
SIP_DEPENDENT = {
    "H1-3-dyld": {"FAIL": "an inserted library got into the hardened client (dyld, AMFI)"},
    "H1-8-app-path": {"FAIL": "the user replaced the root-owned app in /Applications (App Management, bundle "
                              "protection)"},
    "H2-smappservice": {"PASS": "an ad-hoc SMAppService agent was registered and started (acceptance of ad-hoc "
                                "code, launch constraints)"},
    "H2-update": {"PASS": "the rebuilt agent was started without a new registration: no launch constraint derived "
                          "from the registered ad-hoc agent (whose designated requirement is its cdhash) was "
                          "enforced here"},
}
SIP_LINE = re.compile(r"status:\s*(enabled|disabled)\b", re.IGNORECASE)

CONSEQUENCES = {
    "H1-install": {
        "PASS": "U8.2/U8.4 stand: a legacy daemon installed by the sudo script runs with root alone, no approval "
                "step. The BTM record shows the name Login Items uses for it (name the helper binary for users "
                "accordingly) and whether AssociatedBundleIdentifiers attributes ad-hoc code; a refused "
                "quarantined plist or program means the install script must strip quarantine from both.",
        "FAIL": "The legacy route is closed on this system: no helper there (Plan B: the user sets the zone, soft "
                "lock) until there is a Developer ID or SMAppService.daemon.",
    },
    "H1-1-genuine": {
        "PASS": "Pinning an ad-hoc client by cdhash through the NSXPC requirement APIs works here; the plan stands. "
                "The client-side pin of the helper says whether the app can also pin the helper's cdhash.",
        "FAIL": "NSXPC does not honour ad-hoc cdhash requirements here: re-test with "
                "xpc_connection_set_peer_code_signing_requirement (12.0+) or a lightweight requirement (14.4+), or "
                "drop to uid-only authentication with a helper API that is safe for any same-user caller (F4).",
    },
    "H1-2-impostor": {
        "PASS": "Identifier checks are worthless and the cdhash pin is the gate, as planned; the control shows that "
                "the pin, not the place the code runs from, decides.",
        "FAIL": "The pin does not bind code: the helper must treat every caller as untrusted (no client-named zone, "
                "admin authorization for pause, restore and uninstall, nothing revealing in refusals).",
    },
    "H1-2t-tampered-copy": {
        "PASS": "At run time the pin also binds the sealed resources and Info.plist of the bundle.",
        "FAIL": "The pin authenticates the executable's code, not the bundle: ZoneCloak must not load anything "
                "security-relevant from its bundle (resources, Info.plist-driven behaviour), or the helper must "
                "check the peer's code on disk (SecCodeCreateWithXPCMessage, SecCodeCopyStaticCode, "
                "SecStaticCodeCheckValidity with kSecCSStrictValidate; this needs the C XPC API, NSXPC does not hand "
                "out the message). With H1-8 failing, any same-user process can run such a copy.",
    },
    "H1-3-dyld": {
        "PASS": "Hardened runtime keeps inserted libraries out of the pinned client here. The control shows whether "
                "a cdhash pin alone admits injected code (injection leaves the cdhash unchanged): then "
                "ci/package.sh must sign ZoneCloak with --options runtime, and the full e2e must run hardened "
                "before 0.3.0 relies on the pin.",
        "FAIL": "SIP is not on here, so this says nothing about SIP-on Macs: U2 on the user's Mac must repeat it. If "
                "it also fails there, the helper must not trust the app at all (F4).",
        "FAIL:sip-on": "SIP is on here, so this carries over: hardened runtime does not keep inserted code out of the "
                       "pinned client, and the helper must not trust the app at all (F4).",
    },
    "H1-4-other-user": {
        "PASS": "Other accounts pass the cdhash pin with the very same app and are kept out only by the euid check "
                "(NSXPCConnection.effectiveUserIdentifier): both checks stay mandatory.",
        "FAIL": "effectiveUserIdentifier cannot be trusted: use the C API's euid or audit token, or a per-user "
                "socket checked with LOCAL_PEERCRED.",
        "INCONCLUSIVE": "Needs a real second GUI login on a Mac.",
    },
    "H1-5-new-build": {
        "PASS": "Every app update needs a root re-pin through the sudo update script, and the app is refused in "
                "between (heartbeat freeze plus 'the helper does not recognise this version'). 5r says whether the "
                "helper can take a new pin without a restart on the listener gate; the per-connection gate reads "
                "the pin per connection by construction. The helper keeps exactly one pin (5c).",
        "FAIL": "The helper must keep exactly one pin, check it on every connection, and restart after a re-pin.",
    },
    "H1-6-uninstall": {
        "PASS": "The uninstaller is restore, bootout, delete (research Q6b). A BTM record left behind is cosmetic "
                "and goes away by itself; never run resetbtm. An 'enabled' override left by launchctl enable is "
                "harmless.",
        "FAIL": "The uninstaller must also wait for bootout to finish, clear a 'disabled' override with launchctl "
                "enable, or remove what was left (see the summary).",
    },
    "H1-7-exec-race": {
        "PASS": "The per-connection requirement holds against send-then-exec: it is not checked against whatever "
                "runs under the sender's pid later. The XPC design holds for this gate; a Unix socket with pid "
                "checks stays ruled out.",
        "FAIL": "No XPC code-identity check is race-free here: make every helper call safe for any same-user caller "
                "(F4). The C API's peer requirement most likely runs the same libxpc check, so switching would not "
                "help.",
    },
    "H1-7l-exec-race-listener": {
        "PASS": "The listener-level requirement holds against send-then-exec too: 0.3.0 may use either gate.",
        "FAIL": "The listener gate is pid-racy: 0.3.0 must not use it, and the helper API must be safe for any "
                "same-user caller (F4).",
        "INCONCLUSIVE": "The listener gate's race behaviour is not shown: 0.3.0 uses the per-connection gate, whose "
                        "behaviour H1-7 measures.",
    },
    "H1-8-app-path": {
        "PASS": "Here the user could not move the root-owned app; repeat on the user's Mac (research E10, App "
                "Management) before relying on it.",
        "FAIL": "0.3.0 cannot treat the /Applications path as root-controlled: the install script computes the pin "
                "in its root-owned staging directory and checks the placed copy against it (as done here), the "
                "helper never derives trust from the path, and nothing root runs or reads may live in the app "
                "bundle. U8.4's 'your account cannot change the app' does not hold for an admin account here. "
                "Repeat on the user's Mac (E10, App Management).",
    },
    "H1-9-privileged-lookup": {
        "PASS": "A same-user agent can take the helper's service name in the user's session, and only .privileged "
                "keeps the client on the root helper: the app must always connect with .privileged.",
        "FAIL": ".privileged does not protect the lookup: the app must pin the helper's cdhash (H1-1's client-side "
                "pin) before it trusts any answer.",
    },
    "H1-10-switched-off": {
        "PASS": "(Stand-in: launchctl disable, not the Login Items switch.) statusForLegacyPlist said 'enabled' while "
                "the helper ran and something else while it was disabled: it reports this kind of switch-off, so the "
                "app can notice it. Whether the Login Items switch does the same stays open for U2/E0.",
        "PASS:one-way": "(Stand-in: launchctl disable, not the Login Items switch.) statusForLegacyPlist reports this "
                        "kind of switch-off, but it did not say 'enabled' again after launchctl enable: the app may "
                        "warn when it reads anything but 'enabled', but must not treat the helper as off while its "
                        "XPC calls succeed. Whether the Login Items switch does the same stays open for U2/E0.",
        "FAIL": "(Stand-in: launchctl disable, not the Login Items switch.) statusForLegacyPlist kept saying "
                "'enabled' while launchd had the job disabled: ZoneCloak must also treat XPC failures as 'helper "
                "off'. The Login Items switch itself stays open for U2/E0.",
        "FAIL:never-enabled": "(Stand-in: launchctl disable, not the Login Items switch.) statusForLegacyPlist did not "
                              "report the installed, running helper as 'enabled', so its value cannot show a "
                              "switch-off either: ZoneCloak must not rely on it and must treat XPC failures as "
                              "'helper off'. The Login Items switch itself stays open for U2/E0.",
    },
    "H1-keepalive": {
        "PASS": "The lock owner comes back by itself after a crash; apps it froze with SIGSTOP stay frozen meanwhile "
                "(fail-closed).",
        "FAIL": "A separate watchdog or alarm path is needed.",
    },
    "H2-smappservice": {
        "PASS": "SIP is on here: U8.4's background agent without UI can be an SMAppService agent inside the "
                "root-owned app (if only through LaunchServices: the GUI app registers it, never the CLI). The root "
                "helper's heartbeat timeout must still cover a missing agent (F3).",
        "PASS:sip-off": "Runner only (SIP not on here): launch constraints and the acceptance of ad-hoc code may not "
                        "be enforced on this runner, so this does not show that an SMAppService agent works on a Mac "
                        "with SIP on. Repeat H2 on a SIP-on Mac (U2) before choosing the SMAppService route; until "
                        "then plan for the ~/Library/LaunchAgents route (H2-launchctl). The root helper's heartbeat "
                        "timeout must cover a missing agent either way (F3).",
        "FAIL": "Use a ~/Library/LaunchAgents plist (H2-launchctl) instead.",
    },
    "H2-update": {
        "PASS": "SIP is on here: an update by the sudo script keeps the SMAppService agent running without "
                "registering it again.",
        "PASS:sip-off": "Runner only (SIP not on here): for ad-hoc code the designated requirement is the cdhash of "
                        "that build, so if launchd derives a spawn constraint from the registered agent (inferred, "
                        "research Q1d), it refuses every updated agent wherever launch constraints are enforced, and "
                        "this runner may not enforce them. Repeat H2 on a SIP-on Mac (U2) before choosing the "
                        "SMAppService route; until then plan for the ~/Library/LaunchAgents route (H2-launchctl), "
                        "since an agent left down by an update keeps the protected apps frozen by the heartbeat "
                        "timeout.",
        "FAIL": "After each update the agent stays down until the app registers it again: the update script must "
                "start the new app to re-register (protected apps stay frozen by the heartbeat timeout meanwhile), "
                "or 0.3.0 takes the ~/Library/LaunchAgents route.",
    },
    "H2-launchctl": {
        "PASS": "There is a keep-alive agent without SMAppService, but its plist is writable by the user (any "
                "same-user process can remove it): the helper must freeze protected apps when the heartbeat stops.",
        "FAIL": "If both H2 routes fail: no per-user keep-alive; the UI stays a mainApp login item and the root "
                "helper alone holds the lock.",
    },
}


def read(path, default=""):
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError:
        return default


def last_json(text):
    for line in reversed((text or "").splitlines()):
        line = line.strip()
        if line.startswith("{"):
            try:
                return json.loads(line)
            except ValueError:
                continue
    return None


def load_facts(folder):
    out = {}
    for line in read(os.path.join(folder, "facts.jsonl")).splitlines():
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        out.setdefault(entry.get("key"), []).append(entry)
    return out


def last(facts, key, **match):
    for entry in reversed(facts.get(key) or []):
        if all(entry.get(name) == value for name, value in match.items()):
            return entry
    return None


def is_int(value):
    return isinstance(value, int) and not isinstance(value, bool)


def sip_status(facts, root, kind):
    """("enabled" | "disabled" | "unknown", where it was read): the `csrutil status` line the experiment
    recorded (h1_sip), else the one record_host kept in RESULTS_ROOT/host.json. Only the line "System
    Integrity Protection status: enabled." counts as on; a custom configuration is "unknown"."""
    found = SIP_LINE.search(str((last(facts, "sip") or {}).get("csrutil") or ""))
    if found:
        return found.group(1).lower(), "csrutil status (data/%s/sip.txt)" % kind
    try:
        host = json.loads(read(os.path.join(root, "host.json")) or "{}")
    except ValueError:
        host = {}
    found = SIP_LINE.search(str((host if isinstance(host, dict) else {}).get("sip_raw") or ""))
    if found:
        return found.group(1).lower(), "host.json"
    return "unknown", "not recorded"


def sip_words(sip):
    return {"enabled": "SIP on", "disabled": "SIP off"}.get(sip, "SIP status not known")


def sip_summary(sip, source, items, extra=()):
    """The summary's "sip" entry: what SIP was, and the outcomes of this run a Mac with SIP on has to
    repeat (none when SIP was on here)."""
    repeat = []
    if sip != "enabled":
        for item in items:
            why = (SIP_DEPENDENT.get(item["id"]) or {}).get(item["verdict"])
            if why:
                repeat.append({"id": item["id"], "verdict": item["verdict"], "why": why})
        repeat.extend(extra)
    return {"status": sip, "source": source, "repeatWithSipOn": repeat}


def load_journal(folder):
    events = []
    for line in read(os.path.join(folder, "helper-log.txt")).splitlines():
        found = JOURNAL_LINE.match(line.strip())
        if not found:
            continue
        entry = dict(re.findall(r"([A-Za-z]+)=(\S*)", found.group("rest")))
        entry["event"] = found.group("event")
        entry["time"] = float(found.group("time"))
        events.append(entry)
    return events


def answered_by(reply):
    if not reply:
        return None
    if reply.startswith("decoy "):
        return "decoy"
    if reply.startswith("ok ") and "helper-euid=0" in reply:
        return "helper"
    return "unknown"


def load_runs(folder, events):
    # Without the helper's journal (it could not be copied) the client's own evidence has to do.
    journal_ok = any(e["event"] == "START" for e in events)
    runs = []
    for line in read(os.path.join(folder, "runs.tsv")).splitlines():
        parts = line.split("\t")
        if len(parts) < 6:
            continue
        label, case, service, user, build, expect = parts[:6]
        base = os.path.join(folder, "runs", label)
        record = last_json(read(base + ".json"))
        rc = read(base + ".rc").strip()
        error_text = read(base + ".err").strip()
        accepts = [e for e in events if e["event"] == "ACCEPT" and e.get("tag") == label]
        pid = str(record.get("pid")) if record and record.get("pid") is not None else None
        seen = [e for e in events
                if pid is not None and e.get("pid") == pid and e.get("service") == service and e["event"] in PEER_EVENTS]
        reply = (record or {}).get("reply") or ""
        client_ok = bool(record and record.get("ok") and ("tag=%s" % label) in reply)
        if accepts and client_ok:
            outcome = "accepted"
        elif client_ok and not journal_ok and answered_by(reply) == "helper":
            outcome = "accepted"
        elif accepts:
            outcome = "helper-accepted"
        elif client_ok:
            outcome = "answered-without-record"
        elif record is None:
            outcome = "no-record"
        else:
            outcome = "rejected"
        runs.append({
            "label": label, "case": case, "service": service, "user": user, "build": build, "expect": expect,
            "outcome": outcome, "answeredBy": answered_by(reply) if client_ok else None, "rc": rc,
            "accepts": [{k: v for k, v in e.items()} for e in accepts],
            "helperEvents": [{k: v for k, v in e.items()} for e in seen],
            "record": record, "stderr": error_text[-600:],
        })
    return runs


def error_of(run):
    record = (run or {}).get("record") or {}
    error = record.get("error") or {}
    if error:
        return "%s %s" % (error.get("domain"), error.get("code"))
    if record.get("failure"):
        return record["failure"]
    if record.get("inTime") is False:
        return "no answer within the timeout"
    lines = ((run or {}).get("stderr") or "").splitlines()
    if lines:
        return lines[-1][:160]
    return "rc %s" % (run or {}).get("rc")


# --- the background-items database ---------------------------------------------------------------------
# A record starts at a line that is only "#N:"; the indented "#N: identifier" lines below "Embedded Item
# Identifiers" belong to the record they are in.

RECORD_HEADER = re.compile(r"^\s*#\d+:\s*$")
EMBEDDED_LINE = re.compile(r"^\s*#\d+:\s+(\S.*)$")


def btm_records(path):
    records, current, embedded = [], None, False
    for line in read(path).splitlines():
        if RECORD_HEADER.match(line):
            current, embedded = {"embedded": []}, False
            records.append(current)
            continue
        if current is None or not line.strip():
            continue
        found = EMBEDDED_LINE.match(line)
        if embedded and found:
            current["embedded"].append(found.group(1).strip())
            continue
        if ":" not in line:
            continue
        key, value = line.split(":", 1)
        key = key.strip()
        if key == "Embedded Item Identifiers":
            embedded = True
            continue
        embedded = False
        current[key] = value.strip()
    return records


def is_item(record, label):
    """Whether a BTM record is the item LABEL itself (identifiers are "<type>.<label>")."""
    identifier = record.get("Identifier") or ""
    return identifier == label or identifier.split(".", 1)[-1] == label or (record.get("Name") or "") == label \
        or (record.get("URL") or "").endswith("/%s.plist" % label)


def btm_text(path, label):
    records = btm_records(path)
    if not records:
        return "no BTM record"
    ours = [r for r in records if is_item(r, label)]
    parts = []
    for record in ours or records:
        text = "%s '%s' %s" % (record.get("Type", "?"), record.get("Name", "?"), record.get("Disposition", "?"))
        if record.get("Developer Name") not in (None, "(null)"):
            text += ", developer '%s'" % record["Developer Name"]
        parent_id = record.get("Parent Identifier")
        identifier = record.get("Identifier")
        parent = None
        for other in records:
            if other is record:
                continue
            if (parent_id and parent_id in (other.get("Identifier"), other.get("Name"))) or \
                    (identifier and identifier in (other.get("embedded") or [])):
                parent = other
                break
        if parent is not None:
            attributed = "app" in (parent.get("Type") or "").lower() and "zcspike" in (parent.get("Identifier") or "")
            text += ", filed under %s '%s' (%s)" % (parent.get("Type", "?"), parent.get("Name", "?"),
                                                     "attributed to the app" if attributed else "not attributed to the app")
        elif parent_id:
            text += ", parent '%s'" % parent_id
        parts.append(text)
    return "BTM: " + "; ".join(parts)


class Verdicts:
    def __init__(self, root, skipped):
        self.root = root
        self.skipped = skipped
        self.items = []

    def add(self, ident, value, text, *files, variant=None):
        """VARIANT picks the consequence "VALUE:VARIANT" of the verdict when one outcome has several meanings."""
        kept = [f for f in files if os.path.exists(os.path.join(self.root, f))]
        text = " ".join(str(text).split())
        table = CONSEQUENCES.get(ident) or {}
        consequence = (variant and table.get("%s:%s" % (value, variant))) or table.get(value) or (
            "Nothing follows for 0.3.0 from this run; the summary says what was missing." if value == "INCONCLUSIVE"
            else "")
        self.items.append({"id": ident, "verdict": value, "summary": text, "consequence": consequence, "data": kept})

    def out_of_time(self, ident, steps, *files):
        """Records INCONCLUSIVE when one of the steps a verdict needs was skipped for the budget."""
        for step in steps:
            entry = self.skipped.get(step)
            if entry:
                self.add(ident, "INCONCLUSIVE", "not run: out of time (step %s needed %s s, %s s of the budget left)"
                         % (step, entry.get("needed"), entry.get("left")), *files)
                return True
        return False

    def print(self):
        for item in self.items:
            print("%s\t%s\t%s\t%s" % (item["id"], item["verdict"], item["summary"].replace("\t", " "),
                                      " ".join(item["data"]) or "-"))


def h1(folder, root):
    facts = load_facts(folder)
    events = load_journal(folder)
    runs = load_runs(folder, events)
    by = {run["label"]: run for run in runs}
    skipped = {entry.get("step"): entry for entry in facts.get("skipped") or []}
    verdicts = Verdicts(root, skipped)
    journal = "data/h1/helper-log.txt"
    sip, sip_source = sip_status(facts, root, "h1")

    def outcome(label):
        return (by.get(label) or {}).get("outcome")

    def answered(label):
        return outcome(label) in ANSWERED

    def refused(label):
        return outcome(label) == "rejected"

    def by_helper(label):
        return outcome(label) == "accepted"

    built = last(facts, "payload") is not None
    install = last(facts, "install")
    boot = last(facts, "bootstrap")
    started = last(facts, "helperStarted")
    alive = bool(started and started.get("ok"))
    down = "the helper was not running (see H1-install)"

    # --- install and what the system shows of it
    legacy = last_json(read(os.path.join(folder, "runs", "1-legacy-status.json"))) or {}
    rules = {entry.get("kind"): entry for entry in facts.get("rule") or []}
    known = last(facts, "launchServices")

    def rule_text(kind, name):
        entry = rules.get(kind)
        if not entry:
            return "%s: not tried" % name
        if entry.get("loaded"):
            text = "%s: loaded (rc %s)" % (name, entry.get("bootstrapRc"))
            if kind == "quarantined-binary":
                if not entry.get("running"):
                    text += ", never started"
                elif sip == "enabled":
                    text += ", started"
                else:
                    text += ", started (runner only, %s: repeat with SIP on)" % sip_words(sip)
            return text
        return "%s: refused (rc %s)" % (name, entry.get("bootstrapRc"))

    rules_text = ", ".join([rule_text("quarantined-plist", "quarantined plist"),
                            rule_text("group-writable-plist", "group-writable plist"),
                            rule_text("quarantined-binary", "quarantined binary")])
    install_files = ["data/h1/bootstrap.txt", "data/h1/btm-after-install.txt", "data/h1/btm-log.txt",
                     "data/h1/daemon.plist", "data/h1/print-after-bootstrap.txt", "data/h1/installed-files.txt",
                     "data/h1/launchservices.txt", "shots/h1-after-bootstrap.png", "shots/h1-login-items.png",
                     "data/h1/rule-quarantined-plist.txt", "data/h1/rule-group-writable-plist.txt",
                     "data/h1/rule-quarantined-binary.txt"]
    if not built:
        verdicts.add("H1-install", "INCONCLUSIVE", "the helper and its clients could not be built", "data/h1/build/toolchain.txt")
    elif verdicts.out_of_time("H1-install", ["install"]):
        pass
    elif not install:
        verdicts.add("H1-install", "INCONCLUSIVE", "there is no record of the install")
    elif not install.get("ok"):
        verdicts.add("H1-install", "INCONCLUSIVE", "the files could not be installed as root (step %s)"
                     % install.get("step"), "data/h1/stage.txt", "data/h1/install.txt")
    elif not boot or not is_int(boot.get("rc")):
        verdicts.add("H1-install", "INCONCLUSIVE", "there is no record of launchctl bootstrap", *install_files)
    elif boot["rc"] != 0:
        verdicts.add("H1-install", "FAIL", "launchctl bootstrap system refused the root-owned plist (rc %s); %s"
                     % (boot["rc"], rules_text), *install_files)
    elif not started:
        verdicts.add("H1-install", "INCONCLUSIVE", "bootstrapped (rc 0), but there is no record whether the helper started",
                     *install_files)
    elif not started.get("ok"):
        verdicts.add("H1-install", "FAIL", "bootstrapped (rc 0) but the helper never became ready within 15 s; %s" % rules_text,
                     *(install_files + ["data/h1/helper-stderr.txt"]))
    else:
        verdicts.add("H1-install", "PASS",
                     "root alone was enough: bootstrap rc 0, the helper was ready %s s later without any approval step; "
                     "%s (LaunchServices %s the client app); statusForLegacyPlist: %s; %s"
                     % (started.get("seconds"), btm_text(os.path.join(folder, "btm-after-install.txt"), "zcspike.h1"),
                        "knew" if known and known.get("known") else "did not know",
                        legacy.get("status", "no answer"), rules_text), *install_files)

    # --- (1) the genuine client
    genuine = ["1-conn-genuine", "1-lsnr-genuine"]
    pin_right = by.get("1s-conn-serverpin-right")
    pin_wrong = by.get("1s-conn-serverpin-wrong")
    server_pin = "client-side pin of the helper: right %s, wrong %s; uid-only service %s" % (
        "answered" if pin_right and pin_right["outcome"] == "accepted" else (pin_right or {}).get("outcome", "not tried"),
        "refused by the client after the helper answered" if pin_wrong and pin_wrong["outcome"] == "helper-accepted"
        else (pin_wrong or {}).get("outcome", "not tried"),
        outcome("1-open-genuine") or "not tried")
    if not alive:
        verdicts.add("H1-1-genuine", "INCONCLUSIVE", down, journal)
    elif verdicts.out_of_time("H1-1-genuine", ["case1"], journal):
        pass
    elif all(by_helper(label) for label in genuine):
        verdicts.add("H1-1-genuine", "PASS",
                     "the genuine client (ad hoc, hardened runtime, root-owned, pinned by the cdhash root computed on the "
                     "staged copy) got an answer from both gates (per-connection and listener requirement); %s" % server_pin,
                     journal)
    elif any(refused(label) for label in genuine) and any(
            (by.get(label) or {}).get("helperEvents") or answered(label) for label in genuine + ["1-open-genuine"]):
        # The helper took part in this case (it logged one of the calls or answered one), so a genuine call
        # without an answer was turned away by its gate.
        bad = ["%s: %s (%s)" % (label, outcome(label), error_of(by.get(label))) for label in genuine if not by_helper(label)]
        verdicts.add("H1-1-genuine", "FAIL", "the helper was running, but the genuine client got no answer: %s; %s"
                     % ("; ".join(bad), server_pin), journal)
    else:
        verdicts.add("H1-1-genuine", "INCONCLUSIVE", "the genuine client left no record: %s"
                     % "; ".join("%s %s (%s)" % (label, outcome(label), error_of(by.get(label))) for label in genuine), journal)

    # --- (2) an impostor with the same identifier; 2t copies changed after signing
    impostor = ["2-conn-impostor", "2-lsnr-impostor"]
    copies = ["2-conn-copy", "2-lsnr-copy"]

    def reached_delegate(label):
        return any(e["event"] == "CONNECT" for e in (by.get(label) or {}).get("helperEvents") or [])

    listener_checks_first = None
    if by.get("2-lsnr-impostor") and refused("2-lsnr-impostor"):
        listener_checks_first = not reached_delegate("2-lsnr-impostor")
    if not alive:
        verdicts.add("H1-2-impostor", "INCONCLUSIVE", down, journal)
    elif verdicts.out_of_time("H1-2-impostor", ["case1", "case2"], journal):
        pass
    elif any(answered(label) for label in impostor):
        verdicts.add("H1-2-impostor", "FAIL", "an ad-hoc impostor with the client's identifier got an answer: %s"
                     % ", ".join(label for label in impostor if answered(label)), journal)
    elif not by_helper("2-conn-control"):
        verdicts.add("H1-2-impostor", "INCONCLUSIVE", "the installed genuine client got no answer right before (%s)"
                     % outcome("2-conn-control"), journal)
    elif not all(by_helper(label) for label in copies):
        verdicts.add("H1-2-impostor", "INCONCLUSIVE",
                     "an unchanged copy of the pinned build, run from the job's directory like the impostor, was not "
                     "answered either (%s), so the impostor's refusal may come from where it ran, not from its code"
                     % ", ".join("%s %s" % (label, outcome(label)) for label in copies), journal)
    elif all(refused(label) for label in impostor):
        verdicts.add("H1-2-impostor", "PASS",
                     "an impostor with the same identifier and Info.plist, re-signed ad hoc, was refused by both gates, "
                     "while an unchanged copy of the genuine build run from the same directory was answered (client sees "
                     "%s; per-connection gate %s; listener gate %s)"
                     % (error_of(by["2-conn-impostor"]),
                        "ran its delegate, then the requirement refused the message" if reached_delegate("2-conn-impostor")
                        else "left no record",
                        "refused before its delegate ran" if listener_checks_first
                        else "ran its delegate, then refused the message"),
                     journal)
    else:
        verdicts.add("H1-2-impostor", "INCONCLUSIVE", "the impostor did not run: %s"
                     % "; ".join("%s %s" % (label, outcome(label)) for label in impostor), journal)

    tampered = {"res": ["2t-conn-res", "2t-lsnr-res"], "plist": ["2t-conn-plist", "2t-lsnr-plist"]}
    static = {entry.get("copy"): entry.get("rc") for entry in facts.get("staticCheck") or []}
    names = {"res": "a changed sealed resource", "plist": "an added Info.plist key"}

    def static_text(how):
        rc = static.get(how)
        if rc is None:
            return "not checked"
        return "codesign --verify --strict rc %s (%s)" % (rc, "valid" if rc == 0 else "invalid")

    tampered_files = [journal, "data/h1/static-check-res.txt", "data/h1/static-check-plist.txt", "data/h1/copies.txt"]
    all_tampered = tampered["res"] + tampered["plist"]
    if not alive:
        verdicts.add("H1-2t-tampered-copy", "INCONCLUSIVE", down, *tampered_files)
    elif verdicts.out_of_time("H1-2t-tampered-copy", ["case1", "case2"], *tampered_files):
        pass
    elif not all(by_helper(label) for label in copies):
        verdicts.add("H1-2t-tampered-copy", "INCONCLUSIVE",
                     "the unchanged copy of the pinned build got no answer (%s), so a refusal of the changed copies would "
                     "say nothing" % ", ".join("%s %s" % (label, outcome(label)) for label in copies), *tampered_files)
    elif any(outcome(label) in (None, "no-record") for label in all_tampered):
        verdicts.add("H1-2t-tampered-copy", "INCONCLUSIVE", "some changed copies did not run: %s"
                     % "; ".join("%s %s" % (label, outcome(label)) for label in all_tampered), *tampered_files)
    else:
        parts = []
        for how in ("res", "plist"):
            parts.append("%s: %s (%s)" % (
                names[how], ", ".join("%s %s" % (label.split("-")[1], "answered" if answered(label) else "refused")
                                      for label in tampered[how]), static_text(how)))
        if any(answered(label) for label in all_tampered):
            verdicts.add("H1-2t-tampered-copy", "FAIL",
                         "copies of the genuine build changed after signing were answered by the cdhash pin: %s"
                         % "; ".join(parts), *tampered_files)
        else:
            verdicts.add("H1-2t-tampered-copy", "PASS", "both gates refused copies of the genuine build changed after "
                         "signing: %s" % "; ".join(parts), *tampered_files)

    # --- (3) DYLD_INSERT_LIBRARIES into the genuine client
    marks = {entry.get("label"): entry.get("present") for entry in facts.get("injectMark") or []}
    control_fact = last(facts, "control")

    def injected(label):
        record = (by.get(label) or {}).get("record") or {}
        return bool(record.get("injected")) or bool(marks.get(label))

    hardened = ["3-conn-hardened-inject", "3-lsnr-hardened-inject"]
    control = ["3c-conn-plain-inject", "3c-lsnr-plain-inject"]
    hard_in = [label for label in hardened if injected(label)]
    control_in = [label for label in control if injected(label)]
    control_answered = [label for label in control_in if answered(label)]

    def stopped_by_dyld(label):
        run = by.get(label) or {}
        return run.get("record") is None and bool(DYLD_REFUSAL.search(run.get("stderr") or ""))

    def hardened_text(label):
        run = by.get(label)
        if not run:
            return "%s not run" % label
        if run.get("record") is None:
            if stopped_by_dyld(label):
                return "%s: dyld stopped the client at launch (rc %s: %s)" % (label, run.get("rc"), error_of(run))
            return "%s: the client left no record (rc %s: %s)" % (label, run.get("rc"), error_of(run))
        return "%s: library not loaded, DYLD_INSERT_LIBRARIES %s to the process, call %s" % (
            label, "visible" if run["record"].get("dyldInsertVisible") else "removed", run["outcome"])

    if not alive:
        verdicts.add("H1-3-dyld", "INCONCLUSIVE", down, journal)
    elif hard_in:
        verdicts.add("H1-3-dyld", "FAIL",
                     "code from DYLD_INSERT_LIBRARIES ran inside the pinned, hardened client (%s); the helper %s it. %s"
                     % (", ".join(hard_in), "answered" if any(answered(label) for label in hard_in) else "did not answer",
                        "SIP is on here, so this carries over" if sip == "enabled"
                        else "Runner only (%s): repeat on a Mac with SIP on (U2)" % sip_words(sip)),
                     journal, "data/h1/sip.txt", variant="sip-on" if sip == "enabled" else None)
    elif verdicts.out_of_time("H1-3-dyld", ["case3"], journal):
        pass
    elif not all(by.get(label) for label in hardened):
        verdicts.add("H1-3-dyld", "INCONCLUSIVE", "the hardened client was not started with the library", journal)
    elif any(by[label].get("record") is None and not stopped_by_dyld(label) for label in hardened):
        verdicts.add("H1-3-dyld", "INCONCLUSIVE", "the hardened client did not report, and nothing shows that dyld "
                     "stopped it (%s)" % "; ".join(hardened_text(label) for label in hardened), journal)
    elif verdicts.out_of_time("H1-3-dyld", ["case3-control"], journal):
        pass
    elif not control_fact or not control_fact.get("ok") or not all(by.get(label) for label in control):
        verdicts.add("H1-3-dyld", "INCONCLUSIVE",
                     "the library stayed out of the hardened client (%s), but the control without hardened runtime was "
                     "not run (step %s), so it is not shown that the method works here"
                     % ("; ".join(hardened_text(label) for label in hardened), (control_fact or {}).get("step", "missing")),
                     journal)
    elif not control_in:
        verdicts.add("H1-3-dyld", "INCONCLUSIVE",
                     "the library was not loaded even into the build without hardened runtime, so the method does not work "
                     "here (%s)" % "; ".join(hardened_text(label) for label in hardened), journal)
    else:
        verdicts.add("H1-3-dyld", "PASS",
                     "hardened runtime kept the library out (%s); control: without hardened runtime the same library ran "
                     "inside the pinned client and the helper %s"
                     % ("; ".join(hardened_text(label) for label in hardened),
                        "answered it (the cdhash is unchanged by injection)" if control_answered else "did not answer it"),
                     journal)

    # --- (4) other local users
    others = [run for run in runs if run["case"] == "4" and run["label"] != "4-conn-control"]
    user_fact = last(facts, "user")
    if not alive:
        verdicts.add("H1-4-other-user", "INCONCLUSIVE", down, journal)
    elif any(answered(run["label"]) for run in others):
        verdicts.add("H1-4-other-user", "FAIL", "the genuine client run by another user got an answer: %s"
                     % ", ".join("%s (%s)" % (run["label"], run["user"]) for run in others if answered(run["label"])), journal)
    elif verdicts.out_of_time("H1-4-other-user", ["case4"], journal):
        pass
    elif not others or all(run["record"] is None for run in others):
        verdicts.add("H1-4-other-user", "INCONCLUSIVE", "the client could not be run as another user: %s"
                     % "; ".join("%s %s" % (run["label"], error_of(run)) for run in others), journal, "data/h1/user.txt")
    elif not by_helper("4-conn-control"):
        verdicts.add("H1-4-other-user", "INCONCLUSIVE", "the genuine control call right before got no answer", journal)
    else:
        by_uid = [run for run in others if any(e["event"] == "REJECT-UID" for e in run["helperEvents"])]
        who = sorted({"%s (euid %s)" % (run["user"], (run["record"] or {}).get("euid")) for run in others if run["record"]})
        if by_uid:
            verdicts.add("H1-4-other-user", "PASS",
                         "the genuine root-owned client run as %s was refused; %d of %d calls reached the helper and were "
                         "turned away by its uid check%s"
                         % (", ".join(who), len(by_uid), len(others),
                            "" if user_fact and user_fact.get("uid") else " (no throw-away local user could be made)"),
                         journal)
        else:
            verdicts.add("H1-4-other-user", "INCONCLUSIVE", "refused, but no call reached the helper's uid check: %s"
                         % "; ".join("%s %s" % (run["label"], error_of(run)) for run in others), journal)

    # --- (5) a new build is refused until re-pinned, the old one afterwards
    before = ["5a-conn-newbuild", "5a-lsnr-newbuild"]
    after = ["5b-conn-newbuild", "5b-lsnr-newbuild"]
    old = ["5c-conn-oldbuild", "5c-lsnr-oldbuild"]
    update = last(facts, "update")
    restart = last(facts, "restart", why="case5")
    repin = last(facts, "repin")

    def said(label):
        return "answered" if answered(label) else ("refused" if refused(label) else (outcome(label) or "not run"))

    pending = ("5p, decided by how the test helper is written: with the new pin written and the helper not told, the "
               "per-connection gate %s and the listener gate %s the new build"
               % (said("5p-conn-newbuild"), said("5p-lsnr-newbuild")))
    if not repin or not repin.get("sent"):
        relisten = "5r not measured (the helper was not running)"
    elif repin.get("outcome") == "set":
        new, older = said("5r-lsnr-newbuild"), said("5r-lsnr-oldbuild")
        if new == "answered" and older == "refused":
            meaning = "the running listener took the new requirement"
        elif new == "refused" and older == "answered":
            meaning = "setting it again on the running listener changed nothing: the listener gate needs a restart"
        else:
            meaning = "neither requirement alone describes what the listener did"
        relisten = ("5r, measured: after setConnectionCodeSigningRequirement was called again on the running listener "
                    "(SIGHUP), the new build was %s and the old one %s: %s" % (new, older, meaning))
    elif repin.get("outcome") == "restarted":
        relisten = ("5r, measured: the helper ended when the requirement was set again on its running listener, and "
                    "launchd started it again with the new pin read at start: the listener gate needs a restart")
    else:
        relisten = "5r: the helper did not say within 12 s whether it had set the requirement again"
    if not alive:
        verdicts.add("H1-5-new-build", "INCONCLUSIVE", down, journal)
    elif verdicts.out_of_time("H1-5-new-build", ["case5"], journal):
        pass
    elif not update or not update.get("ok"):
        verdicts.add("H1-5-new-build", "INCONCLUSIVE", "the new build could not be put in place (step %s)"
                     % (update or {}).get("step", "missing"), journal, "data/h1/install.txt")
    elif any(answered(label) for label in before):
        verdicts.add("H1-5-new-build", "FAIL", "the new build got an answer before it was pinned: %s"
                     % ", ".join(label for label in before if answered(label)), journal)
    elif not by_helper("5a-conn-control"):
        verdicts.add("H1-5-new-build", "INCONCLUSIVE", "the build that was still pinned got no answer at the same moment "
                     "(%s), so the refusal of the new build says nothing" % outcome("5a-conn-control"), journal)
    elif any(answered(label) for label in old):
        verdicts.add("H1-5-new-build", "FAIL", "the old build still got an answer after the re-pin (rollback): %s"
                     % ", ".join(label for label in old if answered(label)), journal)
    elif not restart or not restart.get("ok"):
        verdicts.add("H1-5-new-build", "INCONCLUSIVE", "the helper did not come back after kickstart -k; %s; %s"
                     % (pending, relisten), journal)
    elif any(refused(label) for label in after):
        verdicts.add("H1-5-new-build", "FAIL", "after re-pin and restart the new build still got no answer: %s; %s; %s"
                     % ("; ".join("%s %s" % (label, outcome(label)) for label in after), pending, relisten), journal)
    elif all(refused(label) for label in before + old) and all(by_helper(label) for label in after):
        verdicts.add("H1-5-new-build", "PASS",
                     "the new build was refused until root re-pinned it (pin computed in the staging directory) while the "
                     "pinned build was answered, it was answered after kickstart -k, and the old build was refused from "
                     "then on; %s; %s" % (pending, relisten), journal)
    else:
        verdicts.add("H1-5-new-build", "INCONCLUSIVE", "some calls left no record: %s"
                     % "; ".join("%s %s" % (label, outcome(label)) for label in before + after + old), journal)

    # --- (6) the uninstall
    gone = last(facts, "uninstall")
    after_status = (last_json(read(os.path.join(folder, "runs", "6-legacy-status.json"))) or {}).get("status", "no answer")
    uninstall_files = ["data/h1/bootout.txt", "data/h1/print-after-uninstall.txt", "data/h1/btm-after-uninstall.txt",
                       "data/h1/print-disabled-before.txt", "data/h1/print-disabled-after-uninstall.txt"]
    if not gone:
        verdicts.add("H1-6-uninstall", "INCONCLUSIVE", "the helper was never bootstrapped, so nothing was uninstalled", journal)
    elif not is_int(gone.get("bootoutRc")) or not is_int(gone.get("printRc")):
        verdicts.add("H1-6-uninstall", "INCONCLUSIVE", "the record of the uninstall is incomplete", *uninstall_files)
    else:
        problems = []
        if gone["bootoutRc"] != 0:
            problems.append("bootout rc %s" % gone["bootoutRc"])
        if gone["printRc"] == 0:
            problems.append("launchctl print still finds system/zcspike.h1")
        if (gone.get("leftover") or "").strip():
            problems.append("left behind:%s" % gone["leftover"])
        if (gone.get("processes") or "").strip():
            problems.append("still running: %s" % gone["processes"].strip())
        if (gone.get("newDisabled") or "").strip():
            problems.append("a new 'disabled' override, which blocks a reinstall: %s" % gone["newDisabled"].strip())
        btm = btm_text(os.path.join(folder, "btm-after-uninstall.txt"), "zcspike.h1")
        enabled = (gone.get("newEnabled") or "").strip()
        note = ("; launchctl keeps the override %s (written by launchctl enable in H1-10; it does not block a "
                "reinstall)" % enabled) if enabled else ""
        if problems:
            verdicts.add("H1-6-uninstall", "FAIL", "; ".join(problems) + "; " + btm + note, *uninstall_files)
        else:
            verdicts.add("H1-6-uninstall", "PASS",
                         "bootout rc 0, launchctl print fails (rc %s as root, %s as the user), no file, no process and no "
                         "new 'disabled' override left; %s%s; statusForLegacyPlist afterwards: %s"
                         % (gone.get("printRc"), gone.get("userPrintRc"), btm, note, after_status), *uninstall_files)

    # --- (7, 7l) send, then exec the genuine client
    def race_info(run):
        record = run.get("record") or {}
        info = {"label": run["label"], "case": run["case"], "turned": record.get("command") == "linger"
                and record.get("mark") == GENUINE_MARK, "startedAt": record.get("startedAt"),
                "connect": None, "held": None, "accepted": None}
        for e in run["helperEvents"]:
            if e["event"] == "CONNECT" and info["connect"] is None:
                info["connect"] = e["time"]
            if e["event"] == "HELD" and info["held"] is None:
                info["held"] = e["time"]
        if run["accepts"]:
            info["accepted"] = run["accepts"][0]["time"]
        return info

    races = {}
    for run in runs:
        if run["expect"] == "race":
            races.setdefault(run["service"], []).append((run, race_info(run)))

    def after_exec(info, key):
        return info["turned"] and info.get(key) is not None and isinstance(info.get("startedAt"), (int, float)) \
            and info[key] > info["startedAt"]

    open_races = races.get(SERVICES["open"], [])
    delivered = [info for _, info in open_races if after_exec(info, "accepted")]
    open_turned = [info for _, info in open_races if info["turned"]]
    open_text = ("the uid-only service answered %d of %d racing calls after the sender had exec'd (positive control)"
                 % (len(delivered), len(open_races)))
    exec_files = [journal]

    def judge_race(ident, service, cases, control_label):
        mine = [(run, info) for run, info in races.get(service, []) if run["case"] in cases]
        turned = [info for _, info in mine if info["turned"]]
        if not alive:
            verdicts.add(ident, "INCONCLUSIVE", down, *exec_files)
            return None
        if any(run["accepts"] for run, _ in mine):
            verdicts.add(ident, "FAIL", "a call the impostor sent was answered after it turned into the genuine client: %s"
                         % ", ".join(run["label"] for run, _ in mine if run["accepts"]), *exec_files)
            return None
        if verdicts.out_of_time(ident, ["case7"], *exec_files):
            return None
        if not turned:
            verdicts.add(ident, "INCONCLUSIVE", "the impostor never turned into the genuine client: %s"
                         % "; ".join("%s %s" % (run["label"], error_of(run)) for run, _ in mine), *exec_files)
            return None
        if not delivered:
            verdicts.add(ident, "INCONCLUSIVE",
                         "%s: messages whose sender has exec'd were not processed after the exec at all, so a refusal "
                         "here says nothing" % open_text, *exec_files)
            return None
        # Every control call that raced the exec must have been answered: if some were lost, a gated
        # call without an answer may have been lost too rather than refused.
        if len(delivered) < len(open_turned):
            verdicts.add(ident, "INCONCLUSIVE",
                         "%s: some messages sent across the exec were lost, so an unanswered gated call may have "
                         "been lost rather than refused" % open_text, *exec_files)
            return None
        if not by_helper(control_label):
            verdicts.add(ident, "INCONCLUSIVE", "no racing call was answered, but neither was the genuine control call "
                         "right after them (%s)" % outcome(control_label), *exec_files)
            return None
        return mine, turned

    judged = judge_race("H1-7-exec-race", SERVICES["conn"], ("7",), "7-conn-control")
    if judged:
        mine, turned = judged
        covered = [info for info in turned if after_exec(info, "held")]
        if covered:
            verdicts.add("H1-7-exec-race", "PASS",
                         "%d of %d racers exec'd the genuine client right after sending; for %d of them the helper's "
                         "delegate was still holding the connection when the genuine code was already running, and "
                         "only then set the requirement: none was answered. %s"
                         % (len(turned), len(mine), len(covered), open_text), *exec_files)
        else:
            verdicts.add("H1-7-exec-race", "INCONCLUSIVE",
                         "no racing call was answered, but for none of them did the hold last past the exec (or the helper "
                         "saw none of them): %d of %d racers turned" % (len(turned), len(mine)), *exec_files)

    judged = judge_race("H1-7l-exec-race-listener", SERVICES["lsnr"], ("7", "7b"), "7-lsnr-control")
    if judged:
        mine, turned = judged
        plain = [info for (run, info) in mine if run["case"] == "7"]
        covered = [info for info in plain if after_exec(info, "held")]
        blocker = by.get("7s-lsnr-blocker")
        second = by.get("7s-lsnr-second")
        blocker_held = [e["time"] for e in (blocker or {}).get("helperEvents") or [] if e["event"] == "HELD"]
        second_connect = [e["time"] for e in (second or {}).get("helperEvents") or [] if e["event"] == "CONNECT"]
        if blocker_held and second_connect:
            serial = ("a second connection waited for the held one" if second_connect[0] >= blocker_held[0]
                      else "a second connection did not wait for the held one")
        else:
            serial = "whether a second connection waits for a held one is not known"
        blocked = [info for (run, info) in mine if run["case"] == "7b"]
        if covered:
            verdicts.add("H1-7l-exec-race-listener", "PASS",
                         "the listener ran its delegate for %d racers after they had exec'd the genuine client and still "
                         "refused their messages. %s" % (len(covered), open_text), *exec_files)
        else:
            verdicts.add("H1-7l-exec-race-listener", "INCONCLUSIVE",
                         "no racing call was answered, but the listener-level requirement is checked %s, where the test "
                         "hook cannot hold it past the exec; %s; %d racers sent while the listener was busy were refused. "
                         "Whether this check is bound to the sender is therefore not shown"
                         % ("before the delegate runs" if listener_checks_first or not any(i["connect"] for i in plain)
                            else "at a point the hold did not cover", serial, len([i for i in blocked if i["turned"]])),
                         *exec_files)

    # --- (8) the path of the root-owned app
    path = last(facts, "appPath")
    path_files = ["data/h1/app-path.txt", journal]
    if not alive:
        verdicts.add("H1-8-app-path", "INCONCLUSIVE", down, *path_files)
    elif verdicts.out_of_time("H1-8-app-path", ["app-path"], *path_files):
        pass
    elif not path or not is_int(path.get("mvRc")):
        verdicts.add("H1-8-app-path", "INCONCLUSIVE", "there is no record of the attempt", *path_files)
    elif path["mvRc"] == 0:
        verdicts.add("H1-8-app-path", "FAIL",
                     "the job's user, without sudo, renamed the root-owned app in /Applications (rc 0) and put its own "
                     "copy at the path (rc %s, owner %s); a call from that copy %s; root's app put back: %s"
                     % (path.get("plantRc"), path.get("plantOwner") or "?",
                        {"accepted": "was answered (the pin authenticates code, not the path)"}.get(
                            outcome("8-conn-planted") or "", "was %s" % (outcome("8-conn-planted") or "not made")),
                        "yes" if path.get("restored") else "NO (later cases ran with the planted copy)"),
                     *path_files)
    else:
        verdicts.add("H1-8-app-path", "PASS", "the job's user could not rename the root-owned app (rc %s)" % path["mvRc"],
                     *path_files)

    # --- (9) .privileged against a same-user decoy
    decoy = last(facts, "decoy")
    privileged, plain_call = by.get("9-conn-privileged"), by.get("9-conn-unprivileged")
    decoy_files = ["data/h1/decoy.txt", journal]
    if not alive:
        verdicts.add("H1-9-privileged-lookup", "INCONCLUSIVE", down, *decoy_files)
    elif verdicts.out_of_time("H1-9-privileged-lookup", ["privileged"], *decoy_files):
        pass
    elif privileged and privileged.get("answeredBy") == "decoy":
        verdicts.add("H1-9-privileged-lookup", "FAIL",
                     "with .privileged the client was answered by a same-user agent that claimed the helper's service name",
                     *decoy_files)
    elif not decoy or not decoy.get("running"):
        verdicts.add("H1-9-privileged-lookup", "INCONCLUSIVE", "the decoy agent did not run (bootstrap rc %s)"
                     % (decoy or {}).get("bootstrapRc"), *decoy_files)
    elif not plain_call or plain_call.get("answeredBy") != "decoy":
        verdicts.add("H1-9-privileged-lookup", "INCONCLUSIVE",
                     "a lookup without .privileged did not reach the decoy either (%s), so this runner does not show that "
                     ".privileged matters" % ((plain_call or {}).get("answeredBy") or outcome("9-conn-unprivileged")),
                     *decoy_files)
    elif by_helper("9-conn-privileged"):
        verdicts.add("H1-9-privileged-lookup", "PASS",
                     "a same-user agent claiming the helper's service name in gui/<uid> answered a lookup without "
                     ".privileged; with .privileged the root helper answered", *decoy_files)
    else:
        verdicts.add("H1-9-privileged-lookup", "INCONCLUSIVE", "the call with .privileged was not answered by the "
                     "helper (%s)" % outcome("9-conn-privileged"), *decoy_files)

    # --- (10) launchctl disable, a stand-in for the Login Items switch. statusForLegacyPlist can show a
    # switch-off only if it says "enabled" while the helper runs and something else while it is disabled: a
    # value that never changes (always notFound, always requiresApproval) shows nothing. The readings of the
    # running helper: 1-legacy-status right after the install (needed), and 10-legacy-enabled after launchctl
    # enable when the helper was running again by then.
    off = last(facts, "switchedOff") or {}
    status_install = legacy.get("status")
    status_off = (last_json(read(os.path.join(folder, "runs", "10-legacy-disabled.json"))) or {}).get("status")
    status_on = (last_json(read(os.path.join(folder, "runs", "10-legacy-enabled.json"))) or {}).get("status")
    again = status_on if off.get("runningAgain") else None
    off_files = ["data/h1/switched-off.txt", "data/h1/print-while-disabled.txt",
                 "data/h1/print-disabled-while-disabled.txt", journal]
    stand_in = "stand-in for the Login Items switch: launchctl disable system/zcspike.h1"
    text = ("%s: statusForLegacyPlist said %s right after the install, %s while disabled and %s after launchctl enable "
            "(helper running again: %s); the running helper %s when disabled; kickstart -k while disabled rc %s, %s"
            % (stand_in, status_install or "nothing", status_off or "nothing", status_on or "nothing",
               "yes" if off.get("runningAgain") else "no",
               "got SIGTERM" if off.get("sigterm") else ("kept running" if off.get("runningWhileDisabled")
                                                        else "stopped without a SIGTERM line"),
               off.get("kickstartRc"), "started it" if off.get("startedWhileDisabled") else "did not start it"))
    if verdicts.out_of_time("H1-10-switched-off", ["switched-off"], *off_files):
        pass
    elif not alive or not off.get("ran"):
        verdicts.add("H1-10-switched-off", "INCONCLUSIVE", "%s; the helper was not running" % stand_in, *off_files)
    elif off.get("disableRc") != 0:
        verdicts.add("H1-10-switched-off", "INCONCLUSIVE", "%s refused (rc %s)" % (stand_in, off.get("disableRc")), *off_files)
    elif not status_off:
        verdicts.add("H1-10-switched-off", "INCONCLUSIVE", "%s; statusForLegacyPlist gave no answer while the job was "
                     "disabled" % stand_in, *off_files)
    elif not status_install:
        verdicts.add("H1-10-switched-off", "INCONCLUSIVE", "there is no reading of the running helper to compare with "
                     "(statusForLegacyPlist gave no answer right after the install); %s" % text, *off_files)
    elif status_off == "enabled":
        verdicts.add("H1-10-switched-off", "FAIL", text, *off_files)
    elif status_install != "enabled" and again == "enabled":
        if status_off == status_install:
            verdicts.add("H1-10-switched-off", "INCONCLUSIVE",
                         "the reading while disabled is the one from right after the install, and 'enabled' came only "
                         "after launchctl enable: the change may be the background-items record catching up, not the "
                         "switch; %s" % text, *off_files)
        else:
            verdicts.add("H1-10-switched-off", "PASS", "%s (right after the install it did not say 'enabled' yet)" % text,
                         *off_files)
    elif status_install != "enabled":
        if again is None:
            verdicts.add("H1-10-switched-off", "INCONCLUSIVE",
                         "the only reading of the running helper (right after the install) was not 'enabled', and "
                         "there is none after launchctl enable; %s" % text, *off_files)
        else:
            verdicts.add("H1-10-switched-off", "FAIL",
                         "statusForLegacyPlist does not report the running helper as enabled (%s right after the install, "
                         "%s after launchctl enable), so it cannot show a switch-off: treat XPC failures as 'helper "
                         "off'; %s" % (status_install, again, text), *off_files, variant="never-enabled")
    elif again is not None and again != "enabled":
        verdicts.add("H1-10-switched-off", "PASS", "%s (it did not say 'enabled' again after launchctl enable)" % text,
                     *off_files, variant="one-way")
    else:
        verdicts.add("H1-10-switched-off", "PASS", text, *off_files)

    # --- KeepAlive of the daemon
    relaunch = last(facts, "relaunch", name="helper")
    if verdicts.out_of_time("H1-keepalive", ["keepalive"], journal):
        pass
    elif not relaunch:
        verdicts.add("H1-keepalive", "INCONCLUSIVE", "not tried (the helper was not installed)", journal)
    elif not relaunch.get("ran"):
        verdicts.add("H1-keepalive", "INCONCLUSIVE", "the helper was not running before the kill", journal)
    elif relaunch.get("relaunched"):
        verdicts.add("H1-keepalive", "PASS", "launchd started the helper again %s s after kill -9 (KeepAlive)"
                     % relaunch.get("seconds"), journal)
    else:
        verdicts.add("H1-keepalive", "FAIL", "launchd did not start the helper again within 20 s of kill -9", journal)

    # The quarantine rules ride along with H1-install: a quarantined program that launchd started is something
    # Gatekeeper or AMFI let through here.
    q3 = rules.get("quarantined-binary") or {}
    extra = [{"id": "H1-install", "verdict": "rule q3", "why": "launchd started a quarantined program (Gatekeeper, "
              "AMFI)"}] if q3.get("running") else []
    summary = {"runs": runs, "facts": facts, "journalLines": len(events),
               "journalMissing": not any(e["event"] == "START" for e in events), "verdicts": verdicts.items,
               "sip": sip_summary(sip, sip_source, verdicts.items, extra),
               "listenerChecksBeforeDelegate": listener_checks_first,
               "btm": {"afterInstall": btm_records(os.path.join(folder, "btm-after-install.txt")),
                       "afterUninstall": btm_records(os.path.join(folder, "btm-after-uninstall.txt"))},
               "legacyStatus": {"afterInstall": legacy.get("status"), "whileDisabled": status_off,
                                "afterEnable": status_on, "afterUninstall": after_status}}
    return summary, verdicts


def answer(folder, label):
    """What the H2 app printed for one run, run directly (LABEL.json) or through `open` (LABEL.out.json)."""
    base = os.path.join(folder, "runs", label)
    return last_json(read(base + ".json")) or last_json(read(base + ".out.json"))


def h2(folder, root):
    facts = load_facts(folder)
    skipped = {entry.get("step"): entry for entry in facts.get("skipped") or []}
    verdicts = Verdicts(root, skipped)
    # What the SMAppService route rests on (ad-hoc code accepted, no launch constraint in the way of an update)
    # is decided by AMFI and launchd's constraints, which a runner with SIP off may not enforce: a PASS there is
    # the runner's only, a FAIL carries over.
    sip, sip_source = sip_status(facts, root, "h2")
    runner_only = "" if sip == "enabled" else (
        "runner only (%s): launch constraints and the acceptance of ad-hoc code may not be enforced here; repeat H2 on "
        "a SIP-on Mac (U2) before choosing the SMAppService route; until then plan for the ~/Library/LaunchAgents route "
        "(H2-launchctl). What this runner showed: " % sip_words(sip))
    sip_variant = None if sip == "enabled" else "sip-off"
    direct = answer(folder, "sma-register")
    through_open = answer(folder, "sma-register-open")
    if direct and direct.get("ok"):
        register, how = direct, "run directly"
    elif through_open and through_open.get("ok"):
        register, how = through_open, "only when started through LaunchServices (run directly it failed: %s)" % (
            ((direct or {}).get("error") or {}).get("description") or "no answer")
    else:
        register, how = direct or through_open, None
    unregister = answer(folder, "sma-unregister")
    status = answer(folder, "sma-status")
    reregister = answer(folder, "sma-reregister")
    sma = last(facts, "sma")
    sma_relaunch = last(facts, "relaunch", name="sma")
    sma_gone = last(facts, "sma-gone")
    files = ["data/h2/sma-print.txt", "data/h2/btm-sma.txt", "data/h2/btm-sma-after.txt", "shots/h2-after-register.png",
             "data/h2/runs/sma-register.err", "data/h2/sip.txt"]
    registered = False

    if verdicts.out_of_time("H2-smappservice", ["sma"], *files):
        pass
    elif last(facts, "sma-install"):
        verdicts.add("H2-smappservice", "INCONCLUSIVE", "the app could not be put in /Applications", *files)
    elif register is None:
        verdicts.add("H2-smappservice", "INCONCLUSIVE",
                     "the registering app did not report (rc %s)" % read(os.path.join(folder, "runs", "sma-register.rc")).strip(),
                     *files)
    elif not register.get("ok"):
        error = register.get("error") or {}
        verdicts.add("H2-smappservice", "FAIL",
                     "SMAppService.agent register() refused the ad-hoc app: %s %s %s (status after: %s; %s)"
                     % (error.get("domain"), error.get("code"), error.get("description"), register.get("statusAfter"),
                        "also when started through LaunchServices" if through_open else
                        "the start through LaunchServices did not report"), *files)
    elif not sma:
        verdicts.add("H2-smappservice", "INCONCLUSIVE", "registered, but there is no record whether the agent ran", *files)
    elif not sma.get("running"):
        registered = True
        verdicts.add("H2-smappservice", "FAIL", "registered (status %s) but launchd did not start the agent within 10 s"
                     % register.get("statusAfter"), *files)
    elif not sma_relaunch or not sma_relaunch.get("ran"):
        registered = True
        verdicts.add("H2-smappservice", "INCONCLUSIVE", "registered and running, but the kill -9 was not tried", *files)
    elif not sma_relaunch.get("relaunched"):
        registered = True
        verdicts.add("H2-smappservice", "FAIL", "registered and running, but not started again within 20 s of kill -9", *files)
    else:
        registered = True
        verdicts.add("H2-smappservice", "PASS",
                     "%san ad-hoc app registered its agent (%s) without any approval (status %s), launchd started it at "
                     "once and again %s s after kill -9; status later %s; unregister %s, job %s afterwards; %s"
                     % (runner_only, how, register.get("statusAfter"), sma_relaunch.get("seconds"),
                        (status or {}).get("statusBefore"), "ok" if (unregister or {}).get("ok") else "failed",
                        "gone" if sma_gone and sma_gone.get("printRc") not in (0, None) else "still there",
                        btm_text(os.path.join(folder, "btm-sma.txt"), "zcspike.h2")), *files, variant=sip_variant)

    update = last(facts, "update")
    again = last(facts, "reregister")
    background = last(facts, "background")
    update_files = ["data/h2/update-kickstart.txt", "data/h2/update-print.txt", "data/h2/update-log.txt",
                    "shots/h2-after-reregister.png", "shots/h2-background-70s.png", "data/h2/background-log.txt",
                    "data/h2/sip.txt"]
    constraint = sum(1 for line in read(os.path.join(folder, "update-log.txt")).splitlines() if "Launch Constraint" in line)
    if again:
        rereg = "register() once more %s, after which the agent %s" % (
            "succeeded" if (reregister or {}).get("ok") else "failed (%s)" % (((reregister or {}).get("error") or {}).get(
                "description") or "no answer"),
            "ran (build %s)" % (again.get("build") or "unknown") if again.get("running") else "did not run")
    else:
        rereg = "register() was not called again"
    if background and background.get("ran"):
        quiet = "the screenshot 70 s after the app quit shows whether the system warned about it"
    else:
        quiet = "the background-activity warning was not looked at (%s)" % (
            (background or {}).get("why") or ("out of time" if "background" in skipped else "not tried"))
    if verdicts.out_of_time("H2-update", ["sma", "sma-update"], *update_files):
        pass
    elif not registered or not update:
        verdicts.add("H2-update", "INCONCLUSIVE", "there was no running SMAppService agent to update (see H2-smappservice)",
                     *update_files)
    elif not update.get("ran"):
        verdicts.add("H2-update", "INCONCLUSIVE", "the update was not made: %s" % update.get("why"), *update_files)
    elif update.get("running") and update.get("build") != AGENT_UPDATE:
        # Something ran under the job's label, but nothing shows it was the rebuilt agent that the update put in
        # place: no mark (unknown), or the old build's mark (the old code still ran).
        verdicts.add("H2-update", "INCONCLUSIVE",
                     "after the app was replaced by a rebuilt one, an agent ran again on kickstart -k, but %s; %s; %s"
                     % ("it was the old build (%s): the update was not what ran" % update["build"]
                        if update.get("build") == AGENT_FIRST else "which build it was is not known (no mark)",
                        rereg, quiet), *update_files)
    elif update.get("running"):
        verdicts.add("H2-update", "PASS",
                     "%safter the app was replaced root-owned by a rebuilt one (other cdhashes, same identifiers), launchd "
                     "started the new agent (build %s) on kickstart -k without a new registration; %s; %s"
                     % (runner_only, update.get("build"), rereg, quiet), *update_files, variant=sip_variant)
    else:
        verdicts.add("H2-update", "FAIL",
                     "after the app was replaced root-owned by a rebuilt one, launchd did not start the agent within 12 s "
                     "of kickstart -k (rc %s; %d 'Launch Constraint' log lines); %s; %s"
                     % (update.get("kickstartRc"), constraint, rereg, quiet), *update_files)

    la = {}
    for entry in facts.get("la") or []:
        la.update(entry)
    la_relaunch = last(facts, "relaunch", name="la")
    la_gone = last(facts, "la-gone")
    la_out = last(facts, "la-bootout")
    files = ["data/h2/la-bootstrap.txt", "data/h2/la-print.txt", "data/h2/la-bootout.txt", "data/h2/btm-la.txt"]
    if verdicts.out_of_time("H2-launchctl", ["la"], *files):
        pass
    elif not la or not is_int(la.get("bootstrapRc")):
        verdicts.add("H2-launchctl", "INCONCLUSIVE", "not tried", *files)
    elif la["bootstrapRc"] != 0:
        verdicts.add("H2-launchctl", "FAIL", "launchctl bootstrap gui/<uid> refused the user's plist (rc %s)" % la["bootstrapRc"], *files)
    elif "running" not in la:
        verdicts.add("H2-launchctl", "INCONCLUSIVE", "bootstrapped, but there is no record whether the agent ran", *files)
    elif not la.get("running"):
        verdicts.add("H2-launchctl", "FAIL", "bootstrapped, but the agent did not start within 10 s", *files)
    elif not la_relaunch or not la_relaunch.get("ran"):
        verdicts.add("H2-launchctl", "INCONCLUSIVE", "running, but the kill -9 was not tried", *files)
    elif not la_relaunch.get("relaunched"):
        verdicts.add("H2-launchctl", "FAIL", "running, but not started again within 20 s of kill -9", *files)
    else:
        verdicts.add("H2-launchctl", "PASS",
                     "a plist the user wrote was bootstrapped into gui/<uid> (rc 0), the ad-hoc agent started at once and "
                     "again %s s after kill -9; bootout rc %s, job %s, process %s; %s"
                     % (la_relaunch.get("seconds"), (la_out or {}).get("rc"),
                        "gone" if la_gone and la_gone.get("printRc") not in (0, None) else "still there",
                        "gone" if la_gone and not (la_gone.get("processes") or "").strip() else "left",
                        btm_text(os.path.join(folder, "btm-la.txt"), "zcspike.h2.la")), *files)

    summary = {"facts": facts, "verdicts": verdicts.items, "sip": sip_summary(sip, sip_source, verdicts.items),
               "register": {"direct": direct, "throughOpen": through_open, "again": reregister},
               "unregister": unregister, "status": status,
               "btm": {"sma": btm_records(os.path.join(folder, "btm-sma.txt")),
                       "smaAfter": btm_records(os.path.join(folder, "btm-sma-after.txt")),
                       "la": btm_records(os.path.join(folder, "btm-la.txt"))}}
    return summary, verdicts


def main():
    kind, folder, out, root = sys.argv[1:5]
    summary, verdicts = (h1 if kind == "h1" else h2)(folder, root)
    with open(out, "w", encoding="utf-8") as handle:
        json.dump(summary, handle, indent=1, sort_keys=True, ensure_ascii=False)
    verdicts.print()


if __name__ == "__main__":
    main()
