# Handoff — VNC Guard iOS → next AI agent

**Date:** 2026-12-03 20:53 (UTC+6)
**From:** Claude Code agent — session 6
**To:** the next AI agent
**Project:** `/home/boss/Music/VNC_For_Android/VNC_For_IOS`
(iOS only — `/home/boss/Music/VNC_For_Android` is read-only)

> **Start here.** **`Instruction.md`** (project root) has the hard rules,
> exact commands and gotchas. This file is the 60-second orientation. The full
> runbook is **`test_progress/04-NEXT-STEPS.md`**; the per-feature dashboard is
> **`test_progress/00-STATUS.md`**. Do not redo completed work — §2.

> **Repo hygiene (session 6):** the folder is GitHub-ready. Host/session
> ids/passwords were scrubbed; `vnc_controll_data` secrets and `.revyl/` were
> deleted (they regenerate); `keystore/`, `Parental_Control/`, `NEED_help/`,
> `Work/toolchain/` are gitignored. Never re-introduce the real Funnel host or
> session ids — run `python3 -I Work/redact_secrets.py` before committing.

## 1. Status: functionally complete on the simulator

- Both 2026-12-03 fixes are **applied + verified**: #6 screen fail-fast, #7
  camera no-device.
- AES-GCM hot path is a **4-bit table GHASH (~55×)**, proven bit-identical.
- New **background/reboot module** (`VGBackground`): BGTaskScheduler
  (refresh+processing), significant-location relaunch, APNs client.
- **Screen-render** is verified end-to-end on the simulator (periodic frames to
  the controller; browser showed 27+ frames).
- **Upload path hardened:** stall detection + one-shot resume from the
  device's `.vncguard-part` file; 4 MiB uploads complete in ~131 s,
  sha-verified, link intact (previously hung 900 s and dropped the link). The
  public Funnel's inbound leg is ~25–40 KB/s — a link limit, documented.
- All gates green: IPA **47/47**, contract **58/58**, protocol suite **15/15**.
- Artifacts are **consistent and reproducible**: device IPA `c242062b…`
  (247,486 B), simulator zip `b726bfb8…` (241,761 B) — the exact bytes on
  Revyl (`069186b4…`).
- **No known blocking bugs.**

## 2. Do NOT redo

#6, #7, the GHASH work, the background module, or the completed simulator tests.
They are recorded in `01-TEST-LOG.md`. Only continue with §3.

## 3. What you must do next (in order)

1. **P0 (2 min):** `./Work/run_checks.sh` and confirm 47/47 + 58/58 + protocol
   PASS. If you change source, rebuild both artifacts and update hashes
   (`04-NEXT-STEPS.md` §6).
2. **P1 — only if a physical iPhone is available:** signed-IPA install, real
   Keychain, `selftest` 15/15, real screen capture, real camera, battery,
   background audio, lock/wake, significant-location relaunch. Full checklist in
   `04-NEXT-STEPS.md` §3/P1.
3. **P2 — make push-wake live:** APNs key + `aps-environment` entitlement +
   controller push sender. This is the only path to *instant* wake after reboot
   (the WhatsApp mechanism). True boot-start needs MDM/supervision.
4. **P3 — optional polish:** #8 photo-export UTI, #9 contact label. (`lock` /
   `wake` are already verified: both return a clean `unsupported` on iOS.)
5. **P4:** update `test_progress/` after every test (the owner asked for at
   least every 5 minutes while testing).

## 4. Current snapshot (verify, they may drift)

| Item | Value |
|---|---|
| Release IPA | `Our_version/Apps/VNCGuard-iOS.ipa` · 247,486 B · sha256 `c242062bf4862ff689be317bb4bca7ac55115f37cb96e126ab0730974cd8a164` · v1.0.1/2 (built 19:32) |
| Simulator zip | `Our_version/Apps/VNCGuard-Sim.app.zip` · 241,761 B · sha256 `b726bfb8b85f3b957f1975027d8f594262ddaed96f2e5862835086a56fcd7d37` · v1.0.1/2 (reproducible) |
| Controller | PID from `pgrep -f vnc_controll.py` (changes on restart), `python3 Our_version/vnc_controll.py --all --unified-port 4444 --no-terminal --verbose` |
| Password | 7-char `VNCGUARD_PASSWORD` in `/proc/<pid>/environ` — **never print it** |
| Public endpoint | `https://YOUR-CONTROLLER-HOST.ts.net` (Funnel → 4444) |
| App server row | `YOUR-CONTROLLER-HOST.ts.net:443`, https, no pin, Accept-any OFF |
| Revyl app | app-id `bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318` |
| Tested build | `20261203-190223` = `069186b4-b82e-4f80-8355-7b38c41d814a` (byte-identical to the zip above); earlier `final-1.0.1` `764188f3…`, `bg-screen-1.0.1` `4e8aab60…`, `sim-fixes-6-7` `31e4ac0c…` |
| Last session | `<session-id>` (iOS 27.0 sim, started 19:23, cap ~20:23); verify with `revyl device list --json` |

## 5. Hard rules

- Edit only inside `/home/boss/Music/VNC_For_Android/VNC_For_IOS`.
- The Android tree is read-only.
- Never print the controller password; use `revyl device type --text-env`.
- Preserve the consent warnings and existing behaviour.
- Mark anything you did not run as **untested**; use **SIM-LIMIT** /
  **HARDWARE** for hardware-only behaviour.
- Keep `Work/check_contract.py` 58/58 and the protocol suite green for any
  command-shape change.
- Re-read `revyl device hierarchy` before every coordinate tap (frames move).
- Update `test_progress/` at least every 5 minutes while testing.

## 6. Definition of done

- [x] #6/#7 fixed, built, verified.
- [x] GHASH optimized and proven.
- [x] Background/reboot module + screen-render + `bg_status` implemented and
      tested on the simulator.
- [x] All automated gates green; final IPA + sim zip hashed.
- [x] `test_progress/` complete for the next agent.
- [ ] Hardware-only behaviours validated on a real iPhone (external dependency).
- [ ] (Optional) APNs push-wake wired end-to-end.
- [ ] (Optional) #8 / #9 polish.