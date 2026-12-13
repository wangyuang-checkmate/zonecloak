# CI harness

Everything that needs macOS is built and tested on GitHub Actions. The workflow file
(`.github/workflows/ci.yml`) is kept thin and stable; all logic lives in the scripts here and is
steered by `ci/plan.json`, so day-to-day changes never touch the workflow.

## Flow

```
plan ──► linux                      swift build + swift test of ZCCore
     ├─► build  (one leg per builder)   package the app, upload one zip per builder
     └─► test   (one leg per system)    download the zips, run the mode's checks
                └─► release             only on the default branch, only for a release version
```

Every job ends with `ci/report.sh`, which pushes that job's results to the `ci-results` branch under
`<commit>/<job id>/`. Jobs report independently, so one stuck runner never hides the others.

## `ci/plan.json`

| Key | Meaning |
|---|---|
| `mode` | `smoke` (default for ordinary pushes), `ui` (the main window only), `z3` (0.3 end to end only, `ci/z3.sh`), `full` (release candidate: smoke, the window, the installer tests on the system bash, the real Sigstore chain, and z3), `spike` (experiments) |
| `builders` | list of `{id, runner, xcode, timeout}`; `xcode` is an Xcode app path, empty for the image default |
| `systems` | list of `{id, runner, timeout}`: where the built app is tested |
| `experiments` | experiment ids to run in `spike` mode, for example `["S0", "S1a"]` |
| `release_probe` | `true` makes the run create a throw-away prerelease, download one asset anonymously and delete release and tag again |
| `sdk_grep` | list of regular expressions; the build job looks each up in the SDK it builds with (`sdk_grep_frameworks`, default AppKit and SwiftUI) and records the lines in `data/sdk-grep.txt` |
| `ui` | parts of the window checks to run (`shell`, `gallery`, `scenes`); all when absent. A plan with this key is not released from |
| `update_from` | `{version, install_sha256}`: the released version z3 installs from its public address, gives rules and a login item, and then updates with this build, and the checksum of that release's `install.sh` (the script is run as it arrives, so it has to be the one that was released). A plan without it is not released from |
| `z3_admin_control` | the id of the window control z3 presses (`zonecloak debug press`) for the agent's own administrator path, approved through the helper's `ci-auth` file. Without it that check is a failed step that says it was not run |
| `e2e` | parts of the end-to-end run (`fixture`, `browsers`); all when absent. A plan with this key is not released from |

A release is published only when all of these hold: the push is to the default branch, `VERSION` has
no `-dev` suffix, no release `v$VERSION` exists yet, and this run executed the `full` mode and passed.

## `z3`: 0.3 end to end (`ci/z3.sh`)

The release's own `install.sh` and `uninstall.sh`, run for real (sudo needs no password on a
hosted runner), and a real VPN made of two root mihomo cores, pinned like K1's: a node (a mixed port
on 127.0.0.1, everything DIRECT through the physical interface) and a client with TUN, fake-IP DNS
and global mode through a proxy entry that points at the node, its control socket where ClashX Meta
keeps one. The protected apps are the fixture (`ci/fixturelib.sh`) and Safari. Each check is a step
with its data in `data/z3-*.json` and `data/z3-facts.jsonl`; `data/z3-summary.json` gathers them:

