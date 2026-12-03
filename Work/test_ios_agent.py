#!/usr/bin/env python3
"""End-to-end test: fake iOS agent <-> vnc_controll.py <-> browser UI client.

Covers the vncguard.v1 handshake, AES-GCM framing, platform/caps/limits
reporting, command round-trips, the screen-consent error path, and file
transfer in both directions (T_FILE_DOWN = 4 out, T_FILE_UP = 3 in).
"""
import base64
import hashlib
import hmac
import json
import os
import secrets
import shutil
import re
import socket
import struct
import subprocess
import tempfile
import sys
import threading
import time
import urllib.parse
import urllib.request

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

CONTROLLER = "/home/boss/Music/VNC_For_Android/VNC_For_IOS/Our_version/vnc_controll.py"
PORT = 18099
PASSWORD = "testpass123"
AAD = b"vncguard-frame-v1"
SESSION_INFO = b"vncguard-session-v1"
AUTH_SALT = b"vncguard-auth-v1"
CHUNK = 256 * 1024

AUTH_KEY = hashlib.pbkdf2_hmac("sha256", PASSWORD.encode(), AUTH_SALT, 120000, 32)

DEVICE = {
    "platform": "ios",
    "os": "27.2.1",
    "name": "Test iPhone",
    "model": "iPhone17,2",
    "manufacturer": "Apple",
    "instance": "ios-test-1",
    "ips": ["192.0.2.10"],
    "battery": {"level": 88, "charging": False},
    "storage": {"total": 256 * 1024**3, "free": 100 * 1024**3},
    "screen": {"w": 1290, "h": 2796, "scale": 3.0},
    "network": {"type": "wifi", "wifi": "test-net"},
    "uptime": 3600,
    "caps": ["screen", "camera", "mic", "files", "contacts", "location",
             "clipboard", "find", "apps", "battery", "open_url", "screenshot"],
    "limits": {"platform": "ios", "screen": "consent", "camera": "foreground",
               "mic": "background", "shell": "restricted", "sms": "no",
               "calls": "no", "notifications": "local", "input": "no",
               "apps": "limited", "admin": "no", "device_owner": "no",
               "uninstall": "no", "boot": "no", "background": "audio"},
}


def hkdf(ikm, salt, info, length):
    prk = hmac.new(salt or b"\x00" * 32, ikm, hashlib.sha256).digest()
    out = b""
    t = b""
    counter = 1
    while len(out) < length:
        t = hmac.new(prk, t + info + bytes([counter]), hashlib.sha256).digest()
        out += t
        counter += 1
    return out[:length]


