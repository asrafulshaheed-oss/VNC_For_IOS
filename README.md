# VNC Guard for iOS

**A self-hosted remote-support and parental-control agent for iPhone, driven
by the same single-file controller as the Android build.**

VNC Guard is two small pieces that talk to each other over your own network or
your own tunnel — no cloud account, no third-party relay, no subscription:

| Piece | File | What it is |
|---|---|---|
| **Phone app** | `Our_version/Apps/VNCGuard-iOS.ipa` | An ad-hoc signed arm64 iOS agent (`com.vncguard.ios`, iOS 18+) that connects **out** to your controller and stays connected. |
| **Controller** | `Our_version/vnc_controll.py` | A single-file Python 3 program (standard library only) that listens for the phone and serves a browser UI. It drives Android devices too. |

Because the phone dials out, it works behind CGNAT, mobile data and home
routers without port-forwarding. The controller can be a laptop, a Raspberry
Pi, a VPS, or a phone running Termux — and it can show an Android phone and an
iPhone in the same device list.

> **Consent and legality.** This app can capture the screen, camera and
> microphone of an iPhone and read the files inside its own container. iOS
> will not let it inject touches into other apps, but what it can do is still
> sensitive. Install it only on devices you own or are explicitly authorised
> to manage (for example a child's phone, or a company device with written
> consent). Recording people, reading their messages, or tracking their
> location without permission is illegal in most countries. You are
> responsible for how you use it.

---

## At a glance

| | |
|---|---|
| **Phone support** | iOS 18.0 and newer — 18.7.12, 26.7.3 and 27.2.1 are the supported releases |
| **Controller** | Python 3.8+ on Linux, Windows, macOS, Termux; no pip packages required |
| **Transports** | HTTPS + WebSocket (default 8443), HTTP + WebSocket (8080), raw TCP (9443), one unified auto-detect port (4444) |
| **Encryption** | TLS on HTTPS/WSS; AES-256-GCM on plain HTTP/TCP after the password handshake |
| **Authentication** | Password chosen on the phone; HMAC challenge-response; the controller stores only a PBKDF2 verifier |
| **Reconnect** | 1-second retry while the app runs; network switch detected in milliseconds; reconnect on launch and foreground |
| **Servers per phone** | Up to 5 controllers at once |
| **Build** | `1.0.1` (build 2), arm64, ad-hoc signed IPA, 242 KB, reproducible |
| **Status** | built, packaged, protocol-tested and **run end-to-end on a cloud iPhone 18 Pro Max simulator (iOS 27.0)**; hardware-only checks are listed at the end |

**This build:**

```
Our_version/Apps/VNCGuard-iOS.ipa   247,486 bytes
  c242062bf4862ff689be317bb4bca7ac55115f37cb96e126ab0730974cd8a164
Our_version/Apps/VNCGuard-Sim.app.zip  241,761 bytes (signed simulator build)
  b726bfb8b85f3b957f1975027d8f594262ddaed96f2e5862835086a56fcd7d37
Our_version/vnc_controll.py         232,177 bytes
  e399de3fb5b0c5189414625365818fb5c2bd41bd1946bf195c057e92cd7b1b81
Work/run_checks.sh -> 47 IPA checks, 58 contract checks, 15 protocol checks
```

The IPA is **reproducible**: the link step omits the random `LC_UUID`, the
archive uses fixed timestamps and `zip -X`, so the same sources produce the
same SHA-256 on every build.

---

## What 1:1 with Android means on iOS

The wire protocol (`vncguard.v1`), the controller, the browser UI, the
password/login model, the file semantics and the reconnect behaviour are the
same. The agent implements every command iOS can implement, and answers
`unsupported` with a readable reason for the rest — the controller hides those
controls for iOS instead of showing a dead button.

The only differences are the ones the operating system imposes. A normal,
non-jailbroken app **cannot**:

