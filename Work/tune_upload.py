#!/usr/bin/env python3
"""Measure upload throughput for a range of chunk/window settings.

Restarts the local controller with different --upload-chunk/--upload-window
values, waits for the app to reconnect, then times uploads of a few sizes.
The password is read from the running controller's /proc environ and passed
to the new process; it is never printed.
"""
import glob
import json
import os
import time
import urllib.request
import subprocess
import sys

ROOT = "/home/boss/Music/VNC_For_Android/VNC_For_IOS"
BASE = "http://127.0.0.1:4444"
LOG = ROOT + "/Work/logs/tune.log"


def pids():
    out = []
    for p in glob.glob("/proc/[0-9]*"):
        try:
            cmd = open(p + "/cmdline", "rb").read()
        except OSError:
            continue
        if b"vnc_controll.py" in cmd:
            out.append(int(p.rsplit("/", 1)[1]))
    return out


def read_password(pid):
    try:
        env = open("/proc/%d/environ" % pid, "rb").read().split(b"\0")
    except OSError:
        return ""
    for e in env:
        if e.startswith(b"VNCGUARD_PASSWORD="):
            return e.split(b"=", 1)[1].decode()
    return ""


def stop_all(passwd_holder):
    for pid in pids():
        try:
            os.kill(pid, 15)
        except OSError:
            pass
    for _ in range(30):
        if not pids():
            return
        time.sleep(0.2)


def start(chunk, window, passwd):
    args = [sys.executable, "Our_version/vnc_controll.py", "--all",
            "--unified-port", "4444", "--no-terminal", "--verbose"]
    if chunk:
        args += ["--upload-chunk", str(chunk), "--upload-window", str(window)]
    env = dict(os.environ)
    if passwd:
        env["VNCGUARD_PASSWORD"] = passwd
    log = open(LOG, "ab")
    return subprocess.Popen(args, cwd=ROOT, env=env, stdout=log,
                            stderr=subprocess.STDOUT, start_new_session=True)


def wait_device(timeout=120):
    end = time.time() + timeout
    while time.time() < end:
        try:
            with urllib.request.urlopen(BASE + "/status", timeout=3) as r:
                devs = json.load(r).get("devices") or []
                if devs:
                    return devs[0]["id"]
        except Exception:
            pass
        time.sleep(1)
    return None


def upload(dev, data, name):
    req = urllib.request.Request(
        BASE + "/upload?device=%s&path=%s" % (dev, name), data=data,
        headers={"Content-Type": "application/octet-stream"})
    t = time.time()
    with urllib.request.urlopen(req, timeout=600) as r:
        out = json.load(r)
    return time.time() - t, out


def measure(dev, sizes):
    res = {}
    for size in sizes:
        data = os.urandom(size)
        times = []
        for rep in range(2):
            try:
                dt, out = upload(dev, data, "tune%d_%d.bin" % (size, rep))
                times.append(dt if out.get("ok") else None)
            except Exception as e:
                times.append(None)
        res[size] = times
    return res


def main():
    combos = [(None, None), (65536, 4), (32768, 2), (16384, 4), (8192, 4),
              (262144, 1)]
    sizes = [262144, 1048576]
    passwd = ""
    for pid in pids():
        passwd = read_password(pid)
        if passwd:
            break
    print("combos: %s" % combos, flush=True)
    for chunk, window in combos:
        stop_all(passwd)
        proc = start(chunk, window, passwd)
        dev = wait_device()
        label = "default" if chunk is None else "%dK x%d" % (chunk // 1024, window)
        if dev is None:
            print("%-12s NO DEVICE" % label, flush=True)
            continue
        res = measure(dev, sizes)
        line = ["%-12s" % label]
        for size in sizes:
            ts = res[size]
            good = [t for t in ts if t]
            if good:
                line.append("%dKiB %.1f-%.1fs (%.0f KB/s best)" % (
                    size // 1024, min(good), max(good),
                    size / min(good) / 1024))
            else:
                line.append("%dKiB FAIL" % (size // 1024))
        print("  ".join(line), flush=True)
    stop_all(passwd)
    start(None, None, passwd)
    print("controller restarted with defaults", flush=True)


if __name__ == "__main__":
    main()