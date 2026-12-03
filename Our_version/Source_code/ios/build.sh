#!/usr/bin/env bash
# Build the iOS agent on Linux and package it as an IPA.
#
# Toolchain: system clang (>= 15) for compilation, Apple ld64 + ldid from
# Theos for linking and signing, iPhoneOS27.2.sdk as the sysroot.
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$PWD"
IOS_ROOT="$ROOT/../../.."
WORK="$IOS_ROOT/Work/toolchain"
SDK="${SDK:-$WORK/sdks-repo/iPhoneOS27.2.sdk}"
LD="${LD:-$WORK/theos/toolchain/linux/iphone/bin/ld}"
LDID="${LDID:-$WORK/theos/toolchain/linux/iphone/bin/ldid}"
CLANG="${CLANG:-clang}"

if [ ! -d "$SDK" ]; then
  echo "error: SDK not found at $SDK" >&2
  exit 1
fi
if [ ! -x "$LD" ]; then
  echo "error: Apple ld not found at $LD" >&2
  exit 1
fi

BUILD="$ROOT/build"
APP="$BUILD/VNCGuard.app"
OBJ="$BUILD/obj"
rm -rf "$BUILD"
mkdir -p "$APP" "$OBJ" "$BUILD/Payload"

# TARGET_OS=simulator cross-compiles the same sources for the iOS Simulator
# (Apple Silicon Macs run the arm64 slice) so the app can be launched in a
# simulator on a Mac, e.g. by Revyl. The default build targets real devices.
TRIPLE="arm64-apple-ios18.0"
if [ "${TARGET_OS:-device}" = simulator ]; then
  TRIPLE="${SIM_ARCH:-arm64}-apple-ios18.0-simulator"
  APP="$BUILD/VNCGuard-Sim.app"
  mkdir -p "$APP"
  echo "==> simulator build ($TRIPLE)"
fi

CFLAGS=(-target "$TRIPLE" -isysroot "$SDK" -miphoneos-version-min=18.0
        -fobjc-arc -fmodules -O2 -g0
        -I Sources/Core -I Sources/Features -I Sources/App
        -Wno-deprecated-declarations)
if [ "${TARGET_OS:-device}" = simulator ]; then
  CFLAGS+=(-DVG_SIMULATOR=1)
fi
# The simulator image ships every system framework, exactly like a Mac, so a
# simulator link lets the loader resolve symbols at launch.
UNDEF=()
PLATFORM=ios
if [ "${TARGET_OS:-device}" = simulator ]; then
  UNDEF=(-Wl,-undefined,dynamic_lookup)
  PLATFORM=ios-simulator
fi
LDFLAGS=(-target "$TRIPLE" -isysroot "$SDK" -miphoneos-version-min=18.0
         -fuse-ld="$LD" -Wl,-platform_version,$PLATFORM,18.0,27.2
         "${UNDEF[@]}" -Wl,-dead_strip -Wl,-dead_strip_dylibs)
if [ "${TARGET_OS:-device}" != simulator ]; then
  # -no_uuid makes the device IPA reproducible, but the iOS simulator
  # refuses to launch a Mach-O without LC_UUID (seen on Revyl iOS 27.0:
  # FBSOpenApplicationServiceErrorDomain code 3, no logs). Keep the flag
  # for device builds only.
  LDFLAGS+=(-Wl,-no_uuid)
fi

echo "==> compiling"
SOURCES=$(find Sources -name '*.m' -not -path 'Sources/Broadcast/*' | sort)
for src in $SOURCES; do
  obj="$OBJ/$(basename "${src%.m}").o"
  echo "    ${src}"
  "$CLANG" "${CFLAGS[@]}" -c "$src" -o "$obj"
done