- inject taps, swipes or keystrokes into other apps;
- read SMS, the call log, or other apps' notifications;
- run a real shell (`fork`/`exec` and system binaries do not exist for apps);
- install or uninstall apps, or list the full installed-app inventory;
- hide its icon, block its own uninstall, or start itself after a reboot;
- keep the camera running while it is backgrounded;
- set the system volume (brightness is allowed).

Everything else has an iOS implementation — screen capture, microphone, file
and folder transfer, contacts, location, clipboard, find-device siren,
open-URL, photos, battery/device info. The detailed matrix is below.

---

## Quick start

### 1. Start the controller

```bash
cd Our_version
python3 vnc_controll.py --all
```

The first run asks for the password **you will set on the phone** and stores
only a derived verifier (`vnc_controll_data/controller-auth.json`). Later runs
need no password at all.

The banner prints the addresses to use, for example:

```
HTTPS  host = 192.168.1.20   port = 8443
HTTP   host = 192.168.1.20   port = 8080
TCP    host = 192.168.1.20   port = 9443
UNIFIED host = 192.168.1.20  port = 4444
```

### 2. Install the app

The IPA is built and signed on Linux with `ldid` (ad-hoc). A stock iPhone will
not install it unchanged — pick one of these:

- **TrollStore / jailbroken device** (iOS 18.x where TrollStore is supported):
  open `Our_version/Apps/VNCGuard-iOS.ipa` and install.
- **AltStore / Sideloadly** (stock iOS 18–27): the tool re-signs the IPA with
  your Apple ID. A free account expires after 7 days and does **not** carry
  App Groups; a paid account keeps the group used by the 18–26 broadcast
  extension.
- **Xcode 27**: open `Our_version/Source_code/ios`, set your team and a unique
  bundle id, add the `group.com.vncguard.ios` App Group to both targets, and
  run on the device.

See *Troubleshooting* if iOS says the developer is untrusted.

### 3. Set the password and add the server

On first launch the app asks you to choose a password (at least 4 characters,
twice). Then, on the setup screen:

1. Tap **Add server**.
2. Choose `https` (recommended), enter the controller's IP/host and port
   `8443`.
3. If the controller uses its auto-generated certificate, turn on
   **Accept any TLS certificate** (or paste the SHA-256 pin printed by the
   controller).
4. Tap **Save**, then **Start agent**. iOS asks for Local Network, Camera,
   Microphone, Photos, Contacts and Location the first time each is used —
   allow what you need.

The phone appears in the controller's `devices` list within a second or two.

### 4. Open the browser UI

On the controller machine (or any machine that can reach it):

```
http://192.168.1.20:8080/
```

Select the iPhone. The **Screen** tab starts a capture session: on iOS 27 the
phone shows the system **screen-sharing picker**, and on iOS 18–26 you start
the **broadcast** from Control Center (the app's extension receives the
frames). The page is **view-only on iOS** — iOS has no touch injection — and
the File, Device and Messages tabs work as described below.

---

<details>
<summary><b>📊 Feature matrix: Android vs iOS</b></summary>

