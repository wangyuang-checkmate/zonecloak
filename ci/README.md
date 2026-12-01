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
| `mode` | `smoke` (default for ordinary pushes), `ui` (the main window only), `full` (release candidate), `spike` (experiments) |
| `builders` | list of `{id, runner, xcode, timeout}`; `xcode` is an Xcode app path, empty for the image default |
| `systems` | list of `{id, runner, timeout}`: where the built app is tested |
| `experiments` | experiment ids to run in `spike` mode, for example `["S0", "S1a"]` |
| `release_probe` | `true` makes the run create a throw-away prerelease, download one asset anonymously and delete release and tag again |
| `sdk_grep` | list of regular expressions; the build job looks each up in the SDK it builds with (`sdk_grep_frameworks`, default AppKit and SwiftUI) and records the lines in `data/sdk-grep.txt` |
| `ui` | parts of the window checks to run (`shell`, `gallery`, `scenes`); all when absent. A plan with this key is not released from |
| `update_from` | `{version, install_sha256}`: the released version S11 installs from its public address and then updates with this build, and the checksum of that release's `install.sh` (the script is run as it arrives, so it has to be the one that was released). A plan without it is not released from |
| `e2e` | parts of the end-to-end run (`fixture`, `browsers`); all when absent. A plan with this key is not released from |

A release is published only when all of these hold: the push is to the default branch, `VERSION` has
no `-dev` suffix, no release `v$VERSION` exists yet, and this run executed the `full` mode and passed.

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
