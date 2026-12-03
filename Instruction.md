# Instruction.md — working rules for future AI agents (and humans)

**Project:** VNC Guard for iOS — remote-support / parental-control agent +
single-file controller.
**This file is the entry point.** Read it fully, then `README.md`, then
`test_progress/00-STATUS.md`. Update `test_progress/` as you work.

---

## 1. Scope rules (hard)

1. **Work only inside this directory** (`.../Music/VNC_For_Android/VNC_For_IOS/`).
   You may *read* elsewhere (e.g. the Android tree) but never modify anything
   outside, and never write files outside — not even temp files.
2. **`NEED_help/` and `Parental_Control/` are read-only references.** Never
   edit, delete, or move anything in them; they are third-party material and
   are gitignored. Do not redistribute their contents.
3. **Do not modify the Android tree** (`Music/VNC_For_Android/` outside this
   folder) — view only.
4. Deliverables live in `Our_version/` (`Apps/`, `vnc_controll.py`,
   `Source_code/ios/`). Evidence lives in `test_progress/`.
5. **Never print the controller password.** It is in the controller process
   environment only:

   ```bash
   PID=$(pgrep -f vnc_controll.py | head -1)
   export VNCGUARD_PASSWORD=$(tr '\0' '\n' < /proc/$PID/environ \
     | grep '^VNCGUARD_PASSWORD=' | cut -d= -f2-)
   ```

   Pass it to the simulator with `revyl device type --text-env VNCGUARD_PASSWORD`.
   Never echo it, never log it, never commit it.
6. **Report tested vs untested honestly.** "PASS" means you ran it; otherwise
   write SIM-LIMIT / HARDWARE / NOT TESTED. Do not claim a platform you did
   not touch.
7. **Update `test_progress/` at least every 5 minutes** while working —
   another agent must be able to resume from it cold.

## 2. Repository hygiene (GitHub rules)

These files must **never** be committed (`.gitignore` enforces it):

| Path | Why |
|---|---|
| `Parental_Control/`, `NEED_help/` | third-party references, 1.6 GB |
| `Work/toolchain/` | 1.5 GB SDK / ld64 / ldid |
| `Our_version/keystore/` | store/key passwords + `.jks` private key |
| `Our_version/vnc_controll_data/` | password verifier + TLS private key (regenerate on next start) |
| `.revyl/`, `test_progress/.revyl/` | account email + session ids |
| `Work/sim-signed/`, `Our_version/Source_code/ios/build/` | regenerable build output |

Personal identifiers were scrubbed from tracked files: the Funnel host is
`YOUR-CONTROLLER-HOST.ts.net`, Revyl session ids are `<session-id>`, and
screenshot regions showing the host are greyed out. After any merge or new
doc, re-run:

```bash
python3 -I Work/redact_secrets.py   # idempotent; run from project root
```

If you add a new secret (host, token, email, password) anywhere, scrub it
before committing. When unsure whether something is sensitive, ask.

## 3. What the project is

- **Protocol** `vncguard.v1`: JSON control frames + binary frames
  (`T_SCREEN`, `T_FILE_UP`, `T_FILE_DOWN`, ping/pong), AES-256-GCM after a
  PBKDF2/HMAC handshake, HKDF session key. Same wire format as the Android
  build; the controller drives both.
- **App** (`Sources/{Core,Features,App,Broadcast}`): ObjC/UIKit, iOS 18+,
  ad-hoc signed IPA, connects *out* to the controller, up to 5 servers,
  reconnect in ~1 s, keep-alive in background.
- **Controller** (`Our_version/vnc_controll.py`): Python 3 stdlib only,
  unified port 4444 (auto-detects WebSocket/TCP/TLS), browser UI.
- **Known platform limits** (not bugs): no boot auto-start (iOS forbids it —
  substitutes are BGTaskScheduler + significant-location + APNs), no SMS/call
  log, no shell, no touch injection, camera dead in background, keychain
  needs a signed install.

## 4. Exact commands