| Android capability | iOS | How / why |
|---|---|---|
| Live screen stream | **YES**, consent | ScreenCaptureKit on 27+, ReplayKit broadcast on 18–26 |
| Silent screenshot render every N s | **YES** | the same capture stream, throttled to the interval |
| Remote tap / swipe / keyboard | **NO** | no public touch-injection API |
| Screenshot | **YES** | while a capture session is active |
| Camera photo / interval render | **LIMITED** | `AVCaptureSession`, foreground only |
| Camera + mic video (MP4) | **LIMITED** | camera foreground, audio continues in background |
| Mic live / WAV record | **YES** | 16 kHz mono PCM, background audio allowed |
| File browse / upload / download | **YES** | app `Documents/` sandbox, resumable, SHA-256 |
| Folder upload / download (ZIP) | **YES** | nested tree recreated; stored ZIP built on the phone |
| Photos import / export | **YES**, permission | `PHPhotoLibrary` |
| Contacts | **YES**, permission | `CNContactStore` |
| SMS / call log / others' notifications | **NO** | no public API |
| Local notification | **YES** | `UNUserNotificationCenter` |
| Shell / PTY | **NO** | restricted virtual file shell over `Documents/` only |
| Apps list / open | **LIMITED** | declared URL schemes via `canOpenURL` |
| Install / uninstall apps | **NO** | MDM only |
| Clipboard get / set | **LIMITED** | `UIPasteboard`; iOS shows a paste prompt on read |
| Open URL | **YES** | `UIApplication.open` |
| Location | **YES**, permission | CoreLocation |
| Find-device sound + vibrate | **YES** | playback session, ignores the silent switch |
| Volume / brightness | **LIMITED** | brightness yes, system volume no |
| Lock / wipe / reboot / admin / device owner | **NO** | MDM only |
| Hide icon / stealth / uninstall guard | **NO** | SpringBoard owns icons and removal |
| Auto-start after reboot | **NO** | iOS does not launch third-party apps at boot |
| Persistent link, 1 s retry | **LIMITED** | while running (silent audio); reconnect on launch and foreground |
| Up to 5 servers | **YES** | same JSON list and limit |

</details>

<details>
<summary><b>📱 The iOS app in detail</b></summary>

### What it does

The app keeps an encrypted outbound link to every enabled controller and
reconnects every second when a link drops. It has no analytics, no crash
reporting and no third-party SDK.

### First run

- Password setup, stored as a PBKDF2-HMAC-SHA256 verifier (never plain text);
  the agent keeps that verifier in the Keychain.
- Server list (up to 5), each with type, host, port, optional certificate pin
  and the **Accept any TLS certificate** switch.
- One **Start agent / Stop agent** control. Stopping the agent closes the
  links; starting it reconnects immediately.
- A **Permissions** section with the current status of camera, microphone,
  photos, contacts, location and notifications.

### Staying alive

- A silent audio loop under the `audio` background mode keeps the process and
  the socket alive while the app is running.
- Heartbeat: a `ping` every 10 s; a peer that stays silent for 45 s is
  considered dead and the 1 s retry loop takes over.
- When iOS changes the network (Wi-Fi to cellular), a path monitor closes the
  stale socket immediately instead of waiting for the heartbeat, and the
  normal retry reconnects on the new interface.
- If iOS suspends or kills the app, it reconnects when the app is opened
  again. There is **no boot auto-start** and no way to add one.

### Screen capture

- **iOS 27+** uses ScreenCaptureKit. `screen_start` makes the phone show the
  system `SCContentSharingPicker` — the app must be open on the phone to
  confirm; after that, capture continues in the background under the
  `screen-capture` background mode.
- **iOS 18–26** uses the ReplayKit broadcast extension. Start the broadcast
  from Control Center (Screen Recording → VNC Guard), then start the stream in
  the browser.
- `screen_start` accepts `fps`, `quality` and `max_width`; frames are JPEG.
- The stream is **view-only**: there is no input injection on iOS. Camera
  render is foreground-only; microphone and audio recording continue in the
  background.
- If the phone has not granted capture, the command returns
  `needs_consent` and the browser shows that hint instead of hanging.

### Camera, microphone and video

- Camera photo (front/back) and interval render, while the app is in the
  foreground.
- Microphone live PCM to the browser, or a WAV recording saved on the phone.
- Camera + mic MP4 recording (H.264 + AAC) while the app is in the
  foreground; the file lands in `Documents/recordings/` and can be downloaded
  from the Files tab.
- Recordings are excluded from iCloud backup so long videos do not bloat the
  account.

### Permissions the app may ask for

Camera, microphone, photos (read and add), contacts, location (when in use and
always), local network, notifications. Screen capture is a separate system
consent. Anything not granted simply makes its command return an error; the
rest of the app keeps working.

### Diagnostics on the phone

