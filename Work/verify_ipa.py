#!/usr/bin/env python3
"""Static verification of Our_version/Apps/VNCGuard-iOS.ipa.

Checks the things that break a sideloaded build in ways the source tree cannot
show: Mach-O architecture/platform, bundle layout, extension wiring, icon
sizes, privacy strings, transport exceptions, and the entitlements actually
embedded in the code signature (application-identifier + app group).

Run: python3 Work/verify_ipa.py [path/to.ipa]
Exit code 0 = every check passed.
"""
import os
import plistlib
import struct
import subprocess
import sys
import tempfile
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_IPA = os.path.join(ROOT, "Our_version", "Apps", "VNCGuard-iOS.ipa")
LDID = os.path.join(ROOT, "Work", "toolchain", "theos", "toolchain",
                    "linux", "iphone", "bin", "ldid")

CPU_TYPE_ARM64 = 0x0100000C
MH_EXECUTE = 2
PLATFORM_IOS = 2
LC_BUILD_VERSION = 0x32
LC_VERSION_MIN_IPHONEOS = 0x25
MH_MAGIC_64 = 0xFEEDFACF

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


def fmt_version(v):
    major, minor, patch = (v >> 16) & 0xFFFF, (v >> 8) & 0xFF, v & 0xFF
    return "%d.%d" % (major, minor) if patch == 0 else "%d.%d.%d" % (major, minor, patch)


def parse_macho(data, label):
    if len(data) < 32:
        return None
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic != MH_MAGIC_64:
        check("%s is 64-bit Mach-O" % label, False, "magic 0x%08x" % magic)
        return None
    cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, _ = struct.unpack_from(
        "<iiIIIII", data, 4)
    info = {"cputype": cputype, "filetype": filetype,
            "platform": None, "minos": None, "sdk": None, "cmds": ncmds}
    off = 32
    for _ in range(ncmds):
        if off + 8 > len(data):
            break
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmdsize < 8:
            break
        if cmd == LC_BUILD_VERSION and off + 24 <= len(data):
            platform, minos, sdk, _ntools = struct.unpack_from("<IIII", data, off + 8)
            info["platform"] = platform
            info["minos"] = fmt_version(minos)
            info["sdk"] = fmt_version(sdk)
        elif cmd == LC_VERSION_MIN_IPHONEOS and off + 16 <= len(data):
            version, sdk = struct.unpack_from("<II", data, off + 8)
            info["platform"] = PLATFORM_IOS
            info["minos"] = fmt_version(version)
            info["sdk"] = fmt_version(sdk)
        off += cmdsize
    check("%s is arm64" % label, info["cputype"] == CPU_TYPE_ARM64,
          "cputype 0x%x" % info["cputype"])
    check("%s is an executable" % label, info["filetype"] == MH_EXECUTE,
          "filetype %d" % info["filetype"])
    check("%s targets iOS" % label, info["platform"] == PLATFORM_IOS,
          "platform %s" % info["platform"])
    check("%s minimum iOS is 18.0" % label, info["minos"] == "18.0",
          "minos %s, sdk %s" % (info["minos"], info["sdk"]))
    return info


def png_size(data):
    if len(data) < 24 or data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
        return None
    return struct.unpack(">II", data[16:24])


def embedded_entitlements(binary_path, label):
    if not os.access(LDID, os.X_OK):
        check("%s entitlements (ldid present)" % label, False, "ldid missing at %s" % LDID)
        return {}
    proc = subprocess.run([LDID, "-e", binary_path], capture_output=True, timeout=30)
    if proc.returncode != 0 or not proc.stdout.strip():
        check("%s has a code signature with entitlements" % label, False,
              (proc.stderr or proc.stdout).decode("utf-8", "replace")[:200])
        return {}
    try:
        ent = plistlib.loads(proc.stdout)
    except Exception as e:
        check("%s entitlements parse" % label, False, str(e))
        return {}
    print("    %s entitlements: %s" % (label, ", ".join(sorted(ent))))
    return ent


