#!/usr/bin/env python3
import io

P = "/home/boss/Music/VNC_For_Android/VNC_For_IOS/Progress/05-WORKLOG.md"
s = io.open(P, encoding="utf-8").read()
head = "# Work log\n\nNewest first. All times local (UTC+6).\n"
idx = s.find("\n## ")
if s.startswith("# Work log"):
    s = head + s[idx + 1:]
else:
    s = head + s

entry = """## 2026-12-01 23:48 — iOS build works, controller speaks iOS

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

"""
s = s.replace(head, head + "\n" + entry, 1)
io.open(P, "w", encoding="utf-8").write(s)
print("worklog updated")