echo "==> linking"
"$CLANG" "${LDFLAGS[@]}" "$OBJ"/*.o -o "$APP/VNCGuard" \
  -framework Foundation -framework UIKit -framework AVFoundation -framework AVFAudio \
  -framework CoreMedia -framework CoreVideo -framework CoreGraphics -framework CoreImage \
  -framework ImageIO -framework Photos -framework Contacts -framework CoreLocation \
  -framework SystemConfiguration -framework Network -framework UserNotifications -framework AudioToolbox \
  -framework Security -framework UniformTypeIdentifiers -framework BackgroundTasks \
  -weak_framework ScreenCaptureKit \
  -lz

echo "==> broadcast extension"
EXT="$BUILD/BroadcastExtension.appex"
mkdir -p "$EXT"
"$CLANG" "${CFLAGS[@]}" -fapplication-extension -I Sources/Broadcast   -c Sources/Broadcast/VGBroadcastSampleHandler.m -o "$BUILD/VGBroadcastSampleHandler.o"
"$CLANG" "${LDFLAGS[@]}" "$BUILD/VGBroadcastSampleHandler.o" -o "$EXT/BroadcastExtension"   -Wl,-e,_NSExtensionMain   -framework Foundation -framework UIKit -framework ReplayKit -framework CoreImage   -framework ImageIO -framework CoreMedia -framework CoreVideo -framework CoreGraphics
cp Resources/Broadcast-Info.plist "$EXT/Info.plist"
printf 'XPC!????' > "$EXT/PkgInfo"

echo "==> bundling"
cp Resources/Info.plist "$APP/Info.plist"
# Xcode stamps every bundle with the platform it targets. Simulator builds
# advertise iPhoneSimulator and carry no broadcast extension, which is a
# device-only plug-in.
if [ "${TARGET_OS:-device}" = simulator ]; then
  python3 - "$APP/Info.plist" <<'PY'
import plistlib, sys
p = sys.argv[1]
d = plistlib.load(open(p, 'rb'))
d['CFBundleSupportedPlatforms'] = ['iPhoneSimulator']
d['DTPlatformName'] = 'iphonesimulator'
d['DTSDKName'] = 'iphonesimulator27.2'
plistlib.dump(d, open(p, 'wb'), fmt=plistlib.FMT_BINARY)
PY
fi
if [ -d Resources/Icons ]; then
  cp Resources/Icons/*.png "$APP/"
fi
printf 'APPL????' > "$APP/PkgInfo"
if [ -d "$BUILD/BroadcastExtension.appex" ] && [ "${TARGET_OS:-device}" != simulator ]; then
  mkdir -p "$APP/PlugIns"
  cp -R "$BUILD/BroadcastExtension.appex" "$APP/PlugIns/"
fi

echo "==> signing"
if [ -x "$LDID" ]; then
  # Simulator binaries get no entitlements: the simulator does not enforce
  # app groups or keychain access groups.
  if [ "${TARGET_OS:-device}" = simulator ]; then
    :
  else
    "$LDID" -SResources/entitlements.plist "$APP/VNCGuard" || true
    if [ -f "$APP/PlugIns/BroadcastExtension.appex/BroadcastExtension" ]; then
      "$LDID" -SResources/Broadcast-entitlements.plist "$APP/PlugIns/BroadcastExtension.appex/BroadcastExtension" || true
    fi
  fi
else
  echo "    ldid not found; leaving the binary unsigned"
fi

if [ "${TARGET_OS:-device}" = simulator ]; then
  # A simulator .app is not an IPA: ship it as a zip of the bundle itself so a
  # Mac (or Revyl) can unzip it and install it with "xcrun simctl install".
  OUT="$IOS_ROOT/Our_version/Apps/VNCGuard-Sim.app.zip"
  rm -f "$OUT"
  (cd "$BUILD" && find "${APP##*/}" -exec touch -h -t 202001010000.00 {} + \
     && zip -qryX "$OUT" "${APP##*/}")
  echo "built $OUT"
  ls -lh "$OUT"
  exit 0
fi

echo "==> packaging"
cp -R "$APP" "$BUILD/Payload/"
mkdir -p "$IOS_ROOT/Our_version/Apps"
OUT="$IOS_ROOT/Our_version/Apps/VNCGuard-iOS.ipa"
rm -f "$OUT"
# Reproducible archive: fixed timestamps and no extra attributes, so the same
# sources always hash to the same IPA (useful for pinning and the README).
(cd "$BUILD" && find Payload -exec touch -h -t 202001010000.00 {} + \
   && zip -qryX "$OUT" Payload)
echo "built $OUT"
ls -lh "$OUT"
