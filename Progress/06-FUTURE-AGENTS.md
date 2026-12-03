# Handoff — where the work stands

Last updated: 2026-12-03 01:10

## Done and verified

- Full Linux-only build: 23 app sources → arm64 Mach-O + arm64 broadcast
  extension, `ldid`-signed, packaged as `Our_version/Apps/VNCGuard-iOS.ipa`
  (~233 KB, icons included).
- Handshake, PBKDF2 auth, HKDF session key and AES-256-GCM framing verified
  end-to-end by `Work/test_ios_agent.py` against the real controller code.
- Platform advertisement (`platform`, `os`, `caps`, `limits`) and the iOS
  branches in `vnc_controll.py` (hidden Android-only controls, iOS hints,
  `needs_consent` result + event) verified by the same test.
- File download (768 KB, type 4 frames) and upload (512 KB, type 3 frames +
  acks) verified byte-for-byte, including the SHA-256 the agent receives
  (hashed while the HTTP body is staged) and a nested folder upload that
  keeps its full relative path.
- Folder downloads: the phone writes a stored, single-pass ZIP (1 MiB chunks,
  data descriptor) and the controller either saves it or unpacks it; empty,
  small and 70 KB entries validated with `unzip -t` and Python's zipfile.
- Every socket is tuned: TCP_NODELAY, keepalive 30/5/3, 1 MiB send/receive
  buffers, on ws, wss and raw TCP alike. Zipping refuses >4 GiB entries and
  deletes partial archives.
- Every command the browser can send was checked against
  `VGCommandDispatcher.execute:`; unsupported ones return a specific reason.
- Two full bug passes over all modules (see `05-WORKLOG.md`): transfer frame
  type, GCM nonce ordering, subscriber locking, Core Location run loop,
  camera start/stop generation, audio recording semaphore race, find-siren
  main-queue race, screen consent timeout, photo double-delivery, UI rebuild
  churn.
- On-device diagnostics: 14 known-answer self-tests (`selftest` command and
  Setup → Diagnostics → Run self-test) plus a 300-line in-memory log
  (`log` command, controller Device tab). The controller renders both and
  hides the buttons for Android.
- Packaged IPA and cross-language contract verified by
  `Work/verify_ipa.py` (47 checks: Mach-O, plists, icons, extension,
  entitlements) and `Work/check_contract.py` (58 checks: frame types, crypto
  constants, every controller command, UI, perf invariants). Both pass, as
  does the 14-check protocol test; `Work/run_checks.sh` runs all three.

## Cloud simulator (Revyl) — launch crash SOLVED (2026-12-03)

Revyl is installed (`~/.revyl/bin/revyl`, v0.2.116) and signed in to the
Shaheed organization. App `VNC_For_IOS ios` is
`bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318` (branch `base`); bundle
`com.vncguard.ios`.

**Root cause:** the simulator will not launch a Mach-O without `LC_UUID`.
`build.sh` added `-Wl,-no_uuid` for reproducible device builds and applied it
to simulator builds too. The probe binaries that launched (Bisect C2,
SceneProbe) all have `LC_UUID`; every crashing build lacked it. The decisive
comparison: the crashing VNC-build binary and the launching Bisect C2 binary
were identical in size, sections, dylibs, disassembly and strings; the only
load-command difference was `LC_UUID`.

**Fix:** `build.sh` now adds `-Wl,-no_uuid` only for device builds. The
simulator build keeps the linker-generated UUID. Rebuilt and verified:
`Our_version/Apps/VNCGuard-Sim.app.zip` (231,283 bytes, sha256
`84fe6738cf4228f2516362fe977632bdadcabdd547c06a268ce19570ac7c0d02`),
`LC_UUID 607160B8-6841-3D43-9CC9-F0669DBDCFBE`, rcodesign-signed. Uploaded
as build `7211a5c5-7aea-4098-8434-3b306c9fd9a1`; `revyl device start`
returned `device_ready: true` (session
`e7020e7b-068d-4aa3-b299-18a9bfbb6887`); the hierarchy shows the real setup
UI and the log says `[VNCGuard] launched, version 1.0`. Session stopped.
Gate: 47/58/14 green.

**Do not repeat these dead ends:**
- The Probe main (`/tmp/opencode/vncbisect/ios/Sources/App/main.m`, classes
  `ProbeAppDelegate`/`ProbeSceneDelegate`) does not launch even with no VNC
  objects. All object-subset tests built on it are invalid. Use
  `/tmp/opencode/bisectC2/main.m` or `/tmp/opencode/probescene/main.m`
  (`AppDelegate`/`SceneDelegate`) as the known-good minimal main.
- The lld 23.1.5 experiments in `/tmp/opencode` also used `-no_uuid`, so they
  never tested lld fairly. The old Theos ld64 works once the UUID is present.
- `revyl device launch` often returns 504 even when the app is fine; the
  reliable launch oracle is `revyl device start --build-version-id <id>`.
  A live-session launch of a known-good app (SceneProbe) returns
  `status: launched` and is a good endpoint check.
- `revyl device logs` captures app OSLog, not crash reports. A launch failure
  with no app logs is consistent with a missing UUID / code-signing rejection.
- The controller `https://YOUR-CONTROLLER-HOST.ts.net` returned 502 during this
  round; start `Our_version/vnc_controll.py` and check
  `ss -ltnp | grep -E '8443|8080|9443'` before blaming the app.

