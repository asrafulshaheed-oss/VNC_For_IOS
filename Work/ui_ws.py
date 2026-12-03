#!/usr/bin/env python3
"""Minimal controller UI WebSocket client (RFC 6455, stdlib only).

Used for tests that only the browser UI can trigger, such as
`{"cmd":"download"}` which streams a file from the phone into
`vnc_controll_data/downloads/` and returns a `/downloads/...` URL.

Usage:
    python3 Work/ui_ws.py download hello.txt
    python3 Work/ui_ws.py download random-1mb.bin
    python3 Work/ui_ws.py download --zip uploadfolder
    python3 Work/ui_ws.py agent screen_start '{"fps":2}'
"""
import base64
import hashlib
import json
import os
import socket
import struct
import sys
import time
import urllib.request

HOST = os.environ.get("VNCGUARD_HOST", "127.0.0.1")
PORT = int(os.environ.get("VNCGUARD_PORT", "4444"))


class WS:
    def __init__(self, host, port, path):
        self.sock = socket.create_connection((host, port), timeout=180)
        key = base64.b64encode(os.urandom(16)).decode()
        req = (
            "GET %s HTTP/1.1\r\nHost: %s:%d\r\nUpgrade: websocket\r\n"
            "Connection: Upgrade\r\nSec-WebSocket-Key: %s\r\n"
            "Sec-WebSocket-Version: 13\r\n\r\n" % (path, host, port, key)
        )
        self.sock.sendall(req.encode())
        buf = b""
        while b"\r\n\r\n" not in buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise RuntimeError("closed during handshake")
            buf += chunk
        head, _, rest = buf.partition(b"\r\n\r\n")
        if b" 101 " not in head.split(b"\r\n")[0]:
            raise RuntimeError("handshake failed: " + head.decode(errors="replace"))
        self.buf = rest

    def _read(self, n):
        while len(self.buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise RuntimeError("closed")
            self.buf += chunk
        out, self.buf = self.buf[:n], self.buf[n:]
        return out

    def send_text(self, text):
        data = text.encode()
        header = bytearray([0x81])
        n = len(data)
        if n < 126:
            header.append(0x80 | n)
        elif n < 65536:
            header.append(0x80 | 126)
            header += struct.pack(">H", n)
        else:
            header.append(0x80 | 127)
            header += struct.pack(">Q", n)
        mask = os.urandom(4)
        header += mask
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
        self.sock.sendall(bytes(header) + masked)

    def recv(self):
        b1, b2 = self._read(2)
        opcode = b1 & 0x0F
        n = b2 & 0x7F
        if n == 126:
            n = struct.unpack(">H", self._read(2))[0]
        elif n == 127:
            n = struct.unpack(">Q", self._read(8))[0]
        payload = self._read(n)
        return opcode, payload

    def close(self):
        try:
            self.sock.close()
        except Exception:
            pass


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    kind = sys.argv[1]
    ws = WS(HOST, PORT, "/ui")
    ws.send_text(json.dumps({"cmd": "devices"}))
    devices = None
    deadline = time.time() + 10
    while time.time() < deadline:
        op, payload = ws.recv()
        if op != 0x1:
            continue
        obj = json.loads(payload)
        if obj.get("type") == "devices":
            devices = obj.get("devices", [])
            break
    if not devices:
        print("no devices")
        return 2
    dev = os.environ.get("VNCGUARD_DEVICE") or devices[0]["id"]
    ws.send_text(json.dumps({"cmd": "select", "device": dev}))
    print("selected", dev, file=sys.stderr)

    if kind == "download":
        zip_flag = "--zip" in sys.argv
        path = [a for a in sys.argv[2:] if a != "--zip"][0]
        ws.send_text(json.dumps({"cmd": "download", "path": path, "zip": zip_flag}))
        result = None
        deadline = time.time() + 300
        while time.time() < deadline:
            op, payload = ws.recv()
            if op != 0x1:
                continue
            obj = json.loads(payload)
            if obj.get("type") == "result" and obj.get("name") == "download":
                result = obj
                data = obj.get("data") or {}
                if data.get("status") == "started":
                    continue
                if not obj.get("ok"):
                    break
                # Final success message has no "status" (or an explicit done
                # for folder downloads); either way the transfer is finished.
                if data.get("status") in (None, "done"):
                    break
        if result is None:
            print("no download result")
            return 2
        print(json.dumps(result, indent=2))
        data = result.get("data") or {}
        url = data.get("url")
        if not url:
            return 0 if result.get("ok") else 2
        base = "http://%s:%d%s" % (HOST, PORT, url)
        with urllib.request.urlopen(base, timeout=300) as r:
            body = r.read()
        out = os.environ.get("VNCGUARD_SAVE")
        if out:
            with open(out, "wb") as f:
                f.write(body)
            print("saved", out, len(body), "sha256",
                  hashlib.sha256(body).hexdigest(), file=sys.stderr)
        else:
            print("downloaded", len(body), "bytes sha256",
                  hashlib.sha256(body).hexdigest())
        return 0 if result.get("ok") else 2

    if kind == "agent":
        name = sys.argv[2]
        args = json.loads(sys.argv[3]) if len(sys.argv) > 3 else {}
        ws.send_text(json.dumps({"cmd": "agent", "name": name, "args": args}))
        result = None
        deadline = time.time() + 300
        while time.time() < deadline:
            op, payload = ws.recv()
            if op != 0x1:
                continue
            obj = json.loads(payload)
            print(json.dumps(obj)[:2000])
            if obj.get("type") == "result" and obj.get("name") == name:
                result = obj
                break
        return 0 if result and result.get("ok") else 2

    print("unknown command", kind)
    return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
