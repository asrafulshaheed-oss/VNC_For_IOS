# Bugs and limitations

Last updated: 2026-12-03 17:00 (UTC+6)

Severity: **S1** blocks the app · **S2** wrong behaviour, workaround exists ·
**S3** cosmetic/doc · **LIMIT** platform or simulator limit, not a code bug.

| # | Sev | Status | What |
|---|---|---|---|
| 1 | S1 | **FIXED (simulator only)** | Keychain `SecItemAdd -34018` on the Revyl simulator. Simulator-only container fallback added; device still uses Keychain. |
| 2 | S3 | **FIXED (doc)** | `Progress/04-BUILD.md` re-zip path was one `..` short. |
| 3 | LIMIT | open | Simulator battery reports `level: -1`, `status: 0`. Verify on hardware. |
| 4 | LIMIT | open | Simulator self-test `keychain` check fails for `-34018`. Must pass on a signed device build. |
| 5 | S1 | **FIXED + VERIFIED** | App crashed on every non-empty download. Replaced the chunk-window `dispatch_semaphore_t` with `NSCondition`. |
| 6 | S2 | **FIXED + VERIFIED (simulator)** | `screen_start` now fails fast with "screen capture is not available on this device" in <1 s when ScreenCaptureKit is absent; no 120 s wait, no subscriber leak. |
| 7 | S2 | **FIXED + VERIFIED (simulator)** | `camera_render_start` / `mic_video_start` now return `no camera`; no false `ok:true`, no stray mic. |
| 8 | S3 | **FIXED (code)** | Photo export writes the original HEIC bytes even when the caller asks for `.jpg`; reply now also carries `uti` + `ext` (`Features/VGSystem.m:387`). Not re-checked on device (this simulator has no photos). |
| 9 | S3 | **FIXED (code)** | Contacts labels `_$!<X>!$_` are now normalized generically, not just Mobile/Home/Work (`Features/VGSystem.m:198`). The current simulator has no contacts to re-check. |
| 10 | LIMIT | open | Simulator `render_start` uses the **self-window** fallback (no ScreenCaptureKit + no app group); it captures only the VNC Guard window. Whole-screen capture is **HARDWARE** and always needs a one-time user consent. |
| 11 | S3 | **FIXED** | The "Always location" prompt appeared before setup. It is now deferred until a password is saved (`VGBackground refresh` from `VGSetupViewController`). |
| 12 | LIMIT | open | `bg_status` shows `push=none`; the APNs client is implemented but inert without an `aps-environment` entitlement + key. Wiring it is `04-NEXT-STEPS.md` P2. |
| 13 | S1 | **FIXED + VERIFIED** | Uploads larger than ~2 MiB hung for the full 900 s timeout and dropped the agent link (observed at 4 MiB). Root cause is not the file code: the controller→agent leg of the public Funnel carries only **~25–40 KB/s** regardless of chunk size or window (measured 8 KiB … 1 MiB payloads; RTT stays flat, so it is burst loss, not queueing). Fix: `UploadState` records the last ack advance, `wait_for(..., stall_after=45)` raises `UploadStalled`, and `upload()` retries once with `file_put {offset:-1}` so the agent continues its `.vncguard-part` file; a second stall returns `upload stalled at N of M bytes`. Covered by a protocol-suite case (mock drops acks) and **verified on device**. |
| 14 | LIMIT | open | Upload throughput through the Tailscale Funnel is ~25–40 KB/s while download is ~690 KB/s. The limit is on the Funnel's inbound leg (frame shape and window make no difference: 256K×4, 64K×4, 32K×2, 16K×4 all land in the same band). **Verified end state:** 4 MiB uploads in 131–153 s, sha256-verified, link intact. New controller flags `--upload-chunk/--upload-window/--upload-stall` tune the window; nothing recovers the rate. A LAN/tailnet-direct path or a non-Funnel port should be much faster — untested. |

> **No new blocking bugs** were found in the background/reboot or screen-render
> work.
>
> **Hardening observation (not a bug):** the public Funnel accepts unlimited
> unauthenticated `/agent` connections; a client with a wrong password (a
> Xiaomi phone, `24090RA29G`, observed every ~15–30 s) is rejected before any
> command runs and closes immediately, but nothing throttles repeat attempts.
> Suggested mitigation if it ever matters: per-source-IP cap on *concurrent
> unauthenticated* handshakes (e.g. 4) plus a short exponential backoff after
> repeated failures. Not implemented — the controller's only transport path
> deserves its own verification round. #3/#4 remain hardware-only Keychain/battery limits; #8/#9 are cosmetic.
> Rows 10 and 12 are documented **platform limits**, not defects.