```bash
cd /home/boss/Music/VNC_For_Android/VNC_For_IOS

# --- gates (run these before claiming anything works) ---
Work/run_checks.sh                  # device build + IPA 47 + contract 58 + protocol 15
python3 -I Work/verify_ipa.py       # packaging checks (47)
python3 -I Work/check_contract.py   # Python<->ObjC contract (58)
python3 -I Work/test_ios_agent.py   # protocol suite incl. upload stall+resume (15)

# --- controller ---
python3 -m py_compile Our_version/vnc_controll.py
python3 Our_version/vnc_controll.py --all --unified-port 4444 --no-terminal --verbose
#   first start: set VNCGUARD_PASSWORD (or --password) to (re)enrol the verifier
#   public URL (when the Tailscale Funnel is up): https://YOUR-CONTROLLER-HOST.ts.net

# --- build ---
Our_version/Source_code/ios/build.sh          # device IPA + simulator zip (sim zip is UNSIGNED)
#   reproducible: no LC_UUID, fixed mtimes, zip -X — same sources → same sha256
#   simulator zip must be signed (rcodesign) + repacked to match the published hash

# --- device (Revyl cloud simulator) ---
revyl auth status
revyl device start                # ~60-minute cap per session; stop it to save minutes
revyl device install --build-version-id <id>   # NOT with --app-id together
revyl device hierarchy / tap / type / screenshot
```

Never print the password when driving the UI — use `--text-env VNCGUARD_PASSWORD`.

## 5. Gotchas (learned the hard way)

- **Funnel upload cap:** controller→phone over the public Funnel is
  ~25–40 KB/s (download ~690 KB/s). A 4 MiB upload takes ~130 s. The
  controller stalls after 45 s without ack progress and resumes once from
  `.vncguard-part`; a second stall errors cleanly. This is a link limit, not
  a code bug — do not "fix" it by changing chunk sizes (measured: flat across
  8 KiB–1 MiB frames, 1–4 windows).
- **Revyl sessions expire at ~60 minutes** and `revyl device install`
  rejects `--app-id` + `--build-version-id` together.
- **Simulator limits:** keychain returns `-34018` (unsigned), no battery, no
  camera, `BGTaskScheduler` reports `not available on this platform`,
  whole-screen capture unavailable (the app's `render_start` falls back to a
  self-window and that path *is* testable; SCStream/ReplayKit is hardware).
- **Artifacts must match sources.** After editing sources, rebuild both
  artifacts and re-run all gates; record new sha256s in `test_progress/00-STATUS.md`.
- Controller restarts invalidate nothing on the phone — it retries in ~1 s.
- Doc files may use `…` (U+2026); text replacement must match exactly.

## 6. Definition of done

1. `Work/run_checks.sh` fully green (47 + 58 + 15).
2. Both artifacts rebuilt from the final sources; sha256s recorded.
3. On-device (simulator) verification of the changed behaviour, with the
   exact evidence appended to `test_progress/01-TEST-LOG.md`.
4. Bugs filed/updated in `02-BUGS.md`; status table in `00-STATUS.md`
   refreshed; `04-NEXT-STEPS.md` says what is next.
5. `python3 -I Work/redact_secrets.py` reports nothing new to scrub.
6. Tested vs untested stated plainly. Hardware-only items stay marked
   HARDWARE — never claim them.

## 7. Current state (see `test_progress/00-STATUS.md` for live truth)

- App **1.0.1 / build 2**, IPA `247,486 B` `c242062b…`, sim zip `241,761 B`
  `b726bfb8…`, controller `232,177 B` `e399de3f…`.
- Gates: 47/47, 58/58, 15/15 — green as of the last run.
- End-to-end verified on the Revyl iPhone 18 Pro Max simulator (iOS 27.0):
  files (51-case suite), 10 MiB download, 4 MiB upload, screen-render
  (27+ frames), location, bg_status, relaunch/restart/toggle flows, browser
  UI walk.
- Remaining: hardware-only (real screen/camera/battery/keychain/signed
  install/lock-wake) and optional APNs server provisioning.
