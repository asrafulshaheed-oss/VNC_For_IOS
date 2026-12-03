# Work log

Newest first. All times local (UTC+6).

## 2026-12-03 12:00–19:45 — Audit fixes, crypto speedup, background/reboot, upload hardening

Result: the app is **functionally complete on the Revyl iOS 27.0 simulator**,
all gates green, artifacts consistent and reproducible. Full per-feature
evidence in `test_progress/` (00 dashboard, 01 log, 02 bugs, 03 environment,
04 runbook, 05 handoff).

- **Audit fixes applied and verified** (A2 two-step location grant, A3–A6,
  B1–B7, C1–C3, D1–D3; #6 screen fail-fast, #7 camera no-device, #8 photo
  UTI, #9 contact labels, #11 deferred location prompt).
- **Crypto:** AES-GCM GHASH rewritten as a 4-bit table — ~55× faster,
  proven bit-identical over 2M cases; ~852 MB/s.
- **Background/reboot module** `VGBackground`: BGTaskScheduler refresh +
  processing, significant-location relaunch, APNs client; `bg_status`
  reports `tasks=failed location=significant push=none` on the simulator
  (`BGTaskScheduler is not available on this platform.` is the simulator
  limit, now surfaced as `task_error`).
- **Screen-render** on the simulator: periodic self-window frames to the
  controller (27+ frames in the browser); whole-screen capture stays
  hardware-only.
- **Upload hardening:** root-caused the 4 MiB hang to the public Funnel's
  inbound leg (~25–40 KB/s vs ~690 KB/s down) and added stall detection +
  one-shot resume from the agent's `.vncguard-part` file, plus
  `--upload-chunk/--upload-window/--upload-stall`. Verified on device:
  **4 MiB in 131.5 s, sha256-verified, link intact**; link loss returns
  `agent closed` in ~2 min instead of hanging 900 s.
- **Artifacts:** device IPA 247,486 B `c242062b…` (IPA 47/47, contract
  58/58); simulator zip 241,761 B `b726bfb8…`, reproducible byte-for-byte
  (build.sh's sim zip is unsigned — the documented sign/repack step is
  required); uploaded as Revyl build `069186b4…` (version
  `20261203-190223`) and verified byte-identical after download.

## 2026-12-03 01:10 — Revyl launch crash SOLVED: missing `LC_UUID`

Goal: finish the launch-crash diagnosis from the 2026-12-02 20:05 entry and
get the real app running on Revyl's iOS 27.0 simulator.

Result: **the real app launches.** The cause was not the VNC objects, the SDK,
the frameworks or the simulator: the simulator refuses to launch a Mach-O
that has no `LC_UUID`. `build.sh` added `-Wl,-no_uuid` for reproducible device
builds and applied it to simulator builds too. The probe binaries that
launched (Bisect C2, SceneProbe) all have `LC_UUID`; every crashing build
(fix1, lld, weak-all, object subsets) lacked it.

Evidence:
- Rebuilt the real fix1 source for the simulator with `-no_uuid` removed, old
  Theos ld64, `sdk-sim`, rcodesign-signed. Uploaded as `uuid-real`, build id
  `7211a5c5-7aea-4098-8434-3b306c9fd9a1`.
- `revyl device start --platform ios --build-version-id 7211a5c5... \
  --device-model "iPhone 16" --os-version "iOS 27.0" --no-open --json`
  returned `device_ready: true`, session
  `e7020e7b-068d-4aa3-b299-18a9bfbb6887`, worker slot 1.
- `revyl device hierarchy`: application `VNC Guard`, `Status`,
  `password: not set agent: stopped` — the real setup UI
  (`VGSetupViewController`).
- `revyl device logs`: `VNCGuard: [VNCGuard] launched, version 1.0` — the
  `VGAppDelegate` log. Screenshot `/tmp/opencode/uuid-real.png` (230,813
  bytes). Session stopped (`{"stopped": true}`).

The decisive comparison: the crashing VNC-build binary (`base-c2`, C2 main,
old ld64, `-no_uuid`) and the launching Bisect C2 binary are the same size
(59,840 bytes), same sections/addresses, same dylibs, same disassembly and
strings. The **only** load-command difference is `LC_UUID` (Bisect C2:
`ncmds 40`, UUID `F30D7698-...`; base-c2: `ncmds 39`, no UUID). That isolated
the flag. The `__objc_classlist`/`__objc_selrefs` layouts and the `main`
disassembly are identical.

Fix applied:
- `Our_version/Source_code/ios/build.sh`: `-Wl,-no_uuid` is now added **only
  for device builds**. Simulator builds keep the linker-generated `LC_UUID`.
  The device branch is unchanged, so the device IPA remains reproducible.
- Rebuilt `Our_version/Apps/VNCGuard-Sim.app.zip` with the fix,
  rcodesign-signed: 231,283 bytes, sha256
  `84fe6738cf4228f2516362fe977632bdadcabdd547c06a268ce19570ac7c0d02`,
  `LC_UUID 607160B8-6841-3D43-9CC9-F0669DBDCFBE`.
- Gate after the change: `Work/verify_ipa.py` 47/47,
  `Work/check_contract.py` 58/58, `Work/test_ios_agent.py` 14/14.

Dead ends tried before the root cause (kept so nobody repeats them):
- lld 23.1.5 (`/tmp/opencode/lldpkg`) with strong undefined and with
  `dynamic_lookup`: still crashed. Those builds also used `-no_uuid`, so they
  were never a valid test of lld.
- Instrumented real app with `VGMark` UserDefaults markers (`ctor`, `main`,
  `app:didFinish:start`, `app:config`, `scene:start`, `setup:start`, ...): no
  marker; the crash was before the constructor. That is consistent with a
  launch-time code-signing/UUID rejection, not app code.
- Object-subset bisection (`/tmp/opencode/subset.sh`) on the Probe main:
  core-only `e6ea5014`, simple `e6baaa6b`, base `b25e3f9e`, base-old
  `5348fbac` all failed. **Confound:** the Probe main itself
  (`/tmp/opencode/vncbisect/ios/Sources/App/main.m`, classes
  `ProbeAppDelegate`/`ProbeSceneDelegate`) does not launch even with no VNC
  objects. All subset conclusions are invalid. The known-good minimal mains
  are `/tmp/opencode/bisectC2/main.m` and `/tmp/opencode/probescene/main.m`
  (classes `AppDelegate`/`SceneDelegate`).
- The `_LocationEssentials` strong-bind fix from the previous entry was real
  but not the launch cause.
- The "lld Bisect A hang" (`simctl launch timed out after 180s`) was the same
  missing-UUID failure reported as a timeout, not evidence of an app hang.

Still open:
- Controller `https://YOUR-CONTROLLER-HOST.ts.net` returned **502**; no local
  `vnc_controll.py` process and no listener on 8443/8080/9443. Start
  `Our_version/vnc_controll.py` and verify before the app can connect.
- End-to-end test on the simulator: set the server URL and a test password in
  the setup UI, then `info`, file list/upload/download, screenshot, setup UI.
- iOS 18.5 and 18.7.12/26.7.3/27.2.1 verification; no physical iPhone here.
- Revyl free-plan minutes are billed; check the dashboard before heavy
  testing. The launch oracle is `revyl device start` (1-3 min each).

Build IDs from this round: `5215539b` lld strong, `fe3c299f` lld dynamic,
`3a210aba` lld-mark sceneprobe, `571268c3` lld-mark real, `e6ea5014`
subset-core, `e6baaa6b` subset-simple, `b25e3f9e` subset-base, `5348fbac`
base-old, `94e66628` base-c2, `1e5fce31` base-c2-id, `7211a5c5` **uuid-real
(launches)**.

## 2026-12-02 20:05 — Revyl cloud device: simulator build, launch crash

Goal: run the iOS app on a real (cloud) iOS simulator, not only on paper,
and confirm first-run behaviour. Revyl provides that from Linux.

What was done:
- Installed `revyl` CLI 0.2.116 into `~/.revyl/bin` and authenticated as the
  Shaheed organization (browser approval, persistent key).
- `revyl setup detect` finds no app in this checkout (only Theos docs): this
  project is not a Git repository and has no Xcode project, package.json or
  Gradle file to detect.
- Created Revyl app `VNC_For_IOS ios` -> id
  `bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318`, default branch `base`
  (`6b97fd02-e9b9-4bd6-9170-e2f221fc0d56`).
- `revyl build upload` refuses the device IPA: "IPA files are not supported.
  Please upload a simulator-built .app bundle (zipped)".
- Added a simulator target to `Our_version/Source_code/ios/build.sh`:
  `TARGET_OS=simulator` selects the triple
  `arm64-apple-ios18.0-simulator`, the bundle `VNCGuard-Sim.app`, link
  platform `ios-simulator`, skips `ldid` (simulators ignore entitlements) and
  writes `Our_version/Apps/VNCGuard-Sim.app.zip` instead of an IPA. The
  default device build is unchanged.
- The device SDK has no simulator stubs: its `.tbd` files declare device
  targets only, so ld64 rejects them for a simulator link. Created
  `Work/toolchain/sdk-sim`, a hardlink copy of the 27.2 SDK, and rewrote
  every `.tbd` target `...-ios` to `...-ios-simulator` (4165 stubs). The
  simulator link uses that shadow SDK plus `-Wl,-undefined,dynamic_lookup`;
  `sdks-repo/iPhoneOS27.2.sdk` and the device IPA are untouched.
- Verified the simulator Mach-O: `LC_BUILD_VERSION platform 7` (iOS
  Simulator), minos 18.0, sdk 27.2, and `/System/Library/Frameworks/...`
  load commands.
- Uploaded `VNCGuard-Sim.app.zip` (233,512 bytes, sha256
  `0b327f6693cbdd51931ff2e9a7107f87ef5bee9b51f3ffb7623d84a40cf7b558`) as
  build `20261202-193447`, build id `0066d7d9-c13f-40f2-899b-c675012dca92`.

Result: **the build installs on the Revyl iOS 27.0 simulator (iPhone 18 Pro
Max) but crashes at launch.** `revyl device start --app-id` fails with
`FBSOpenApplicationServiceErrorDomain` code 3 — "The process did launch, but
has since exited or crashed". A raw session
(`41d93bac-6a0c-4cf0-8981-8d2c506f0661`) installed the same build by id, and
a manual launch timed out with a gateway 504 before returning;
`revyl device logs` was empty, so the crash reason is not captured yet. The
session was stopped (the retry reported `{"stopped": true}`).

Likely causes, in order:
1. dyld mismatch: the binary loads `UIKit` by device path and one of the
   20+ frameworks may not resolve under the iOS 27 simulator runtime, so dyld
   aborts before writing a crash report.
2. Simulator-specific plist keys (`CFBundleSupportedPlatforms`) or the
   device-built .appex in `PlugIns/` upsetting launchd.
3. Startup code touching an entitlement-gated API (app group, keychain
   access group) that is absent because simulator builds are not signed.

Next debugging steps: start a raw iOS session, install the build by id,
launch, then read `revyl device logs` immediately and
`revyl device report --session-id <id>`; if the log stays empty, bisect with
a stripped app (AppDelegate plus one label) built by the same patched SDK to
separate dyld/SDK problems from app startup code.

Blocked on user: this checkout has no GitHub remote at all (it is not even a
git repository), so `revyl github connect` and Proof of Changes cannot be
published without creating a repository and naming its owner.

Checks after all of this: 47 IPA, 58 contract, 14 protocol, all green. The
device IPA is byte-identical to before (`7d89882c...`): the simulator work is
opt-in and leaves device flags unchanged.

## 2026-12-02 03:40 — README, recordings, 57 checks

- Wrote `VNC_For_IOS/README.md` (606 lines) as the iOS counterpart of the
  Android README: deliverable table, at-a-glance, an honest Android-vs-iOS
  feature matrix, install paths (TrollStore / AltStore / Sideloadly / Xcode),
  first-run steps, screen-capture consent on 18–26 vs 27, the full iOS CLI
  command table, the browser tabs, security model, tunnels, build and
  verification, troubleshooting, limitations, layout and publishing rules.
  It states plainly that this is 1:1 wherever iOS exposes an API and explicit
  `unsupported` errors elsewhere.
- Recordings now go to `Documents/recordings/` instead of
  `Library/Caches/recordings/`: they survive relaunches, are visible in the
  Files app and can be downloaded later; the folder is marked
  `NSURLIsExcludedFromBackupKey` so multi-GB MP4s do not bloat iCloud.
  Contract check added (57 total).
- Rebuilt IPA: 239,071 bytes, reproducible (see below),
  `7d89882ce39b65a38752e8d602d482a1b0895b97e3219a7c5af54f71e17140d1`.
  Gate green: 47 IPA, 58 contract, 14 protocol.
- Made the build **reproducible**: `-Wl,-no_uuid` removes the random Mach-O
  UUID, `touch -h -t 202001010000.00` fixes every archive mtime and
  `zip -qryX` drops extra attributes. Two consecutive builds now produce the
  identical SHA-256, so a hash can be pinned in the README and verified.
  `check_contract.py` guards the three flags (58 checks).

## 2026-12-02 03:05 — Network-switch heuristic tightened

- The path monitor now reconnects only when an interface the link could have
  been using disappears: the new interface set is a strict subset of the old
  one (w+c -> c: Wi-Fi gone) or fully disjoint (w -> c: the phone switched).
  Adding an interface, which is what Wi-Fi Assist does when it brings
  cellular up beside Wi-Fi, no longer tears down a healthy socket.
- Same run: build clean (only the known benign ld min-version warning), IPA
  234 KB, 47 IPA checks, 56 contract checks and 14 protocol checks pass.
- `test_ios_agent.py` now also runs `node --check` over the inline script
  the controller serves, so a broken bracket in the browser UI fails the gate
  instead of only showing up in a browser. The extractor finds one script
  block; the check is skipped when node is not installed.

## 2026-12-02 02:50 — Instant reconnect on network switch

- Added a single `nw_path_monitor` (C API, `<Network/Network.h>`, linked with
  `-framework Network`). Every `VGLink` registers itself in a weak table at
  init; when the satisfied interface set changes (Wi-Fi -> cellular, wired ->
  Wi-Fi, ...) the monitor calls `networkPathChanged` on each link, which
  closes the stale transport while in Ready/Authing. The normal 1 s retry then
  reconnects on the new interface. Before this, an idle link could take up to
  45 s (heartbeat timeout) to notice the phone changed networks.
- The monitor deliberately ignores down -> up and down -> down transitions:
  transports report their own errors on a dead network, and a fresh
  unsatisfied -> satisfied event is a normal connect, not a stale socket.
- `NWPathMonitor` is not in this SDK's headers (only the C `nw_*` API ships),
  so the code uses `nw_path_monitor_create` + `nw_path_get_status` +
  `nw_path_uses_interface_type` and a serial queue; the selector is declared
  in a small category above the monitor block so the block can target links.
- Controller portability re-audited for the "any OS, stock Python" promise:
  stdlib-only imports, pure-Python AES-256-GCM fallback when `cryptography`
  is absent, and `tune_conn` skips keepalive knobs a platform does not expose
  (Linux `TCP_KEEPIDLE`, macOS `TCP_KEEPALIVE`, Windows keeps defaults).
  HTTPS still needs the `openssl` binary (it generates the self-signed cert);
  without it the controller prints that and the operator can run `--http` or
  `--tcp`, which are still app-layer encrypted.
- `check_contract.py` now also guards the path monitor, both socket buffers
  and the `Network` link flag: 56 checks. Full gate green (build, 47 IPA,
  56 contract, 13 protocol).

## 2026-12-02 02:15 — Folders both ways, faster wire, one-pass ZIP

Files *and* folders move both directions now, and the wire is tuned on every
transport (ws, wss, raw TCP; iOS 18–27).

- ZIP writer is single-pass. Each file is read once in 1 MiB chunks; the CRC
  and sizes go into a trailing data descriptor (flag 0x0008, signature
  0x08074b50), so "Download folder" no longer reads every file twice. Entries
  stay stored (method 0) so zipping is disk-bound and CPU-free. Layout was
  verified with an independent Python mirror: both `unzip -t` and
  `python3 -m zipfile -t` report no errors for empty, small and 70 KB files.
- ZIP still refuses entries > 4 GiB (classic limit), aborts if a file changes
  while copying, and deletes the partial archive so a truncated download is
  never offered.
- Folder upload: the browser sends each file with `webkitRelativePath`; the
  agent's `VGFiles resolve:forWrite:` creates every missing parent, so a
  whole tree lands under Documents in one resolve per file. `test_ios_agent`
  now asserts the exact nested path and that a bare (no-path) iOS upload lands
  in Documents instead of the Android `/sdcard/Download` tree
  (`default_remote()`, used by `/upload` and the CLI `put`; `install` keeps
  its Android path).
- Upload throughput: `_read_body_to_file` hashes the request body while it
  streams to the staging file, and `AgentConn.upload(..., sha=)` reuses that
  digest, removing one full read pass before `file_put` starts. The
  integration test now asserts the sha the agent receives equals the body's.
- Socket tuning, shared by Android and iOS agents:
  `tune_conn()` in the controller sets TCP_NODELAY, keepalive 30/5/3 and
  1 MiB send/receive buffers on every accepted link; the iOS TCP transport
  also sets SO_SNDBUF 1 MiB. Dead peers are reaped in ~30 s instead of 45 s
  and bursts of 256 KiB chunks no longer stall the sender.
- `Work/run_checks.sh` remains the gate: build, 47 IPA checks, 53 contract
  checks, 13 protocol/browser checks — all green.
- Boundary: every edit stayed inside `VNC_For_IOS/`. The Android tree and
  `Parental_Control/` were only read, and the Android tree's
  `Our_version/vnc_client.py` was not touched.

## 2026-12-02 01:40 — Streaming ZIP, log init, one-command gate

Performance/persistence pass on the file path and the new diagnostics.

- `VGFiles` ZIP writer no longer loads each file into memory. It streams the
  file twice in 1 MiB chunks (first pass CRC, second pass copy), so a folder
  with a multi-gigabyte video no longer OOMs the app. Entries stay stored
  (method 0) on purpose: zipping at disk speed costs almost no CPU/battery,
  and the archive is transferred once anyway.
- ZIP refuses entries over 4 GiB (classic format limit) with a clear error
  instead of writing a truncated/corrupt archive, and deletes the half-written
  archive if a file changes between the two passes (`copied != size`).
- Verified the header/central-directory/offset math with an independent Python
  mirror of the same field layout: `unzip -t` reports "No errors detected"
  for a 3-entry archive including an empty file and a 70 KB file.
- `VGLog`: removed `if (gStamp == nil) [self initialize];` from `+add:`.
  The runtime guarantees `+initialize` ran before the first message; calling
  it by hand could reset the ring and drop a lock another thread held.
- `VGSelfTest`: device summary (UIDevice/UIScreen are main-thread API) is now
  gathered once on the main queue and reused by the `device-info` check and
  the reply, instead of touching UIKit from a dispatcher worker.
- `Work/run_checks.sh`: build + the three suites in one command, exits on the
  first failure (used as the handover gate). Current output: 47 IPA checks,
  50 contract checks, 11 protocol checks, all pass.
- `check_contract.py` grew three guards: ZIP must stream (not
  `dataWithContentsOfFile` the whole entry), the log must not re-run
  `+initialize`, and the self-test must probe the device on main.

## 2026-12-02 01:10 — On-device diagnostics + static verification

Added the diagnostics that make a bug report possible without a Mac, and two
scripts that diff the things the compiler cannot: the IPA layout and the
Python ↔ ObjC contract.

- `Sources/Core/VGLog` (new): 300-line ring buffer, millisecond timestamps,
  `VGLOG(fmt, ...)` macro. Wired into link ready/loss, dispatcher failures and
  exceptions, agent start/stop, self-test results.
- `Sources/Features/VGSelfTest` (new): 14 checks with published vectors —
  SHA-256 (RFC 6234), HMAC (RFC 4231 #2), PBKDF2 (120 000 iterations used by
  the app, plus the 4096 vector), auth-key determinism, HKDF (RFC 5869 #1,
  42 bytes), AES-256-GCM (GCM spec cases 13/14, tamper, wrong AAD), 256 KiB
  GCM round trip, base64/hex/constant-time, JSON, files (write/stat/read/
  sha256/delete), zip (EOCD entry count + names), JPEG encode dimensions,
  Keychain add/read/delete, config, device info. Returns `{ok, passed,
  failed, ms, tests[], device, password_set, log}`.
- Dispatcher: `selftest` / `diag` / `diagnostics` run it; `log` returns the
  ring buffer both as one string and as `lines`.
- Setup UI: "Diagnostics" section with a **Run self-test** button; report is
  shown in a monospaced `UITextView` inside a navigation controller. Runs on a
  background queue; the button is disabled until the report appears.
- Controller: `.ios-only` CSS (body gets `.ios` from `applyPlatform`),
  **Self-test** and **Device log** buttons in the Device tab, `renderSelfTest`
  / `renderDeviceLog` renderers. Android never sees them and its paths are
  untouched.
- `Work/verify_ipa.py`: 47 checks on the packaged IPA — zip integrity, one
  `.app`, Info.plist keys/privacy strings/ATS/background modes/scene
  delegate, arm64 + MH_EXECUTE + platform iOS + minos 18.0 for both binaries,
  icon presence *and pixel size*, extension bundle id / extension point /
  principal class / process mode, and the entitlements read back from the
  signatures (`application-identifier`, app group on both targets).
- `Work/check_contract.py`: 47 checks — frame type numbers on both sides,
  AAD/HKDF/salt strings, KDF parameters, nonce direction bytes, all 69
  controller agent commands handled by the dispatcher (prefixes `shell`,
  `sms`, `app_install` count), diagnostics UI present, plus regression guards
  (dispatch-source heartbeat, `TCP_NODELAY`, keepalive, credit window,
  converter lifetime, location main-thread hop, GCM KAT present).
- Verification run: build exit 0, IPA 232 KB, `verify_ipa.py` 47/47,
  `check_contract.py` 47/47, `test_ios_agent.py` 11/11 (added self-test, log
  and browser-HTML assertions to the fake agent).
- Two checker bugs found and fixed while writing them: version words print
  as `18.0` not `18.0.0` (trailing zero suppressed), and the GCM nonce
  direction must be read per role — the controller is the **server**
  (`client=False` → TX 2 / RX 1), the iOS agent is the **client** (TX 1 / RX 2).
- Self-test made re-runnable: the files check deletes `~/.vncguard-selftest.bin`
  first (`VGFiles write:` does not truncate), and the zip check reads the EOCD
  entry count instead of scanning for `PK\x01\x02` (which can also occur in
  compressed payload bytes).

## 2026-12-02 00:00 — Full source audit, second bug pass

Read every remaining module against the controller and fixed the races and
protocol gaps that the first pass missed. Build and end-to-end test still pass.

- `VGLink`: the real failure reason was overwritten by the transport's generic
  "closed" when we closed it ourselves, so `servers` always showed "closed"
  for handshake/auth/timeout failures. Added `pendingReason` and clear it on
  each new attempt.
- `VGCamera`: `stopAll` could be followed by a queued `rebuildSession` block
  that brought the camera back up with no subscribers (camera indicator on,
  battery drain). Added a generation counter checked before and after
  `startRunning`.
- `VGAudio`: recording completion signalled `recordDone` while the waiter
  could already have set it to nil → crash on a nil semaphore. The semaphore
  is now captured under the lock and signalled outside it; `stopAll` also
  wakes a running recording. The PCM buffer is snapshotted under the same
  lock the audio tap uses, so a late tap callback cannot mutate it while the
  WAV is written.
- `VGFind`: `startForSeconds:` queued a stop on the main queue and then
  started the player on the worker thread, so the queued stop could silence
  the new siren and leave a stray vibrate timer. The whole start now runs
  synchronously on the main queue.
- `VGScreen`: sending frames held `@synchronized(self)` across socket writes,
  blocking `screen_ack` on the receive thread. Payload building and credit
  accounting stay inside the lock; sends moved outside.
- `VGScreen`: `screen_start` re-opened the consent picker when an engine
  existed but no frame had arrived yet. Now any live engine counts as
  "already"; consent is checked first.
- `VGScreen`: the picker could be dismissed without a callback, leaving
  `consentPending` stuck forever. Added a 120 s consent timeout that stops
  the engine and reports an error.
- `VGScreen`: on iOS 18–26, a missing app group returned a misleading
  "start the broadcast" message. It now says the app group entitlement is
  required (TrollStore or a profile that allows app groups).
- `VGSystem`: photo export used opportunistic delivery, which calls the
  handler twice (degraded then full size) and wrote a `__block` result from
  two threads. Switched to high-quality single delivery, no resize.
- `VGSetupViewController`: the server rows were destroyed and rebuilt every
  2 s, swallowing taps and flickering switches. Rebuild only when the server
  list actually changes; corrected the HTTPS hint (8443 is the default, 443
  is the fallback).
- `VGAppDelegate`: background keep-alive no longer starts when the agent is
  stopped (links == 0).
- `stop` command now tells the operator that iOS cannot restart the app
  remotely, so the device needs a manual launch after a remote stop.
- Rebuilt `Our_version/Apps/VNCGuard-iOS.ipa` (218 KB) and re-ran
  `Work/test_ios_agent.py`: all 8 checks pass.
- Second batch after the first rebuild:
  - Downloads no longer load the whole file into memory: `runDownload` reads
    256 KiB chunks from the open handle. `sha256OfFile:` streams 1 MiB
    chunks instead of mapping the file, so a multi-GB upload does not
    pressure memory on finalise.
  - Closing a download is now serialised with the read (`@synchronized(d)`),
    and a cancelled transfer reports "canceled" rather than a read error.
  - The microphone engine is restarted after an audio interruption (phone
    call, Siri) and `mic_live_start` revives a stopped engine even when a
    subscriber already exists.
  - The silent keep-alive player also restarts after an interruption and
    re-activates the session.
  - The WebSocket transport invalidates its `NSURLSession` on every close
    path; previously each failed reconnect leaked a session that retained
    the transport as its delegate.
  - "Start agent" in the setup UI calls `reload`, so it also works when the
    agent is marked running but every server is disabled.
- Third batch:
  - `info`, `battery` and clipboard commands marshal to the main thread:
    `UIScreen`, `UIApplication.connectedScenes`, `UIDevice` and
    `UIPasteboard` are UIKit API and `info` is also called from the link's
    receive thread during the handshake.
  - `mic_video_record` without `seconds` now records a 5 s clip instead of
    silently starting a live stream; `mic_video_start` with no duration is
    still live.
  - Changing the password in the setup UI reloads the links immediately, so
    a controller/device password mismatch surfaces at once instead of at the
    next reconnect.
  - A second `screen_start` now updates the live engine's width/quality/fps
    instead of reporting values it did not apply; the consent timeout and
    `stop` also remove the content-sharing-picker observer.
  - Verified the IPA binary: `LC_LOAD_WEAK_DYLIB` for ScreenCaptureKit,
    `minos 18.0`, SDK 27.2, extension signed separately, app group in both
    entitlements.
- Final build: 220 KB IPA, no compiler warnings, protocol test still green.

## 2026-12-01 23:57 — Transfer/protocol hardening pass

- Fixed the file-download frame type: the iOS agent was sending chunks as
  T_SCREEN (2); the controller only reads T_FILE_DOWN (4). Downloads would
  have hung silently.
- Added an end-to-end transfer test (fake iOS agent): a 768 KB download is
  reassembled through T_FILE_DOWN frames and a 512 KB upload arrives through
  T_FILE_UP frames with the controller's acks. Both pass.
- Made AES-GCM sealing and sending atomic in `VGLink`; concurrent screen and
  JSON sends could otherwise reuse a nonce or arrive out of order.
- Locked the screen/camera subscriber lists against concurrent mutation.
- Fixed Core Location: `CLLocationManager` was created on a background queue
  with no run loop, so callbacks never fired. It now lives on the main thread
  while the command waits on its worker.
- Fixed `needs_consent` data loss in the controller: `RemoteError` dropped the
  agent's response payload, so the browser never showed the iOS consent
  banner. The test now asserts the result and the event.
- Keep-alive: the silent audio loop is restarted after the microphone or the
  find-siren changes the audio session category, instead of dying silently.
- Camera: video frames are rotated to portrait and photo EXIF orientation is
  applied before JPEG encoding.
- Video: stop the movie output on timeout and honour
  `AVErrorRecordingSuccessfullyFinishedKey`.
- Setup UI: status timer restarts when the view reappears; port 80/8080
  selects HTTP and 9443 selects raw TCP.
- Aligned the OS field: the agent now sends both `os` and `ios`, and the
  controller accepts either.

## 2026-12-01 23:48 — iOS build works, controller speaks iOS

- All 22 app sources compile with system clang 23 against iPhoneOS27.2.sdk
  and link with Apple `ld64`; IPA built at
  `Our_version/Apps/VNCGuard-iOS.ipa` (~157 KB).
- Added `VGPlatformVersion.m`: the Linux host has no `libclang_rt.ios.a`, so
  the one compiler-rt symbol `___isPlatformVersionAtLeast` is implemented
  with `NSProcessInfo` to back `@available` checks.
- Added the ReplayKit broadcast extension (`Sources/Broadcast/`,
  `Resources/Broadcast-Info.plist`, entitlements). It writes 10 fps JPEGs to
  the shared app group; the app polls and forwards them. Verified the
  packaged `.appex` is Mach-O arm64 and signed with its own entitlements.
- Fixed extension signing: ldid was signing the build copy instead of the
  copy inside `VNCGuard.app/PlugIns`.
- Controller: `status()` now reports `platform`, `os`, `caps`, `limits`;
  browser UI hides Android-only controls via `body.ios .android-only`, shows
  iOS versions in the device list/info panel, uses the app Documents folder
  as the file root, and blocks touch/typing with an explicit iOS hint.
- End-to-end test `Work/test_ios_agent.py` (fake iOS agent + controller + UI
  client) passes: handshake, AES-GCM framing, platform/caps/limits
  reporting, `info` round-trip, and an unsupported `sms` error.
- JS extracted from the controller passes `node --check`.

## 2026-12-01 18:12 — Linux iOS build chain proven

- Downloaded the public `iPhoneOS27.2.sdk` (389 MB) from `xybp888/iOS-SDKs`
  into `Work/toolchain/sdks-repo/iPhoneOS27.2.sdk`.
- Downloaded the L1ghtmann Linux iOS toolchain (clang 11 + `ldid` + Apple
  `ld64`) into `Work/toolchain/theos/toolchain/linux/iphone`.
- Found that clang 11 cannot build the iOS 27 SDK module maps
  (`_DarwinFoundation1`, `Foundation` module failures). **System clang 23
  compiles the SDK cleanly.**
- Verified the working combination:
  - compile: `/usr/bin/clang -target arm64-apple-ios18.0 -isysroot
    <iPhoneOS27.2.sdk> -fobjc-arc -fmodules`
  - link: `-fuse-ld=<theos>/toolchain/linux/iphone/bin/ld`
  - result: `Mach-O 64-bit arm64 executable` (67 KB test app).
- This means an **unsigned IPA can be built on this Linux machine**; the user
  only has to re-sign it (AltStore/Sideloadly/TrollStore).

## 2026-12-01 18:08 — Reference IPA analysis

- `air_mirror.ipa`: audio background mode, WebRTC, camera/mic/photo; no
  broadcast extension.
- `cast_airdroid.ipa`: audio background mode, `Broadcast.appex`
  (`com.apple.broadcast-services-upload`), WebRTC, Starscream, MQTT.
- `airdroid_fileshare.ipa`: document types + share extension.
- `easy_shell.ipa` / `shell_ssh.ipa`: SSH clients; ShellFish uses audio,
  fetch, location, processing and remote-notification background modes.
- All main binaries are FairPlay-encrypted (`cryptid=1`), so only metadata,
  strings and linked frameworks are readable.

## 2026-12-01 18:05 — Project inspection

- `Our_version/vnc_controll.py` is byte-identical to the Android controller.
- `Our_version/Source_code/` and `Apps/` are empty.
- No Swift/Xcode toolchain was installed; no iOS SDK.
- Created `Progress/00-START-HERE.md` and `01-FEASIBILITY.md`.

## 2026-12-01 17:58 — User todo received

- Build a 1:1 iOS version of the Android VNC/parental-control system.
- One controller must control both Android and iPhone.
- Keep all work inside `VNC_For_IOS/`; `NEED_help/` and `Parental_Control/`
  are read-only references.