## 1. Keychain `-34018` on the cloud simulator

**Symptom:** after typing the password twice and tapping **Set password**, an
alert says *Could not save the key in the Keychain*. Status stays
`password: not set`, so the agent cannot start.

**Cause:** the simulator `.app` is built on Linux and ad-hoc signed with
`rcodesign`. It carries no `application-identifier` /
`keychain-access-groups` entitlement, so the simulator's securityd refuses
`SecItemAdd` with `-34018`.

Signing the simulator bundle with hand-written entitlements made the app
**crash at launch** (SpringBoard `FBSOpenApplicationServiceErrorDomain`), so
that route is a dead end. See `01-TEST-LOG.md`.

**Fix:** `Sources/Core/VGConfig.m` has a `#if TARGET_OS_SIMULATOR` branch:

- `authKey` falls back to `Library/Application Support/VNCGuard/auth-key.bin`
  when the Keychain read fails;
- `setPassword:` writes that 32-byte file when `SecItemAdd` fails;
- `clearPassword` deletes it.

The file is inside the app container. Device builds compile this branch out:
they still use the Keychain only, so **the IPA is unchanged by this fix**.

**Verified:** password saved, agent connected, `selftest` 14/15 (only the
keychain probe fails, #4).

**Still to do:** on real hardware, confirm `password: set` and the `selftest`
keychain check pass with the signed IPA.

## 5. S1 — app crash on every non-empty download (FIXED + VERIFIED)

**Symptom:** `file_get` or any UI download of a file with at least one byte
killed the app. The controller logged `device disconnected: ... (EOFError:
peer closed)`. A 0-byte file downloaded fine and kept the link up.

**Root cause:** `VGTransfers.runDownload` used a `dispatch_semaphore_create(4)`
window and `VGDownload` was released while unacknowledged chunk slots remained.
`dispatch_semaphore_dispose` deliberately crashes in that case:
`DISPATCH_CLIENT_CRASH("Semaphore object deallocated while in use")`.
Because the crash happens in libdispatch teardown, there is no ObjC close
callback and no crash line in OSLog.

**Not simulator-specific:** the same assertion exists on iOS hardware, so
every real download of a non-empty file would terminate the app.

**Fix:** `VGDownload.window` is now an `NSCondition` with an integer token
count (`windowTokens`). `takeWindow:` waits up to 30 s with
`waitUntilDate:`; `onJson:` returns a token and broadcasts on each chunk ack;
`cancelDownload:` marks canceled and broadcasts. Late acks are ignored because
the finished transfer is already removed from `downloads`.

**Verification (done):** clean build, no debug probes. `file_get hello.txt`
(54 B) and the UI path for **1 MiB** and a **folder ZIP** all downloaded
byte-identically; the app stayed connected. `run_checks.sh` protocol suite
passes, including 768 KB download reassembly and 512 KB upload.

## 6. S2 — `screen_start` fail-slow / misleading when ScreenCaptureKit is absent

**Status: FIXED + VERIFIED 2026-12-03 15:34.** Applied the guard below in
`Sources/Features/VGScreen.m` `start:forLink:` (before the subscriber is added).
Verified on the Revyl simulator: `screen_start {}` returns
`{ok:false, available:false, error:"screen capture is not available on this
device"}` in **0.478 s**; a second call is equally fast (no 120 s wait);
`screen_info.subscribers` stays `[]` (no leak); `screenshot` still returns
`start screen capture first`. Real capture remains HARDWARE.

**Symptom (Revyl simulator, iOS 27.0):**

- `screen_start` returns
  `{"ok":false,"needs_consent":true,"error":"approve screen capture on the device"}`.
- No system picker ever appears (checked at 1 s and 3 s; the app stays
  foreground and the hierarchy shows only the setup screen).
- `screen_info` returns `available:false`, `engine:"none"`.
- Repeating `screen_start` immediately returns the same message; a new attempt
  is only possible after ~120 s, which matches the watchdog in
  `VGScreenEngine requestConsent:`.
- No `screen consent failed` line appears in the app log ring buffer.

**Cause:** `VGScreen start:forLink:` enters the `@available(iOS 27.0, *)`
branch without checking `[VGScreen available]`. That helper is
`NSClassFromString(@"SCStream") != nil`. The Revyl iOS 27 simulator runtime
does **not** ship ScreenCaptureKit, so `available` is false, yet the code still
creates a `VGScreenEngine` and calls `SCContentSharingPicker`. The picker can
never present in that runtime, and the 120 s watchdog eventually removes the
subscriber and resets state.

**Impact:** on the simulator (and on any future/restricted iOS 27 device
without SCK) the operator waits 2 minutes and is told to approve a prompt that
cannot appear. The command still recovers, so it is S2, not S1.

**Fix (recommended, exact):** in
`Sources/Features/VGScreen.m`, in `- (NSDictionary *)start:(NSDictionary *)args forLink:(VGLink *)link`,
**before** adding the subscriber (the subscriber is currently added around
lines 318-326), add:

```objc
if (@available(iOS 27.0, *)) {
    if (![VGScreen available]) {
        return @{@"ok": @NO, @"available": @NO,
                 @"error": @"screen capture is not available on this device"};
    }
}
```

Do **not** apply this on iOS 18-26: those use the ReplayKit broadcast path.
Keep the existing `needs_consent` flow for real iOS 27 devices.

**Test after the fix:** `screen_start` must return the new error **immediately**
(< 1 s), `screen_info.available` stays false, no subscriber is left behind
(`screen_info.subscribers` empty), and a second call does not wait 120 s.
Mark screen capture **SIM-LIMIT** and re-test the picker on hardware.

## 7. S2 — camera / live A/V false success when there is no camera

**Status: FIXED + VERIFIED 2026-12-03 15:35.** Applied the synchronous device
discovery below in `Sources/Features/VGCamera.m` `start:forLink:` (after the
permission checks, before the subscriber). Verified on the Revyl simulator:
`camera`, `camera_render_start`, `mic_video_record`, `mic_video_start` all
return `{ok:false, error:"no camera"}`; after `mic_video_start` the audio meter
does **not** advance (no new packets); `mic_stop`/`mic_video_stop` still ok;
`mic_record` still produces a 64,676 B WAV. Real camera remains HARDWARE.

**Symptom (simulator, no camera hardware):**

- `camera {"facing":"back"}` → correct `{"ok":false,"error":"no camera"}`.
- `mic_video_record {"seconds":2}` → correct `no camera`.
- `camera_render_start {"facing":"back"}` → **`{"ok":true}`** (no frames).
- `mic_video_start` → **`{"ok":true}`**; it also starts live audio because the
  camera "succeeded".

**Cause:** `VGCamera start:forLink:` adds a subscriber and calls
`rebuildSession` asynchronously, then returns `ok:true`. `rebuildSession`
discovers the device on `sessionQueue`, logs `no camera at position ...`, and
returns. The caller never learns.

**Impact:** the controller shows a camera stream that can never produce a
frame; `mic_video_start` leaves the microphone streaming until `mic_stop` /
`mic_video_stop`. Real iPhones always have a camera, so this is a
simulator/defensive-path bug, but a false success is still wrong.

**Fix (recommended, exact):** in
`Sources/Features/VGCamera.m`, in `- (NSDictionary *)start:args forLink:`
after the permission checks and before creating the subscriber, do the same
discovery synchronously:

```objc
AVCaptureDevicePosition pos = wantFront ? AVCaptureDevicePositionFront
                                        : AVCaptureDevicePositionBack;
AVCaptureDeviceDiscoverySession *ds =
    [AVCaptureDeviceDiscoverySession
        discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeBuiltInWideAngleCamera]
                              mediaType:AVMediaTypeVideo
                               position:pos];
if (ds.devices.firstObject == nil) {
    return @{@"ok": @NO, @"error": @"no camera"};
}
```

Then let `rebuildSession` run as before. Because the dispatcher starts audio
only after the camera reply is ok, `mic_video_start` will now fail cleanly and
will not start the mic.

**Test after the fix:** `camera`, `camera_render_start`, `mic_video_start`,
`mic_video_record` all return `no camera`; after `mic_video_start` the audio
meter must not advance (no new packets); `mic_stop` / `mic_video_stop` still ok.

## 8. Observation — photo export keeps the original HEIC bytes

`photo_export {"id":"...","path":"exported.jpg"}` writes 2,808,983 B whose
magic is `ftypheic`. The app returns the original resource data; it does not
transcode and the reply does not include the UTI. A client can still display
the image by content sniffing, but a saved `.jpg` is really HEIC.

**Suggested polish (not required for correctness):** add `"uti"` (and a
suggested extension) to the export reply and let the controller choose the
file name. Do not transcode on the phone (costly); just label it correctly.

## 9. Observation — contact labels

`VGSystem contactsWithLimit:` maps Mobile/Home/Work but leaves Apple's
`_$!<Main>!$_` label raw. Generic normalization would strip the
`_$!<` / `>!$_` wrapper and lowercase the result. Cosmetic only.

## Other verified-clean edge cases

- `file_delete` with `""`, `/`, `.`, `..` + `recursive+confirm` is refused
  ("refusing to delete the app root").
- Path traversal (`../../etc/passwd`, `/etc/passwd`, `/private/etc/passwd`)
  is refused for read, stat, write, rename and zip destination.
- `%2f` is not URL-decoded; it stays a literal file name inside `Documents`.
- `file_read` with `length: -1` or `10^9` does not crash; past-EOF reads are
  empty.
- Android-only commands return clean `unsupported` errors (full matrix in
  `01-TEST-LOG.md`).

---

## Appendix — performance & complexity review (2026-12-03 16:22)

Not bugs; these are the hot paths checked for asymptotic and constant-factor
health, since the requirement is "fast and consistent".

| Path | Design | Complexity |
|---|---|---|
| Frame crypto (`Core/VGCrypto.m`) | AES-256-CTR on the hardware AES unit; **4-bit table GHASH** (was bit-by-bit) | table build O(1) per message; GHASH O(n); measured 15→**852 MB/s** |
| TCP recv framing (`Core/VGTransport.m drainBuffer`) | parse in place, then one `replaceBytesInRange` per drain | amortized **O(n)** — each byte is shifted at most once per frame boundary, no O(n²) |
| File download (`Features/VGTransfers.m`) | 4-token sliding window with `NSCondition` acks (`kVGWindow`) | **O(n)** transfer, bounded in-flight memory (~4 chunks) |
| File read (`Features/VGFiles.m`) | 1 MiB reads, 4 MiB single-`file_read` cap with `eof` | **O(n)**; clients loop on `offset` |
| Folder zip (`Features/VGFiles.m`) | streams entries, never loads the whole folder | **O(n)** memory |
| Screen capture (`Features/VGScreen.m`) | `frameInterval` throttle (1-30 fps), JPEG quality clamp, credit window | bounded per-frame memory; no unbounded queue |
| Camera (`Features/VGCamera.m`) | serial session queue, generation counter to discard stale builds | no leaked sessions; O(1) state |
| Network change (`Core/VGLink.m`) | `nw_path_monitor` signature diff to reconnect on interface loss only | O(1) per path event |
| Concurrency | 67 explicit locks/`@synchronized`/serial queues; `NSCondition` only for the transfer window | no busy-wait; waits are 30 s-bounded |

No quadratic loops, no unbounded buffers, no unbounded thread growth found in
the transfer, crypto, screen, camera or reconnect paths.

---

## Appendix — reboot / persistence: what is (and is not) possible

The owner asked why WhatsApp/Messenger "survive reboot" and pointed at
`Parental_Control/{whatspp,messenger,air_mirror,sms}.ipa`. Unpacking their
`Info.plist` (read-only) showed:

| App | Background modes | Real wake mechanism |
|---|---|---|
| WhatsApp | audio, fetch, location, processing, remote-notification, voip, bluetooth ×2 | **APNs push** (normal + PushKit VoIP) |
| Messenger | + external-accessory | **APNs push** |
| AirMirror | audio only | ReplayKit broadcast the user starts manually |
| Text Messenger (`sms.ipa`) | none | nothing — plain foreground app |

**None of them run a socket from boot.** iOS does not launch third-party apps at
boot. The app therefore implements the three legitimate substitutes:

1. **BGTaskScheduler** (`com.vncguard.ios.refresh` / `.processing`) — the same
   `fetch`/`processing` mechanism; opportunistic wake after suspension.
2. **Significant-location-change monitoring** — the only mechanism that
   genuinely relaunches a *terminated* app after a reboot. Needs "Always"
   location; armed when granted (`bg_status: location=significant`). A
   **force-quit suppresses it** until the app is reopened.
3. **APNs client** — `registerForRemoteNotifications` +
   `didReceiveRemoteNotification:` restart the agent. This is the WhatsApp
   "instant wake"; it needs an `aps-environment` entitlement + key (P2).

True boot auto-start = **MDM/supervised deployment**, not a code change.