**Next:** start the controller, configure the app (server URL + test password)
and run the end-to-end checklist below; then test iOS 18.5/18.7.12/26.7.3/
27.2.1 on hardware. Check the Revyl free-plan balance before many sessions.

- Proof of Changes is **not** set up: the checkout is not a Git repository
  and has no GitHub remote. Do not push the project to a repository without
  asking the user which owner/repo to use.

## Not verified on hardware

There is no iPhone in this environment. Everything below is code-complete
but only compile/link/protocol-tested:

1. ScreenCaptureKit on iOS 27 (`SCContentSharingPicker`, `SCStream`,
   `SCContentFilter.pointPixelScale`). The API names come from the
   iPhoneOS27.2 SDK headers; the runtime flow (picker → filter → stream) has
   not been exercised.
2. ReplayKit relay on iOS 18–26: extension packaging and file handoff via
   `group.com.vncguard.ios` are built, but the app group only works when the
   signing method grants it (TrollStore yes; free-account sideload no).
3. Camera, microphone, MP4 recording, contacts, photos, location prompts on a
   real device.
4. Background survival: silent audio loop + reconnect after lock, network
   change, and low-memory kills.
5. Installation on iOS 27.2.1 / 26.7.3 / 18.7.12 with the user's signing tool.

## First things to do on a device

```bash
# 1. install the IPA, open the app, set a password, add the controller host
# 2. on the controller:
python3 Our_version/vnc_controll.py            # https://<controller>:8443/ui
# 3. confirm the device appears as "iOS <version>"
# 4. test in this order (each isolates one subsystem):
#    info → battery → file_list → download/upload → screenshot
#    → camera → camera_render_start → mic_live_start → mic_record
#    → screen_start (approve the picker) → lock the phone, confirm frames
# 5. reboot the phone: the agent must NOT come back by itself (iOS rule);
#    open the app and confirm it reconnects within ~1 s.
```

If screen capture fails on iOS 27, check `screen_info`: `available` tells
whether `SCStream` exists, `engine` shows `screencapturekit` / `replaykit` /
`none`. The consent error text distinguishes "open the app", "not available",
"timed out" and "not approved".

## Known limits (do not try to "fix" these in code)

- No touch/keyboard injection into other apps, no SMS/call log/other-app
  notifications, no shell/fork/exec, no icon hiding, no uninstall
  protection, no boot auto-start, no background camera.
- `stop` cannot be undone remotely: iOS will not relaunch the app. The
  response says so; the operator must open the app again.
- A disabled server (or a wrong password) leaves the device unreachable until
  someone opens the app. This is inherent to an outbound-only design.
- App Store review would reject the silent-audio keep-alive and the
  TrollStore-only `LSApplicationWorkspace` paths; this is a sideloaded tool.

## Build / test commands

```bash
cd Our_version/Source_code/ios && ./build.sh      # IPA into Our_version/Apps
cd VNC_For_IOS
python3 Work/verify_ipa.py                        # packaged IPA (47 checks)
python3 Work/check_contract.py                    # Python <-> ObjC (58 checks)
python3 Work/test_ios_agent.py                    # protocol end-to-end (15 checks)
# README.md is the user manual; keep its hashes, counts and feature matrix
# current when the IPA or the supported-command set changes.
./Work/run_checks.sh                              # build + all three suites
```

All three exit non-zero on failure, so they can gate a handover. If a
self-test fails on a real device, the failing `detail` plus the device log is
enough to identify the subsystem without a debugger.

Toolchain lives in `Work/toolchain/` (Theos ld64/ldid + iPhoneOS27.2.sdk).
`build.sh` expects system `clang` (>= 15); the Theos-bundled clang 11 cannot
build iOS 27 modules.

## Environment pitfalls

- The default shell is fish. Heredocs, `for` loops and unbalanced quotes in
  one-liners break; write a Python patch script under `Work/` and run it with
  `bash -lc 'python3 Work/script.py'`, or use the editor tools.
- `___isPlatformVersionAtLeast` is not in the Linux SDK's compiler-rt;
  `Sources/Core/VGPlatformVersion.m` provides it. Do not delete it.
- `-weak_framework ScreenCaptureKit` is required so the app still launches on
  iOS 18–26.
- The broadcast extension is linked with `-Wl,-e,_NSExtensionMain` and signed
  separately; both entitlements files must list the same app group.

## If you continue

Highest-value next steps, in order:

1. Start `Our_version/vnc_controll.py`, verify
   `https://YOUR-CONTROLLER-HOST.ts.net` (it was 502), then connect the
   simulator app: server URL + test password in Setup → Start agent. Test
   `info`, file list/upload/download, screenshot and the setup UI. Then
   repeat on iOS 18.5.
2. Real-device pass over the list above; fix whatever the logs show
   (`Console.app` / `idevicesyslog`, filter `VNCGuard`).
3. If ScreenCaptureKit's picker flow differs from the headers, adjust
   `VGScreenEngine` only; the rest of the pipeline (JPEG → credit window)
   is shared with the ReplayKit path.
4. Run the on-device self-test first on every new iOS version; it separates
   "the toolchain/signing broke something" from "the OS changed an API".
   Extend it if a new module is added (the pattern is one `[self check:...]`
   block with a published vector, returning `NO` and a reason).
5. Only after hardware validation: tune `max_width`/quality defaults for
   cellular vs Wi-Fi (the controller already sends `max_width`/`quality`).