class WS:
    def __init__(self, path, protocols=None):
        self.sock = socket.create_connection(("127.0.0.1", PORT), timeout=10)
        key = base64.b64encode(secrets.token_bytes(16)).decode()
        req = ("GET %s HTTP/1.1\r\nHost: 127.0.0.1:%d\r\n"
               "Upgrade: websocket\r\nConnection: Upgrade\r\n"
               "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n"
               % (path, PORT, key))
        if protocols:
            req += "Sec-WebSocket-Protocol: %s\r\n" % protocols
        self.sock.sendall((req + "\r\n").encode())
        buf = b""
        while b"\r\n\r\n" not in buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise EOFError("handshake closed")
            buf += chunk
        head, rest = buf.split(b"\r\n\r\n", 1)
        if b" 101 " not in head.split(b"\r\n")[0]:
            raise RuntimeError("upgrade failed: %r" % head[:200])
        self.buf = rest
        self.sock.settimeout(20)

    def _take(self, n):
        while len(self.buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise EOFError("closed")
            self.buf += chunk
        out, self.buf = self.buf[:n], self.buf[n:]
        return out

    def recv(self):
        b1, b2 = self._take(2)
        op = b1 & 0x0F
        length = b2 & 0x7F
        if length == 126:
            length = struct.unpack(">H", self._take(2))[0]
        elif length == 127:
            length = struct.unpack(">Q", self._take(8))[0]
        mask = self._take(4) if b2 & 0x80 else None
        data = self._take(length)
        if mask:
            data = bytes(c ^ mask[i % 4] for i, c in enumerate(data))
        if op == 9:
            self.send(10, data)
            return self.recv()
        if op == 8:
            raise EOFError("close frame")
        return op, data

    def send(self, op, data):
        header = bytes([0x80 | op])
        n = len(data)
        if n < 126:
            header += bytes([0x80 | n])
        elif n < 65536:
            header += bytes([0x80 | 126]) + struct.pack(">H", n)
        else:
            header += bytes([0x80 | 127]) + struct.pack(">Q", n)
        mask = secrets.token_bytes(4)
        self.sock.sendall(header + mask + bytes(c ^ mask[i % 4] for i, c in enumerate(data)))

    def send_json(self, obj):
        self.send(0x1, json.dumps(obj).encode())

    def close(self):
        try:
            self.sock.close()
        except Exception:
            pass


class FakeAgent(threading.Thread):
    def __init__(self):
        super().__init__(daemon=True)
        self.ws = None
        self.aes = None
        self.tx = 0
        self.rx = 0
        self.send_lock = threading.Lock()
        self.ready = threading.Event()
        self.errors = []
        self.seen = []
        self.files = {}
        self.uploads = {}
        self.uploaded = {}
        self.sha_seen = None
        self.put_paths = []
        # Set to N to swallow the next N chunk acks, which makes the
        # controller see a stalled transfer and retry from the partial file.
        self.drop_acks = 0
        self.resumes = 0

    def run(self):
        try:
            self.ws = WS("/agent", "vncguard.v1")
            op, data = self.ws.recv()
            ftype, payload = data[0], data[1:]
            auth = json.loads(payload.decode())
            assert ftype == 1 and auth["t"] == "auth", auth
            nonce = base64.b64decode(auth["nonce"])
            proof = hmac.new(AUTH_KEY, nonce, hashlib.sha256).hexdigest()
            client_nonce = secrets.token_bytes(32)
            hello = {
                "t": "hello",
                "proof": proof,
                "client_nonce": base64.b64encode(client_nonce).decode(),
                "instance": DEVICE["instance"],
                "device": DEVICE,
            }
            self.ws.send(0x2, bytes([1]) + json.dumps(hello).encode())
            op, data = self.ws.recv()
            ack = json.loads(data[1:].decode())
            assert ack["t"] == "hello_ack", ack
            assert ack.get("secure") is True, ack
            server_nonce = base64.b64decode(ack["server_nonce"])
            key = hkdf(AUTH_KEY, client_nonce + server_nonce, SESSION_INFO, 32)
            self.aes = AESGCM(key)
            self.ready.set()
            while True:
                ftype, payload = self.recv_frame()
                if ftype == 3:
                    self.on_chunk(payload)
                    continue
                if ftype != 1:
                    continue
                msg = json.loads(payload.decode())
                self.seen.append(msg)
                if msg.get("t") == "ping":
                    self.send_json({"t": "pong", "ts": msg.get("ts", 0)})
                    continue
                rid = msg.get("id")
                if rid is None:
                    continue
                cmd = msg.get("cmd", "")
                args = msg.get("args") or {}
                if cmd == "info":
                    self.reply(rid, True, dict(DEVICE, id=DEVICE["instance"]))
                elif cmd == "sms":
                    self.reply(rid, False, None,
                               "iOS does not give apps access to SMS, call logs or other apps' notifications")
                elif cmd == "screen_start":
                    self.reply(rid, False,
                               {"ok": False, "needs_consent": True},
                               "approve screen capture on the device")
                elif cmd == "selftest":
                    self.reply(rid, True, {
                        "ok": True, "passed": 2, "failed": 0, "ms": 7,
                        "tests": [{"name": "sha256", "ok": True, "ms": 1},
                                  {"name": "aes-256-gcm", "ok": True, "ms": 2}],
                        "device": {"model": "iPhone17,2", "ios": "27.2.1", "app": "1.0"},
                        "password_set": True,
                        "log": ["selftest PASS sha256", "selftest PASS aes-256-gcm"],
                    })
                elif cmd == "log":
                    self.reply(rid, True, {"ok": True, "count": 2,
                                           "lines": ["line one", "line two"],
                                           "log": "line one\nline two"})
                elif cmd == "file_get":
                    path = str(args.get("path", ""))
                    data = self.files.get(path, b"")
                    self.reply(rid, True, {"tid": rid, "size": len(data),
                                           "name": os.path.basename(path), "offset": 0})
                    threading.Thread(target=self.send_download, args=(rid, data),
                                     daemon=True).start()
                elif cmd == "file_put":
                    tid = str(args.get("tid") or rid)
                    self.sha_seen = args.get("sha256")
                    self.put_paths.append(str(args.get("path") or ""))
                    offset = int(args.get("offset", 0))
                    buf = self.uploads.get(tid)
                    if offset < 0 and buf is not None:
                        # Resume: report how much of the partial file exists.
                        self.resumes += 1
                    else:
                        buf = bytearray()
                        offset = 0
                        self.uploads[tid] = buf
                    self.reply(rid, True, {"tid": tid, "offset": len(buf),
                                           "path": args.get("path", "")})
                elif cmd == "file_end":
                    tid = str(args.get("tid") or rid)
                    data = bytes(self.uploads.pop(tid, bytearray()))
                    self.uploaded[tid] = data
                    self.reply(rid, True, {"path": args.get("path", ""), "size": len(data)})
                else:
                    self.reply(rid, True, {"echo": cmd})
        except Exception as e:
            self.errors.append("%s: %s" % (type(e).__name__, e))

    def recv_frame(self):
        op, data = self.ws.recv()
        if op != 0x2:
            raise RuntimeError("expected binary, got opcode %d" % op)
        if data[0] == 7:
            nonce, ct = data[1:13], data[13:]
            want = struct.pack(">I", 2) + struct.pack(">Q", self.rx)
            assert nonce == want, "rx counter mismatch"
            self.rx += 1
            plain = self.aes.decrypt(nonce, ct, AAD)
            return plain[0], plain[1:]
        return data[0], data[1:]

    def send_frame(self, ftype, payload):
        body = bytes([ftype]) + payload
        with self.send_lock:
            nonce = struct.pack(">I", 1) + struct.pack(">Q", self.tx)
            self.tx += 1
            ct = self.aes.encrypt(nonce, body, AAD)
            self.ws.send(0x2, bytes([7]) + nonce + ct)

    def send_json(self, obj):
        self.send_frame(1, json.dumps(obj).encode())

    def reply(self, rid, ok, data=None, error=None):
        msg = {"id": rid, "ok": ok, "done": True}
        if data is not None:
            msg["data"] = data
        if error:
            msg["error"] = error
        self.send_json(msg)

    def send_download(self, tid, data):
        try:
            tid_bytes = tid.encode()
            for off in range(0, len(data), CHUNK):
                chunk = data[off:off + CHUNK]
                payload = bytes([len(tid_bytes)]) + tid_bytes + struct.pack(">Q", off) + chunk
                self.send_frame(4, payload)
            self.send_json({"t": "file_done", "tid": tid, "size": len(data), "path": "x"})
        except Exception as e:
            self.errors.append("download: %s" % e)

    def on_chunk(self, payload):
        if len(payload) < 10:
            return
        tl = payload[0]
        if len(payload) < 1 + tl + 8:
            return
        tid = payload[1:1 + tl].decode()
        off = struct.unpack(">Q", payload[1 + tl:1 + tl + 8])[0]
        data = payload[1 + tl + 8:]
        buf = self.uploads.get(tid)
        if buf is None:
            return
        if len(buf) < off + len(data):
            buf.extend(b"\x00" * (off + len(data) - len(buf)))
        buf[off:off + len(data)] = data
        if self.drop_acks > 0:
            self.drop_acks -= 1
            return
        self.send_json({"t": "ack", "kind": "up", "tid": tid, "offset": off + len(data)})


def wait_port(timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        try:
            socket.create_connection(("127.0.0.1", PORT), timeout=0.5).close()
            return True
        except OSError:
            time.sleep(0.1)
    return False


def read_until(ws, want_type, timeout=15, name=None):
    end = time.time() + timeout
    while time.time() < end:
        op, data = ws.recv()
        if op != 0x1:
            continue
        msg = json.loads(data.decode())
        if msg.get("type") == want_type and (name is None or msg.get("name") == name):
            return msg
    raise TimeoutError("no %s message" % want_type)


def main():
    data_dir = "/tmp/vgtest-ios"
    shutil.rmtree(data_dir, ignore_errors=True)
    os.makedirs(data_dir, exist_ok=True)
    proc = subprocess.Popen(
        [sys.executable, CONTROLLER, "--http", "--port", str(PORT),
         "--host", "127.0.0.1", "--password", PASSWORD,
         "--data-dir", data_dir, "--no-terminal", "--upload-stall", "2"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        if not wait_port():
            raise SystemExit("controller did not start")
        agent = FakeAgent()
        agent.start()
        if not agent.ready.wait(10):
            raise SystemExit("agent handshake failed: %s" % agent.errors)
        print("PASS handshake (auth -> hello -> hello_ack, AES-GCM ready)")

        ui = WS("/ui")
        msg = read_until(ui, "devices")
        devs = msg["devices"]
        assert len(devs) == 1, devs
        d = devs[0]
        assert d["platform"] == "ios", d
        assert d["os"] == "27.2.1", d
        assert "screen" in d["caps"], d
        assert d["limits"]["sms"] == "no", d
        print("PASS controller reports platform=ios, os=%s, caps=%d, limits.sms=no"
              % (d["os"], len(d["caps"])))

        ui.send_json({"cmd": "select", "device": d["id"]})
        read_until(ui, "selected")

        ui.send_json({"cmd": "agent", "name": "info", "args": {}})
        res = read_until(ui, "result", name="info")
        assert res["ok"] and res["data"]["platform"] == "ios", res
        print("PASS info round-trip through encrypted channel")

        # iOS-only diagnostics: the agent answers with known-answer test results.
        ui.send_json({"cmd": "agent", "name": "selftest", "args": {}})
        res = read_until(ui, "result", name="selftest")
        assert res["ok"] and res["data"]["failed"] == 0, res
        assert len(res["data"]["tests"]) == 2 and res["data"]["device"]["ios"], res
        print("PASS selftest round-trip: %d passed, %d failed, %d ms"
              % (res["data"]["passed"], res["data"]["failed"], res["data"]["ms"]))

        ui.send_json({"cmd": "agent", "name": "log", "args": {}})
        res = read_until(ui, "result", name="log")
        assert res["ok"] and len(res["data"]["lines"]) == 2, res
        print("PASS device log round-trip: %d lines" % res["data"]["count"])

        page = urllib.request.urlopen("http://127.0.0.1:%d/" % PORT, timeout=10).read().decode()
        assert 'data-action="selftest"' in page and 'class="ios-only"' in page, "self-test button missing"
        assert "function renderSelfTest" in page, "self-test renderer missing"
        print("PASS browser UI exposes the iOS-only self-test button and renderer")

        # Parse the inline JavaScript with node when it is installed: a stray
        # bracket in the controller HTML would otherwise only show up as a
        # dead UI in a browser.
        blocks = re.findall(r"<script[^>]*>(.*?)</script>", page, re.S)
        node = shutil.which("node")
        if blocks and node:
            fd, js_path = tempfile.mkstemp(suffix=".js")
            try:
                with os.fdopen(fd, "w") as f:
                    f.write("\n".join(blocks))
                parsed = subprocess.run([node, "--check", js_path],
                                        capture_output=True, text=True)
                assert parsed.returncode == 0, parsed.stderr
            finally:
                os.unlink(js_path)
            print("PASS browser script parses (node --check, %d blocks)" % len(blocks))

        ui.send_json({"cmd": "agent", "name": "sms", "args": {"limit": 10}})
        res = read_until(ui, "result", name="sms")
        assert res["ok"] is False and "SMS" in res["error"], res
        print("PASS unsupported SMS surfaces an error: %s" % res["error"][:60])

        ui.send_json({"cmd": "agent", "name": "screen_start", "args": {"fps": 5}})
        res = read_until(ui, "result", name="screen_start")
        assert res["ok"] is False and res["data"]["needs_consent"] is True, res
        end = time.time() + 5
        got = False
        while time.time() < end and not got:
            op, data = ui.recv()
            if op != 0x1:
                continue
            msg = json.loads(data.decode())
            if msg.get("type") == "event" and msg.get("event") == "needs_consent":
                got = True
        assert got, "needs_consent event not delivered"
        print("PASS needs_consent result + event reach the browser")

        # ---- download: agent -> controller (T_FILE_DOWN = 4)
        payload = bytes(range(256)) * 3000  # 768 KB, three chunks
        agent.files["Documents/big.bin"] = payload
        ui.send_json({"cmd": "download", "path": "Documents/big.bin"})
        read_until(ui, "result", name="download")          # started
        done = read_until(ui, "result", name="download")   # done
        assert done["ok"], done
        url = done["data"]["url"]
        got = urllib.request.urlopen("http://127.0.0.1:%d%s" % (PORT, url), timeout=15).read()
        assert got == payload, "downloaded bytes differ (%d vs %d)" % (len(got), len(payload))
        print("PASS download: %d bytes reassembled from T_FILE_DOWN frames" % len(got))

        # ---- upload: controller -> agent (T_FILE_UP = 3)
        body = os.urandom(500 * 1024)
        q = urllib.parse.urlencode({"device": d["id"], "path": "Documents/up.bin"})
        req = urllib.request.Request("http://127.0.0.1:%d/upload?%s" % (PORT, q),
                                     data=body, method="POST")
        with urllib.request.urlopen(req, timeout=30) as r:
            up = json.load(r)
        assert up["ok"], up
        end = time.time() + 10
        while time.time() < end and not any(v == body for v in agent.uploaded.values()):
            time.sleep(0.1)
        assert any(v == body for v in agent.uploaded.values()), "uploaded bytes did not arrive"
        want = hashlib.sha256(body).hexdigest()
        assert agent.sha_seen == want, "staging hash %r != %r" % (agent.sha_seen, want)
        print("PASS upload: %d bytes delivered in T_FILE_UP frames (sha from staging)" % len(body))

        # ---- stalled upload resumes from the device's partial file
        # The mock swallows every chunk ack, so the controller sees no
        # progress and (with --upload-stall 2) retries with offset -1.
        agent.drop_acks = 10
        agent.resumes = 0
        body2 = os.urandom(700 * 1024)
        q = urllib.parse.urlencode({"device": d["id"], "path": "Documents/resume.bin"})
        req = urllib.request.Request("http://127.0.0.1:%d/upload?%s" % (PORT, q),
                                     data=body2, method="POST")
        with urllib.request.urlopen(req, timeout=60) as r:
            up = json.load(r)
        assert up["ok"], up
        assert agent.resumes >= 1, "controller did not resume the stalled upload"
        assert any(v == body2 for v in agent.uploaded.values()), "resumed bytes differ"
        print("PASS stalled upload resumes from the partial file (%d resume(s))"
              % agent.resumes)
        agent.drop_acks = 0

        # Folder upload: the browser sends every file with its relative path,
        # and the agent creates the missing parents in one resolve.
        nested = b"nested" * 100
        q = urllib.parse.urlencode({"device": d["id"], "path": "Documents/trip/day1/a.txt"})
        req = urllib.request.Request("http://127.0.0.1:%d/upload?%s" % (PORT, q),
                                     data=nested, method="POST")
        with urllib.request.urlopen(req, timeout=30) as r:
            assert json.load(r)["ok"]
        assert agent.put_paths[-1] == "Documents/trip/day1/a.txt", agent.put_paths[-1]
        print("PASS folder upload keeps the nested relative path")

        # Bare upload (no path): on iOS it lands in Documents by name, never
        # in the Android-only /sdcard/Download tree.
        q = urllib.parse.urlencode({"device": d["id"], "name": "loose name.bin"})
        req = urllib.request.Request("http://127.0.0.1:%d/upload?%s" % (PORT, q),
                                     data=b"x", method="POST")
        with urllib.request.urlopen(req, timeout=30) as r:
            assert json.load(r)["ok"]
        assert agent.put_paths[-1] == "loose_name.bin", agent.put_paths[-1]
        print("PASS bare iOS upload lands in Documents")

        assert not agent.errors, agent.errors
        print("PASS no agent-side errors")
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()


if __name__ == "__main__":
    main()
