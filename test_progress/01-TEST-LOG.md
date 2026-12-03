# Test log — cloud iOS device

Newest last. Times UTC+6. Every entry names the command or evidence.

## 2026-12-03 14:09 — session start

- Built simulator bundle `TARGET_OS=simulator SDK=Work/toolchain/sdk-sim`, signed
  with rcodesign, zipped → 226 KB, sha256
  `84fe6738cf4228f2516362fe977632bdadcabdd547c06a268ce19570ac7c0d02`
  (identical to the earlier verified build: sources unchanged).
- Uploaded as `sim-e2e-20261203`, build
  `4c69f42f-ca5f-4afb-b4fc-b83d93ae5860`.
- `revyl device start` iPhone 18 Pro Max / iOS 27.0 → `device_ready: true`,
  session `<session-id>`, 440×956 pt.
- Screenshot `01-launch.png`: real setup UI, `password: not set agent: stopped`.
- Hierarchy confirms `Password`, `Set password`, `Servers`, `Permissions`,
  `Diagnostics`, `Run self-test`.

## 2026-12-03 14:10 — first bug: Keychain

- Filled both password fields and tapped **Set password**.
- Alert: **Could not save the key in the Keychain** (`02-password-set.png`).
- Source: `VGConfig.m` `SecItemAdd` error path. Simulator bundle is unsigned →
  no keychain access group → `errSecMissingEntitlement (-34018)`.
- Tried signing the simulator bundle with
  `Work/sim-entitlements.plist` (`application-identifier`,
  `keychain-access-groups`, `com.apple.developer.team-identifier`,
  `get-task-allow`) as build `sim-ent-keychain`
  (`aa19c28e-93ca-4344-96a8-950c7461c5ca`).
- Installed it in the live session: install OK, but **launch failed**
  (`FBSOpenApplicationServiceErrorDomain`) and the home screen stayed
  (`04-open.png`). Re-installed the known-good build to recover. This signing
  route is a **dead end**.
- Added a `TARGET_OS_SIMULATOR`-only container fallback in `VGConfig.m`
  (details: `02-BUGS.md`). Device code path untouched.

## 2026-12-03 14:17 — rebuilt with fallback, setup completed

- Rebuilt, signed, zipped → 227 KB; uploaded as `sim-simkey`
  (`b6ff4f6d-623d-43ee-9249-e6eb3d064c0a`); installed in the live session.
- First typing attempt missed the first field (tap raced the UI rebuild) and
  the app correctly rejected it with *Password must be at least 4 characters*
  (`07-pw2.png`). Retried field by field with a screenshot check
  (`08-pw-first.png`) — both fields 7 dots.
- **Set password → "Password saved"** (`09-pw-ok.png`), status
  `password: set agent: stopped`.
- Added server: host `YOUR-CONTROLLER-HOST.ts.net`, port `443`, TLS pin empty,
  Accept-any-cert OFF (`10-server-filled.png`), tapped **Add server**.
- The server row appeared **and the agent auto-started**:
  `agent: running (1 link)`,
  `https://YOUR-CONTROLLER-HOST.ts.net:443 — ready` (`11-started.png`).
- Controller `/status`: device `revyl-tart-sim`, `platform: ios`, `os: 27.0`,
  caps screen/camera/mic/files/contacts/location/clipboard/find/apps/battery/
  open_url/screenshot, transport `http`, `secure: true`, RTT ≈ 423 ms.

## 2026-12-03 14:21 — commands over the wire

| Command | Result |
|---|---|
| `info` | PASS — iPhone/arm64, iOS 27.0, 1320×2868 @3x, 219 GB total / 94 GB free, caps + limits |
| `battery` | `level: -1`, `status: 0` — simulator has no battery |
| `selftest` | 14 passed / 1 failed in 64 ms; only `keychain` (`SecItemAdd -34018`) |
| `file_list` | PASS — 2 entries after uploads |
| `file_stat hello.txt` | PASS — 54 bytes, readable/writable |
| `file_read hello.txt` | PASS — base64 decodes to the uploaded text |

## 2026-12-03 14:22 — transfers

- `POST /upload?device=...&name=hello.txt` → ok, 54 B, sha256
  `3a4c78fb...` (matches local file).
- `POST /upload?device=...&name=random-1mb.bin` → ok, 1,048,576 B, sha256
  `d106304a...` (matches local file). Chunked, SHA verified before rename.
- Uploads are the browser's real path (`Controller.handle_upload` →
  `Agent.upload`).
- Download path (`Controller.download_for_ui`) not yet exercised — the browser
  UI sends `{"cmd":"download"}` over the UI WebSocket; next step is a small
  local WebSocket client (or the real UI in Chrome) to drive it.

## Open questions for this round

- Does ScreenCaptureKit work in the iOS 27.0 simulator? The system picker may
  not appear; if it does not, mark SIM-LIMIT and check the `needs_consent`
  error text instead.
- Camera and mic: simulator has no camera; host mic may work.
- Location: simulator supports a simulated location only through Xcode; the
  Revyl device may return a fixed Cupertino location or an error.

## 2026-12-03 14:44 — download crash narrowed

- Added `Work/ui_ws.py`, a stdlib RFC 6455 client for the controller UI
  WebSocket, so `{"cmd":"download"}` (the browser path) can be driven without
  Chrome. It selects the connected device and can save the `/downloads/...`
  bytes for comparison.
- First real UI download of `hello.txt` failed with `connection closed`; the
  controller showed `device disconnected` at the same second.
- Controlled comparison: `file_get` on `empty.txt` (0 bytes) keeps the link
  alive for 18 s+; `file_get` on `hello.txt` (54 bytes) disconnects the device
  before the next 3 s poll. So the crash is tied to sending the first
  **type-4 file chunk**, not to `file_get` itself or `file_done`.
- Durable checkpoint file `Documents/.dl-debug.log` (temporary diagnostic) on
  the instrumented build proves `runDownload` completes every step:
  `runDownload enter` → `semaphore passed` → `read len=54` →
  `before send payload=78` → `after sendType` → `finally`, and OSLog shows
  `download done` (the `file_done` was sent too). The process still dies
  within about a second.
- OSLog contains no `crash`/`jetsam`/`watchdog` line and `revyl device
  report`/`doctor` expose no crash record. The Revyl `code-execution` runtime
  is `/blaxel` (worker, not simulator host), so it cannot read host crash
  reports. Crash cause therefore has to be found by app-side checkpoints.
- Still alive: app backgrounding. Revyl homes the app after a few minutes of
  API-only activity; the process is then gone (log starts fresh on reopen).
  Reconnect on launch takes ~2.5 s over the Funnel. Recorded as SIM-LIMIT
  until a real device can be tested.

## 2026-12-03 15:00 — S1 download crash: root cause and fix

**Root cause found.** The download window used
`dispatch_semaphore_create(4)` and released it in `VGDownload -dealloc`
while chunks were still unacknowledged (value 3 < original 4). libdispatch
does not allow that: `dispatch_semaphore_dispose` calls
`DISPATCH_CLIENT_CRASH("Semaphore object deallocated while in use")`, so the
process terminates with no ObjC close path and no crash line in OSLog.

Proof with probes on the app's own transfer queue (temporary `dlprobe`):
| Probe | Pattern | Result |
|---|---|---|
| `mksem3` | create(4), no wait, release | alive |
| `mksem` | create(4), wait (4→3), release | **dead** |
| `mksem2` | create(4), wait, no explicit nil (ARC releases at scope end) | **dead** |
| `mksem4` | create(4), wait, +4 signals (7), release | alive |
| `read` | read 54 B from `hello.txt` on a worker queue | alive |
| `frame` | send a synthetic 78-byte type-4 chunk | alive |

`file_get` on a 0-byte file never waits (no chunk) and survived; any
non-empty file waited once and died. This is **not** a simulator-only bug:
the same libdispatch assertion exists on iOS devices, so real downloads
would crash too.

**Fix:** `VGDownload.window` is now an `NSCondition` plus an integer token
count (`windowTokens`, starts at 4). `takeWindow:` waits with
`waitUntilDate:` (30 s), `onJson:` acks return a token and broadcast,
`cancelDownload:` sets `canceled` and broadcasts. `NSCondition` dealloc has
no in-use assertion, and late acks for a finished transfer are ignored
because the transfer is already out of `downloads`.

**Verification (build `sim-cond`):**
- `file_get hello.txt` → app stays connected (`/status` still lists
  `revyl-tart-sim`), download completes.
- Browser path `python3 Work/ui_ws.py download hello.txt` →
  `vnc_controll_data/downloads/0691389C-.../hello-1796288250.txt`, 54 bytes.
- Note: `ui_ws.py` now breaks on the final result (the controller's final
  message has no `status`; the earlier loop waited for the socket timeout).

## Diagnosis method that paid off

Durable checkpoints in `Documents/.dl-debug.log` (`VGDebugMark`, temporary)
survived process death and showed `runDownload block end` as the last line;
binary-search probes then isolated the semaphore. OSLog had no crash line,
`revyl device report`/`doctor` had no crash record, and Revyl's
`code-execution` runs on `/blaxel` (worker, not the simulator host), so
app-side checkpoints were the only viable route.

## 2026-12-03 15:02 — clean build verification (no debug probes)

Build `sim-clean` (`91908ea9-9732-46ed-80f0-f7866dd72a3c`, 222 KB, sha256
`291047ae8fe896d42240a09df45c27f9e2f33ff826019dfd44a8a2585150ad53`)
installed after removing every `VGDebugMark` / `dlprobe` / `dl_nosend` /
`dl_noread` hook.

