#!/usr/bin/env python3
"""Mirror of Sources/Core/VGCrypto.m's AES-256-GCM to prove the hand-written
GHASH/CTR/tag construction matches a reference implementation."""
import os
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


def ecb(key, block):
    e = Cipher(algorithms.AES(key), modes.ECB()).encryptor()
    return e.update(block) + e.finalize()


def gf_mul(y, h):
    z = bytearray(16)
    v = bytearray(h)
    for i in range(128):
        if y[i >> 3] & (0x80 >> (i & 7)):
            for j in range(16):
                z[j] ^= v[j]
        lsb = v[15] & 1
        for j in range(15, 0, -1):
            v[j] = ((v[j] >> 1) | ((v[j - 1] << 7) & 0xFF)) & 0xFF
        v[0] = (v[0] >> 1) & 0xFF
        if lsb:
            v[0] ^= 0xE1
    return bytes(z)


def ghash(aad, ct, h):
    y = bytearray(16)
    for buf in (aad, ct):
        i = 0
        while i + 16 <= len(buf):
            for k in range(16):
                y[k] ^= buf[i + k]
            y = bytearray(gf_mul(y, h))
            i += 16
        if i < len(buf):
            b = bytearray(16)
            b[:len(buf) - i] = buf[i:]
            for k in range(16):
                y[k] ^= b[k]
            y = bytearray(gf_mul(y, h))
    lens = (len(aad) * 8).to_bytes(8, "big") + (len(ct) * 8).to_bytes(8, "big")
    for k in range(16):
        y[k] ^= lens[k]
    return bytes(gf_mul(y, h))


def seal(key, nonce, pt, aad):
    h = ecb(key, bytes(16))
    j0 = nonce + b"\x00\x00\x00\x01"
    ek = ecb(key, j0)
    c = Cipher(algorithms.AES(key), modes.CTR(nonce + b"\x00\x00\x00\x02")).encryptor()
    ct = c.update(pt) + c.finalize()
    tag = bytes(a ^ b for a, b in zip(ghash(aad, ct, h), ek))
    return nonce + ct + tag


fails = 0
for n in range(300):
    key = os.urandom(32)
    nonce = os.urandom(12)
    pt = os.urandom(n * 7 % 4096)
    aad = os.urandom(n % 37)
    mine = seal(key, nonce, pt, aad)
    ref = AESGCM(key).encrypt(nonce, pt, aad)
    if mine[12:] != ref:
        fails += 1
        print("MISMATCH", n, len(pt), len(aad))
        break
print("vectors=300 failures=%d" % fails)
