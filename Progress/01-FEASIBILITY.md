# iOS feasibility matrix

Last updated: 2026-12-01 18:10

Legend: **YES** public API, **CONSENT** needs a visible user action,
**LIMITED** partial data/function, **NO** impossible for a normal app.

| Android feature | iOS status | API / reason |
|---|---|---|
| Screen mirror (live) | YES on iOS 27; CONSENT | ScreenCaptureKit + `SCContentSharingPicker`, `screen-capture` background mode. On iOS 18–26: ReplayKit Broadcast Upload extension, user starts from Control Center. |
| Remote touch / keyboard | NO | No public touch-injection API. Accessibility APIs only expose the app's own UI. `Control Nearby Device` is a user-driven Accessibility feature, not an app API. |
| Screenshot | YES (while capture active) | `SCScreenshotManager` on the active stream; otherwise only the app's own windows. |
| Screen render interval | YES | `SCStreamConfiguration.minimumFrameInterval` + JPEG throttle. |
| Camera render / photo | LIMITED | `AVCaptureSession`; camera stops when the app is backgrounded. Needs foreground. |
| Camera + mic video | LIMITED | Same camera limit; audio can continue in background. |
| Mic live / record | YES | `AVAudioSession` `.playAndRecord` + `audio` background mode; PCM 16 kHz mono. |
| Files (browse/upload/download) | LIMITED | App sandbox + Files app. `Documents/` is the shared root. No `/sdcard`, no other apps. |
| Folder download | YES | App builds a ZIP in `Documents/` and sends it. |
| Photos | YES (permission) | `PHPhotoLibrary` read/add. |
| Contacts | YES (permission) | `CNContactStore`. |
| SMS read/send | NO | No public SMS database or send API. `MFMessageComposeViewController` only opens a user-composed sheet. |
| Call log | NO | No public API. |
| Notifications (read others) | NO | Only the app's own notifications via Notification Service Extension. |
| Notification send | YES | `UNUserNotificationCenter` local notification. |
| Shell / PTY | NO (real); LIMITED (virtual) | iOS forbids `fork`/`exec` and system binaries. The app offers a restricted file-shell over `Documents/` (`ls`, `cd`, `cat`, `mkdir`, …) and documents that real shells require SSH to another host. |
| Installed apps | LIMITED | Only URL schemes declared in `LSApplicationQueriesSchemes` (max 50), via `canOpenURL`. No full inventory. |
| App install/uninstall | NO | No public API. MDM can install/remove managed apps. |
| Input injection (tap/swipe/key) | NO | Same as remote touch. |
| Clipboard get/set | LIMITED | `UIPasteboard`; iOS 16+ shows a paste prompt when reading another app's clipboard. |
| Open URL | YES | `UIApplication.open`. |
| Location | YES (permission) | CoreLocation; background with Always authorization. |
| Find device sound | YES | `AVAudioPlayer` in `.playback` (ignores silent switch) + vibration. Volume is the app's, not the system's. |
| Volume / brightness | LIMITED | Brightness yes (`UIScreen.brightness`); system volume has no public setter (`MPVolumeView` workaround only). |
| Wi-Fi / mobile data toggle | NO | No public API. |
| Lock / wipe / reboot | NO | Device admin does not exist on iOS. MDM only. |
| Device owner | NO | iOS uses MDM/DEP supervision, not an in-app owner. |
| Hide icon / stealth | NO | SpringBoard controls icons. The app can use a neutral name/icon; it cannot hide itself. |
| Uninstall protection | NO | Only supervised MDM with `allowAppRemoval=false`. |
| Auto-start after reboot | NO | Third-party apps are not launched at boot. Background audio/location can keep a running process alive; BGTaskScheduler is opportunistic. |
| Persistent connection | LIMITED | While the app is running (background audio), reconnect every 1 s. After suspension/reboot, reconnect on next launch/wake. |
| Multiple servers | YES | Same JSON list in `NSUserDefaults`, same 5-server limit. |

## Evidence from the reference IPAs

- **AirDroid Cast** (`cast_airdroid.ipa`): `UIBackgroundModes = audio`; embedded
  `Broadcast.appex` with `com.apple.broadcast-services-upload`; links
  WebRTC, Starscream (WebSocket), CocoaMQTT, OpenSSL. This is the canonical
  screen-cast architecture on iOS 12–26.
- **AirMirror** (`air_mirror.ipa`): `UIBackgroundModes = audio`; WebRTC;
  camera/mic/photo usage strings; no broadcast extension (it is primarily a
  viewer/receiver).
- **AirDroid** (`airdroid_fileshare.ipa`): document types, share extension,
  local-network usage string; file transfer via the Files/share sheet.
- **Easy SSH / ShellFish**: SSH clients. ShellFish declares `audio`, `fetch`,
  `location`, `processing`, `remote-notification` background modes and ships a
  File Provider extension; it does **not** run a local shell. This confirms the
  only real shell on iOS is a network shell to another machine.
- **WhatsApp**: `BroadcastUploadExtension` for screen sharing in calls;
  Notification Service/Content extensions for its own notifications only.

## iOS 27 change

Apple's ScreenCaptureKit documentation (fetched 2026-12-01) says:

> "ScreenCaptureKit replaces ReplayKit for screen streaming and mirroring. A
> broadcast extension is no longer necessary."

and the iOS sample declares `screen-capture` in `UIBackgroundModes` "so the
stream survives backgrounding for full-display capture." This is why the app
targets iOS 27 for the best experience while keeping the ReplayKit fallback
for 18.7.12 and 26.7.3.