Setup → **Diagnostics** → **Run self-test** runs 14 known-answer checks on the
device: SHA-256, HMAC, PBKDF2, HKDF, AES-256-GCM (including tamper rejection
and a 256 KiB message), base64/hex, JSON, files, ZIP, JPEG, Keychain, config
and device info. It shows PASS/FAIL with timings and appends the result to the
in-memory log. The same report is available from the controller (`selftest`
command and the iOS-only buttons in the Device tab).

</details>

<details>
<summary><b>🖥️ The controller in detail</b></summary>

### Requirements

- Python 3.8 or newer. Standard library only; `cryptography` is used
  automatically if installed (faster AES-GCM for HTTP/TCP).
- No database, no service file, no root. One process, one data directory.
- HTTPS needs the `openssl` binary once, to create the self-signed
  certificate. Without it, run `--http` or `--tcp` (the link is still
  AES-256-GCM encrypted at the application layer).

### Command line

```bash
python3 vnc_controll.py --all                 # everything (recommended)
python3 vnc_controll.py --https               # 8443 only
python3 vnc_controll.py --http --port 8080    # HTTP only
python3 vnc_controll.py --tcp                 # raw TCP 9443
python3 vnc_controll.py --unified --unified-port 4444
python3 vnc_controll.py --all --no-terminal   # headless / background
python3 vnc_controll.py --all --open-browser
```

| Flag | Meaning |
|---|---|
| `--password` | Enrol the controller key once (or `VNCGUARD_PASSWORD`). Later runs read the saved verifier. |
| `--https` / `--http` / `--tcp` / `--unified` / `--all` | Which listeners to start. |
| `--host` | Bind address, default `0.0.0.0`. Use `127.0.0.1` behind a tunnel. |
| `--https-port` / `--http-port` / `--tcp-port` / `--unified-port` | Ports, defaults 8443 / 8080 / 9443 / 4444. `0` picks a free port. |
| `--cert` / `--key` | Your own TLS certificate instead of the self-signed one. |
| `--data-dir` | Where keys, certificates and downloads live. Default `vnc_controll_data/`. |
| `--no-terminal` | Do not read terminal commands (systemd, Docker, `&`). |
| `--open-browser` | Open the UI after the listeners are up. |
| `--verbose` | More logging. |

If a port is busy the controller moves to the next free one and prints the
real port.

### Terminal commands (iOS)

| Command | iOS behaviour |
|---|---|
| `devices`, `use`, `info` | yes |
| `screen [fps] [quality]`, `stopscreen` | view-only stream; needs consent |
| `render [sec] [q]`, `renderstop` | view-only screenshot stream |
| `tap`, `swipe`, `key`, `text` | `unsupported` — no input injection |
| `shell`, `term` | restricted virtual file shell over `Documents/` |
| `ls [path]`, `get`, `put` | yes, within the app container |
| `shot` / `screenshot` | while a capture session is active |
| `camera`, `camera-render`, `camera-renderstop` | foreground only |
| `mic-live`, `mic-stop`, `mic-record`, `mic-video-*` | yes |
| `ring`, `ring-stop`, `vibrate` | yes |
| `search <query> [root]` | names and contents under `Documents/` |
| `loc`, `contacts` | yes, with permission |
| `sms`, `calls`, `notif` | `unsupported` on iOS |
| `apps`, `open <scheme>` | limited list / open a URL |
| `install`, `uninstall` | `unsupported` |
| `servers`, `addserver`, `password`, `restart`, `stopagent` | yes |
| `hide`, `stealth`, `guard` | `unsupported` |
| `selftest`, `log` | iOS diagnostics (also in the Device tab) |
| `raw <command> <json>`, `help`, `quit` | yes |

`quit` (and the **Quit** button, and Ctrl+C) stops **only the controller**.
The phone notices the closed socket and keeps retrying every second until the
controller comes back.

### Browser UI for an iOS device

