# VNC Guard for iOS — START HERE

Last updated: 2026-12-03 19:52 (local)

> **Next agent:** read `../ins.txt` (project root) first, then every file in
> `Progress/`. The newest `05-WORKLOG.md` entry (2026-12-03 12:00–19:45)
> summarises the audit fixes, crypto speedup, background module and upload
> hardening. **`../test_progress/` is now the authoritative test record**
> (dashboard, log, bugs, environment, runbook, handoff) — read `00-STATUS.md`
> and `04-NEXT-STEPS.md` there before testing.

## What this project is

A from-scratch iOS agent for the existing VNC Guard system. One Python
controller (`Our_version/vnc_controll.py`) must control **both** Android and
iOS devices with the same browser UI, the same login, and the same command
protocol.

The Android side lives at `/home/boss/Music/VNC_For_Android` and is the
reference for behaviour, protocol and UI. It is read-only from this project.

## Current state (2026-12-03 19:52)

- `Our_version/Apps/VNCGuard-iOS.ipa` builds on this Linux machine
  (233 KB, arm64, signed with `ldid`, icons included). It contains the app
  and the ReplayKit broadcast extension.
- `Our_version/Source_code/ios/` contains the complete Objective-C/UIKit
  agent: crypto, config/keychain, WebSocket + TCP transports, link state
  machine, command dispatcher, screen (ScreenCaptureKit + ReplayKit relay),
  camera, mic, video, files/transfers, contacts/location/apps, find siren,
  setup UI and keep-alive.
- `Our_version/vnc_controll.py` is the shared controller. It detects
  `platform: "ios"`, uses `caps`/`limits`, hides Android-only controls, and
  shows iOS-specific hints. `Work/test_ios_agent.py` exercises the protocol
  end-to-end against a fake iOS agent (plus a node parse of the inline UI
  script); all 15 checks pass, including upload stall+resume. `Work/run_checks.sh` (47 IPA + 58 contract + 15 protocol checks) is the gate.
- Files and folders both ways: files upload/download with resume and
  SHA-256 verification; a folder upload recreates the whole nested tree in
  one pass, and "Download folder" builds a stored ZIP on the phone and either
  saves it as a zip or unpacks it on the controller. Zipping reads each file
  once (1 MiB chunks, data descriptor) so multi-GB videos do not blow up
  memory or double disk I/O.
- Diagnostics: the app has a **Run self-test** button (Setup → Diagnostics)
  that runs 14 known-answer tests on the device (hash/HMAC/PBKDF2/HKDF/
  AES-GCM, files, zip, JPEG, Keychain, config) and shows the report on screen;
  the controller's Device tab has matching **Self-test** and **Device log**
  buttons for iOS only.
- `README.md` is the user-facing manual: quick start, install paths,
  Android-vs-iOS matrix, CLI, browser tabs, security, build, troubleshooting.
- `Work/verify_ipa.py` (47 checks) and `Work/check_contract.py` (58 checks)
  validate the packaged IPA and the Python ↔ ObjC contract;
  `Work/run_checks.sh` runs build + all three suites. Every link is tuned
  for low latency (TCP_NODELAY, keepalive 30/5/3, 1 MiB socket buffers) on
  ws, wss and raw TCP alike.
- `Work/toolchain/` contains the Linux iOS build chain: Theos `ld64`/`ldid`,
  the L1ghtmann toolchain and `iPhoneOS27.2.sdk`.
- `Work/toolchain/sdk-sim` is a hardlink shadow of that SDK with every
  `.tbd` retargeted to `ios-simulator`. `TARGET_OS=simulator ./build.sh`
  produces `Our_version/Apps/VNCGuard-Sim.app.zip`; the default run still
  produces the device IPA, byte-identical, because the flag is opt-in.
- Revyl CLI 0.2.116 is installed and signed in (org Shaheed). The simulator
  build **now launches** on Revyl's iOS 27.0 simulator: the cause was
  `-Wl,-no_uuid` stripping `LC_UUID`; the simulator refuses to launch a
  Mach-O without it. `build.sh` now keeps `-no_uuid` for device builds only.
  Verified build `7211a5c5` / session `e7020e7b` shows the real setup UI and
  logs `[VNCGuard] launched, version 1.0`. The working artifact is
  `Our_version/Apps/VNCGuard-Sim.app.zip` (sha256 `84fe6738...`). Remaining:
  start the controller (`https://YOUR-CONTROLLER-HOST.ts.net` was 502) and run
  the end-to-end checklist. Revyl Proof of Changes is not set up because this
  checkout is not a Git repository and has no GitHub remote.
- No iPhone is available here: the code compiles, links and speaks the
  protocol, but camera/screen/mic behaviour still needs a real device.

## The hard truth about "1:1"

iOS does not expose the Android APIs. A normal (non-jailbroken) app **cannot**:

- inject touches or keystrokes into other apps (no remote control);
- read SMS, call logs, or other apps' notifications;
- run a local shell, `fork`, `exec`, or read another app's sandbox;
- hide its home-screen icon or prevent its own uninstall;
- start itself after a reboot;
- run the camera while backgrounded.

These are OS sandbox rules, not missing code. The app exposes the same
commands where iOS allows them, and returns a clear `unsupported` error where
it does not. The controller hides those controls for iOS devices instead of
showing a broken button.

## What iOS *does* allow (and this project will implement)

- Full-display screen capture on **iOS 27+** with ScreenCaptureKit
  (`SCContentSharingPicker`; user consent, then capture continues in the
  background with the `screen-capture` background mode). ReplayKit broadcast
  extension fallback for iOS 18–26 (user starts it from Control Center).
- Camera snapshots / interval render (foreground).
- Live microphone PCM and WAV/MP4 recordings (background audio allowed).
- App-sandbox file browser, upload/download, folder ZIP, Photos import/export.
- Contacts, location, clipboard, battery/device info, open URL.
- Find-device siren and vibration (app audio session, ignores silent switch).
- Persistent outbound HTTPS/WSS/TCP connection with 1 s reconnect, same
  `vncguard.v1` wire protocol and AES-256-GCM transport encryption.
- Background audio keep-alive while the user has enabled it; reconnect on
  foreground, network change, and BGTask wake. **No boot auto-start.**

## Deliverables

- `Our_version/Source_code/ios/` — Objective-C/UIKit app, Theos makefiles,
  Xcode-compatible sources, ReplayKit extension, build script.
- `Our_version/Apps/VNCGuard-iOS.ipa` — unsigned/ad-hoc IPA built on Linux.
  The user signs it with AltStore/Sideloadly/Xcode.
- `Our_version/vnc_controll.py` — shared controller with iOS capability
  detection and iOS-aware UI.
- `Progress/` — this documentation, kept current.

## Quick start (build)

```bash
cd Our_version/Source_code/ios
./build.sh            # uses Work/toolchain, produces Apps/VNCGuard-iOS.ipa
cd ../../..           # VNC_For_IOS/
python3 Work/verify_ipa.py      # packaged IPA: arch, plists, icons, entitlements
python3 Work/check_contract.py  # frame types, crypto constants, command coverage
python3 Work/test_ios_agent.py  # protocol end-to-end against a fake agent
```

## Read next

0. `../ins.txt` — the current handoff: read this first.
1. `01-FEASIBILITY.md` — exact feature matrix and why.
2. `02-ARCHITECTURE.md` — modules and data flow.
3. `03-PROTOCOL.md` — wire format and iOS additions.
4. `04-BUILD.md` — toolchain, signing, install.
5. `06-FUTURE-AGENTS.md` — where work stopped and what to do next.
