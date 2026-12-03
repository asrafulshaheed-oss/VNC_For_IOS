# Architecture

Last updated: 2026-12-02 00:05

## Shape of the system

```
controller (Linux/macOS/Windows)            phone
┌────────────────────────────┐              ┌──────────────────────────────┐
│ vnc_controll.py            │  wss/ws/tcp  │ VNCGuard.app                 │
│  • HTTPS server :8443      │◄────────────►│  VGAgent                     │
│  • browser UI (same page)  │  vncguard.v1 │   ├─ VGLink (one per server) │
│  • AgentConn per device    │              │   │   └─ VGTransport         │
│  • file download/upload    │              │   ├─ VGCommandDispatcher     │
└────────────────────────────┘              │   │   ├─ VGScreen           │
                                            │   │   ├─ VGCamera           │
                                            │   │   ├─ VGAudio / VGVideo  │
                                            │   │   ├─ VGFiles/Transfers  │
                                            │   │   └─ VGSystem / VGFind  │
                                            │   └─ VGConfig (keychain +  │
                                            │       NSUserDefaults)      │
                                            └──────────────────────────────┘
```

The controller is shared with the Android agent. It decides what to show from
the `platform`, `caps` and `limits` fields in the agent's `hello`.

## Source map (iOS app)

| Path | Responsibility |
| --- | --- |
| `Sources/Core/VGCrypto.{h,m}` | PBKDF2, HMAC, HKDF, AES-256-GCM, SHA-256, base64/hex |
| `Sources/Core/VGConfig.{h,m}` | servers (max 5), keychain password, instance id, prefs |
| `Sources/Core/VGTransport.{h,m}` | `VGWebSocketTransport` (NSURLSession, TLS pinning) and `VGTCPTransport` (BSD sockets, length-prefixed frames) |
| `Sources/Core/VGLink.{h,m}` | handshake, AES-GCM framing, heartbeat, endpoint failover, 1 s reconnect |
| `Sources/Core/VGPlatformVersion.m` | `___isPlatformVersionAtLeast` shim for the Linux toolchain |
| `Sources/App/VGAgent.m` | owns links + dispatchers, fans events out, reload/stop |
| `Sources/App/VGCommandDispatcher.m` | command table, fast paths, unsupported answers |
| `Sources/App/VGAppDelegate.m` | launch, background task, keep-alive on background |
| `Sources/App/VGSceneDelegate.m` | window + setup view controller |
| `Sources/App/VGSetupViewController.m` | status, password, servers, permission buttons |
| `Sources/App/VGKeepAlive.m` | silent audio loop that keeps the process alive |
| `Sources/Features/VGScreen.m` | ScreenCaptureKit (iOS 27+) and ReplayKit relay (18–26) |
| `Sources/Features/VGCamera.m` | interval camera stream and still capture |
| `Sources/Features/VGAudio.m` | 16 kHz mono PCM live stream and WAV recording |
| `Sources/Features/VGVideo.m` | MP4 camera+mic recording |
| `Sources/Features/VGFiles.m` | sandbox file browser, ZIP writer, search |
| `Sources/Features/VGTransfers.m` | chunked upload (`.vncguard-part`) and download |
| `Sources/Features/VGSystem.m` | battery, permissions, contacts, location, apps, clipboard, photos, vibrate |
| `Sources/Features/VGFind.m` | siren + vibration |
| `Sources/Features/VGDeviceInfo.m` | `info` payload, capabilities, limits |
| `Sources/Features/VGImage.m` | JPEG encode with orientation and downscale |
| `Sources/Broadcast/VGBroadcastSampleHandler.m` | ReplayKit upload extension; writes JPEGs to the app group |

## Threading model

- **Link receive**: one serial queue per transport. JSON is handed to the
  dispatcher; binary file chunks go straight to `VGTransfers`.
- **Commands**: a concurrent queue with 8 permits (`kVGWorkers`). A command
  that blocks (location, recordings, transfers) holds one permit; excess
  commands get `busy` immediately rather than queueing without bound.
- **Fast paths** run on the receive thread: `screen_ack`, `file_put`,
  `file_get`, `file_end`, `file_cancel`, `ping`, `cancel`. They must not
  block.
