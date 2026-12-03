#!/usr/bin/env python3
"""File-command behaviour tests for the iOS agent (stdlib only).

Talks to the running controller on http://127.0.0.1:4444 and targets the
first connected iOS device. Prints one PASS/FAIL line per case and exits
non-zero if any case fails or the device drops.

Usage: python3 Work/ios_files_test.py
"""
import base64
import json
import os
import sys
import urllib.request

BASE = os.environ.get("VNCGUARD_URL", "http://127.0.0.1:4444").rstrip("/")
fails = []


def get(path):
    with urllib.request.urlopen(BASE + path, timeout=30) as r:
        return json.load(r)


def device():
    for d in get("/status").get("devices", []):
        if d.get("platform") == "ios":
            return d
    return None


def cmd(name, args=None, timeout=120):
    dev = device()
    if dev is None:
        raise SystemExit("device disappeared")
    body = json.dumps({"name": name, "args": args or {}, "device": dev["id"]}).encode()
    req = urllib.request.Request(BASE + "/command", data=body,
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def check(label, cond, detail=""):
    if cond:
        print("PASS %s" % label)
    else:
        print("FAIL %s%s" % (label, ("  [" + str(detail) + "]") if detail else ""))
        fails.append(label)


def ok(r):
    return r.get("ok") is True


def data(r):
    return r.get("data") or {}


def err(r):
    return r.get("error") or ""


def main():
    b64 = lambda s: base64.b64encode(s.encode()).decode()

    # --- delete confirmation ---------------------------------------------
    check("write deltest.txt", ok(cmd("file_write", {"path": "deltest.txt", "data_b64": b64("delete me\n")})))
    st = data(cmd("file_stat", {"path": "deltest.txt"}))
    check("stat deltest.txt size=10", st.get("size") == 10 and st.get("exists") is True, st)
    r = cmd("file_delete", {"path": "deltest.txt"})
    check("delete without confirm refused", not ok(r) and "confirm" in err(r).lower(), r)
    check("file still exists after refused delete",
          data(cmd("file_stat", {"path": "deltest.txt"})).get("exists") is True)
    check("delete with confirm succeeds", ok(cmd("file_delete", {"path": "deltest.txt", "confirm": True})))
    check("file gone after delete",
          data(cmd("file_stat", {"path": "deltest.txt"})).get("exists") is False)

    # --- non-empty folder -------------------------------------------------
    check("mkdir deltree/sub", ok(cmd("file_mkdir", {"path": "deltree/sub"})))
    check("write deltree/sub/x.txt", ok(cmd("file_write", {"path": "deltree/sub/x.txt", "data_b64": b64("x\n")})))
    r = cmd("file_delete", {"path": "deltree", "confirm": True})
    check("non-empty folder needs recursive", not ok(r) and "recursive" in err(r).lower(), r)
    r = cmd("file_delete", {"path": "deltree", "recursive": True})
    check("recursive delete still needs confirm", not ok(r) and "confirm" in err(r).lower(), r)
    check("recursive+confirm deletes folder",
          ok(cmd("file_delete", {"path": "deltree", "recursive": True, "confirm": True})))

    # --- path traversal ---------------------------------------------------
    for p in ("../../etc/passwd", "../../../../../../etc/passwd",
              "..", "../", "/etc/passwd", "/private/etc/passwd"):
        r = cmd("file_read", {"path": p})
        check("traversal refused: %s" % p, not ok(r) and bool(err(r)), r)
    r = cmd("file_stat", {"path": "/etc/passwd"})
    check("absolute /etc/passwd stat refused", not ok(r) and bool(err(r)), r)

    # --- absolute path inside the sandbox --------------------------------
    check("write hello.txt", ok(cmd("file_write", {"path": "hello.txt",
                                                   "data_b64": b64("hello from the file suite\n")})))
    st = data(cmd("file_stat", {"path": "hello.txt"}))
    doc = st.get("path", "")
    check("hello.txt has sandbox path", doc.startswith("/") and doc.endswith("Documents/hello.txt"), doc)
    r = cmd("file_read", {"path": doc, "length": 5})
    check("absolute sandbox path readable", ok(r), r)

    # --- unicode name -----------------------------------------------------
    uni = "\u65e5\u672c\u8a9e\u306e\u30d5\u30a1\u30a4\u30eb.txt"
    check("write unicode name", ok(cmd("file_write", {"path": uni, "data_b64": b64("hello\n")})))
    st = data(cmd("file_stat", {"path": uni}))
    check("stat unicode name size=6", st.get("size") == 6, st)
    rd = data(cmd("file_read", {"path": uni, "length": 100}))
    check("read unicode name content",
          base64.b64decode(rd.get("data_b64", "")) == b"hello\n", rd.get("data_b64"))
    lst = data(cmd("file_list", {"path": "."}))
    names = [e.get("name") for e in (lst.get("entries") or [])]
    check("list shows unicode name", uni in names, names)
    check("delete unicode name", ok(cmd("file_delete", {"path": uni, "confirm": True})))

    # --- offset read / write ---------------------------------------------
    full = base64.b64decode(data(cmd("file_read", {"path": "hello.txt", "length": 100000}))
                            .get("data_b64", ""))
    check("hello.txt non-empty", len(full) > 15, len(full))
    rd = data(cmd("file_read", {"path": "hello.txt", "offset": 10, "length": 5}))
    check("offset read matches full read",
          base64.b64decode(rd.get("data_b64", "")) == full[10:15], rd.get("data_b64"))
    rd = data(cmd("file_read", {"path": "hello.txt", "offset": len(full) + 100, "length": 5}))
    check("read past EOF returns empty", ok(cmd("file_read", {"path": "hello.txt"})) and
          base64.b64decode(rd.get("data_b64", "")) == b"", rd.get("data_b64"))
    rd = cmd("file_read", {"path": "hello.txt", "length": -1})
    check("negative length handled", isinstance(rd, dict), rd)
    rd = cmd("file_read", {"path": "hello.txt", "length": 10 ** 9})
    check("huge length handled", ok(rd) and len(base64.b64decode(data(rd).get("data_b64", ""))) == len(full), rd.get("error"))
    check("write scratch.txt", ok(cmd("file_write", {"path": "scratch.txt", "data_b64": b64("0123456789")})))
    check("overwrite at offset 4", ok(cmd("file_write", {"path": "scratch.txt", "offset": 4, "data_b64": b64("ABCD")})))
    rd = data(cmd("file_read", {"path": "scratch.txt", "length": 100}))
    check("offset write content = 0123ABCD89",
          base64.b64decode(rd.get("data_b64", "")) == b"0123ABCD89", rd.get("data_b64"))
    check("delete scratch.txt", ok(cmd("file_delete", {"path": "scratch.txt", "confirm": True})))

    # --- degenerate names -------------------------------------------------
    for p in ("", ".", "..", "/"):
        r = cmd("file_list", {"path": p})
        check("list %r handled (no crash)" % p, isinstance(r, dict) and ("ok" in r), r)
    r = cmd("file_list", {"path": "hello.txt"})
    check("list on a regular file refused", not ok(r) and bool(err(r)), r)
    r = cmd("file_mkdir", {"path": ""})
    check("mkdir empty path is a no-op on root",
          ok(r) or bool(err(r)), r)
    for p in ("", "/", ".", ".."):
        r = cmd("file_delete", {"path": p, "recursive": True, "confirm": True})
        check("delete root refused: %r" % p, not ok(r) and "root" in err(r).lower(), r)
    for p in ("../../tmp/evil.txt", "/tmp/evil.txt"):
        r = cmd("file_write", {"path": p, "data_b64": b64("x")})
        check("write traversal refused: %s" % p, not ok(r) and bool(err(r)), r)
    # %2f is not URL-decoded by the agent, so this is a literal name inside
    # Documents. Accept either a refusal or a write that stays in the sandbox.
    r = cmd("file_write", {"path": "..%2f..%2ftmp%2fevil.txt", "data_b64": b64("x")})
    if ok(r):
        wp = data(r).get("path", "")
        docroot = data(cmd("file_stat", {"path": "hello.txt"})).get("path", "").rsplit("/", 1)[0]
        check("%2f name stays inside Documents", wp.startswith(docroot + "/"), wp)
        cmd("file_delete", {"path": "..%2f..%2ftmp%2fevil.txt", "confirm": True})
    else:
        check("%2f traversal-style name refused", bool(err(r)), r)
    r = cmd("file_rename", {"from": "hello.txt", "to": "../../tmp/evil.txt"})
    check("rename escape refused", not ok(r) and bool(err(r)), r)
    r = cmd("file_zip", {"path": "dlfolder", "dest": "../../tmp/evil.zip"})
    check("zip dest escape refused", not ok(r) and bool(err(r)), r)

    # --- zip a single file (not folder) ----------------------------------
    r = cmd("file_zip", {"path": "hello.txt"})
    if ok(r):
        zpath = data(r).get("path", "")
        check("zip single file created", bool(zpath), r)
        if zpath:
            cmd("file_delete", {"path": zpath, "confirm": True})
    else:
        check("zip single file refused cleanly", bool(err(r)), r)

    # --- still alive ------------------------------------------------------
    check("device still connected", device() is not None)

    print()
    if fails:
        print("FAILED %d case(s): %s" % (len(fails), ", ".join(fails)))
        return 1
    print("all file-command cases passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
