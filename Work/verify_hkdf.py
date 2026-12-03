#!/usr/bin/env python3
import os, hmac, hashlib
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives import hashes


def objc_hkdf(ikm, salt, info, n):
    prk = hmac.new(salt, ikm, hashlib.sha256).digest()
    out, t, c = b"", b"", 1
    while len(out) < n:
        t = hmac.new(prk, t + info + bytes([c]), hashlib.sha256).digest()
        out += t
        c += 1
    return out[:n]


ok = 0
for _ in range(50):
    ikm, salt, info = os.urandom(32), os.urandom(64), b"vncguard-session-v1"
    mine = objc_hkdf(ikm, salt, info, 32)
    ref = HKDF(algorithm=hashes.SHA256(), length=32, salt=salt, info=info).derive(ikm)
    ok += mine == ref
print("hkdf ok", ok, "/50")
