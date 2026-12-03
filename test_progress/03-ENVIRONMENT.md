# Test environment — exact recipe

Last updated: 2026-12-03 20:53 (UTC+6)

## Revyl

```sh
export PATH="$HOME/.revyl/bin:$PATH"
export REVYL_AGENT=opencode
revyl auth status            # authenticated, org Shaheed
```

- App: `VNC_For_IOS ios` — `bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318` (branch `base`)
- Bundle id: `com.vncguard.ios`
- Build installed on the last session: `20261203-190223` upload
  `069186b4-b82e-4f80-8355-7b38c41d814a` — byte-identical to
  `Our_version/Apps/VNCGuard-Sim.app.zip` (sha256 `b726bfb8…`);
  installed over the previous build, app data kept
- Other uploads built here: `bg-screen-1.0.1` `4e8aab60…`,
  `sim-fixes-6-7` `31e4ac0c…`, `sim-clean` `91908ea9…`
- Device: iPhone 18 Pro Max, iOS 27.0 (simulator)
- **Last session:** `<session-id>`
  - started **2026-12-03 19:23:40 +06**, hard cap ~60 min → **~20:23**
  - viewer https://app.revyl.ai/sessions/<session-id>
  - earlier `<session-id>` (16:43, capped 17:43)
  - **hard cap ~60 min**, idle timeout ~15 min
  - a new simulator is a fresh container: password + server must be re-entered
  - earlier session `<session-id>…` capped at ~16:10
  - idle timeout ~15 min without a Revyl command
  - the simulator is erased between sessions: password + server must be
    entered again
- Free-plan minutes: 999 left of 1,200 at session start (iOS simulator
  $0.075/min)

Check whether the session is alive:

```sh
revyl device list --json
```

Start a new one with the current build:

```sh
revyl device start --platform ios \
  --app-id bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318 \
  --build-version-id 91908ea9-9732-46ed-80f0-f7866dd72a3c \
  --device-model "iPhone 18 Pro Max" \
  --os-version "iOS 27.0" --no-open --json
```

## Fresh-session setup (must be repeated for every new simulator)

The app opens on the setup screen with `password: not set agent: stopped`.

1. Read the controller password into an environment variable **without
   printing it**:

   ```sh
   PID=$(ps -o pid= -C python3 | xargs -r -n1 sh -c 'grep -q vnc_controll /proc/$0/cmdline 2>/dev/null && echo $0' | head -1)
   export VNCGUARD_PASSWORD=$(tr '\0' '\n' < /proc/$PID/environ \
     | grep '^VNCGUARD_PASSWORD=' | cut -d= -f2-)
   ```

   (`$PID` is auto-detected as the running controller; never echo the value.)