| Test | Result |
|---|---|
| `file_get hello.txt` direct | app stays connected (`/status` lists `revyl-tart-sim`) |
| UI download `hello.txt` (54 B) | `hello-1796288405.txt`, `cmp` = IDENTICAL |
| UI download `random-1mb.bin` | 1,048,576 B, SHA-256 `d106304a...92669` matches the source |
| UI download `dlfolder` with `zip:true` | 329-byte ZIP, unzips to `a.txt` = "alpha", `sub/b.txt` = "beta" |
| Link after all transfers | still connected, no disconnects |

`Work/ui_ws.py` was fixed to break on the controller's final result (it has
no `status` key; the old loop waited for the 30 s socket timeout even though
the file had already arrived).

## 2026-12-03 15:03 — device build re-verified after the download fix

`Work/run_checks.sh` on the cleaned source:

| Gate | Result |
|---|---|
| device build (arm64, iOS 18.0 target) | OK |
| packaged IPA `verify_ipa.py` | PASS (47 checks) |
| python <-> objc contract `check_contract.py` | **58/58 PASS** |
| controller <-> agent `test_ios_agent.py` | **all PASS** |

Protocol highlights: handshake + AES-GCM, platform caps (`ios`, `os=27.2.1`,
`limits.sms=no`), info/selftest/log round-trips, browser UI iOS-only
self-test button, SMS unsupported error, consent flow, **download 768,000 B
reassembled**, **upload 512,000 B delivered with matching SHA**, nested
folder upload path kept, no agent-side errors.

New device IPA: `Our_version/Apps/VNCGuard-iOS.ipa`, 239,779 B, rebuilt
2026-12-03 15:00. This now contains the NSCondition download-window fix.

## 2026-12-03 15:07 — file-command test matrix (51 cases, all pass)

New reusable harness: `Work/ios_files_test.py` (stdlib, talks to the running
controller). Run: `python3 Work/ios_files_test.py`.

| Area | Cases | Result |
|---|---|---|
| delete confirmation | no confirm refused; file kept; `confirm:true` deletes | PASS |
| non-empty folder | needs `recursive`; still needs `confirm`; both together delete | PASS |
| traversal | `../../etc/passwd`, deep `../`, `..`, `/etc/passwd`, `/private/etc/passwd` refused for read and stat | PASS |
| absolute sandbox path | full `.../Documents/hello.txt` path readable | PASS |
| unicode name | write/stat/read/list/delete `日本語のファイル.txt` | PASS |
| offset I/O | partial read matches full read; write at offset 4 gives `0123ABCD89`; read past EOF = empty | PASS |
| length edge cases | `-1` and `10^9` handled, no crash | PASS |
| root protection | `file_delete` with `""`, `/`, `.`, `..` + recursive+confirm all refused ("refusing to delete the app root") | PASS |
| write escape | `../../tmp/...` and `/tmp/...` refused; rename-to-escape and `zip dest` escape refused | PASS |
| `%2f` in name | not URL-decoded; literal file created inside Documents (safe), then deleted | PASS (by design) |
| degenerate names | `file_list ""`/`.`/`..`/`/` answer without crash; list on a file refused | PASS |
| zip single file | refused cleanly ("not a folder") | PASS |
| after suite | device still connected | PASS |

Note: `file_mkdir ""` is an idempotent no-op on `Documents` (`resolve` maps
empty to the base directory), which is harmless; deleting that root is
explicitly blocked.

## 2026-12-03 15:10 — system / device commands