| Tab | What you can do |
|---|---|
| **Screen** | Live view with fps/quality/max-width, Start render (view only), camera render, microphone live/record, camera + mic live/record, Find device. Click/drag input is hidden for iOS. |
| **Files** | Browse, search names or contents, upload files, **upload a whole folder**, download files, **download a folder** (save as ZIP or unpack), new folder, rename, delete. |
| **Apps** | Open a declared URL scheme; the Android install/uninstall buttons are hidden. |
| **Messages** | Contacts search and list; SMS and call-log panels are hidden. |
| **Device** | Battery, Wi-Fi, location, permissions, brightness, clipboard, screenshots, camera, **Self-test**, **Device log**. Android-only admin/owner/volume controls are hidden. |
| **Settings** | Servers, password, agent start/stop. |
| **Raw** | Send any JSON command and see the reply. |

### Where files go

```
vnc_controll_data/
├── controller-auth.json     PBKDF2 verifier (0600) — no plaintext password
├── controller-cert.pem      auto-generated TLS certificate
├── controller-key.pem       TLS private key
├── controller.pid           running instance
└── downloads/<device>/      screenshots, camera photos, downloads,
                             recordings copied from the phone
```

On the phone the shared root is the app's `Documents/` folder, visible in the
Files app (the app declares `UIFileSharingEnabled`). An upload without an
explicit path lands as `Documents/<name>`; a folder upload keeps its whole
relative path.

</details>

<details>
<summary><b>📁 Files and folders</b></summary>

- **Any file type, any size.** Transfers are chunked (256 KiB), flow
  controlled and resumable; a dropped link resumes from the last acknowledged
  offset.
- **Upload** from the Files tab (multiple files) or drag-and-drop.
- **Upload a folder**: the picker sends every file with its relative path and
  the agent creates the missing parents, so a nested tree arrives intact.
- **Download a folder**: the phone builds a stored ZIP in one pass (each file
  read once, CRC in a trailing data descriptor), the controller downloads that
  single stream, then either saves the zip or unpacks it. Empty folders are
  preserved.
- **SHA-256** of every upload is computed while the body is streamed to the
  staging file, and verified before the file is renamed into place.
- Downloads land in `vnc_controll_data/downloads/<device>/` and are served at
  `/downloads/...` for the browser.
- Photos can be exported from the photo library into `Documents/` (with
  permission) and downloaded from there.

</details>

<details>
<summary><b>🔐 Security model</b></summary>

1. **Password lives on the phone.** The controller derives a
   PBKDF2-HMAC-SHA256 verifier (120,000 iterations, salt `vncguard-auth-v1`)
   and stores only that. A stolen controller disk does not reveal the
   password.
2. **Challenge-response.** The phone proves knowledge of the password with an
   HMAC over a random challenge; the password is never sent.
3. **Session encryption.** Both sides derive a session key with HKDF
   (`vncguard-session-v1`). HTTPS/WSS uses TLS; plain HTTP/TCP wraps every
   frame in AES-256-GCM with a per-direction counter nonce.
4. **Certificate pinning.** The controller prints its TLS SHA-256 pin. Paste
   it in the app, or use **Accept any TLS certificate** for a LAN-only setup.
5. **Keychain.** The agent keeps its password verifier in the iOS Keychain;
   the server list and UI settings live in `NSUserDefaults`.
6. **No cloud.** There is no account, no telemetry and no relay. Traffic goes
   only between your phone and your controller (or through a tunnel you run).

**The browser UI has no login.** Anyone who can reach the controller's port can
control the phone. Run it on a trusted LAN, bind it to `127.0.0.1` behind a
tunnel, or firewall the ports. Do not expose 8080/8443/4444 to the public
internet without TLS and a strong password.

</details>

<details>
<summary><b>🌍 Connecting over the internet</b></summary>

The phone connects out, so any tunnel that forwards TCP works. Recommended:

- **Tailscale** (private): install Tailscale on the controller and phone, then
  add the controller's tailnet IP and port 8443. No public exposure.
