#!/usr/bin/env python3
import io

P = "/home/boss/Music/VNC_For_Android/VNC_For_IOS/Progress/05-WORKLOG.md"
s = io.open(P, encoding="utf-8").read()
anchor = "\n## 2026-12-01 23:48 — iOS build works, controller speaks iOS"
entry = """## 2026-12-01 23:57 — Transfer/protocol hardening pass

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

"""
assert s.count(anchor) == 1
s = s.replace(anchor, "\n" + entry + anchor.lstrip("\n"), 1)
io.open(P, "w", encoding="utf-8").write(s)
print("worklog updated")
