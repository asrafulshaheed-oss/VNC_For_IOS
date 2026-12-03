# Test progress — VNC Guard for iOS

**Last updated:** 2026-12-03 20:53 (UTC+6)
**Updated by:** Claude Code agent — session 6
**Scope:** `/home/boss/Music/VNC_For_Android/VNC_For_IOS` only. The Android tree
is read-only reference.

> **Active work:** none. The upload defect is resolved as far as this path
> allows: the 4 MiB upload that used to hang 900 s and drop the link now
> finishes in **153 s** with the link intact, and a stall retries once from
> the device's `.vncguard-part` file. What remains is the **~27 KB/s inbound
> cap of the public Tailscale Funnel** (download is ~690 KB/s) — a link
> limit, not a code limit; evidence in `01-TEST-LOG.md` (19:05–20:25).

> **Start here:** this file, then **`../Instruction.md`** (rules + commands),
> then `04-NEXT-STEPS.md` (the runbook), then `05-HANDOFF.md`.

> **Asked explicitly — screen-render / reboot:** screen-render **works on the
> simulator** (self-window fallback, 27+ frames; whole-screen capture is
> HARDWARE). Reboot survival: iOS forbids boot auto-start, so the app ships
> the three allowed substitutes (BGTaskScheduler, significant-location, APNs)
> and verified relaunch paths (app relaunch ~6 s, controller restart ~2 s,
> background keep-alive); a literal power-off/on relaunch is HARDWARE-only.
> **Repository:** GitHub-ready as of 20:53 — `.gitignore` + `Instruction.md`
> added, host/session-ids/passwords scrubbed (`python3 -I Work/redact_secrets.py`),
> app and work untouched.
> **Both code fixes (#6, #7) are applied, built, and verified**; the frame-crypto
> hot path is optimized (**4-bit table GHASH, ~55x, proven bit-identical**); and
> a **background/reboot module** (BGTaskScheduler + significant-location + APNs
> client) plus a testable **screen-render** path were added and verified on the
> simulator. The project is functionally finished on the cloud simulator.
> Everything that remains is **hardware-only** (real camera, real whole-screen
> capture, battery, keychain, signed-IPA install, lock/wake) or optional
> **APNs server** work, and cannot be closed on this machine.

## Where the test stands

| Item | State |
|---|---|
| Build (device IPA, **release**) | `Our_version/Apps/VNCGuard-iOS.ipa`, **247,486 B**, sha256 `c242062bf4862ff689be317bb4bca7ac55115f37cb96e126ab0730974cd8a164`, version **1.0.1 / build 2**, rebuilt 19:32 from the final sources. Contains every session-4/5 fix (A2–A6, B1–B7, C1–C3, D1–D3, #8/#9, the 18:30 `bg_status.task_error`). |
| `Work/run_checks.sh` | **device build OK · IPA verify 47/47 PASS · contract 58/58 PASS · protocol suite PASS** |
| Build (simulator, **final artifact**) | `Our_version/Apps/VNCGuard-Sim.app.zip`, **241,761 B**, sha256 `b726bfb8b85f3b957f1975027d8f594262ddaed96f2e5862835086a56fcd7d37`, version 1.0.1/2, rcodesign-signed. **Reproducible**: a clean rebuild plus the documented sign/repack steps reproduces this hash byte-for-byte. |
| Build (simulator, **tested on device**) | upload `20261203-190223` = `069186b4-b82e-4f80-8355-7b38c41d814a` — downloaded back and confirmed **byte-identical** to the zip above (`b726bfb8…`). Earlier: `final-1.0.1` (`764188f3…`, predates the 18:30 sources), `bg-screen-1.0.1` (`4e8aab60…`), `sim-fixes-6-7` (`31e4ac0c…`). |
| Cloud device | Revyl iPhone 18 Pro Max, **iOS 27.0**. Latest session `<session-id>` started 19:23, **stopped 19:55 after the last check** (saves plan minutes); the final artifact (`069186b4…`) was installed over the previous build (app data kept), and re-tested. Earlier: `<session-id>…` (16:43–17:43, capped) and `<session-id>…`. Verify with `revyl device list --json`. |
| Controller | PID changes on every restart — find it with `pgrep -f vnc_controll.py` (960210 in sessions 1–5; the tuning sweep restarted it repeatedly). Command: `python3 Our_version/vnc_controll.py --all --unified-port 4444 --no-terminal --verbose`. Password: 7-char `VNCGUARD_PASSWORD` in `/proc/<pid>/environ` — **never print it**. |
| Public address | `https://YOUR-CONTROLLER-HOST.ts.net` (Tailscale Funnel → `127.0.0.1:4444`) |
| Repository | **GitHub-ready (20:53):** `.gitignore` + `Instruction.md` added; Funnel host / Revyl session ids / account email / passwords scrubbed from text and screenshots (`python3 -I Work/redact_secrets.py` is idempotent); `vnc_controll_data` secrets and `.revyl/` deleted (regenerate on demand); keystore gitignored, kept on disk. App + work untouched. |
| Verdict | **Final artifact installed and re-tested (4 MiB upload 131.5 s, intact); fixes #6/#7 verified; 51-case file suite PASS; 10 MiB round-trip PASS; controller restart PASS; app relaunch PASS; server toggle PASS; wrong-password reject+recover PASS; bogus second server PASS; browser UI walked PASS; screen-render 27+ frames PASS; location PASS; `bg_status` PASS; clean first-run of the final artifact PASS.** Only hardware-only + APNs-server items remain. |

## Feature status (quick)

Legend: **PASS** tested on the cloud device · **FAIL** reproducible failure ·
**SIM-LIMIT** simulator limitation, must be re-tested on hardware ·
**HARDWARE** needs a physical iPhone · **TODO** not tested yet.

| Feature | Status | Evidence / note |
|---|---|---|
| First launch / setup UI | PASS | fresh session setup completed |
| Password set (PBKDF2 verifier) | PASS | `password: set`; wrong password rejected, correct one recovers |
| Keychain storage | HARDWARE | unsigned simulator returns `-34018`; simulator-only container fallback. Device path unchanged. |
| Add HTTPS server + connect through Funnel | PASS | `https://YOUR-CONTROLLER-HOST.ts.net:443 — ready` in ≤ 6 s |
| Server toggle on/off | **PASS** | off drops the link; on reconnects (~12 s) |
| Bogus second server | **PASS** | `example.invalid:443` → `retry_wait`; good link stays up; removal confirmed |
| `info` | PASS | model arm64, iOS 27.0, caps/limits, storage 204.4 GB |
| `battery` | SIM-LIMIT | `level: -1`, `status: 0` (no battery hardware) |
| `selftest` / `diag` / `diagnostics` | 14/15 PASS | only `keychain` fails on simulator (`SecItemAdd -34018`); 64 ms |
| File list/stat/read/write/mkdir/rename/search/delete | **PASS** | 51-case `Work/ios_files_test.py` — full pass |
| Upload / download | **both PASS (upload link-capped)** | download: 10 MiB byte-identical (sha `66b9950e…`) in 15.5 s (~690 KB/s). Upload: **4 MiB in 153 s (26.7 KB/s), sha256 verified by the device, read-back identical, link intact** — the size that used to hang 900 s and drop the link. The controller→agent leg of the public Funnel is capped at ~25–40 KB/s (measured across 8 KiB–1 MiB frames and 1–4-chunk windows). A stall retries once from `.vncguard-part`; a second stall returns a clean `upload stalled at N of M`. |
| 8× concurrent `file_stat` | **PASS** | 8/8 clean, no device drop |
| Folder upload / download (ZIP) | PASS | `a.txt` + `sub/b.txt` intact |
| `screen_start` | **PASS (fail-fast)** / SIM-LIMIT | fix #6: immediate `"screen capture is not available on this device"` in 0.478 s, no 120 s wait, no subscriber leak. Real whole-screen capture HARDWARE. |
| **`render_start` (periodic screen-render)** | **PASS** | `{ok:true, mode:"screenshot", via:"simulator-self-window"}`; `seq` advanced at the 2 s interval; browser Screen panel showed **27+ frames (`440x956 #27`)**. Device path = SCStream/ReplayKit whole-screen capture after one-time consent. |
| `render_stop` | **PASS** | `running:0`, `subscribers:[]`; `seq` stops |
| `screenshot` | PASS | `start screen capture first` (correct until capture runs) |
| Camera photo | **PASS (no-device)** / HARDWARE | `camera` → `{"ok":false,"error":"no camera"}` |
| `camera_render_start` / live camera | **PASS (fail-fast)** | fix #7: `{"ok":false,"error":"no camera"}` (no false success) |
| Mic record | PASS | `mic_record 2s` → 64,676 B WAV in `Documents/recordings/` |
| Mic live start/stop | PASS | `mic_live_start` + `mic_stop` ok; no stray mic after `mic_video_start` |
| Camera+mic video (`mic_video_record`) | **PASS (no-device)** | `no camera` |
| Contacts | PASS | 6 sample contacts; filter; labels mostly normalized (see #9) |
| Photos list/export | PASS | export writes original HEIC bytes even for `.jpg` (see #8) |
| Location | PASS | after `revyl device set-location` = 37.3349,-122.009, accuracy 5 m |
| Find / vibrate | PASS | `find` ok + location, `find_stop` ok; `vibrate` ok |
| Clipboard get/set | PASS | 16-char round-trip |
| Apps list / details / open | PASS | `apps` (10), `app_details`, `app_open` foregrounds the app |
| `open_url` + background keep-alive | PASS | agent stayed connected in background |
| **`bg_status` (reboot diagnostics)** | **PASS** | `tasks=on location=significant push=none` |
| Local notification | PASS | permission prompt + `notification_send`; banner shown |
| Unsupported Android-only commands | PASS | calls/logcat/input/ime_*/toast/icon/stealth/upex/uninstall_blocked/admin_status/device_owner/volume/mobile_data all return clean `unsupported` |
| Stop agent / Start agent | PASS | link drops, reconnects in ~6 s |
| Wrong password retry | **PASS** | rejected (`authentication failed`), recovers with correct password |
| Server toggle / multiple servers / bad server | **PASS** | see rows above |
| Controller restart while app open | **PASS** | new PID 960210; app reconnected in ~2 s |
| App kill + relaunch (`revyl device kill-app`) | **PASS** | reconnects in ~6 s; password+server persist in-session |
| Browser UI walk | **PASS** | `http://127.0.0.1:4444/` — Screen/Files/Apps/Contacts/Device/Settings/Raw panels; shell tab hidden on iOS; no Android-only controls |
| `lock` / `wake` | PASS | both return a clean `unsupported` ("not available on iOS") |
| Install signed IPA on a real iPhone | HARDWARE | cannot be done on this machine |

## Persistence, reconnect and reboot (iOS platform reality)

The app is built to be *consistent and persistent*, using every mechanism iOS
allows a normal (non-MDM) app. iOS **never auto-launches a third-party app at
boot** — WhatsApp/Messenger only *appear* to survive a reboot because a server
sends them an APNs push; iMessage is an OS daemon; AirMirror needs the user to
start its broadcast. We implement the same three legitimate substitutes.

| Requirement | How the app meets it | Evidence |
|---|---|---|
| Config survives relaunch | `VGConfig` stores the password verifier + server list in Keychain/`NSUserDefaults` | kill-app + launch reconnects with no re-entry (~6 s) |
| Agent auto-starts when the app runs | `didFinishLaunching` starts the agent whenever `hasPassword` | verified ~6 s |
| Survives backgrounding | `VGKeepAlive` silent-audio loop (`audio` mode) + a background task | stayed connected in background |
| Survives controller restart | 1 s retry + `nw_path_monitor` | reconnected ~2 s (PID 960210) |
| Wi-Fi↔cellular switch | path-monitor signature diff forces a reconnect | implemented (`VGLink.m`) |
| **Woken after reboot/suspension** | `BGTaskScheduler` refresh (15 min) + processing (1 h) tasks — `fetch`/`processing` modes | `bg_status: tasks=on`; scheduled on launch + every background |
| **Relaunch on movement** | `startMonitoringSignificantLocationChanges` (Always location) | `bg_status: location=significant` |
| **Instant wake (push)** | `registerForRemoteNotifications` + `didReceiveRemoteNotification` restart the agent (WhatsApp’s mechanism) | `push=none` until an APNs key/server is provisioned |
| Boot auto-start | **not permitted by iOS** for third-party apps | needs MDM/supervision; out of scope |

> iOS forbids a normal app from launching itself at boot. With the three
> mechanisms above the agent is woken by a push (instant), relaunched when the
> device moves (location), or given a BG-task window (opportunistic), and it
> reconnects on its own with no reconfiguration. True zero-interaction
> boot-start would need an MDM/supervised deployment, not a code change.

## Open bugs

- **None blocking.** #6 and #7 are **FIXED + VERIFIED**, and #13 (4 MiB upload
  hang) is **FIXED + VERIFIED on device** (see `02-BUGS.md`). #14 (Funnel inbound
  ~25–40 KB/s) is a **link limit**, documented, not a defect.
- #8 (photo export keeps original HEIC bytes) and #9 (contact label `_$!<Main>!$_`
  raw) remain open **S3 cosmetic observations**; the fix plans are optional polish.
- #10 (simulator render is self-window only) and #12 (`push=none` without an APNs
  key) are **platform limits**, not defects; #11 (early location prompt) is fixed.
- Fixed: #1 simulator Keychain fallback, #2 doc path, #5 S1 download crash,
  #6 screen fail-fast, #7 camera no-device, #11 location-prompt timing,
  #13 upload stall+resume.

## Files

- `01-TEST-LOG.md` — chronological evidence since the first session
- `02-BUGS.md` — every bug/limitation with root cause and fix plan (+ reboot appendix)
- `03-ENVIRONMENT.md` — exact build / upload / session / setup recipe
- `04-NEXT-STEPS.md` — **the runbook**: what to test, exact commands, definition of done
- `05-HANDOFF.md` — short top-level handoff for the next agent
- `screenshots/` — kept evidence (setup, consent prompts, background notification)