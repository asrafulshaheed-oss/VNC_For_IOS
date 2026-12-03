#!/usr/bin/env python3
"""Small controller client for exercising the iOS agent from the shell.

Usage:
    python3 Work/ios_probe.py <command> [json-args]
    python3 Work/ios_probe.py --list
    python3 Work/ios_probe.py --raw '{"name": "...", "args": {...}}'

Talks to the running controller on http://127.0.0.1:4444 (override with
VNCGUARD_URL) and targets the first connected iOS device (override with
VNCGUARD_DEVICE=<id>). Standard library only.
"""
import json
import os
import sys
import urllib.request

BASE = os.environ.get("VNCGUARD_URL", "http://127.0.0.1:4444").rstrip("/")


def get(path):
    with urllib.request.urlopen(BASE + path, timeout=30) as r:
        return json.load(r)


def post(path, obj, timeout=300):
    data = json.dumps(obj).encode()
    req = urllib.request.Request(BASE + path, data=data,
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def pick_device():
    want = os.environ.get("VNCGUARD_DEVICE")
    for d in get("/status").get("devices", []):
        if want and d["id"] != want:
            continue
        if d.get("platform") == "ios":
            return d
    raise SystemExit("no connected iOS device")


def main():
    if len(sys.argv) < 2 or sys.argv[1] in ("-h", "--help"):
        print(__doc__)
        return 1
    if sys.argv[1] == "--list":
        print(json.dumps(get("/status"), indent=2))
        return 0
    if sys.argv[1] == "--raw":
        payload = json.loads(sys.argv[2])
    else:
        payload = {"name": sys.argv[1], "args": json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}}
    dev = pick_device()
    payload["device"] = dev["id"]
    out = post("/command", payload)
    print(json.dumps(out, indent=2)[:20000])
    return 0 if out.get("ok") else 2


if __name__ == "__main__":
    sys.exit(main())
