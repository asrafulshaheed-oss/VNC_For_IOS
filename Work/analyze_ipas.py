#!/usr/bin/env python3
"""Read-only inspector for the reference IPAs in Parental_Control/.

Prints bundle metadata, privacy usage strings, background modes, URL schemes,
extensions and linked frameworks.  Writes nothing outside this script's
stdout; extracted data stays in memory.
"""
import glob
import os
import plistlib
import struct
import zipfile

ROOT = "/home/boss/Music/VNC_For_Android/VNC_For_IOS/Parental_Control"


def macho_info(data: bytes):
    """Return (cputype, encrypted_range) for a thin/thin-ish Mach-O."""
    if len(data) < 32:
        return None
    magic = struct.unpack(">I", data[:4])[0]
    if magic not in (0xFEEDFACE, 0xFEEDFACF, 0xCEFAEDFE, 0xCFFAEDFE):
        return None
    le = magic in (0xCEFAEDFE, 0xCFFAEDFE)
    endian = "<" if le else ">"
    is64 = magic in (0xFEEDFACF, 0xCFFAEDFE)
    cputype = struct.unpack(endian + "i", data[4:8])[0]
    ncmds = struct.unpack(endian + "I", data[16:20])[0]
    off = 32 if is64 else 28
    enc = None
    for _ in range(min(ncmds, 4096)):
        if off + 8 > len(data):
            break
        cmd, cmdsize = struct.unpack(endian + "II", data[off:off + 8])
        if cmdsize < 8:
            break
        if cmd == 0x2C:  # LC_ENCRYPTION_INFO
            cryptoff, cryptsize, cryptid = struct.unpack(endian + "III", data[off + 8:off + 20])
            enc = (cryptoff, cryptsize, cryptid)
        elif cmd == 0x2D:  # LC_ENCRYPTION_INFO_64
            cryptoff, cryptsize, cryptid = struct.unpack(endian + "III", data[off + 8:off + 20])
            enc = (cryptoff, cryptsize, cryptid)
        off += cmdsize
    return cputype, enc


def dump(path):
    print("=" * 78)
    print(os.path.basename(path), "%.1f MB" % (os.path.getsize(path) / 1e6))
    with zipfile.ZipFile(path) as z:
        names = z.namelist()
        apps = sorted({n.split("/")[1] for n in names
                       if n.startswith("Payload/") and n.count("/") >= 2
                       and n.split("/")[1].endswith(".app")})
        print("apps:", apps)
        for app in apps:
            base = "Payload/" + app
            info_name = base + "/Info.plist"
            if info_name in names:
                d = plistlib.loads(z.read(info_name))
                for k in ("CFBundleIdentifier", "CFBundleDisplayName", "CFBundleName",
                          "CFBundleShortVersionString", "CFBundleVersion",
                          "MinimumOSVersion", "UIDeviceFamily", "UIBackgroundModes",
                          "LSApplicationQueriesSchemes", "UIRequiredDeviceCapabilities",
                          "NSPrincipalClass", "ITSAppUsesNonExemptEncryption"):
                    if k in d:
                        print("  %-32s %s" % (k + ":", d[k]))
                for k in sorted(d):
                    if k.startswith("NS") and k.endswith("UsageDescription"):
                        print("  %-32s %s" % (k + ":", str(d[k])[:160]))
                for t in d.get("CFBundleURLTypes", []):
                    print("  URL scheme:                  ", t.get("CFBundleURLSchemes"))
                print("  document types:              ", [x.get("CFBundleTypeName") for x in d.get("CFBundleDocumentTypes", [])])
                if "NSExtension" in d:
                    print("  NSExtension:                 ", d["NSExtension"])
            # PlugIns / extensions
            for n in names:
                if n.startswith(base + "/PlugIns/") and n.endswith("/Info.plist"):
                    try:
                        e = plistlib.loads(z.read(n))
                        ext = e.get("NSExtension", {})
                        print("  plugin %-22s %s  %s" % (n.split("/")[-2],
                              e.get("CFBundleIdentifier"), ext.get("NSExtensionPointIdentifier")))
                        if ext.get("NSExtensionAttributes"):
                            print("     attrs:", str(ext["NSExtensionAttributes"])[:300])
                    except Exception as ex:
                        print("  plugin parse error", n, ex)
            # Frameworks
            fws = sorted({n.split("/")[3] for n in names
                          if n.startswith(base + "/Frameworks/") and n.count("/") >= 4})
            print("  frameworks:", ", ".join(fws[:40]) + (" ..." if len(fws) > 40 else ""))
            # Binary
            exe = d.get("CFBundleExecutable", app[:-4]) if info_name in names else app[:-4]
            bin_name = base + "/" + exe
            if bin_name in names:
                data = z.read(bin_name)
                print("  executable: %s  %.1f MB" % (exe, len(data) / 1e6))
                mi = macho_info(data)
                if mi:
                    cputype, enc = mi
                    print("  cputype=%s encryption=%s" % (cputype, enc))
            # Mobileprovision
            mp = base + "/embedded.mobileprovision"
            if mp in names:
                print("  embedded.mobileprovision: yes")
    print()


def main():
    for path in sorted(glob.glob(os.path.join(ROOT, "*.ipa"))):
        try:
            dump(path)
        except Exception as exc:
            print("ERROR", path, exc)


if __name__ == "__main__":
    main()