2. A clean first launch shows the **Contacts** prompt; tap **Continue** (or
   Don't Allow). Then tap the password field and type. Fields are unlabeled
   `TextField`s whose `AXValue` is the placeholder. Coordinates in points
   (440×956 screen), verified on the final build:
   - password field `(220, 352)`
   - confirm field `(220, 402)`
   - `Set password` button `(220, 452)`

   ```sh
   revyl device tap  --target "Continue" -s $S
   revyl device type --x 220 --y 352 --text-env VNCGUARD_PASSWORD -s $S
   revyl device type --x 220 --y 402 --text-env VNCGUARD_PASSWORD -s $S
   revyl device tap  --target "Set password" -s $S
   ```

3. The **location** prompt now appears *after* the password save (deferred by
   design). Tap **Allow While Using App**, then **OK** on "Password saved".

   ```sh
   revyl device tap --target "Allow While Using App" -s $S
   revyl device tap --target "OK" -s $S
   ```

4. Fill the server (host/port first, then dismiss the keyboard):
   - host field `(220, 592)`: `YOUR-CONTROLLER-HOST.ts.net`
   - port field `(220, 642)`: `443`
   - leave the cert pin empty, **Accept any TLS certificate OFF**
   - focus the password field then tap `return` (~`(383, 856)`) to dismiss the
     numeric keypad, then tap `Add server` (y≈782).

   ```sh
   revyl device type --x 220 --y 592 --text "YOUR-CONTROLLER-HOST.ts.net" -s $S
   revyl device tap  --x 383 --y 856 -s $S        # return (host field)
   revyl device type --x 220 --y 642 --text "443" -s $S
   revyl device tap  --x 220 --y 352 -s $S        # focus password -> kbd
   revyl device tap  --x 383 --y 856 -s $S        # return: dismiss keypad
   revyl device tap  --target "Add server" -s $S
   ```

5. Wait ≤ 10 s, then verify on the host:

   ```sh
   curl -sS http://127.0.0.1:4444/status | python3 -m json.tool
   python3 Work/ios_probe.py info
   ```

   Expect status text `password: set agent: running (1 link) • https://YOUR-CONTROLLER-HOST.ts.net:443 — ready`
   and the controller device `revyl-tart-sim` (ios 27.0).

**Field-targeting gotcha:** `revyl device type --target "<placeholder>"` can
report `target_not_found` while the keyboard is up, and keyboard avoidance
scrolls the form, so the frames move. If a tap lands in the wrong field,
dismiss the keyboard, re-read `revyl device hierarchy`, and use the current
frames. `--clear-first` is on by default, so a coordinate-targeted type clears
the field it taps.

## Build the simulator bundle (from `VNC_For_IOS/`)

**Gotcha:** `build.sh` in simulator mode creates a *zip* but does **not**
sign it into that zip (no `_CodeSignature`; ~9 KB smaller). Run the three
manual steps below after it — the result is reproducible byte-for-byte.

```sh
cd Our_version/Source_code/ios
TARGET_OS=simulator SDK=../../../Work/toolchain/sdk-sim ./build.sh

cd /home/boss/Music/VNC_For_Android/VNC_For_IOS
R=Work/toolchain/rcodesign/apple-codesign-0.29.0-x86_64-unknown-linux-musl/rcodesign
$R sign Our_version/Source_code/ios/build/VNCGuard-Sim.app
rm -f Our_version/Apps/VNCGuard-Sim.app.zip
(cd Our_version/Source_code/ios/build && \
  find VNCGuard-Sim.app -exec touch -h -t 202001010000.00 {} + && \
  zip -qryX ../../../Apps/VNCGuard-Sim.app.zip VNCGuard-Sim.app)
```

Upload and start:

```sh
revyl build upload --file Our_version/Apps/VNCGuard-Sim.app.zip \
  --app bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318 --platform ios \
  --version <name> --json

revyl device start --platform ios \
  --app-id bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318 \
  --build-version-id <id> --device-model "iPhone 18 Pro Max" \
  --os-version "iOS 27.0" --no-open --json
```

`revyl device launch` often returns 504 even when the app is fine. Reliable
checks: `revyl device screenshot`, `revyl device hierarchy`, and the controller
`/status`. `revyl device logs` can block for minutes — use the app's own `log`
command through the controller.

## Device IPA build + full checks

```sh
cd /home/boss/Music/VNC_For_Android/VNC_For_IOS
./Work/run_checks.sh
```

This builds the arm64 device app, packages `Our_version/Apps/VNCGuard-iOS.ipa`,
runs `verify_ipa.py` (47 checks), `check_contract.py` (**58/58**) and the
controller↔agent protocol suite (handshake, AES-GCM, caps, info/selftest/log,
consent, upload/download reassembly, folder paths).

Expected current result: device build OK, IPA PASS, **58/58 contract PASS**,
protocol suite PASS.

## Controller

Already running on this machine:

```sh
python3 Our_version/vnc_controll.py --all --unified-port 4444 --no-terminal --verbose
```

- PID changes on every restart; find it with `pgrep -f vnc_controll.py`
  (960210 in sessions 1–5; restarted many times by the upload tuning sweep).
- **Upload link tuning** (not protocol; defaults are the measured best):
  `--upload-chunk BYTES` (default 262144), `--upload-window N` (default 4),
  `--upload-stall SECONDS` (default 45). A stall (no ack advance) retries the
  upload once from the agent's `.vncguard-part` file via `file_put {offset:-1}`;
  a second stall returns `upload stalled at N of M bytes`.
- Local: `http://127.0.0.1:4444/` (browser UI), `/status`, `/command`,
  `/upload`, `/downloads/...`, `/health`
- **`/ui` is not the browser page** — it is the WebSocket endpoint and returns
  `{"ok":false,"error":"WebSocket upgrade required"}` to a normal GET. Open
  **`http://127.0.0.1:4444/`** in Chrome.
- Public: `https://YOUR-CONTROLLER-HOST.ts.net` — Tailscale Funnel forwards to
  `127.0.0.1:4444`.

The app's server row is `YOUR-CONTROLLER-HOST.ts.net`, port `443`, type `https`,
no pin, **Accept any TLS certificate OFF** (Funnel has a public certificate).
Result: `https://YOUR-CONTROLLER-HOST.ts.net:443 — ready`.

The controller password is the 7-character value in the controller process
environment (`VNCGUARD_PASSWORD` in `/proc/<pid>/environ`). **Never print it.**
Read it into an env var and use `revyl device type --text-env <NAME>`.

## Test helpers

- `Work/ios_probe.py` — one command through the controller:
  `python3 Work/ios_probe.py camera '{"facing":"back"}'`.
  **It truncates output at 20,000 chars**; use `jq` fields or `file_read`
  offset/length for big payloads.
- `Work/ios_files_test.py` — 51-case file-command suite; prints PASS/FAIL and
  exits non-zero on failure.
- `Work/ui_ws.py` — drives the browser UI WebSocket download path (180 s
  timeout, breaks on the final result).
- `Work/run_checks.sh` — device IPA build + contract + protocol suite.
- `Work/tune_upload.py` — restarts the controller per (chunk, window) combo and
  times uploads; reads the password from `/proc`, never prints it.
- `Work/test_upload_big.py` — 4 MiB upload + read-back integrity + link check.
  **It runs `build.sh`, which does `rm -rf build`** — build/sign the simulator
  zip *after* it.
- Screen-render pipeline:
  ```sh
  python3 Work/ios_probe.py render_start '{"interval_ms":2000}'
  sleep 5; python3 Work/ios_probe.py screen_info '{}'   # seq must advance
  python3 Work/ios_probe.py render_stop '{}'
  ```
  On the simulator `via` is `simulator-self-window`; on a device it is the
  SCStream/ReplayKit path after consent.
- Background/reboot diagnostics:
  ```sh
  python3 Work/ios_probe.py bg_status '{}'
  # expect: tasks=on location=significant push=none
  ```

## Revyl device commands used

```sh
revyl device screenshot -s $S --out /tmp/opencode/vncguard/x.png --json
revyl device hierarchy  -s $S --out /tmp/opencode/vncguard/x.json --json
revyl device tap -s $S --target "Add server" --json
revyl device type -s $S --x 220 --y 573 --text "host" --json
revyl device type -s $S --text-env VNCGUARD_PASSWORD --json
revyl device swipe -s $S --direction up --x 220 --y 700 --json   # NOTE: no --end-x
revyl device set-location -s $S --lat 37.3349 --lon -122.0090 --json
revyl device kill-app -s $S --json
revyl device launch -s $S --json
revyl device install -s $S --build-version-id <build_id> --json   # keeps data
```

`revyl device set-location` is required for the location test: the simulator
has no fix until a location is set.

## Screenshots

Kept in `test_progress/screenshots/`:
`12-session2-connected.png`, `13-background-notification.png`,
`14-camera-consent.png`, `15-screen-consent-no-picker.png`,
`16-photos-consent.png`, `17-location-consent.png`.
Transient captures live in `/tmp/opencode/vncguard/`.

## Repository hygiene (2026-12-03 20:53, session 6)

- Deleted (all regenerate): `Our_version/vnc_controll_data/` secrets
  (`controller-auth.json` re-enrols from `VNCGUARD_PASSWORD`, cert/key via
  openssl on the next controller start, pid rewritten automatically) and both
  `.revyl/` dirs (account email + session ids).
- `Our_version/keystore/` (passwords + `.jks`) kept on disk, **gitignored**.
- Funnel host → `YOUR-CONTROLLER-HOST.ts.net`, Revyl session ids →
  `<session-id>` across `Extra/`, `ins.txt`, `Progress/`, `test_progress/`;
  host pixels greyed in screenshots `12`, `14`–`17`.
- Re-scrub after any doc edit or merge: `python3 -I Work/redact_secrets.py`
  (idempotent). `.gitignore` at the project root lists everything excluded.