def main():
    ipa = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_IPA
    check("IPA exists", os.path.isfile(ipa), ipa)
    if not os.path.isfile(ipa):
        return 1

    with zipfile.ZipFile(ipa) as z:
        names = z.namelist()
        bad = z.testzip()
        check("zip archive is intact", bad is None, str(bad))
        check("no __MACOSX junk", not any(n.startswith("__MACOSX") for n in names))
        check("no .DS_Store files", not any(n.endswith(".DS_Store") for n in names))
        apps = sorted({n.split("/")[1] for n in names
                       if n.startswith("Payload/") and len(n.split("/")) > 2
                       and n.split("/")[1].endswith(".app")})
        check("exactly one .app in Payload", len(apps) == 1, str(apps))
        if len(apps) != 1:
            return 1
        app = apps[0]
        base = "Payload/" + app
        prefix = base + "/"
        entries = [n[len(prefix):] for n in names if n.startswith(prefix)]
        print("    bundle: %s (%d entries)" % (app, len(entries)))

        info = plistlib.loads(z.read(prefix + "Info.plist"))
        check("CFBundleIdentifier", info.get("CFBundleIdentifier") == "com.vncguard.ios",
              str(info.get("CFBundleIdentifier")))
        check("CFBundleExecutable", info.get("CFBundleExecutable") == "VNCGuard",
              str(info.get("CFBundleExecutable")))
        check("CFBundlePackageType is APPL", info.get("CFBundlePackageType") == "APPL")
        check("MinimumOSVersion is 18.0", info.get("MinimumOSVersion") == "18.0",
              str(info.get("MinimumOSVersion")))
        check("UIBackgroundModes has audio",
              "audio" in (info.get("UIBackgroundModes") or []),
              str(info.get("UIBackgroundModes")))
        for key in ("NSCameraUsageDescription", "NSMicrophoneUsageDescription",
                    "NSPhotoLibraryUsageDescription", "NSContactsUsageDescription",
                    "NSLocationWhenInUseUsageDescription"):
            check("%s present" % key, bool(info.get(key)))
        ats = info.get("NSAppTransportSecurity") or {}
        check("ATS allows plain http/ws servers", ats.get("NSAllowsArbitraryLoads") is True,
              str(ats))
        scene = info.get("UIApplicationSceneManifest") or {}
        conf = scene.get("UISceneConfigurations") or {}
        roles = conf.get("UIWindowSceneSessionRoleApplication") or []
        check("scene delegate configured",
              bool(roles) and roles[0].get("UISceneDelegateClassName") == "VGSceneDelegate",
              str(roles))

        exe_rel = info.get("CFBundleExecutable", "VNCGuard")
        exe_path = prefix + exe_rel
        check("main executable present", exe_path in names)
        exe_data = z.read(exe_path)
        check("main executable is not empty", len(exe_data) > 100000,
              "%d bytes" % len(exe_data))
        parse_macho(exe_data, "main executable")

        # Icons: every declared name must resolve for @2x and @3x.
        icon_names = []
        for key in ("CFBundleIconFiles",):
            icon_names += info.get(key) or []
        primary = ((info.get("CFBundleIcons") or {}).get("CFBundlePrimaryIcon") or {})
        icon_names += primary.get("CFBundleIconFiles") or []
        icon_names = sorted(set(icon_names))
        check("icon names declared", bool(icon_names), str(icon_names))
        for name in icon_names:
            for scale, want in (("@2x", 2), ("@3x", 3)):
                fn = prefix + name + scale + ".png"
                if want == 3 and (name.endswith("76x76")):
                    continue
                if not check("icon %s%s.png present" % (name, scale), fn in names):
                    continue
                size = png_size(z.read(fn))
                base_px = int(name.replace("AppIcon", "").split("x")[0]) if "x" in name else 0
                expect = (base_px * want, base_px * want) if base_px else None
                check("icon %s%s.png is %s" % (name, scale, expect),
                      size == expect, str(size))

        # Broadcast extension.
        ext_prefix = prefix + "PlugIns/BroadcastExtension.appex/"
        ext_info_path = ext_prefix + "Info.plist"
        if check("Broadcast extension bundled", ext_info_path in names):
            ext = plistlib.loads(z.read(ext_info_path))
            check("extension bundle id", ext.get("CFBundleIdentifier") == "com.vncguard.ios.broadcast",
                  str(ext.get("CFBundleIdentifier")))
            check("extension package type XPC!", ext.get("CFBundlePackageType") == "XPC!")
            ne = ext.get("NSExtension") or {}
            check("extension point is broadcast-services-upload",
                  ne.get("NSExtensionPointIdentifier") == "com.apple.broadcast-services-upload",
                  str(ne.get("NSExtensionPointIdentifier")))
            check("extension principal class",
                  ne.get("NSExtensionPrincipalClass") == "VGBroadcastSampleHandler",
                  str(ne.get("NSExtensionPrincipalClass")))
            check("extension sample-buffer mode",
                  ne.get("RPBroadcastProcessMode") == "RPBroadcastProcessModeSampleBuffer",
                  str(ne.get("RPBroadcastProcessMode")))
            ext_exe = ext_prefix + ext.get("CFBundleExecutable", "BroadcastExtension")
            if check("extension executable present", ext_exe in names):
                parse_macho(z.read(ext_exe), "broadcast extension")
            check("extension PkgInfo", z.read(ext_prefix + "PkgInfo") == b"XPC!????",
                  repr(z.read(ext_prefix + "PkgInfo")))
        check("app PkgInfo", z.read(prefix + "PkgInfo") == b"APPL????",
              repr(z.read(prefix + "PkgInfo")) if prefix + "PkgInfo" in names else "missing")

        # Entitlements come from the signed binary, not from Resources/.
        with tempfile.TemporaryDirectory() as tmp:
            for rel, label in ((exe_rel, "main"), ("PlugIns/BroadcastExtension.appex/BroadcastExtension",
                                                    "broadcast extension")):
                if rel not in [n[len(prefix):] for n in names]:
                    check("%s entitlements: binary present" % label, False)
                    continue
                out = os.path.join(tmp, os.path.basename(rel))
                with open(out, "wb") as f:
                    f.write(z.read(prefix + rel))
                ent = embedded_entitlements(out, label)
                if ent:
                    check("%s application-identifier" % label,
                          str(ent.get("application-identifier", "")).endswith(
                              "com.vncguard.ios.broadcast" if label.startswith("broadcast")
                              else "com.vncguard.ios"),
                          str(ent.get("application-identifier")))
                    groups = ent.get("com.apple.security.application-groups") or []
                    check("%s app group group.com.vncguard.ios" % label,
                          "group.com.vncguard.ios" in groups, str(groups))

    print()
    if failures:
        print("FAILED %d of %d checks: %s" % (len(failures), checks, ", ".join(failures)))
        return 1
    print("OK: all %d checks passed" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
