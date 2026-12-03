# Next steps — VNC Guard iOS · runbook for the next agent

Last updated: **2026-12-03 20:53 (UTC+6)**
Author: OpenCode / DeepSeek V4.1 Flash → handoff to the **next AI agent**
Project root: `/home/boss/Music/VNC_For_Android/VNC_For_IOS` (iOS only; the
Android tree is read-only reference).

> Read `00-STATUS.md` first (dashboard), then this file top-to-bottom. Every
> command here has been run and works. **Do not redo the completed work** — jump
> to §2.

---

## 0. TL;DR — one paragraph

The app is **functionally complete and green on the iOS 27 cloud simulator**.
Both 2026-12-03 code fixes (#6 screen fail-fast, #7 camera no-device) are
applied and verified; the AES-GCM hot path is ~55× faster; screen-render,
location, file transfer, crypto, reconnection, the browser UI and a new
background/reboot module all pass. **What is left is (a) hardware-only
validation that cannot run on this Linux box, (b) three optional polish items,
and (c) making the push-wake path live with an APNs key/server.** There are **no
known blocking bugs.**

---

## 1. Current state (copy these exactly)

| Item | Value |
|---|---|
| Release IPA | `Our_version/Apps/VNCGuard-iOS.ipa` · 247,486 B · sha256 `c242062bf4862ff689be317bb4bca7ac55115f37cb96e126ab0730974cd8a164` · v1.0.1/2 (built 19:32) |
| Simulator zip | `Our_version/Apps/VNCGuard-Sim.app.zip` · 241,761 B · sha256 `b726bfb8b85f3b957f1975027d8f594262ddaed96f2e5862835086a56fcd7d37` · v1.0.1/2 (reproducible) |
| Gates | device build OK · `verify_ipa.py` **47/47** · `check_contract.py` **58/58** · protocol suite PASS |
| Controller | PID from `pgrep -f vnc_controll.py` (changes on restart), `python3 Our_version/vnc_controll.py --all --unified-port 4444 --no-terminal --verbose` |
| Password | 7-char `VNCGUARD_PASSWORD` in `/proc/<pid>/environ` — **never print it** |
| Public endpoint | `https://YOUR-CONTROLLER-HOST.ts.net` (Tailscale Funnel → `127.0.0.1:4444`) |
| App server row | host `YOUR-CONTROLLER-HOST.ts.net`, port `443`, https, no pin, Accept-any **OFF** |
| Revyl app | `VNC_For_IOS ios`, app-id `bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318` (branch `base`) |
| Tested build upload | `20261203-190223` = `069186b4-b82e-4f80-8355-7b38c41d814a` (byte-identical to the zip above); earlier `final-1.0.1` `764188f3…`, `bg-screen-1.0.1` `4e8aab60…`, `sim-fixes-6-7` `31e4ac0c…` |
| Last session | `<session-id>` (iOS 27.0 sim, started 19:23, cap ~20:23); verify with `revyl device list --json` |

---

## 2. What is DONE — do NOT redo

1. **Fix #6** `VGScreen start:forLink:` — fail-fast guard before the subscriber.
2. **Fix #7** `VGCamera start:forLink:` — synchronous no-camera probe.
3. **GHASH** — 4-bit table, bit-identical over 2M cases, ~55× (in `VGCrypto.m`).
4. **Background/reboot module** `VGBackground.{h,m}` — BGTaskScheduler
   (refresh+processing), significant-location relaunch, APNs client; wired into
   `VGAppDelegate` + `VGSetupViewController`; `bg_status` command.
5. **Simulator screen-render fallback** `VGScreen` (`#if VG_SIMULATOR`).
6. All simulator functional tests: 51-case file suite, 10 MiB download, **4 MiB
   upload (131.5 s, sha-verified, link intact)**, 8× concurrent stat, controller
   restart, app relaunch, server toggle, bogus second server, wrong-password
   reject+recover, browser UI walk, `render_start` frames, `location`, `bg_status`.
7. **Upload stall detection + one-shot resume** in the controller
   (`UploadStalled`, `--upload-chunk/--upload-window/--upload-stall`), covered by
   a mock-agent protocol case and observed on device. Known **link** limit: the
   public Funnel's inbound leg is ~25–40 KB/s (download ~690 KB/s) — not a code
   bug; use a tailnet-direct/LAN path to go faster.

Evidence: `01-TEST-LOG.md` (chronological) and `00-STATUS.md` (per feature).

---

## 3. What the next agent MUST do (priority order)

### P0 — Re-confirm the release is green (2 min, no device needed)

```sh
cd /home/boss/Music/VNC_For_Android/VNC_For_IOS
./Work/run_checks.sh            # device build + IPA 47 + contract 58 + protocol suite
```
Expect `OK: all 47 checks passed`, `OK: all 58 checks passed`, `all checks passed`.
If the hashes change because you edited source, rebuild BOTH artifacts and update
the hashes in `00-STATUS.md`, `01-TEST-LOG.md`, `05-HANDOFF.md` (§6 shows how).

### P1 — Hardware validation (only if a real iPhone is available)

Everything here is impossible on this Linux box. Use the signed IPA
`Our_version/Apps/VNCGuard-iOS.ipa` and an Apple Developer signature/trusted
profile. Test and record results in `01-TEST-LOG.md`:

- [ ] Install the signed IPA on a real iPhone (sideload: TrollStore/SideStore/
      a personal-team profile). App launches.
- [ ] `password: set` saves to the **Keychain** and survives an app relaunch
      (the simulator uses a file fallback; the device must use the Keychain).
- [ ] `selftest` → **all 15** pass (the simulator fails only `keychain`, bug #4).
- [ ] **Real whole-screen capture**: `render_start`/`screen_start` on iOS 27
      shows the ScreenCaptureKit picker once, then streams frames; on iOS 18–26
      start the ReplayKit broadcast from Control Center. Confirm frames appear
      in the browser Screen panel.
- [ ] **Real camera**: `camera`, `camera_render_start`, `mic_video_start`,
      `mic_video_record` produce frames; `camera_render` shows live video.
- [ ] **Battery**: `battery` reports a real level/charging state (#3).
- [ ] **Background audio keep-alive**: lock the phone for 10+ min; the link
      stays up (`caps.background == "audio"`).
- [ ] **lock / wake** commands (never got to them on the simulator).
- [ ] **Significant-location relaunch**: background the app (do NOT force-quit),
      then physically move / use a GPS simulator to cross a cell; the app should
      relaunch and reconnect (`bg_status: location=significant`).
- [ ] Notification presentation styles.

Mark each row PASS/FAIL; hardware-only rows are **HARDWARE** until then.

### P2 — Make push-wake live, and decide on true boot-start

The only way to get an *instant* wake after reboot exactly like WhatsApp:
1. Create an Apple Developer **APNs key** (`.p8`) + team id + key id.
2. Add the `aps-environment` entitlement to `Resources/entitlements.plist`
   (`development` for local testing) and re-sign.
3. Teach `vnc_controll.py` to read `bg_status.push_token` and POST to
   `api.push.apple.com/3/device/<token>` with `{"content-available":1}`.
   The app already restarts the agent in
   `application:didReceiveRemoteNotification:fetchCompletionHandler:`.
4. Verify: force-quit the app, send a silent push, the agent reconnects with no
   user tap. (`push=none` in `bg_status` today because there is no key/entitlement.)

**True boot auto-start is not possible for a normal app.** If the customer needs
it, that is an **MDM/supervised** deployment decision, not a code change.

### P3 — Optional polish (S3, safe to skip)

- **#8** `VGSystem.m exportPhoto:toPath:` — add `"uti"` + suggested extension to
  the reply so clients name HEIC correctly (do **not** transcode on the phone).
- **#9** `VGSystem.m contactsWithLimit:` — normalize Apple’s `_$!<Main>!$_`
  label to `main` (strip `_$!<`/`>!$_`, lowercase).
- **`lock`/`wake`** on the simulator (cheap; never run).

### P4 — Keep the docs honest

After any test or code change: append to `01-TEST-LOG.md`, update the table in
`00-STATUS.md`, and refresh the artifact hashes in `05-HANDOFF.md`.

---

## 4. How to test — exact commands

### 4.1 Build both artifacts (device + simulator)

```sh
cd /home/boss/Music/VNC_For_Android/VNC_For_IOS
# device IPA + gates:
./Work/run_checks.sh
# NOTE: run_checks runs build.sh which does `rm -rf build`, so build the
# simulator bundle AFTER it:
(cd Our_version/Source_code/ios && TARGET_OS=simulator SDK=../../../Work/toolchain/sdk-sim ./build.sh)
R=Work/toolchain/rcodesign/apple-codesign-0.29.0-x86_64-unknown-linux-musl/rcodesign
"$R" sign Our_version/Source_code/ios/build/VNCGuard-Sim.app
rm -f Our_version/Apps/VNCGuard-Sim.app.zip
(cd Our_version/Source_code/ios/build && \
  find VNCGuard-Sim.app -exec touch -h -t 202001010000.00 {} + && \
  zip -qryX ../../../Apps/VNCGuard-Sim.app.zip VNCGuard-Sim.app)
shasum -a 256 Our_version/Apps/VNCGuard-iOS.ipa Our_version/Apps/VNCGuard-Sim.app.zip
```

### 4.2 Start a simulator session

```sh
export PATH="$HOME/.revyl/bin:$PATH"; export REVYL_AGENT=opencode
cd /home/boss/Music/VNC_For_Android/VNC_For_IOS
STAMP=$(date +%s)
revyl build upload --file Our_version/Apps/VNCGuard-Sim.app.zip \
  --app bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318 --platform ios \
  --version agent-$STAMP --json      # copy build_id
S=$(revyl device start --platform ios \
  --app-id bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318 \
  --build-version-id <build_id> --device-model "iPhone 18 Pro Max" \
  --os-version "iOS 27.0" --no-open --json | python3 -c "import sys,json;print(json.load(sys.stdin)['session_id'])")
echo "session=$S"          # hard cap ~60 min, idle timeout ~15 min
```
Install a new build over a running session (keeps data):
```sh
revyl device install -s $S --build-version-id <build_id> --json
revyl device launch -s $S --json
```

### 4.3 First-run setup (every new simulator starts fresh)

A clean first launch shows a **Contacts** prompt first — tap **Continue** (or
Don't Allow; not needed to connect). Then set the password; the **location**
prompt now appears *after* the password save (deferred by design), then add the
server.

Password (read from the **running** controller, never printed):
```sh
PID=$(ps -o pid= -C python3 | xargs -r -n1 sh -c 'grep -q vnc_controll /proc/$0/cmdline 2>/dev/null && echo $0' | head -1)
export VNCGUARD_PASSWORD=$(tr '\0' '\n' < /proc/$PID/environ | grep '^VNCGUARD_PASSWORD=' | cut -d= -f2-)
revyl device tap  -s $S --target "Continue"            # contacts prompt (first launch)
revyl device type -s $S --x 220 --y 352 --text-env VNCGUARD_PASSWORD   # password field
revyl device type -s $S --x 220 --y 402 --text-env VNCGUARD_PASSWORD   # confirm
revyl device tap  -s $S --target "Set password" ; sleep 1
revyl device tap  -s $S --target "Allow While Using App"  # deferred location prompt
revyl device tap  -s $S --target "OK"                     # "Password saved"
```
Server (fill host, then port, then dismiss the keyboard and tap Add):
```sh
revyl device type -s $S --x 220 --y 592 --text "YOUR-CONTROLLER-HOST.ts.net"
revyl device tap  -s $S --x 383 --y 856          # keyboard return (host field)
revyl device type -s $S --x 220 --y 642 --text "443"
revyl device tap  -s $S --x 220 --y 352          # focus password -> alphabetic kbd
revyl device tap  -s $S --x 383 --y 856          # return: dismiss numeric keypad
revyl device tap  -s $S --target "Add server"
sleep 6; curl -sS http://127.0.0.1:4444/status | python3 -m json.tool   # expect revyl-tart-sim
```
> **Always re-read `revyl device hierarchy -s $S` before a coordinate tap** —
> the form scrolls/reflows when the keyboard or the agent state changes, so y
> coordinates move. The numeric keypad has no Return key; focus a text field
> first, then tap `return`.

### 4.4 Feature tests (one command each via the controller)

```sh
python3 Work/ios_probe.py info '{}'
python3 Work/ios_probe.py selftest '{}'                 # 14/15 on sim (keychain fails)
python3 Work/ios_probe.py bg_status '{}'                # tasks=on location=significant push=none
python3 Work/ios_probe.py render_start '{"interval_ms":2000}'
sleep 5; python3 Work/ios_probe.py screen_info '{}' | grep -E "seq|running"
sleep 4; python3 Work/ios_probe.py screen_info '{}' | grep -E "seq|running"   # seq must advance
python3 Work/ios_probe.py render_stop '{}'
revyl device set-location -s $S --lat 37.3349 --lon -122.0090 --json
python3 Work/ios_probe.py location '{}'                 # lat/lon/accuracy
python3 Work/ios_files_test.py                          # 51-case file suite
python3 Work/ios_probe.py bg_status '{}'                # after relaunch too
```
Relaunch (config must persist, reconnect ~6 s):
```sh
revyl device kill-app -s $S --json ; sleep 2
curl -sS http://127.0.0.1:4444/status | python3 -m json.tool          # devices []
revyl device launch -s $S --json ; sleep 6
curl -sS http://127.0.0.1:4444/status | python3 -m json.tool          # device back
```

### 4.5 Browser UI walk (local, no device needed)

```sh
cd /tmp/opencode/vncguard
setsid google-chrome-stable --headless=new --no-sandbox --disable-gpu \
  --remote-debugging-port=9222 --remote-allow-origins=* \
  --user-data-dir=/tmp/opencode/vncguard/cp about:blank >chrome.log 2>&1 &
sleep 6
timeout 70 node /tmp/opencode/vncguard/ui-walk.js    # clicks every tab, saves ui-walk-*.png
```
A one-shot capture is also fine:
```sh
google-chrome-stable --headless=new --no-sandbox --window-size=1440,1600 \
  --virtual-time-budget=8000 --screenshot=/tmp/ui.png "http://127.0.0.1:4444/"
```

---

## 5. Gotchas that cost time

- **Password**: never print it; read from `/proc/<pid>/environ`, type with
  `revyl device type --text-env`.
- **`run_checks.sh` wipes `Our_version/Source_code/ios/build`** — build the sim
  zip **after** it, then **rcodesign-sign** the sim bundle before zipping.
- **A new simulator is a fresh container**: password + server must be re-entered.
  `revyl device install` over an installed copy **keeps** data.
- **Element frames move**; the numeric keypad has no Return. Re-read the
  hierarchy; focus a text field then tap `return`.
- **`revyl device type` can drop a character** in the port field — verify before
  submitting.
- **`/ui` is not the page**: open `http://127.0.0.1:4444/` (`/ui` is the WS).
- **`pkill -f "...remote-debugging-port..."` kills the shell running it.**
  Launch Chrome with `setsid`; kill Chrome by `/proc/<pid>/comm == chrome`.
- **`Work/ios_probe.py` truncates at 20,000 chars**; the agent caps one
  `file_read` at 4 MiB and returns `eof` — loop on `offset`.
- **A force-quit suppresses** location/BG relaunch until the app is reopened —
  do not use `kill-app` to test relaunch-on-move.
- **Session cap is 60 min**, idle 15 min — split long suites.
- Only edit inside `VNC_For_IOS`; the Android tree is read-only.

---

## 6. Rebuild + hash-update recipe (after any source change)

1. `./Work/run_checks.sh` → must stay **47/47** + **58/58** + protocol PASS.
2. Build + sign + zip the simulator bundle (§4.1).
3. Put the two new sha256 values into: `00-STATUS.md` (rows 21/23/24),
   `01-TEST-LOG.md` (new dated section), `05-HANDOFF.md` (snapshot).
4. Bump `Resources/Info.plist` `CFBundleVersion` for a new release.

---

## 7. Definition of done (project)

- [x] #6, #7 fixed, built, verified.
- [x] GHASH optimized and proven.
- [x] Background/reboot module + screen-render + `bg_status` implemented & tested.
- [x] All automated gates green; final IPA + sim zip hashed.
- [x] `test_progress/` complete and current.
- [x] GitHub hygiene: `.gitignore` + `Instruction.md`; host/session-id/password
      scrubbed (`python3 -I Work/redact_secrets.py` — re-run before any commit).
- [ ] Hardware-only behaviours validated on a real iPhone (external).
- [ ] (Optional) APNs push-wake wired end-to-end with a real key/server.
- [ ] (Optional) #8 / #9 polish.