- **Main queue**: UI, `AVAudioSession` changes, the silent keep-alive player,
  Core Location manager creation, ScreenCaptureKit consent, photo/contacts
  permission prompts.
- **Locks**: `VGLink.sendLock` serialises seal+send (nonce order);
  `@synchronized(self)` guards screen/camera subscriber lists;
  `VGAudio.lock` guards the PCM ring buffer and recording state;
  `VGConfig` `@synchronized` guards the server list.

## Link state machine

```
stopped ──start──► connecting ──open──► authing ──hello_ack──► ready
                        │                  │                     │
                        │ fail             │ auth error          │ close/timeout
                        ▼                  ▼                     ▼
                    retry_wait ◄───────────┴──────────── disconnected
                        │ 1 s (30 s after an auth failure)
                        └──► connecting (next endpoint)
```

- Endpoint order comes from `VGServer.endpointCandidates`: the configured
  type/port first, then 443/8443/8080/9443 depending on the type. The last
  successful index is remembered in `NSUserDefaults` per server id.
- After a *ready* connection drops, the same endpoint is retried; while still
  connecting, the next candidate is tried.
- Heartbeat: ping every 10 s; if nothing is received for 45 s the link is
  torn down and retried.
- `pendingReason` preserves the real error (handshake timeout, auth failed,
  encrypted frame rejected) instead of the transport's generic "closed".

## Capture paths

### Screen, iOS 27+
`screen_start` → `VGScreenEngine` → `SCContentSharingPicker` (user picks the
display) → `SCStream` at up to 10 fps → `CIImage` → `CGImage` → JPEG at
`max_width` (default 960) → `VGScreen.deliverJPEG` → type 2 frames to each
subscriber, credit window 2, acked with `screen_ack`.

### Screen, iOS 18–26
`screen_start` starts a 10 Hz timer that reads JPEGs from
`group.com.vncguard.ios/frames`. The ReplayKit upload extension writes
`<ms>-<seq>-<w>-<h>.jpg` there (keeps the newest 4). The user must start the
broadcast from Control Center; this path needs the app group entitlement,
which ad-hoc/TrollStore installs honour and plain free-account sideloads do
not.

### Camera
`camera_render_start` → `AVCaptureSession` 1280×720, BGRA, portrait
rotation → downscale to `max_width` (default 960) → JPEG at `quality`
(default 60) → type 2 frames, rate-limited by `interval_ms` (default 1000).
`camera` takes a still through `AVCapturePhotoOutput` and returns
`jpeg_b64`.

### Microphone
`mic_live_start` → `AVAudioEngine` input tap → `AVAudioConverter` to
16 kHz/16-bit/mono → 40 ms (1280 B) chunks → type 8 frames
`[rate:2][ch:1][bits:1][pcm]`. `mic_record` buffers the same PCM and writes a
WAV into `Caches/recordings`, then returns its path so the controller can
download and delete it.

### Video
`mic_video_record` (or `mic_video_start` with `seconds > 0`) records
camera+mic to `Caches/recordings/video-*.mp4` with `AVCaptureMovieFileOutput`.

## File access

`VGFiles.resolve:` maps `~`, relative paths and absolute paths into
`NSHomeDirectory()` and rejects anything that canonicalises outside it.
Writes create parent directories. Uploads land in `<dest>.vncguard-part`
until `file_end` verifies size (and SHA-256 when supplied) and renames them.
Downloads stream from a mapped `NSData` in 256 KiB chunks with a 4-chunk ack
window.

## Persistence

- Password: keychain item `com.vncguard.ios.auth`, accessible after first
  unlock, device-only. Never stored in `NSUserDefaults`.
- Servers, instance id, device name, keep-alive/auto-start flags:
  `NSUserDefaults`.
- Recordings and received files: app container (`Documents`, `Caches`).
- No state lives outside the app container or the keychain.

## Known architectural limits

- iOS suspends apps without an active background mode. The silent audio loop
  is what keeps links alive in the background; if the user turns keep-alive
  off (or iOS kills the audio session), the agent reconnects when the app is
  opened again.
- No boot start, no icon hiding, no uninstall protection, no cross-app input,
  no SMS/call log/notification access. These are OS rules, not TODO items.