- **Tailscale Funnel / Serve** (public HTTPS): map `443` to the unified port
  `4444`. The controller auto-detects TLS/HTTP/TCP on that port.
- **Cloudflare Tunnel / ngrok**: forward to `127.0.0.1:4444` and use the HTTPS
  URL they give you.

If you use a tunnel hostname with a trusted certificate, turn off **Accept any
TLS certificate** and leave the pin empty. With the controller's self-signed
certificate, accept it or paste the pin.

</details>

<details>
<summary><b>🔨 Building from source</b></summary>

Everything needed is inside `Work/toolchain/`: the iOS 27.2 SDK, Theos
`ld64`/`ldid`, and the L1ghtmann toolchain. Compilation uses the system
clang 23; linking uses Apple `ld64`.

```bash
cd Our_version/Source_code/ios
./build.sh                  # compiles, links, signs, packages
cd ../../..
```

Output: `Our_version/Apps/VNCGuard-iOS.ipa` (app + ReplayKit broadcast
extension).

Verification before shipping — no third-party Python packages:

```bash
./Work/run_checks.sh        # build + all suites (handover gate)
python3 Work/verify_ipa.py  # 47 checks on the packaged IPA
python3 Work/check_contract.py  # 58 Python <-> ObjC contract checks
python3 Work/test_ios_agent.py  # 15 protocol checks against a fake agent
```

`verify_ipa.py` parses the zip and both Mach-O files itself: arm64,
`MH_EXECUTE`, platform iOS, minimum 18.0, privacy strings, ATS, background
modes, icons and their pixel sizes, the extension's `NSExtension` wiring,
and the entitlements `ldid` actually embedded in both binaries.

`check_contract.py` catches what the compiler cannot: frame types, crypto
constants, nonce direction, every controller command the dispatcher must
handle, iOS-only UI elements, and the performance fixes (dispatch-source
heartbeat, `TCP_NODELAY`, keepalive, socket buffers, network-path monitor).

</details>

<details>
<summary><b>🩺 Troubleshooting</b></summary>

**iOS refuses to install the IPA**

- The IPA is ad-hoc signed on Linux. Use TrollStore on a supported device, or
  re-sign with AltStore/Sideloadly/Xcode.
- If iOS says *Untrusted Developer*: Settings → General → VPN & Device
  Management → your Apple ID → Trust.

**The phone does not appear in `devices`**

- Same network? Open `http://<controller-ip>:8080/health` in the phone's
  Safari.
- Firewall blocking 8443/8080/9443/4444? Open the port or use a tunnel.
- Is the server row enabled, the type/port right, and the password the same
  one the controller used on first run? A wrong password retries every 30 s.
- With a self-signed controller certificate, turn on **Accept any TLS
  certificate**.
- iOS Local Network permission must be allowed (Settings → VNC Guard → Local
  Network).

**Screen stays black or the browser says consent is needed**

- iOS 27: open VNC Guard on the phone, then confirm the system picker
  (Share Entire Display).
- iOS 18–26: start the broadcast from Control Center first.
- Cancelling the picker returns `needs_consent`; start again.
- A DRM/secure video may still appear black.

**The 18–26 broadcast never reaches the app**

- The app and the extension share `group.com.vncguard.ios`. Re-signing with a
  free Apple ID strips App Groups, so the frames cannot cross. Use a paid
  account or Xcode with the App Group enabled, or use iOS 27 with
  ScreenCaptureKit (no extension needed).

**The app stops connecting after a while**

- iOS suspended the app. Open it again; it reconnects immediately.
- Low Power Mode can suspend background audio; disable it for long sessions.
- There is no boot auto-start on iOS; open the app after a reboot.

**Uploads land in an unexpected place**

- Without a path, an upload becomes `Documents/<name>`. To target the Files
  tab's current folder, type that folder in the path box first.
- The app can only see its own `Documents/`, not other apps' data.

**HTTPS controller will not start**