| Check | Holds when |
|---|---|
| install | with `update_from`: the released version, given rules for Safari and the fixture and its login item, is updated; the rules reach the helper as its protected list and the old login item is off |
| parts | every file has its owner and mode, the pins are the installed code hashes, the right is `{class user, group admin, timeout 0, shared false}`, both launchd jobs run |
| agent (H2-gui) | one agent, started by launchd; back after `kill -9`; after `quit`, protection is off and the agent stays stopped for this login; the kept job file starts it again when loaded, still with protection off; protection is turned back on after these assertions for the remaining scenarios |
| follow | the helper accepts the exit the agent confirmed through the node, and the zone link and the fixture follow |
| freeze | the client core stops: the fixture, Safari and Safari's WebKit processes are in state T within `ZC_Z3_FREEZE_LIMIT` seconds (default 1) |
| reopen | the fixture started again while frozen is stopped by the helper's watcher (how long it ran is recorded) |
| thaw, node | the core comes back, or the node changes: frozen until the exit is confirmed again, then running |
| session | `zonecloak debug session-ending`: running; `session-resumed`: frozen again |
| auth (H1-auth) | for a throw-away admin, measured with `ci/z3auth.c`: denied without approval, granted with the password in the environment (ExtendRights, InteractionAllowed, DestroyRights), not kept, a wrong password refused |
| admin | the agent's own path through `z3_admin_control`, approved with the helper's `ci-auth` file |
| update (`ci/z3update.sh`) | see below |
| Mullvad (`ci/z3mullvad.sh`) | Mullvad (`ZC_MULLVAD_VERSION`, default 2026.6) from the vendor's installer, its signature checked first; the daemon root's, in a root-owned app; recognised while disconnected (frozen, "Connect Mullvad VPN", the self-test's block with its DNS line), `debug press` of its Connect button and of the "yes" to an update check that would go out without the VPN refused ("needs a real click"), its DNS not counted as through the VPN while disconnected (the system's DNS pointed at the daemon's own listener, kept as counts by process: `port 53 held by mullvad-d: 2 sockets`, no address; what the window does say is checked before what it must not say) or in its error state (`mullvad connect` with no account: "blocking the network"); the vendor's uninstaller, then the run's own VPN again. Its status is stored only through `z3040.py mullvad-status`, which replaces the Mac's own address and place |
| uninstall | the original zone link is back and nothing of ZoneCloak is left: files, right, jobs (the update job too), processes, launchd overrides |

Whatever the run changed is taken away on every exit: the cores, the zone link, the helper, the
throw-away user, the hosts file and the throw-away authority of the update, Mullvad.

### The update of 0.4.0 (`ci/z3update.sh`, `ci/e2e-builds.sh`, `ci/z3040.py`)

The build job packages its own binaries again under other versions (`ci/package.sh` with
`ZC_PACKAGE_VERSION`, `ZC_PACKAGE_OUT`, `ZC_PACKAGE_HELPER`; never into `dist/out`) and signs them
under a throw-away Sigstore trust (`ci/mkattest.py`, whose keys stay in the job's temporary folder):
the artifact `e2e-<builder>`, which the release job never downloads (it takes `app-*`). On the test
Mac, root puts that trust into the helper's folder as its test trust (`test-trust.json`, 0600), the
four GitHub hosts and the decoy `codeload.github.com` point at a stand-in on the loopback
(`/etc/hosts`; `z3040.py serve` with a certificate of a throw-away authority trusted for the
scenario only), and the installed agent is driven with `zonecloak update check | install | status`.
As GitHub does, the stand-in's github.com answers a release download with 302 to a store (a signed
query; `release-assets.githubusercontent.com`, or `z3040.py routes --redirect HOST`) and never sends
the file itself:

| Case | Holds when |
|---|---|
| tampered | one byte more than 9.0.0, under its name and with its bundle: the helper refuses (`provenance: provenance`), the agent says the update does not match the published build, the window offers no command, nothing changed or left |
| another artifact | bytes of their own under 9.0.0's name, with the valid bundle of the 8.9.9 archive: refused the same way |
| lying names | 8.9.9 attested and served as 9.0.5, 9.1.0-dev as 9.1.0: proven, then refused (`provenance: subjectMismatch`) |
| broken signature | three whole 9.0.0 archives (a zip comment of their own) whose bundles are right in all but one signature (`mkattest.py sign --sign-with-other-key`, `--sign-other-payload`, `--forge-certificate-signature`): refused, and the helper's log names that signature (`the provenance check refused (envelopeSignature)`, `(chainSignature)`). A signature check that said yes to everything would install them |
| staging | the stand-in holds the archive half sent (`z3040.py routes --stall`) while the agent's updates folder is changed under it: the bundle's name a link to a file of root's, the bundle made root's, a second name (hard link) for the archive, the updates folder replaced by a link. The agent hands both over; the helper refuses (`local: unreadable`) before any provenance check (for the folder with its own log line), and no stage, marker or job is left |
| swap | 9.0.0 while the apps are held (a DNS server on this Mac that answers for real), fetched by the 302 from github.com from `release-assets.githubusercontent.com`: installed, new helper and agent, the pin and the protected list, `update.result` installed and read by the agent ("Updated to 9.0.0"), no job, marker, stage or background item (`sfltool dumpbtm` must exit 0 and list entries, or the step fails as not checkable), and a timeline of the process table (`data/z3-update-timeline.jsonl`) in which the fixture never runs |
| not applicable | 8.9.9 and 9.1.0-dev, honestly named: "Up to date", never downloaded, never handed to the helper |
| rollback | 9.0.1, whose helper is `/usr/bin/false`, redirected to `objects.githubusercontent.com`: `update.result` rolled-back (helper-start), 9.0.0 answers again, and the window shows the install command (the positive control of "no command") |
| redirect refused | 9.0.2 (bytes of its own), github.com's 302 pointing at `codeload.github.com` (GitHub's, not on the updater's list): not followed (no request reaches the decoy), neither file sent, nothing handed to the helper, "Could not download 9.0.2", nothing changed. Last before done: the agent waits an hour after a failed download |
| done | the test trust removed and no longer in the helper's status; the stand-in, the hosts and the authority gone |

The agent remembers a refused archive by its SHA-256 for seven days, so every refusal uses bytes of
its own, and neither 9.0.0's nor 9.0.1's archive is refused before it is installed.

## The real chain (`ci/realchain.sh`)

In the `full` and `z3` modes, on every system: the built app's hidden `zonecloak verify-update`
(production trust only) on the published 0.3.1 archive, downloaded without a token, and the bundle
of its GitHub attestation (`Tests/ZCCoreTests/Fixtures/release-0.3.1.sigstore.json`): verified with
its checksum; the archive with one byte more, or under another release's name, refused; and the
genuine archive with GitHub's bundle broken in one signature (`mkattest.py alter`: the envelope
signed again by another key, its payload in other bytes, one bit of the certificate's signature)
refused for that signature (`refused: envelopeSignature`, `refused: chainSignature`; a check that
said yes to everything would refuse them only for the log's record).

## Results layout (`ci-results` branch)

```
<commit sha>/<job id>/result.json      one object, see below
<commit sha>/<job id>/logs/*.txt       step logs, unified log excerpt, crash reports
<commit sha>/<job id>/shots/*.png      screenshots, downscaled
<commit sha>/<job id>/shots/win/*.png  the app's own pictures of its window, as drawn; kept for the newest 5 commits
<commit sha>/<job id>/data/*.json      raw probe and verify-page outputs
```

`result.json`:

```json
{
  "job": "test-mac27", "commit": "<sha>", "mode": "spike", "status": "pass | fail",
  "host": {"sw_vers": "27.0.1", "build": "26A434", "sip": "enabled | disabled | unknown",
           "managername": "Aqua", "xcode": "...", "swift": "...", "browsers": {"chrome": "158.0", "...": "..."}},
  "steps": [{"name": "...", "status": "pass | fail | skip", "seconds": 1.2, "log": "logs/....txt"}],
  "experiments": {"S1a": {"verdict": "PASS | FAIL | INCONCLUSIVE", "summary": "...", "data": ["data/....json"]}}
}
```

Rules for what goes into the results branch: no environment dumps, no tokens, nothing from outside
the job's own working directory.

## The probe (`ZCProbe.app`)

A small helper app used both as the on-device canary and as the experiment driver. It is always
started through LaunchServices (`open`), never as a child of the shell, because privacy decisions
and environment inheritance differ between the two. It writes one JSON object to the path given
with `--out` and exits.

| Invocation (after `open -n -g ZCProbe.app --args`) | Purpose |
|---|---|
| `report --out FILE` | what this process sees: selected environment variables (`TZ`, `__XPC_TZ`, `TZFILE`), the libc zone and offset, the Foundation zone, the zone inside an off-screen `WKWebView`, pid, parent pid, start time, sandbox flag, OS version and build |
| `launch --app PATH [--env K=V]... [--arg A]... [--url U]... [--hide] [--new-instance] --out FILE` | start another app with an `NSWorkspace.OpenConfiguration`; reports the pid and start time the completion handler returned, or the error |
| `terminate --bundle-id ID [--timeout SEC] --out FILE` | ask every instance to quit with `NSRunningApplication.terminate()`; reports the return value and how long each took to exit |
| `procenv --pid PID --out FILE` | read `KERN_PROCARGS2` of another process: argv, whether the environment was readable, and `TZ` / `__XPC_TZ` / `TZFILE` if it was |
| `list --bundle-id ID --out FILE` | running instances: pid, start time, parent pid, hidden, active |
| `session-env (set NAME VALUE \| unset NAME \| get NAME) --out FILE` | `launchctl setenv / unsetenv / getenv`, issued by a LaunchServices-started process |
| `stay --seconds N --out FILE` | stay alive (used as a target for `terminate`); honours the fault modes below |

Fault modes are read from the probe's own preferences, not from argv, so that a faulty instance still
looks like an ordinary start: `refuseQuit` (ignore a graceful quit) and `respawnClean` (start itself
again through LaunchServices, with no extra environment, when it exits).

A second copy of the probe is signed with the App Sandbox entitlement; `report` from that copy shows
what a sandboxed app receives.

## The beacon server (`ci/beacon.py`)

A stand-in for the app's own verify server, used in CI and for local tests of the verify page.
It listens on the loopback interface only.

```
python3 ci/beacon.py --state-file FILE --log FILE [--stun]
```

* On start it writes `{"port": N, "altPort": M, "token": "...", "stunPort": P}` to `--state-file`.
* `GET /<token>/` serves `Resources/verify.html`; `GET /<token>/t/<name>` records a beacon;
  `POST /<token>/result` records one result object; everything is appended to `--log` as JSON lines.
* The second port serves the cross-origin frame used by the page.
* With `--stun` it also listens for STUN binding requests on UDP and logs each one (source address
  and port only). It never answers with anything derived from outside the machine.

## The verify page (`Resources/verify.html`)

Self-contained, no external requests. It reports what it observes; the comparison with the expected
zone is done by whoever started it. One POST with:

```json
{
  "main":   {"zone": "Asia/Tokyo", "offsetMinutes": -540},
  "native": {"lastModifiedOffsetMinutes": -540},
  "workers": {"dedicated": {"zone": "..."}, "blob": {"zone": "..."}, "shared": {"zone": "..."}, "service": {"zone": "..."}},
  "frame":  {"zone": "..."},
  "early":  {"zone": "..."},
  "webrtc": {"candidates": [{"type": "host | srflx | relay", "protocol": "udp | tcp"}], "error": null},
  "geolocationPermission": "granted | denied | prompt | unsupported",
  "languages": ["..."], "userAgent": "..."
}
```

`native.lastModifiedOffsetMinutes` comes from `document.lastModified`, which the engine formats in
local time itself; it is the channel a page-level override does not reach.
