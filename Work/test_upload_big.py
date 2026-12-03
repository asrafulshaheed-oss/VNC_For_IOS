#!/usr/bin/env python3
"""4 MiB upload against the live agent, then read it back and compare.

This is the size that previously never finished (900 s timeout, link dropped).
With the stall fix it must either complete or fail with a clear
"upload stalled at N of M bytes" message, and the agent must stay connected.
file_end already verifies sha256 on the device; the read-back checks content.
"""
import base64
import json
import os
import sys
import time
import urllib.parse
import urllib.request

BASE = "http://127.0.0.1:4444"
SIZE = 4 * 1024 * 1024


def get(path):
    with urllib.request.urlopen(BASE + path, timeout=30) as r:
        return json.load(r)


def cmd(dev, name, args=None, timeout=120):
    body = json.dumps({"name": name, "args": args or {}, "device": dev}).encode()
    req = urllib.request.Request(BASE + "/command", data=body,
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def main():
    devs = get("/status").get("devices") or []
    if not devs:
        print("NO DEVICE")
        return 1
    dev = devs[0]["id"]
    print("device %s (%s, iOS %s)" % (dev, devs[0].get("model"), devs[0].get("os")))

    body = os.urandom(SIZE)
    name = "big_4mib.bin"
    q = urllib.parse.urlencode({"device": dev, "path": name})
    req = urllib.request.Request(BASE + "/upload?" + q, data=body,
                                 headers={"Content-Type": "application/octet-stream"})
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=600) as r:
            up = json.load(r)
    except Exception as e:
        print("UPLOAD EXCEPTION after %.1fs: %s" % (time.time() - t, e))
        return 1
    dt = time.time() - t
    print("upload ok=%r %.1fs (%.1f KB/s) %s"
          % (up.get("ok"), dt, SIZE / dt / 1024, json.dumps(up.get("data") or up)[:160]))
    if not up.get("ok"):
        return 1

    st = cmd(dev, "file_stat", {"path": name}).get("data") or {}
    print("file_stat size=%r match=%r" % (st.get("size"), st.get("size") == SIZE))

    ok = True
    for off in (0, SIZE - 65536):
        r = cmd(dev, "file_read", {"path": name, "offset": off, "length": 65536})
        d = (r.get("data") or {})
        raw = base64.b64decode(d.get("data_b64") or "")
        same = raw == body[off:off + 65536]
        ok = ok and same
        print("read-back @%d: %d B identical=%s" % (off, len(raw), same))

    still = get("/status").get("devices") or []
    print("agent still connected: %s" % bool(still))
    return 0 if (ok and still and st.get("size") == SIZE) else 1


if __name__ == "__main__":
    sys.exit(main())