- It needs the `openssl` binary to create the certificate. Install it, or run
  `--http` / `--tcp` (still AES-256-GCM encrypted).

**Port already in use**

- The controller picks the next free port and prints it in the banner.

</details>

<details>
<summary><b>⚠️ Limitations and known gaps</b></summary>

**Platform limits (cannot be fixed in code)**

- No remote input, SMS, call log, real shell, app install/uninstall, icon
  hiding, uninstall guard, boot start, or background camera.
- System volume cannot be set; brightness can.
- App inventory is limited to declared URL schemes (max 50).

**Screen**

- iOS 18–26 capture needs the user to start the broadcast; iOS 27 needs the
  picker confirmation.
- Frames are JPEG (5–15 fps typical), not H.264/WebRTC.
- Capture stops if the user stops the broadcast or revokes consent.

**Files**

- The file browser is the app sandbox (`Documents/`), not the whole device.
- Downloading a large folder needs free space for the ZIP on the phone while
  it is built.

**Verification**

- No iPhone was available in this build environment. The app compiles, links,
  packages, passes 47 IPA checks, 58 contract checks and 15 protocol checks,
  and the protocol is exercised end-to-end with a fake agent. Real-device
  checks still to do: screen capture on each iOS version, camera/mic, the
  broadcast extension with a real App Group, background survival, and
  installation with each signing method.

**Language**

- English only.

</details>

<details>
<summary><b>🗂️ Repository layout</b></summary>

```
VNC_For_IOS/
├── .gitignore                     what must never be uploaded (see below)
├── Instruction.md                 rules + workflow for future AI agents
├── README.md                      this file
├── Our_version/
│   ├── Apps/VNCGuard-iOS.ipa      signed release IPA (app + extension)
│   ├── Apps/VNCGuard-Sim.app.zip  signed simulator build (testing)
│   ├── vnc_controll.py            controller (deliverable, shared with Android)
│   └── Source_code/ios/           Objective-C/UIKit sources, resources, build.sh
├── Work/
│   ├── verify_ipa.py              IPA packaging checks
│   ├── check_contract.py          Python <-> ObjC contract checks
│   ├── test_ios_agent.py          protocol end-to-end with a fake agent
│   ├── run_checks.sh              build + all suites
│   ├── redact_secrets.py          re-runnable host/session-id scrubber
│   └── toolchain/                 iOS SDK, ld64, ldid (1.5 GB; gitignored)
├── test_progress/                 test evidence: status, log, bugs, runbook
├── Progress/                      design notes, protocol, build notes, worklog
├── Extra/                         original briefs and handoff notes
└── Parental_Control/, NEED_help/  third-party references (1.6 GB; gitignored)
```

</details>

<details>
<summary><b>📦 Publishing this repository</b></summary>

- `.gitignore` already excludes everything below — `git add .` is safe.
- Never upload: `Work/toolchain/` (1.5 GB SDK), `Parental_Control/` and
  `NEED_help/` (third-party reference material), `Our_version/keystore/`
  (passwords + private key), `Our_version/vnc_controll_data/` (password
  verifier + TLS key — both regenerate on the next controller start with
  `VNCGUARD_PASSWORD` set), and `.revyl/` (account email + session ids).
- Personal identifiers were scrubbed from the tracked files: the Tailscale
  Funnel host appears only as `YOUR-CONTROLLER-HOST.ts.net`, Revyl session
  ids as `<session-id>`, and screenshot pixel regions showing the host are
  greyed out. `python3 -I Work/redact_secrets.py` re-runs the text scrub
  after any merge.
- The release IPA in `Our_version/Apps/` is committed on purpose so users can
  download it without building.
- Keep the consent warning at the top of this README.

</details>

---

## License and disclaimer

This project is provided for lawful remote support and parental control. There
is no warranty; test before relying on it. The authors are not responsible for
misuse or for any damage caused by the software.

If you publish a modified version, keep the consent warning and make sure your
users understand that the app can see the screen, camera, microphone and the
files in its container.
