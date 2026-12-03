#!/usr/bin/env python3
"""Cross-language contract check: vnc_controll.py <-> iOS ObjC agent.

The Python controller is shared with the Android agent, so a rename on one
side can silently break only iOS. This script diffs the things that must
agree and fails loudly:

  * wire frame type numbers, AAD/HKDF/salt strings, KDF parameters
  * AES-GCM nonce direction bytes
  * every agent command the controller can send is handled by the dispatcher
    (or by an explicit prefix handler), except a small documented set that
    iOS intentionally does not support
  * controller UI exposes the iOS-only diagnostics it promises
  * performance/robustness invariants we fixed (dispatch-source heartbeat,
    TCP_NODELAY) have not regressed

Run: python3 Work/check_contract.py
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
IOS = os.path.join(ROOT, "Our_version", "Source_code", "ios", "Sources")
CONTROLLER = os.path.join(ROOT, "Our_version", "vnc_controll.py")

failures = []
checks = 0


def check(name, cond, detail=""):
    global checks
    checks += 1
    if cond:
        print("PASS %s%s" % (name, (" (%s)" % detail) if detail else ""))
    else:
        print("FAIL %s%s" % (name, (" — %s" % detail) if detail else ""))
        failures.append(name)
    return bool(cond)


def read(path):
    with open(path, "r", encoding="utf-8") as f:
        return f.read()


def py_const(src, name):
    m = re.search(r"^%s\s*=\s*(\d+)\s*$" % re.escape(name), src, re.M)
    return int(m.group(1)) if m else None


def objc_const(src, name):
    m = re.search(r"%s\s*=\s*(\d+)\s*;" % re.escape(name), src)
    return int(m.group(1)) if m else None


def main():
    ctl = read(CONTROLLER)
    link = read(os.path.join(IOS, "Core", "VGLink.m"))
    crypto = read(os.path.join(IOS, "Core", "VGCrypto.m"))
    transport = read(os.path.join(IOS, "Core", "VGTransport.m"))
    screen = read(os.path.join(IOS, "Features", "VGScreen.m"))
    camera = read(os.path.join(IOS, "Features", "VGCamera.m"))
    audio = read(os.path.join(IOS, "Features", "VGAudio.m"))
    transfers = read(os.path.join(IOS, "Features", "VGTransfers.m"))
    dispatcher = read(os.path.join(IOS, "App", "VGCommandDispatcher.m"))

    # ---- wire frame types
    expect = {"T_JSON": 1, "T_SCREEN": 2, "T_FILE_UP": 3, "T_FILE_DOWN": 4,
              "T_ENC": 7, "T_AUDIO": 8}
    for key, want in expect.items():
        check("controller %s == %d" % (key, want), py_const(ctl, key) == want,
              str(py_const(ctl, key)))
    check("iOS JSON frame type", objc_const(link, "kVGTJSON") == 1,
          str(objc_const(link, "kVGTJSON")))
    check("iOS encrypted frame type", objc_const(link, "kVGTENC") == 7,
          str(objc_const(link, "kVGTENC")))
    check("iOS file-down frame type", objc_const(transfers, "kVGTFileDown") == 4,
          str(objc_const(transfers, "kVGTFileDown")))
    check("iOS screen frames use type 2", "sendType:2" in screen)
    check("iOS camera frames use type 2", "sendType:2" in camera)
    check("iOS audio frames use type 8", "sendType:8" in audio)
    check("iOS accepts file-up chunks as type 3", re.search(r"type\s*==\s*3\b", dispatcher) is not None)

    # ---- protocol strings
    for s in ("vncguard-frame-v1", "vncguard-auth-v1"):
        check("AAD/salt string %r on both sides" % s,
              s in ctl and s in crypto, "controller=%s ios=%s" % (s in ctl, s in crypto))
    check("HKDF info string 'vncguard-session-v1' on both sides",
          "vncguard-session-v1" in ctl and "vncguard-session-v1" in link)
    check("WebSocket subprotocol vncguard.v1", "vncguard.v1" in ctl and "vncguard.v1" in transport)

    # ---- KDF parameters
    check("PBKDF2 iterations 120000 on both sides",
          re.search(r"120000", ctl) is not None and "120000" in crypto)
    check("controller HKDF session key is 32 bytes", "SESSION_INFO, 32)" in ctl)
    check("iOS HKDF session key length 32", "length:32" in link)
    check("iOS auth key 32 bytes", "iterations:120000 length:32" in crypto,
          "authKeyForPassword constants")

    # ---- nonce direction bytes: TX must be 1, RX check must be 2
    check("iOS TX nonce direction is 1 (agent is the client)",
          re.search(r"nonceBytes\[3\]\s*=\s*1;", link) is not None)
    check("iOS RX nonce requires direction 2 (server frames)",
          re.search(r"want\[3\]\s*=\s*2;", link) is not None)
    check("controller builds nonce as dir||counter", 'struct.pack(">I", direction)' in ctl)
    check("controller roles: client(agent)=1/2, server(controller)=2/1",
          "tx_dir = 1 if client else 2" in ctl and "rx_dir = 2 if client else 1" in ctl)
    check("controller channel is the server side", "SecureChannel(key, client=False)" in ctl)

    # ---- command coverage
    ctl_cmds = set()
    for pat in (r"agent\(\s*['\"]([a-zA-Z0-9_\-]+)['\"]",
                r"\.request\(\s*['\"]([a-zA-Z0-9_\-]+)['\"]"):
        for m in re.finditer(pat, ctl):
            ctl_cmds.add(m.group(1))
    ios_cmds = set(re.findall(r'isEqualToString:@"([a-zA-Z0-9_\-]+)"', dispatcher))
    prefixes = re.findall(r'hasPrefix:@"([a-zA-Z0-9_\-]+)"', dispatcher)
    print("    controller commands: %d, dispatcher commands: %d, prefixes: %s"
          % (len(ctl_cmds), len(ios_cmds), ",".join(sorted(set(prefixes)))))
    missing = []
    for cmd in sorted(ctl_cmds):
        if cmd in ios_cmds:
            continue
        if any(cmd.startswith(p) for p in prefixes):
            continue
        # iOS cannot do these by design (documented in Progress/ and limits).
        missing.append(cmd)
    check("every controller agent command is handled on iOS", not missing,
          "unhandled: %s" % ", ".join(missing))
    for must in ("selftest", "log", "info", "screenshot", "render_start",
                 "mic_live_start", "file_list", "find", "password"):
        check("dispatcher handles %r" % must, must in ios_cmds)

    # ---- controller UI exposes iOS diagnostics
    for needle in ('data-action="selftest"', 'class="ios-only"',
                   "function renderSelfTest", "function renderDeviceLog"):
        check("controller UI contains %r" % needle, needle in ctl)

    # ---- robustness / performance invariants
    check("VGLink heartbeat is a dispatch source",
          "dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER" in link and
          "scheduledTimerWithTimeInterval" not in link)
    check("TCP transport disables Nagle", "TCP_NODELAY" in transport)
    check("TCP transport enables keepalive", "SO_KEEPALIVE" in transport)
    check("TCP transport sizes both socket buffers",
          "SO_SNDBUF" in transport and "SO_RCVBUF" in transport)
    link = read(os.path.join(IOS, "Core", "VGLink.m"))
    check("link drops a stale socket when the network path changes",
          "nw_path_monitor_set_update_handler" in link and
          "nw_path_uses_interface_type" in link and
          "networkPathChanged" in link)
    build = read(os.path.join(ROOT, "Our_version", "Source_code", "ios", "build.sh"))
    check("build links Network.framework", "-framework Network" in build)
    check("build is reproducible (no UUID, fixed mtimes, zip -X)",
          "-no_uuid" in build and "touch -h -t 202001010000.00" in build and
          "zip -qryX" in build)
    check("screen frames stay credit-windowed", "kVGScreenWindow" in screen)
    check("audio tap uses a strong converter local",
          "AVAudioConverter *converter = self.converter;" in audio)
    check("location status reads hop to main", "VGLocationAuthorizationStatus" in read(
        os.path.join(IOS, "Features", "VGSystem.m")))
    ctrl = read(os.path.join(ROOT, "Our_version", "vnc_controll.py"))
    check("controller picks a platform-aware upload default",
          "def default_remote(agent, name: str)" in ctrl and
          "default_remote(self.server.controller.get_agent(device), name)" in ctrl and
          "default_remote(a, local.name)" in ctrl)
    check("controller tunes every agent socket",
          "def tune_conn(conn: socket.socket)" in ctrl and
          ctrl.count("tune_conn(conn)") >= 2 and
          '"TCP_KEEPIDLE", 30' in ctrl)
    check("folder download button uses the agent's default folder",
          "downloadFolder(S.filesPath)" in ctrl and
          "downloadFolder(S.filesPath||'/sdcard/Download')" not in ctrl)
    files = read(os.path.join(IOS, "Features", "VGFiles.m"))
    check("zip streams entries instead of loading whole files",
          "copied != size" in files and "writeEntry:rel path:full" in files and
          "0x08074b50" in files)
    audio = read(os.path.join(IOS, "Features", "VGAudio.m"))
    video = read(os.path.join(IOS, "Features", "VGVideo.m"))
    check("recordings live in Documents and are excluded from backup",
          "NSDocumentDirectory" in audio and "NSDocumentDirectory" in video and
          "NSCachesDirectory" not in audio and "NSCachesDirectory" not in video and
          audio.count("NSURLIsExcludedFromBackupKey") >= 1 and
          video.count("NSURLIsExcludedFromBackupKey") >= 1)
    log = read(os.path.join(IOS, "Core", "VGLog.m"))
    check("log never re-runs +initialize", "[self initialize];" not in log)
    selftest = read(os.path.join(IOS, "Features", "VGSelfTest.m"))
    check("self-test probes the device on the main thread",
          "dispatch_sync(dispatch_get_main_queue(), gather)" in selftest)
    check("self-test covers AES-GCM KATs",
          os.path.isfile(os.path.join(IOS, "Features", "VGSelfTest.m")) and
          "cea7403d4d606b6e074ec5d3baf39d18" in read(os.path.join(IOS, "Features", "VGSelfTest.m")))

    print()
    if failures:
        print("FAILED %d of %d checks: %s" % (len(failures), checks, ", ".join(failures)))
        return 1
    print("OK: all %d checks passed" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