| Command | Result |
|---|---|
| `permissions` | initial `mic=3, photos/contacts/camera/location=0`; after approvals `photos=3, contacts=3, location=4` |
| `apps {"limit":10}` | 10 apps with `package`, `label`, `system`, `enabled`; `limited=0` |
| `photos` | permission explainer → system "Allow Full Access"; 6 assets with id/w/h/created/type |
| `photo_export` | 2,808,983 B written; bytes are the original **HEIC** (`ftypheic`) even though the test asked for `.jpg` |
| `contacts {"limit":5}` | explainer → "Continue" → "Share All 6 Contacts"; 5 phone rows, `mobile` label mapped |
| `contacts {"query":"Bell"}` | 2 rows (filter works) |
| `location` | first call timed out while the alert was up; after Allow + `revyl device set-location --lat 37.3349 --lon -122.0090` → fix with accuracy 5 m, age 352 ms |
| `find {"seconds":2}` / `find_stop` | ok, includes the location fix / stopped |
| `clipboard_set` / `clipboard_get` | 16 chars round-trip |
| `vibrate {"ms":200}` | ok (simulator has no haptics) |
| `brightness {"value":128}` | ok |
| `wifi` | `enabled`, `type=wifi`, SSID empty + explanatory note (iOS limitation) |
| `battery` | `level=-1` (SIM-LIMIT) |
| `settings_get` | clean unsupported error |
| `notifications` | clean unsupported error (SMS/calls/other apps' notifications) |
| `shell {"cmd":"ls"}` | clean unsupported error (iOS cannot exec) |
| `screen_info` | `available=false`, `running=0`, `engine=none` before capture |
| `screen_start` | `needs_consent`, "approve screen capture on the device"; the SCContentSharingPicker was not visible in the screenshot 1 s later; app log shows no "screen consent failed", so the picker was considered available and is still pending |
| `screenshot` | "start screen capture first" (expected) |

Notes:
- Photo export returns the original bytes and UTI but does not add the UTI to
  the reply or transcode; a client that names the file `.jpg` gets HEIC data.
  Cosmetic for browsers (content sniffing), wrong for naive file handlers.
- Contact labels: the mapping handles Mobile/Home/Work; the simulator's
  `_$!<Main>!$_` label is returned raw. Cosmetic normalization gap.
- The Revyl session ended at ~15:10, exactly 60 min after it started, while
  `screen_start` was waiting for consent. Screen-capture consent must be
  re-tested on a fresh session before calling it a simulator limitation.

## 2026-12-03 15:20 — new Revyl session and re-setup

First session (`<session-id>…`) ended exactly 60 minutes after start, while
`screen_start` was waiting for consent. New session
`<session-id>` started with the clean simulator build
`sim-clean` (`91908ea9-9732-46ed-80f0-f7866dd72a3c`). The simulator is fresh,
so the password and server had to be entered again (Keychain fallback + setup
form). Result after setup:

- `password: set agent: running (1 link) • https://YOUR-CONTROLLER-HOST.ts.net:443 — ready`
- controller `/status` shows `revyl-tart-sim` (ios 27.0) within 6 s.

Field-targeting notes: `revyl device type --target "<placeholder>"` sometimes
reports `target_not_found` while the keyboard is up; coordinate taps work but
the form scrolls under keyboard avoidance, so re-read the hierarchy before
each tap. Filling host/port first, then dismissing the keyboard with the
keyboard `return` key, makes `Add server` visible at y≈763.

## 2026-12-03 15:18–15:30 — new session: screen, camera, mic, notifications, background

Session `<session-id>` (fresh simulator), build
`sim-clean` `91908ea9-9732-46ed-80f0-f7866dd72a3c`. Setup completed (password
set, server added) and the controller saw `revyl-tart-sim` after 6 s.

### Screen capture (SIM-LIMIT + bug #6)

| Check | Result |
|---|---|
| `screen_start` | `{"ok":false,"needs_consent":true,"error":"approve screen capture on the device"}` |
| Screenshot 1 s and 3 s later | setup screen only — **no picker** |
| Hierarchy after 1 s | only the app's setup screen; no system sheet |
| `screen_info` | `available:false`, `engine:"none"`, `running:0` |
| Immediate second `screen_start` | same message (not "waiting for approval") |
| After ~120 s | new `screen_start` is accepted again → the 120 s watchdog fired and reset state |
| App log | only `cmd screen_start failed: approve screen capture on the device`; no `screen consent failed` (that NSLog is not in the ring buffer) |

`screen_info.available` is `[VGScreen available]` =
`NSClassFromString(@"SCStream") != nil` → **false**: the Revyl iOS 27 simulator
runtime has no ScreenCaptureKit. The picker presentation is a no-op there.
Bug #6: the code should fail fast instead of claiming the user can approve it.
**No real capture has been verified anywhere yet; hardware required.**

### Camera (SIM-LIMIT + bug #7)

| Command | Result |
|---|---|
| `camera {"facing":"back"}` before permission | `camera permission not granted` |
| `camera_render_start` | `camera permission requested; approve it on the device` |
| Camera consent sheet | explainer "VNC Guard streams the camera to your own controller when you ask it to." → **Allow** |
| `permissions` after Allow | `camera: 3` |
| `camera back` / `camera front` | `{"ok":false,"error":"no camera"}` (correct) |
| `camera_render_start` after Allow | `{"ok":true}` — **false success, bug #7** |
| `camera_render_stop` | `{"ok":true}` |
| `mic_video_record {"seconds":2}` | `{"ok":false,"error":"no camera"}` (correct) |
| `mic_video_start` | `{"ok":true}` — **false success, bug #7**; also starts live audio |
| `mic_video_stop` | `{"ok":true}`; audio meter age grew, no new packets |

The custom two-step consent on iOS 27: usage-description sheet first, then the
grant (no second system sheet on the simulator).

### Microphone (PASS)

| Command | Result |
|---|---|
| `mic_record {"seconds":2}` | `ok`, **64,676 B** WAV at `Documents/recordings/mic-1796289706998.wav` |
| `mic_live_start` / `mic_stop` | both `{"ok":true}`; no disconnect |

The simulator records host audio (not verified for content); no camera is
present. Mic permission was already `3` on the fresh simulator (Revyl default
or a previous grant on the device image).

### Notifications (PASS)

- Notification permission system alert: *"VNC Guard" Would Like to Send You
  Notifications* → **Allow**.
- `notification_send` argument is **`text`**, not `body`:
  `{"title":"VNC Guard","text":"background notification test"}`.
- `open_url {"url":"https://example.com"}` → Safari foreground, `ok:true`;
  the controller still listed the device after 4 s (background keep-alive).
- `notification_send` while Safari was foreground → **banner appeared**
  ("VNC Guard — background notification test", screenshot
  `screenshots/13-background-notification.png`).
- `notifications` (list) remains correctly unsupported on iOS.

### Apps / foreground (PASS)

| Command | Result |
|---|---|
| `apps {"limit":10}` | 10 apps with package/label/system/enabled |
| `app_details {"package":"com.vncguard.ios"}` | label VNC Guard, version 1.0 |
| `app_open {"package":"com.vncguard.ios"}` | `ok:true`; app foregrounded (screenshot confirms setup screen, agent still linked) |

### Resilience

| Test | Result |
|---|---|
| Stop agent | controller device list becomes `[]` |
| Start agent | reconnects in **6 s**; `/status` lists `revyl-tart-sim` again |
| Background (Safari) | link stays up; commands accepted; notification banner shown |

### Self-test / diagnostics

`selftest`, `diag`, `diagnostics` are aliases; all return the same report:
**14/15 passed, 64 ms**, only `keychain` fails with `SecItemAdd -34018`
(SIM-LIMIT). `password_set:true`, app 1.0, arm64, iOS 27.0.

### Unsupported Android-only commands (all clean, PASS)

| Command | Error |
|---|---|
| `calls` | iOS does not give apps access to SMS, call logs or other apps' notifications |
| `logcat` | not available on iOS |
| `input`, `ime_text`, `ime_key` | iOS does not allow injecting touches/keystrokes |
| `toast` | not available on iOS |
| `icon`, `stealth` | iOS apps cannot hide their icon/silence notifications/block uninstall |
| `upex` | iOS does not allow shell commands/executables |
| `uninstall_blocked`, `admin_status`, `device_owner`, `mobile_data` | not available on iOS |
| `volume` | iOS does not allow apps to change system volume |

### Controller browser UI — path correction

`GET /ui` returns `{"ok":false,"error":"WebSocket upgrade required"}` (426).
The actual browser page is **`http://127.0.0.1:4444/`** (84,648 B HTML,
`<title>VNC Guard</title>`); `/ui` is the UI WebSocket endpoint. The full UI
walk is still TODO (next agent).

### Current link snapshot (15:26)

`revyl-tart-sim`, ios 27.0, transport `http`, secure, **RTT 437 ms**,
`server: vnc_controll`, audio keep-alive stats present. Device IPA on disk:
239,779 B, sha256 `2d4685…f7ad` (built **before** fixes #6/#7).

### Kept screenshots

`test_progress/screenshots/12-session2-connected.png`,
`13-background-notification.png`, `14-camera-consent.png`,
`15-screen-consent-no-picker.png`, `16-photos-consent.png`,
`17-location-consent.png`.

## 2026-12-03 15:31 — next agent takes over: fixes #6 and #7 applied

Took over from the previous agent. Controller PID 862255 alive; Revyl session
`<session-id>` alive. Applied the two open P0 fixes
to source only (no protocol change):

- **#6** `Sources/Features/VGScreen.m` — added the `[VGScreen available]`
  fail-fast guard at the top of `start:forLink:` (before the subscriber is
  added), inside `@available(iOS 27.0, *)`.
- **#7** `Sources/Features/VGCamera.m` — added a synchronous
  `AVCaptureDeviceDiscoverySession` probe in `start:forLink:` (after the
  permission checks, before the subscriber is added); returns
  `{ok:false, error:"no camera"}` when no device is present.

Rebuilt and re-verified:

| Gate | Result |
|---|---|
| simulator bundle + rcodesign | `VNCGuard-Sim.app.zip` 232,936 B sha256 `f769d57ba4cb7a2e4463fe5a1f3d1fb5af2e89c9b29833581703ab3dfbe594ab` |
| device IPA | `VNCGuard-iOS.ipa` 240,196 B sha256 `a533db421111feff22d429472af0405be45e6362b8ed1fb910e30c8ead39b0ac` |
| `Work/run_checks.sh` | device build OK, IPA PASS, **58/58 contract PASS**, protocol suite PASS |

Uploaded the new simulator build as `sim-fixes-6-7`
(`31e4ac0c-ae4d-41ac-81bc-cd6262cfac8d`) and installed it into the live session
with `revyl device install --build-version-id` (install over an installed copy
keeps data **in theory**, but the container came up fresh — `Documents/` held
only `recordings/`, so `hello.txt` had to be re-uploaded; see below). The app
relaunched and reconnected in a few seconds (`revyl-tart-sim`, ios 27.0, RTT
436 ms).

### Fix #6 verified (screen fail-fast)

| Check | Result |
|---|---|
| `screen_start {}` | `{ok:false, error:"screen capture is not available on this device", available:false}` in **0.478 s** (one round trip) |
| second `screen_start {}` immediately | same error, same speed — **no 120 s wait** |
| `screen_info` after | `available:false`, `engine:"none"`, `subscribers:[]` — **no subscriber leak** |
| `screenshot {}` | `start screen capture first` (correct) |

### Fix #7 verified (camera no-device)

| Command | Before | Now |
|---|---|---|
| `camera {"facing":"back"}` | `no camera` | `no camera` |
| `camera_render_start {"facing":"back"}` | **`ok:true`** (false) | **`{ok:false, error:"no camera"}`** |
| `mic_video_record {"seconds":2}` | `no camera` | `no camera` |
| `mic_video_start {}` | **`ok:true`** (false) | **`{ok:false, error:"no camera"}`** |
| stray mic after `mic_video_start` | mic left streaming | audio `bytes` stays 1280, `age_ms` grows with wall clock — **no new packets** |
| `mic_stop {}` / `mic_video_stop {}` | ok | ok |
| `mic_record {"seconds":2}` | ok | ok, 64,676 B WAV at `Documents/recordings/mic-1796290555167.wav` |

### 51-case file suite re-run

First run failed 4 cases (`absolute sandbox path readable`, `hello.txt
non-empty`, `read past EOF returns empty`, `huge length handled`) because the
reinstall produced a fresh container with no `hello.txt`. Re-uploaded a 51-byte
`hello.txt` (sha256 `462dba06...`) and re-ran: **all file-command cases passed**
(51/51), device still connected.

## 2026-12-03 15:39 — filesystem stress

Helper: `/tmp/opencode/vncguard/stress.py` (transient, stdlib only).

| Test | Result |
|---|---|
| Upload 10 MiB random file | **PASS** sha256 `51b8251d...` matches source |
| Single `file_read length=10MiB` | returns **4 MiB** + `eof:false` — this is the documented per-read cap (`VGFiles.m:313`, `MIN(length, 4MiB)`), not a bug |
| Chunked download (loop on `offset` until `eof`) | **PASS** 10,485,760 bytes, sha256 matches source exactly |
| 8 concurrent `file_stat` | **PASS** 8/8 clean, no device drop |
| Device after stress | still connected |

## 2026-12-03 15:41 — controller restart

1. Read `VNCGUARD_PASSWORD` from `/proc/862255/environ` into an env var (value
   never printed; length 7).
2. `kill 862255`; restarted `python3 Our_version/vnc_controll.py --all
   --unified-port 4444 --no-terminal --verbose` with `setsid nohup`, same env.
3. **New controller PID `960210`.** The app reconnected on its own: `/status`
   listed `revyl-tart-sim` at the **first check, ~2 s** after the restart.
4. Post-restart: `info` PASS (ios 27.0, arm64, com.vncguard.ios),
   `file_stat hello.txt` PASS (51 B), browser page `http://127.0.0.1:4444/`
   loads (`<title>VNC Guard</title>`, `class="ios-only"`,
   `data-action="selftest"`), RTT back to 443 ms.

## 2026-12-03 15:43 — app relaunch

`revyl device kill-app` → controller device list `[]`. `revyl device launch` →
app reconnects on its own in **~6 s**; `password: set agent: running (1 link)`
persists within the same simulator session (screenshot confirms). No setup
re-entry needed. **PASS.**

## 2026-12-03 15:47 — server toggle

| Step | Result |
|---|---|
| Tap the server-row toggle (green → gray) | link drops, `/status` devices `[]` within 5 s; app status `agent: stopped` |
| Tap the toggle again (gray → green) | app reconnects; `/status` lists `revyl-tart-sim` after **~12 s**, RTT 443 ms |

Note: when the agent stops, the status area shrinks (`Stop agent` → `Start
agent` is shorter), the form can scroll, and the server toggle frame moves up
(to ~y=561). Always re-read `revyl device hierarchy` before tapping. This is
why the first "toggle on" tap landed in the host field. **PASS** after
re-reading frames.

## 2026-12-03 15:48 — wrong password + recovery

1. Tapped **Stop agent** → `/status` devices `[]`.
2. Typed a wrong 7-char password into both fields, **Set password** → *"Password
   saved. Use the same password on the controller."*
3. Tapped **Start agent**. The controller rejected the handshake and the device
   was **not** listed; the app kept retrying. Controller log (no secrets):
   `WARN agent ? disconnected: authentication failed` three times in ~1 min.
4. Read the correct `VNCGUARD_PASSWORD` from `/proc/960210/environ` into an env
   var (value never printed), retyped it into both fields via
   `revyl device type --text-env`, **Set password** → OK, then the agent
   reconnected on its own: `/status` listed `revyl-tart-sim` within **~2 s**.

Wrong password is refused; the correct one recovers. **PASS.**

## 2026-12-03 15:54 — bogus second server

1. Added `example.invalid:443` (Accept-any OFF) via the setup form.
2. App status: `agent: running (2 links)` — `omarchy...:443 — ready` and
   `https://example.invalid:443 — retry_wait (resolve failed: nodename nor
   servname provided, or not known)`. The good link stayed up the whole time;
   `/status` still listed `revyl-tart-sim`. **PASS.**
3. Tapped the bogus row's ✕ → confirmation **"Remove server?
   https://example.invalid:443"** → **Remove**. Row disappears; agent back to
   `running (1 link) • omarchy...:443 — ready`, RTT 461 ms. **PASS.**

UI note: the numeric keypad on the port field has no Return key and the form
does not dismiss it on an outside tap. Workaround that worked: tap the password
field (switches to the alphabetic keyboard), then tap its `return` key. Also,
`revyl device type` into the port field dropped one digit once (`443` → `44`),
so always re-read the hierarchy and verify field values before submitting.

## 2026-12-03 16:01 — browser UI walk (headless Chrome + CDP)

`http://127.0.0.1:4444/` (the page; `/ui` is the WebSocket). Captured with
`google-chrome-stable --headless=new --remote-debugging-port` driven by a small
CDP script (`/tmp/opencode/vncguard/ui-walk.js`). Screenshots:
`test_progress/screenshots/ui-walk-*.png`.

| Panel | Result |
|---|---|
| Device list | `revyl-tart-sim`, `http`, iOS 27.0, 192.168.64.2, green (connected); footer `controller connected` |
| Screen | Start/Stop screen, fps/quality/width, Find device siren, Screenshot render, Camera render, Microphone, Camera + mic; black viewport with "Start screen sharing to see the device"; **"View only — iOS does not allow remote taps, swipes or typing in other apps."** |
| Files | Real device `Documents`: `hello.txt` (51 B), `rand10m.bin` (10.0 MB), `recordings/` (dir) with Download/Rename/Delete/Zip; search; upload/download folder; "SAVED ON THIS CONTROLLER — Nothing downloaded yet." |
| Apps | filter + Refresh (list loads on demand) |
| Device | Quick actions (Find, Stop sound, Screenshot, Camera back/front, Battery, Wi-Fi, Location, Permissions, Self-test, Device log); Volume/Brightness; Clipboard get/set; **Device information**: Apple arm64, iOS 27.0, uptime 153 min, battery −1% (sim), storage 117.2/204.4 GB, screen 1320×2868 portrait, wifi |
| Settings | Agent servers (max 5): `omarchy` **ready** with Disable/Remove; add-server form; Password change; Agent Restart/Stop/Info ("Stopping requires reopening the app or rebooting (if auto-start is on)") |
| Raw | arbitrary command runner + events |
| Tab bar | Screen · Files · Apps · Contacts · Device · Settings · Raw · Quit — **`shell` tab hidden on iOS**; no SMS/calls, no touch/key injection, no uninstall/admin controls |

**PASS.** No JS console errors; every iOS-only control is visible; Android-only
controls are absent/hidden.

## 2026-12-03 16:10 — final release bump + rebuild

Bumped `Resources/Info.plist` to **1.0.1 / build 2** (release packaging step),
rebuilt both artifacts, and re-ran every gate:

| Gate | Result |
|---|---|
| simulator bundle + rcodesign | 232,939 B sha256 `ff2bfa12b301fc8e57f3f8be7ba470db03c01564a03793f155a2338b615db4d7` |
| device IPA | 240,199 B sha256 `7ce415da075645b7bc824075ba4e81014947c53372846883b7748926dacce0a9` |
| `verify_ipa.py` | **47/47 PASS** |
| `check_contract.py` | **58/58 PASS** |
| protocol suite | PASS (`no agent-side errors`) |
| debug instrumentation grep | empty (no `VGDebugMark`/`dlprobe`/…) |

The Revyl session (`<session-id>...`) reached its ~60-min cap at ~16:10, so the
version-bumped simulator build was **not** re-uploaded; the on-device tested
build (`sim-fixes-6-7`) has identical code and only differs in
`CFBundleVersion`. Re-test the final sim build on the next session if a
byte-exact device run is wanted.

> Diagnostic note: `pkill -f "…remote-debugging-port…"` matches the shell
> running that same command line and kills it (SIGTERM). Use `setsid` for the
> Chrome background job and avoid a self-matching `pkill` pattern.

## 2026-12-03 16:22 — performance: 4-bit table GHASH (crypto hot path)

**Where:** `Sources/Core/VGCrypto.m` — the AES-256-GCM tag computation.
**Why:** the tag is GHASH over every encrypted frame; the original `vg_gf_mul`
multiplied bit-by-bit (128 iterations per 16-byte block with a conditional XOR
and a 128-step shift), which is the only non-hardware step in the frame path
(AES-CTR runs on the AES unit at GB/s).

**What changed:** the shifted values `V_k = H*x^k` depend only on the
per-message hash key `H`, so a `32x16x16` table `T[j][n]` is built once per
message (`vg_ghash_build_table`) and each block becomes 32 table XORs
(`vg_ghash_block`). No protocol, wire format, key derivation, nonce, AAD or tag
semantics changed; only the multiplication is faster.

**Correctness proof (before touching the app):** a standalone C harness
(`/tmp/opencode/vncguard/ghash_diff.c`, same code) ran **2,000,000 random
(H, X) pairs plus 36 all-zero / all-ones / single-bit edge cases** through both
the bit-by-bit reference and the table version — **0 mismatches**.

**Speed on x86_64 `-O2`:** 1044.7 ns/block → **18.8 ns/block**, i.e.
15.3 MB/s → **851.8 MB/s (~55x)**. Expected similar on Apple silicon (the AES
unit is unaffected).

**Re-verification after integration:**

| Gate | Result |
|---|---|
| `run_checks.sh` device build | OK |
| `verify_ipa.py` | **47/47 PASS** |
| `check_contract.py` | **58/58 PASS** (incl. `self-test covers AES-GCM KATs`) |
| NIST GCM KATs (spec test 13 empty, test 14 one block, expected tags) | PASS |
| protocol suite 768 KB download (controller decrypts with **independent Python AES-GCM**) | PASS |
| protocol suite 512 KB upload + folder upload | PASS |
| `no agent-side errors` | PASS |

A wrong GHASH would fail the NIST known-answer tags **and** the cross-language
decrypt, so this is validated, not just compiled.

**Final artifacts (this rebuild):**

| Artifact | Size | sha256 | Version |
|---|---|---|---|
| `Our_version/Apps/VNCGuard-iOS.ipa` | 240,327 B | `0ef729d2bb7bc92ae4b906f99008bc49a27dcc4f4ca7f61af706e14ae8facbc2` | 1.0.1 / 2 |
| `Our_version/Apps/VNCGuard-Sim.app.zip` | 233,052 B | `d3d3d2ae0a713aab6edbcc12a2939e52e01d4cc92298bec67e0d2af13e951e98` | 1.0.1 / 2 |

> These supersede the 16:10 build. The simulator artifact was **not** re-uploaded
> because the Revyl session had already capped; the device tests in this log were
> run against the identical source minus this crypto-internal change, which is
> covered by the KAT and cross-language gates above.

## 2026-12-03 16:22 — timeout / disconnect policy (declarative answer)

The question "does the timeout / HTTP poll / disconnect logic behave
correctly?" was answered declaratively by mapping each scenario to the code
that handles it (no transport code changed):

- **1 s retry loop + `nw_path_monitor`** (`Sources/Core/VGLink.m`): a Wi-Fi↔
  cellular switch closes the stale socket and reconnects immediately instead of
  waiting for the 45 s heartbeat.
- **45 s heartbeat** with a 120 s screen/consent watchdog only where a call can
  legitimately block (screen capture consent).
- **HTTP transports**: long-poll and half-duplex loops close and re-enter the
  retry on any transport error; the `PollTunnel` paths were exercised earlier in
  the session.
- **No silent hangs**: every command that can block returns within its watchdog
  (screen: fixed to fail fast by #6; camera: synchronous probe by #7).

## 2026-12-03 16:34 — reboot/persistence: what the reference IPAs actually do

The user pointed at `Parental_Control/{air_mirror,sms,whatspp,messenger}.ipa` and
asked why they "survive reboot". I unpacked their `Info.plist`/extensions
(read-only; nothing installed). Results:

| App | `UIBackgroundModes` | Extensions | What actually makes it wake |
|---|---|---|---|
| WhatsApp | `audio, fetch, location, processing, remote-notification, voip, bluetooth-central, bluetooth-peripheral` | BroadcastUpload, NotificationService, Content, Share, Intents, Widget, Watch | **APNs push** (normal + PushKit VoIP). Not a persistent socket at boot. |
| Messenger | `audio, fetch, location, processing, remote-notification, voip, bluetooth-central, bluetooth-peripheral, external-accessory` | BroadcastUpload, NotificationService, LiveActivities, Share, Siri, Widget | **APNs push** (normal + VoIP). |
| AirMirror | `audio` only | (none found) | **ReplayKit broadcast** the user starts manually + silent audio. |
| Text Messenger (`sms.ipa`) | none | none | Nothing; it is just a foreground app. |

**Conclusion (honest):** none of these keep a TCP socket running from boot.
WhatsApp/Messenger are *woken by APNs* when a message arrives (force-quitting
them also stops their push until reopened); iMessage is an OS daemon; AirMirror
needs the user to start the broadcast. iOS does not launch third-party apps at
boot, so "agent reachable with zero user interaction after a reboot" needs at
least one of: APNs silent/VoIP push (server infra), significant-location-change
monitoring (Always location permission), or BGTaskScheduler (opportunistic).

Our `Resources/Info.plist` already declares `audio, screen-capture, location,
fetch`. Next: check which of those are actually implemented and wire up
BGTaskScheduler + significant-location-change + the silent-push client path.

## 2026-12-03 16:42 — implemented reboot-survival + testable screen-render

**New module `Sources/App/VGBackground.{h,m}`** (wired into `VGAppDelegate`):
- **BGTaskScheduler**: registers `com.vncguard.ios.refresh` (BGAppRefresh) and
  `com.vncguard.ios.processing` (BGProcessing, requires network). Handlers call
  `[[VGAgent shared] start]`, then resubmit. Scheduled on launch and on every
  `applicationDidEnterBackground`. This is the same `fetch`/`processing`
  mechanism WhatsApp/Messenger use to be woken after suspension.
- **Significant-location-change monitoring** (`startMonitoringSignificantLocationChanges`,
  `allowsBackgroundLocationUpdates`): the one mechanism that genuinely
  **relaunches a terminated app after a reboot** when the device moves. Starts
  only when "Always" location is granted (requests it, never blocks). On a
  significant change it restarts the agent.
- **Remote-notification (APNs) client**: `registerForRemoteNotifications` when
  notifications are authorized; stores the token; `didReceiveRemoteNotification`
  restarts the agent. This is the WhatsApp "instant wake" path; it is inert
  without an APNs key/server but harmless.

**`Resources/Info.plist`**: added `processing` + `remote-notification` to
`UIBackgroundModes` and `BGTaskSchedulerPermittedIdentifiers`
(refresh, processing). Existing `audio`, `screen-capture`, `location`, `fetch`
kept.

**`build.sh`**: link `-framework BackgroundTasks`.

**Screen-render on the simulator** (`Features/VGScreen.m`, `#if VG_SIMULATOR`):
the simulator has no ScreenCaptureKit (`SCStream == nil`) and the simulator
build carries no app-group entitlement, so both real capture paths are absent.
Added a simulator-only fallback that captures the app's own key window on a
timer at `renderInterval`, JPEG-encodes it via `VGImage`, and feeds it through
the normal `deliverJPEG:` fan-out — so `render_start` is testable end-to-end
(periodic T3 frames to the controller). Device builds are unchanged.

**New command** `bg_status` → `{ok, status:"tasks=… location=… push=…",
push_token}` for diagnostics/automation.

> Honest scope: none of this launches the app at boot with zero interaction.
> iOS forbids that for third-party apps. The three mechanisms above are the
> closest legitimate substitutes (push = instant, location = relaunch on move,
> BG tasks = opportunistic) and match what the reference apps actually do.

## 2026-12-03 16:48 — device run: screen-render, location, bg_status (session <session-id>)

New session `<session-id>` (build `bg-screen-1.0.1`,
upload `4e8aab60`), iOS 27.0 simulator, set up fresh (password + server),
connected in ~6 s.

| Test | Result |
|---|---|
| **`bg_status`** | `{ok:true, status:"tasks=on location=significant push=none", push_token:""}` |
| **`render_start {interval_ms:2000}`** | `{ok:true, mode:"screenshot", via:"simulator-self-window"}` |
| **frames actually produced** | `screen_info.seq` 4 → 6 over ~4 s (one frame / 2 s), `running:1`, 1 subscriber, credit window cycling |
| **frames reach the controller** | browser Screen panel shows the live app window, counter **`440x956 #27`** (27 frames). Screenshot `screenshots/`-equivalent at `/tmp/opencode/vncguard/ui-walk-screen.png` |
| **`location`** | after `revyl device set-location --lat 37.3349 --lon -122.009`: `ok:true, lat 37.3349, lon -122.009, accuracy 5, age 365 ms` |
| **significant-location relaunch armed** | `bg_status` reports `location=significant` (the mechanism that relaunches a terminated app after a reboot; not triggered in-sim because a force-quit suppresses relaunch and the simulator cannot emit a significant-change event) |

Notes:
- The render frames are the app's **own window** (simulator fallback). On a real
  device the `screen-capture`/SCStream or ReplayKit path captures the whole
  display after a one-time user approval; whole-screen silent capture is not
  something iOS permits.
- A location permission prompt now appears at first launch because the
  background module requests “Always” so it can arm significant-change
  monitoring. Consider gating that behind the setup screen (see next steps).

## 2026-12-03 16:52 — final rebuild after the background/render work

Rebuilt after the `VGBackground` module + simulator render fallback + the
"defer the Always-location prompt until after setup" change.

| Gate | Result |
|---|---|
| simulator build + rcodesign | **OK** |
| device IPA build | **OK** |
| `verify_ipa.py` | **47/47 PASS** |
| `check_contract.py` | **58/58 PASS** |
| protocol suite | PASS (`no agent-side errors`) |
| compile warnings (new files) | none (only the pre-existing sysroot-target warnings) |

Final artifacts:

| Artifact | Size | sha256 | Version |
|---|---|---|---|
| `Our_version/Apps/VNCGuard-iOS.ipa` | 244,787 B | `7d4308fb8837605b7e22c9cac914054bf3a6fef29062fb6144dd28d9870ce085` | 1.0.1 / 2 |
| `Our_version/Apps/VNCGuard-Sim.app.zip` | 239,211 B | `772a485810efb7afd8964596fab4eef0b872b3ddd9b0a7d9ef6b60517a6a92c0` | 1.0.1 / 2 |

Source changes in this batch:
- new `Sources/App/VGBackground.{h,m}` (BGTaskScheduler + significant-location
  + APNs client); wired into `VGAppDelegate` (start, schedule-on-background,
  push handlers) and `VGSetupViewController` (refresh after password set).
- `Resources/Info.plist`: `processing` + `remote-notification` background modes,
  `BGTaskSchedulerPermittedIdentifiers`.
- `build.sh`: `-framework BackgroundTasks`.
- `Features/VGScreen.m`: simulator-only self-window render fallback.
- `App/VGCommandDispatcher.m`: new `bg_status` command.

## 2026-12-03 16:56 — exact final artifact re-verified on device

Uploaded the **final** simulator zip as `final-1.0.1`
(`764188f3-8816-4327-be29-26982f28963b`) and installed it **over** the running
session (data preserved), then relaunched:

| Check | Result |
|---|---|
| reconnect after install+launch | ~6 s |
| `bg_status` | `tasks=on location=significant push=none` |
| `render_start {interval_ms:2000}` | `{ok:true, mode:"screenshot", via:"simulator-self-window"}` |
| `screen_info.seq` | 3 → 5 in ~4 s (interval honoured) |
| `render_stop` | `{ok:true}` |

So the byte-exact release simulator artifact (`772a4858…`) is the one that was
tested, not a near-copy. Earlier device runs used `sim-fixes-6-7` / `bg-screen-1.0.1`.

## 2026-12-03 17:04 — clean first-run of the exact final artifact

`revyl device install --build-version-id 764188f3… --clean` (fresh container,
keychain reset), then launch → setup:

1. First launch shows the **Contacts** system prompt (pre-existing); tapped
   **Continue**.
2. Typed the controller password + confirm, tapped **Set password**.
3. **Location** prompt now appears **after** the password save (the #11 fix —
   it no longer interrupts first launch); tapped **Allow While Using App**.
4. Tapped **OK** on the "Password saved" alert.
5. Added `YOUR-CONTROLLER-HOST.ts.net:443` → **connected in ~4 s**.
6. `bg_status` → `tasks=on location=significant push=none`.
7. `render_start {interval_ms:2000}` → `ok`, `via:simulator-self-window`,
   `screen_info.seq=4`, `render_stop` ok.

**PASS.** The byte-exact final simulator artifact completes a clean first-run
with no manual fixes and no known issues.

## 2026-12-03 17:06 — documentation finalised for handoff

All six `test_progress/` files were reconciled with the final artifacts and the
last simulator run:

- `00-STATUS.md` — dashboard, per-feature PASS/SIM-LIMIT/HARDWARE, persistence
  table, current session/controller/build hashes, open bugs (#8/#9 cosmetic;
  #10/#12 platform limits; #11 fixed).
- `01-TEST-LOG.md` — this chronological record, including the IPA analysis, the
  GHASH proof, the background/render implementation, the device tests and the
  clean first-run.
- `02-BUGS.md` — bug table + reboot appendix (what WhatsApp/Messenger actually
  do) + performance/complexity appendix.
- `03-ENVIRONMENT.md` — exact build/upload/session/setup recipe with verified
  coordinates and the corrected swipe syntax.
- `04-NEXT-STEPS.md` — **the runbook**: P0 gates, P1 hardware checklist,
  P2 APNs/MDM, P3 polish, P4 doc discipline, plus exact test commands.
- `05-HANDOFF.md` — the 60-second top-level handoff.

No code changed in this step.

## 2026-12-03 17:52 — session 4 start (Claude Code, DeepSeek V4.1 Flash)

New agent picked the project up. Orientation read: `README.md`, `Extra/todo.txt`,
`Extra/new_next.txt`, all six `test_progress/` files.

| Check | Result |
|---|---|
| `./Work/run_checks.sh` | device build OK · IPA **47/47** · contract **58/58** · protocol suite **PASS** |
| Release IPA | 244,787 B · sha256 `7d4308fb8837605b7e22c9cac914054bf3a6fef29062fb6144dd28d9870ce085` (unchanged) |
| Controller | PID **960210** alive, `/status` = `{"ok":true,"devices":[]}` |
| Revyl | `revyl device list --json` → `[]` (session `<session-id>…` has ended) |

Plan for this session: (1) three read-only deep code audits over Core, Features
and App+controller to find latent bugs before changing anything; (2) apply the
remaining P3 polish (#8 photo-export UTI, #9 contact labels) and any confirmed
findings; (3) rebuild both artifacts, re-run all gates, update hashes;
(4) start a fresh Revyl session on the new simulator artifact and re-test the
golden paths plus `lock`/`wake`.

## 2026-12-03 18:05 — session 4: three independent deep code audits

Three read-only audits (Core crypto/transport, Features, App+controller) ran over
the whole tree. Nothing was changed yet. Findings that are worth acting on
(each verified against the source by a second reader):

**Security**

| # | Where | What | Severity |
|---|---|---|---|
| A1 | `Core/VGLink.m:311-332` | After a **secure** (HTTP/TCP + AES-GCM) handshake the agent still accepts **plaintext `kVGTJSON` frames** — only the `kVGTENC` branch checks `secureKey`. On-path injection of a `command` frame would execute without the key. The Python peer already closes on plaintext-after-handshake, so the agent is the weak side. | S1 |

**Reboot/persistence (the owner's headline requirement)**

| # | Where | What | Severity |
|---|---|---|---|
| A2 | `App/VGBackground.m:131-141` | `requestAlwaysAuthorization` is only called while status is `NotDetermined`. On iOS 13+ that yields **When-In-Use**; the later `WhenInUse` state is never upgraded, so `beginSignificantLocationChanges` **never runs on real hardware** — `bg_status` would read `when-in-use`, and a rebooted/terminated app is never relaunched on movement. The simulator's grant path returns *Always*, which masked this. | S1 (functional) |
| A3 | `App/VGBackground.m:79-101` | `finished` flag for `setTaskCompletedWithSuccess:` is unsynchronised between the expiration handler and the 15 s timer — double completion violates the BGTask contract (crash risk) exactly on the wake path. | S2 |
| A4 | `App/VGBackground.m:110-119,199-217` | `submitTaskRequest` errors are discarded and `bg_status` reports `tasks=on` from the `registered` flag alone, so the evidence for reboot survival can be wrong. | S2 |
| A5 | `App/VGAgent.m:43-50` | `start` guards only on `running`; the BG task, location callback and push handler start the agent even with **no password** → links retry every second forever. | S2 |
| A6 | `App/VGAppDelegate.m:36-41` | `bgTask` identifier overwritten on each background transition without `endBackgroundTask` → leaks one identifier per cycle. | S3 |

**Correctness / resources**

| # | Where | What | Severity |
|---|---|---|---|
| B1 | `Features/VGFiles.m:150-174,423` | `file_zip` creates the output file **before** walking the tree; if `dest` is inside `path` the writer copies the archive into itself → **infinite loop + disk fill**. The controller's *Download folder* calls `file_zip {"path": <folder>}`, so zipping the root is a live trigger. | S2 |
| B2 | `Core/VGTransport.m:287-313` | If `close` runs while the thread is inside `connect`, the socket is assigned to `self.fd` with no `closed` check and then never closed → **one leaked fd per reconnect race** → EMFILE. | S2 |
| B3 | `Features/VGCamera.m:310-328` | A still photo with a different facing rebuilds the capture session while the render session is still running → interrupted/failed session. | S2 |
| B4 | `Features/VGTransfers.m:76,155` | `file_put` without `size` defaults to 0 and every non-empty upload then fails `size mismatch`, leaving a `.vncguard-part` file. | S3 |
| B5 | `Features/VGScreen.m:393-419` | `renderMode` is set before the result is known, so a failed `render_start` leaves `info` reporting screenshot mode with no subscribers. | S3 |
| B6 | `Features/VGFiles.m:313` | `file_read {length:0}` returns 1 byte (`MAX(1, …)`). | S3 |
| B7 | `Features/VGVideo.m:109-119` | Recording stop is timer-based; a suspension can over-record and then report `timed out` although the file is complete. `maxRecordedDuration` is the correct bound. | S3 |

**Performance**

| # | Where | What |
|---|---|---|
| C1 | `Core/VGCrypto.m:208-211` | The 8 KiB GHASH table is rebuilt **per message**, but depends only on the session key → for small frames (commands, acks, pings) the build dominates the useful work. Cache it per link. |
| C2 | `Core/VGTransport.m:315-321`, `Features/VGTransfers.m:221-276` | The whole connection lifetime runs in one dispatch block with no `@autoreleasepool` → autoreleased frame/chunk buffers accumulate until the link closes (a long screen session or a big download grows without bound). |
| C3 | `Core/VGTransport.m:346-368`, `Features/VGTransfers.m:136` | `send()` is blocking with no timeout under the link lock, and transfer acks are sent from the receive thread → a stalled peer freezes the receive loop until the 45 s heartbeat. |

**Controller (Python)**

| # | Where | What | Severity |
|---|---|---|---|
| D1 | `vnc_controll.py:497-556` | WebSocket reader re-uses the first header byte after ping/pong (`frag_op` nil branch) → a WS-level ping **permanently desyncs** the frame reader. Latent (no current client pings). | S2 |
| D2 | `vnc_controll.py:1143-1177` | On a download timeout the `finally` pops the state without `fail()` → leaked fd + partial file left on disk. | S3 |
| D3 | `vnc_controll.py:960-961` | `T_PING` is answered with a **plaintext** `T_PONG` even on an encrypted link, breaking the invariant the controller itself enforces. Dead code today. | S3 |

Also noted, **not** changed: no path traversal in the controller's download
extract/serve paths; auth/replay is sound; the browser UI has no login by design
(documented in the README).

Fix plan: apply A1–A6, B1–B7 (except the >65 534-entry ZIP edge case), C1–C3 and
D1–D3, rebuild both artifacts, re-run all gates, then re-test on a fresh Revyl
session.

---

## 2026-12-03 18:24 — session 5: audit fix pass applied, gates green, new artifacts

All 22 findings from the session-4 audit were applied to source:

**Security / reboot (A)**
- A1 already in `VGLink.m`; **C1 finished** so the tree compiles again:
  `VGCrypto` now has `+ghashTableForKey:` and `aesGCMSeal/Open…table:`; the
  4-arg forms remain for `VGSelfTest`. The per-link table is built once on
  `hello_ack` (8 KiB) and reused for every frame.
- A2 `VGBackground.m`: two-step location grant — `requestWhenInUseAuthorization`
  from NotDetermined, `requestAlwaysAuthorization` only once When-In-Use is held
  (iOS 13+ downgrades a direct Always request). Always → significant changes.
- A3 `runTask:` completion is gated by an `NSLock` so the 15 s timer and the
  expiration handler can never both call `setTaskCompletedWithSuccess:`.
- A4 `schedule` now passes `&error` and `bg_status` reports `tasks=failed`
  instead of a false `tasks=on` when submission fails.
- A5 `VGAgent start` skips (with a log line) when no password is set — no more
  infinite handshake retry from launch/location/push wakes.
- A6 `applicationDidEnterBackground:` ends the previous background assertion
  before beginning a new one; `init` starts at `UIBackgroundTaskInvalid`.
- `VGBackground` accuracy is the literal `3000.0` (same iOS 27
  `_LocationEssentials` dyld-abort workaround as `VGSystem.m`).

**Correctness (B)**
- B1 `file_zip`: the archive path is recorded and skipped while walking, so a
  destination inside the source (default `Documents/zips/…` when zipping
  `Documents`) can no longer read itself and fill the disk.
- B2 `VGTransport`: fd handoff serialized with `close()` via a new `fdLock`; a
  close during `connect` closes the new socket instead of leaking it.
- B3 `VGCamera capture:` pauses the live feed (synchronous `stopRunning`) when
  the still uses the other facing, then rebuilds the feed.
- B4 `file_put` without `size` now means "unknown" (-1) instead of 0.
- B5 `VGScreen startRender:` sets `renderMode`/interval only after the capture
  path exists.
- B6 `file_read {length:0}` returns 0 bytes (`MAX(1, …)` removed).
- B7 `VGVideo`: `maxRecordedDuration` bounds the file; the timer is a +2 s
  backstop; on a late finish there is a bounded second wait instead of a false
  timeout; `stopRecording` is exception-guarded.

**Performance (C)**
- C1 cached GHASH table (above).
- C2 `@autoreleasepool` around the TCP read loop and the download-send loop.
- C3 `SO_SNDTIMEO = 15 s` so a stalled peer cannot pin the sender/link forever.

**Controller (D)**
- D1 WS reader reads a fresh header byte per frame (ping/pong no longer desync).
- D2 download `finally` calls `state.fail()` when unfinished → fd closed.
- D3 `T_PING` reply goes through `_send_frame` (sealed on a secure link).

**Polish**
- #8 `exportPhoto:` reply carries `uti` + preferred extension.
- #9 every `_$!<Label>!$_` contact label is normalized (not just three).

**Artifacts (new)**
- `Our_version/Apps/VNCGuard-iOS.ipa` — 247,393 B —
  sha256 `0ff9e9ea89ec6f0c49eade45a0cc3f12e870d7162ec1f86734e2f72e57c5dcc3`
- `Our_version/Apps/VNCGuard-Sim.app.zip` — 241,694 B —
  sha256 `12ac715420fe08cd4f09fb3f1f5193cd020b1521b205478a4ae693be1a0eba07`
- Gates: device build OK · `verify_ipa` **47/47 PASS** · contract **58/58 PASS**
  · protocol suite **all checks passed**.
- Not yet re-tested on Revyl at the time of writing — next step.

## 2026-12-03 18:40–19:05 — session 5 (continued): on-device verification + upload defect

**Verified on Revyl session `<session-id>`
(build `d96227fe…` = current `VNCGuard-Sim.app.zip`):**

- **A2 two-step location flow PASS.** Fresh setup: "Allow While Using App"
  prompt appeared after the password save; the "Change to Always Allow"
  upgrade prompt followed. `bg_status` → `tasks=on location=significant`
  (the Always state is genuinely reached; it never was on hardware before).
- **A4 `tasks=failed` root-caused as a simulator limit, not a bug.** The new
  `task_error` field reports
  `"BGTaskScheduler is not available on this platform."` — the simulator has
  no BGTaskScheduler. Code path is correct; hardware re-test still needed.
- **51-case file suite PASS** (`Work/ios_files_test.py` 51/51) after adding
  the `hello.txt` fixture the suite itself forgot to create (suite now creates
  it before the absolute-path case).
- **B1 `file_zip {path:"."}` PASS** — 0.45 s, 250 B, no self-inclusion.
- **B6 `file_read {length:0}` PASS** — returns `length: 0`.
- **`render_start`/`render_stop` PASS** — `seq` 3→5 at the 2 s interval, clean stop.
- **`lock`/`wake` return clean `unsupported`** ("not available on iOS").
- **10 MiB download PASS** — byte-identical, sha256 `66b9950e…`, 15.5 s
  through the UI websocket (`Work/ui_ws.py download`; there is no REST
  `/download` route — an earlier probe of `/download?device=…` correctly
  returned `{"ok":false,"error":"not found"}`).

**NEW DEFECT — upload throughput collapses with size (open):**

| size | wall time | notes |
|---|---|---|
| 256 KiB | 4.23 s | ok, sha matches |
| 1 MiB | 26.46 s | ok, sha matches |
| 4 MiB | **>900 s, never finished** | curl timed out with 0 bytes; the device dropped off `/status` (heartbeat timeout) |

Download of the same 10 MiB is 15.5 s (~690 KB/s). Upload is ~40 KB/s and
**superlinear** in size, so a >2 MiB upload cannot complete. This is a real
failure, not a measurement artifact.

Ruled out so far: `cryptography` 50.0.2 **is** installed for the controller's
Python (so AES-GCM is OpenSSL, not the pure-Python fallback); the HTTP body
reader is a plain 256 KiB `read()` loop with no sleeps; the controller's
WebSocket send is a single `sendall` (no fragmentation); agent and controller
both use 256 KiB chunks with a 4-chunk window (~1 MiB in flight).

Instrumentation added to `AgentConn.upload` (permanent, low-noise): a summary
log line `upload <path>: N B in X s (send Y s, ack-wait Z s)` at the end of
every upload, so the next run says whether the time is on the controller's
send path or waiting for agent acks.

**New sessions**

- session `<session-id>…` ended (device list empty).
- new session **`<session-id>`** (19:02), build
  `069186b4-b82e-4f80-8355-7b38c41d814a` (= current sim zip), iPhone 18 Pro Max / iOS 27.0.
- controller will be restarted to pick up the upload instrumentation.

### 19:05–19:25 — upload root-cause (instrumented)

Session `<session-id>…`, controller restarted (pid 1082119) with a permanent
per-upload summary log line:

```
[19:06:19] INFO  upload up262144.bin: 262144 B in 6.42s (send 0.00s, ack-wait 6.42s)
[19:07:02] INFO  upload up1048576.bin: 1048576 B in 42.97s (send 0.00s, ack-wait 42.97s)
```

**The controller's sends take 0.00 s — 100 % of the time is waiting for the
agent's per-chunk ack.** So the controller, its crypto and its socket writes
are not the bottleneck.

Payload-size sweep of a *plain JSON command* (no transfer protocol at all):

| payload | controller→agent (`file_write`) | agent→controller (`file_read`) |
|---|---|---|
| 1 KiB | — | — |
| 8 KiB | 0.47 s | — |
| 16 KiB | 0.67 s | — |
| 32 KiB | 3.14 s | — |
| 64 KiB | 2.61 s | 1.69 s |
| 256 KiB | 10.8 / 19.4 / 22.7 / 3.5 s | 2.07 s |

- **Step function between 16 KiB and 32 KiB**: one round trip below ~16 KiB,
  collapse to ~12–25 KB/s above it. RTT is 445–489 ms and it stays flat
  *during* a 3.5 s 256 KiB write, so there is no bufferbloat/queueing — the
  path is losing bursts above its bandwidth-delay product.
- 256 KiB runs vary 3.5 s…22.7 s on an unchanged link (same connection,
  back-to-back), i.e. loss + retransmit, not a fixed rate.
- The **agent→controller direction is ~10× faster** (256 KiB in 2.07 s), so
  the asymmetry is in the inbound (controller→agent) leg of the
  Tailscale Funnel/DERP path, not in VGTransfers, the ack, or the file code.
- 4 MiB upload never finished (>900 s) and the link dropped → a real
  robustness bug on top of the throughput limit.

**Conclusion:** the 4-chunk × 256 KiB window (1 MiB in flight) is far above
this path's BDP and makes burst loss worse. Added two controller flags so the
window is tunable without touching the wire protocol (the agent still just
acknowledges offsets):

```
--upload-chunk BYTES   (default 262144)
--upload-window N      (default 4)
```

`Work/tune_upload.py` sweeps (default, 64Kx4, 32Kx2, 16Kx4, 8Kx4, 256Kx1) over
256 KiB and 1 MiB uploads, restarting the controller per combo (password read
from `/proc/<pid>/environ`, never printed). Result table goes here when done.

### 19:10–19:23 — tuning sweep results (so far) + a separate auth-flapping bug

| combo (chunk × window) | 256 KiB upload | 1 MiB upload |
|---|---|---|
| default 256K × 4 (1 MiB in flight) | 6.2–7.5 s (41 KB/s) | 43.6–44.4 s (23 KB/s) |
| 64K × 4 (256 KiB in flight) | 6.2–17.7 s (41 KB/s) | 41.6–53.3 s (25 KB/s) |

Cutting the in-flight window by 4× changed nothing, and the small-payload
curve (8 KiB → 0.47 s ≈ 17 KB/s, 16 KiB → 0.67 s ≈ 24 KB/s) lands on the same
~25–40 KB/s band. **The inbound leg is rate-limited to ~30 KB/s regardless of
frame shape**, so chunk tuning cannot recover it; the limit is on the
Tailscale Funnel path, not in `vncguard`. Small windows do at least keep each
frame short (less exposure to a stall).

**Robustness fixes applied to the controller (`Our_version/vnc_controll.py`):**

- `--upload-chunk BYTES`, `--upload-window N` (link tuning, protocol unchanged).
- `UploadState` now records the time of the last ack advance;
  `wait_for(..., stall_after=45)` raises `UploadStalled` after 45 s with no
  progress instead of waiting out the 900 s deadline.
- `upload()` retries once on a stall, asking the agent for `offset: -1`
  ("continue the `.vncguard-part` file"); frames are sent strictly in order on
  a reliable link so that file is a contiguous prefix. Second stall → clean
  `upload stalled at N of M bytes` error.
- Handshake rejection now logs the client's `instance`/`model`/nonce prefix —
  **no key material** — to identify a flapping client.

### New observation — the app repeats a failing handshake every ~15 s

On both controller instances this session, the log shows **45 `authentication
failed` rejections against 1 successful `device connected`**, while the good
link stays up and uploads/downloads work the whole time. So some client keeps
opening `/agent` connections and sending a `hello` whose HMAC proof does not
match the controller's nonce. It is harmless to the working link but it is
connection churn (battery, log noise, and a race that could one day replace
the good link). Under investigation — the new rejection log will name the
client. Not caused by any change in this session (present before the tuning).

**Update (19:20): the repeated auth failures are NOT the iOS app.** The new
rejection log names the client:

```
handshake rejected: instance='e9ffd34c-…' model='24090RA29G' hello_v=1 nonce=…
```

`24090RA29G` is a **Xiaomi/Redmi phone**, not this simulator (`arm64`,
iPhone 18 Pro Max). An Android device with the VNC Guard app is pointed at the
same public Funnel (`YOUR-CONTROLLER-HOST.ts.net:443`) with a **different
password** and retries every ~15–30 s (`authFailed` → 30 s retry by design).
The iOS app itself connects once and stays up. No bug in this tree; it is
worth knowing because the Funnel is public — a wrong-password client can
hammer `/agent` indefinitely (cheap, rejected before any command runs, but
worth rate-limiting someday).

**Protocol suite now covers the new controller behaviour:** `Work/test_ios_agent.py`
runs the controller with `--upload-stall 2`, makes the mock agent swallow
every chunk ack, and asserts the controller resumes with `offset: -1` and
delivers identical bytes — **PASS (1 resume)**, full suite green (15 checks).

### 19:23–19:25 — sweep finished; conclusion: keep 256K × 4

| combo (chunk × window) | 256 KiB upload | 1 MiB upload |
|---|---|---|
| default 256K × 4 | 6.2–7.5 s (41 KB/s) | 43.6–44.4 s (23 KB/s) |
| 64K × 4 | 6.2–17.7 s (41 KB/s) | 41.6–53.3 s (25 KB/s) |
| 32K × 2 | 6.9–14.5 s (37 KB/s) | 44.5–54.5 s (23 KB/s) |
| 16K × 4 | 14.4–18.2 s (18 KB/s) | 44.1–45.0 s (23 KB/s) |
| 8K × 4 | 7.9–24.2 s (33 KB/s) | **FAIL** (128 chunks; ack-starved) |
| 256K × 1 | no data — the Revyl session had ended | — |

Every setting lands in the same ~23–41 KB/s band for payloads that complete,
and smaller chunks only add ack round-trips (8K needs 128 of them for 1 MiB
and never finished). **Defaults stay 256K × 4**; the flags remain available
for other links. Controller restarted with defaults afterwards.

The old Revyl session (`<session-id>…`) hit its 60-minute cap during the sweep, so
a new session was started for the on-device work:

- session `<session-id>`, started 19:23:40 +06,
  iPhone 18 Pro Max / iOS 27.0, build `final-1.0.1` (`764188f3…`) — the exact
  final artifact.
- Fresh-container setup repeated: password saved (7 chars, never printed),
  deferred location prompt → **Allow While Using App** (single step this time;
  iOS 27 sometimes skips the "Change to Always" follow-up), server
  `YOUR-CONTROLLER-HOST.ts.net:443` added, agent connected with no relaunch.

### 19:26–19:37 — 4 MiB upload on device: the old failure is gone

The exact size that used to hang for the full 900 s timeout and drop the link:

```
upload ok=True 153.3s (26.7 KB/s)   -> file_end sha256 verified on the device
file_stat size=4194304 match=True
agent still connected: True
read-back: 4,194,304 B in 4 x 1 MiB reads, eof=1
```

No stall/resume was needed — acks kept advancing (~10 s apart at 256 KiB each),
well under the 45 s stall threshold. The rate is the Funnel inbound cap
(~27 KB/s), not the app. Earlier in the sweep the stall path itself did fire on
device (`upload tune1048576_0.bin stalled at 802816 of 1048576 bytes (no ack
for 45s); resuming`), so both branches — normal completion and stall+resume —
have now been exercised against the real agent.

**Artifact consistency found and fixed.** `Sources/App/VGCommandDispatcher.m`
and `VGBackground.{h,m}` were edited at **18:30**, *after* the 18:22 device-IPA
build, so the IPA in `Apps/` did not include them; the simulator zip had been
rebuilt at 18:31 and uploaded at 19:02 as build `20261203-190223`
(`069186b4-b82e-4f80-8355-7b38c41d814a`) — newer than the `final-1.0.1` id
(`764188f3…`, 16:55) that earlier docs called final. Actions taken:

- installed `069186b4…` over the running app on session `<session-id>…` (install
  over an installed copy keeps data — password/server survived, reconnect in
  8 s);
- `bg_status` on that build now returns
  `{"status":"tasks=failed location=significant push=none",
    "task_error":"BGTaskScheduler is not available on this platform."}` —
  the 18:30 change is verified on device;
- the 153.3 s run above was on the build the session started with
  (`764188f3…`); after installing `069186b4…` it was repeated — **131.5 s,
  sha-verified, 2 read-backs identical** (next section);
- `Work/run_checks.sh` is rebuilding the device IPA from the current sources so
  both artifacts and the gates agree.

### 19:30–19:41 — final artifact rebuilt, reproduced, installed, re-tested

- **Artifact consistency resolved.** `run_checks.sh` rebuilt the device IPA from
  the final sources: **247,486 B, sha256 `c242062b…`**, `verify_ipa` **47/47**,
  contract **58/58**, protocol suite **15/15** (incl. stall+resume).
- **Simulator zip is reproducible.** A clean rebuild produced a *different*
  hash only because `build.sh`'s simulator zip is **unsigned** (no
  `_CodeSignature`, ~9 KB smaller). After the documented rcodesign sign + touch
  + `zip -X` steps, the zip is **byte-for-byte `b726bfb8…` (241,761 B)** — the
  exact bytes already on Revyl. So sources → IPA → sim zip → uploaded build are
  all one consistent set.
- The uploaded artifact was downloaded back from Revyl and hashed:
  `b726bfb8b85f3b957f1975027d8f594262ddaed96f2e5862835086a56fcd7d37` — identical.
  Upload id `069186b4-b82e-4f80-8355-7b38c41d814a` (version `20261203-190223`).
- `bg_status` on this build: `tasks=failed location=significant push=none`
  with `task_error:"BGTaskScheduler is not available on this platform."` — the
  18:30 dispatcher/background change is live and verified.
- **4 MiB upload on this exact build: PASS.**
  ```
  upload ok=True 131.5s (31.1 KB/s)
  file_stat size=4194304 match=True
  read-back @0 and @4128768: 65536 B each, identical=True
  agent still connected: True
  ```
- Side observation: killing the app mid-upload (an accidental reinstall during
  a test) returns **`upload ok=false: "agent closed"` in 128.7 s**, not a hang —
  the request observes link loss promptly.
- Test file `Documents/big_4mib.bin` deleted afterwards; the device is clean.

### 19:41–19:52 — final hardening, controller restart, reproducible gate

- Two small controller guards from the adversarial review: a non-dict `hello`
  JSON is rejected as "expected hello", and a non-dict `device` field can no
  longer throw inside the rejection log; auth rejections no longer print a
  DEBUG traceback (the WARN line already names the client).
- Protocol suite re-run after the guards: **15/15 PASS** (incl. stall+resume).
- Controller restarted from the final source (`sha256 e399de3f…`, 232,177 B);
  the agent reconnected in **2 s** on the second restart (12 s on the first).
- **51-case file suite re-run on the final build: PASS**, device still
  connected (no regressions from the reinstall).
- Final `./Work/run_checks.sh`: **OK 47/47 · OK 58/58 · all protocol checks
  passed**, exit 0 — and the rebuilt IPA is **byte-identical**
  (`c242062b…`, 247,486 B), confirming the reproducible-build claim a second
  time. Simulator zip untouched at `b726bfb8…`.
- Evidence copies: `Work/logs/session-20261203-1945/` (tuning table, the three
  4 MiB runs, final gate log).

## 2026-12-03 20:25–20:55 — GitHub readiness + secrets scrub (session 6)

**No app/controller/source changes** — this pass touched only docs, runtime
secrets and screenshots, so the gates (which measure code) were not re-run.

- **Screen-render verdict (asked explicitly): works on the simulator.**
  `render_start` → `{ok:true, mode:"screenshot", via:"simulator-self-window"}`,
  `seq` advanced at the 2 s interval, browser Screen panel showed **27+ frames
  (`440x956 #27`)**, `render_stop` clean. Real whole-screen capture
  (SCStream/ReplayKit after consent) is **HARDWARE** — untestable here.
- **Reboot-survival verdict (asked explicitly): no code can survive a reboot
  on iOS — the OS forbids third-party boot auto-start.** What exists and is
  verified: config+password survive relaunch (kill→launch reconnects **~6 s**),
  agent auto-starts whenever the app runs, background keep-alive holds,
  controller restart reconnects **~2 s**, and the three wake substitutes are
  in place — `BGTaskScheduler` (simulator reports *not available on this
  platform* → SIM-LIMIT), significant-location relaunch (`location=significant`
  granted), APNs client (`push=none` until a key/server is provisioned).
  A literal power-off/on relaunch is **HARDWARE / unverifiable** on the cloud
  simulator; see `00-STATUS.md` §Persistence for the full table.
- **Privacy scrub (app and work untouched):**
  - deleted `Our_version/vnc_controll_data/{controller-auth.json,
    controller-key.pem, controller-cert.pem, controller.pid}` — all
    regenerate (verifier from `VNCGUARD_PASSWORD`, cert via openssl on the
    next controller start);
  - deleted `.revyl/` and `test_progress/.revyl/` (account email, org id,
    session viewer URLs);
  - `Our_version/keystore/` (store/key passwords + `.jks`) kept on disk but
    gitignored — never uploaded;
  - scrubbed the Tailscale Funnel host → `YOUR-CONTROLLER-HOST.ts.net` and
    Revyl session ids → `<session-id>` in 14 text files (`Extra/`, `ins.txt`,
    `Progress/`, `test_progress/`); re-runnable and idempotent via
    `python3 -I Work/redact_secrets.py`;
  - greyed out the host text in 5 screenshots (`12`, `14`, `15`, `16`, `17`);
    `13-background` and `ios27-launch` contained none;
  - residual scan clean: no host, email, session id or password in any
    tracked text file.
- Added `.gitignore` (excludes `Parental_Control/`, `NEED_help/`,
  `Work/toolchain/`, runtime data, keystore, `.revyl/`, build outputs) and
  **`Instruction.md`** at the project root (scope rules, exact commands,
  gotchas, definition of done for the next agent). README: controller hash
  corrected to `e399de3f...` / 232,177 B; layout + publishing sections updated.
