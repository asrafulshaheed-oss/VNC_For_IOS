# Build — iOS agent on Linux

Last updated: 2026-12-03 01:10

## Toolchain (already inside Work/toolchain)

| Piece | Path | Notes |
|---|---|---|
| iOS SDK 27.2 | `Work/toolchain/sdks-repo/iPhoneOS27.2.sdk` | 389 MB, from `xybp888/iOS-SDKs` |
| Theos | `Work/toolchain/theos` | vendor submodules updated |
| Apple ld64 + ldid | `Work/toolchain/theos/toolchain/linux/iphone/bin` | from L1ghtmann |
| Compiler | `/usr/bin/clang` (23.1.3) | **not** the bundled clang 11 |

The bundled clang 11 fails on iOS 27 SDK modules. Use system clang 23 for
compilation and the Theos `ld` (Apple ld64-609) for linking.

## Minimal proven command

```bash
SDK=Work/toolchain/sdks-repo/iPhoneOS27.2.sdk
LD=Work/toolchain/theos/toolchain/linux/iphone/bin/ld
clang -target arm64-apple-ios18.0 -isysroot "$SDK" \
  -miphoneos-version-min=18.0 -fobjc-arc -fmodules \
  -fuse-ld="$LD" -Wl,-platform_version,ios,18.0,27.2 \
  Sources/main.m -framework UIKit -framework Foundation -o VNCGuard
```

Produces a Mach-O arm64 executable. No code signature is required for
TrollStore; AltStore/Sideloadly re-sign the IPA with the user's Apple ID.

## Project build

`Our_version/Source_code/ios/build.sh` wraps the above:

1. compiles every `Sources/**/*.m` to `build/obj`;
2. links `build/VNCGuard.app/VNCGuard`;
3. copies `Resources/` and writes `Info.plist`/`PkgInfo`;
4. builds `BroadcastExtension.appex` (ReplayKit fallback) and copies it to
   `VNCGuard.app/PlugIns/`;
5. ad-hoc signs with `ldid -S` (optional entitlements file);
6. zips `Payload/VNCGuard.app` into `Our_version/Apps/VNCGuard-iOS.ipa`.

## Simulator build (Revyl and other cloud simulators)

`revyl build upload` accepts only a simulator `.app` bundle, never an IPA.
`build.sh` therefore has a second, opt-in mode:

```bash
TARGET_OS=simulator SDK=Work/toolchain/sdk-sim ./build.sh
# -> Our_version/Apps/VNCGuard-Sim.app.zip
```

It links `arm64-apple-ios18.0-simulator` with platform `ios-simulator`,
skips `ldid` (the simulator ignores entitlements) and zips the bundle with
fixed timestamps. The device build is unaffected: without `TARGET_OS` the
script produces the same IPA, byte for byte.

The stock device SDK cannot link a simulator binary because its `.tbd`
stubs declare device targets only. `Work/toolchain/sdk-sim` is a hardlink
copy of the SDK whose stubs were retargeted once:

```bash
cp -al Work/toolchain/sdks-repo/iPhoneOS27.2.sdk Work/toolchain/sdk-sim
find Work/toolchain/sdk-sim -name '*.tbd' -print0 | \
  xargs -0 sed -i -E 's/-ios([ ,])/-ios-simulator\1/g'
```

Hardlinks mean the copy costs almost no disk; `sed -i` replaces the inode,
so the original `sdks-repo` SDK stays untouched. A simulator link resolves
system symbols at launch (`-Wl,-undefined,dynamic_lookup`), exactly as a
macOS host linker does.

**`LC_UUID` is required.** The iOS 27.0 simulator will not launch a Mach-O
without `LC_UUID`; `simctl`/SpringBoard report
`FBSOpenApplicationServiceErrorDomain` code 3 and the app produces no logs.
`build.sh` used `-Wl,-no_uuid` for reproducible device builds and applied it
to simulator builds too. The flag is now **device-only**; simulator builds
keep the linker-generated UUID. Do not add `-no_uuid` back to the simulator
path.

The build leaves the simulator bundle unsigned. Sign it with rcodesign and
re-zip before uploading:

```bash
R=Work/toolchain/rcodesign/apple-codesign-0.29.0-x86_64-unknown-linux-musl/rcodesign
$R sign Our_version/Source_code/ios/build/VNCGuard-Sim.app
rm -f Our_version/Apps/VNCGuard-Sim.app.zip
(cd Our_version/Source_code/ios/build && \
  find VNCGuard-Sim.app -exec touch -h -t 202001010000.00 {} + && \
  zip -qryX ../../../Our_version/Apps/VNCGuard-Sim.app.zip VNCGuard-Sim.app)
```

Upload and start:

```bash
export PATH="$HOME/.revyl/bin:$PATH"
revyl build upload --file Our_version/Apps/VNCGuard-Sim.app.zip \
  --app bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318 --platform ios \
  --version sim-uuid --json
revyl device start --platform ios \
  --app-id bfb4c39d-aa1a-4828-a1ef-6a1d5cf31318 \
  --build-version-id <id> --device-model "iPhone 16" \
  --os-version "iOS 27.0" --no-open --json
```

Status: **launch verified** on Revyl iOS 27.0 (session `e7020e7b`, 2026-12-03
01:07). The setup UI appears and the log shows `[VNCGuard] launched, version
1.0`. The working artifact is `Our_version/Apps/VNCGuard-Sim.app.zip`
(231,283 bytes, sha256 `84fe6738...`, `LC_UUID 607160B8...`). The device IPA
is unchanged and still the deliverable. The controller was returning 502
during this round; see `05-WORKLOG.md` for the remaining end-to-end work.

## Verification before shipping

Three suites, all runnable on Linux with Python 3 (no third-party packages):

```bash
python3 Work/verify_ipa.py       # 47 checks on Apps/VNCGuard-iOS.ipa
python3 Work/check_contract.py   # 58 checks: protocol constants + command coverage
python3 Work/test_ios_agent.py   # 15 checks: controller <-> fake iOS agent
./Work/run_checks.sh             # build + all three suites (handover gate)
```

`verify_ipa.py` parses the zip and both Mach-O files itself (no
`otool`/`plutil` on Linux): arm64 + `MH_EXECUTE` + platform iOS + minos 18.0,
Info.plist privacy strings, ATS, background modes, scene delegate, icon files
and their pixel sizes, the extension's `NSExtension` wiring, and the
entitlements that `ldid` actually embedded (read back with `ldid -e`) —
`application-identifier` and `group.com.vncguard.ios` on **both** binaries.

`check_contract.py` catches the class of bug the compiler cannot: a frame
type or crypto constant renamed on one side, a controller command the
dispatcher does not know, a missing iOS-only UI element. It also guards the
performance fixes from regressing (dispatch-source heartbeat, `TCP_NODELAY`,
keepalive, screen credit window).

Run all three after any protocol, dispatcher or packaging change. Do not hand
over an IPA that fails one.

## Signing / installing

- **TrollStore** (iOS 14–17 only): unsigned IPA installs directly.
- **AltStore / Sideloadly** (iOS 18–27): the tool re-signs with a free or paid
  Apple ID. App Groups require a paid account; the ReplayKit extension
  therefore also supports a compiled-in config (see `04-BUILD.md` later).
- **Xcode**: open the sources as a project and set your team; the same files
  compile with Xcode 27.

## Info.plist requirements

- `NSCameraUsageDescription`, `NSMicrophoneUsageDescription`,
  `NSPhotoLibraryUsageDescription`, `NSPhotoLibraryAddUsageDescription`,
  `NSContactsUsageDescription`, `NSLocationWhenInUseUsageDescription`,
  `NSLocationAlwaysAndWhenInUseUsageDescription`,
  `NSLocalNetworkUsageDescription`, `NSScreenCaptureUsageDescription`
  (iOS 27).
- `UIBackgroundModes`: `audio`, `screen-capture` (iOS 27), `location`,
  `fetch`, `processing`.
- `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace` so the
  controller-visible `Documents/` folder is also visible in Files.
- `NSAppTransportSecurity` → `NSAllowsArbitraryLoads` for plain HTTP tests.
- `LSApplicationQueriesSchemes` for the limited app-inventory feature.

## On-device diagnostics

No Mac is needed to find out whether the device's crypto and file code work:

- **In the app**: Setup → Diagnostics → **Run self-test**. It runs 14
  known-answer tests (SHA-256, HMAC, PBKDF2, HKDF, AES-256-GCM incl. tamper
  rejection, 256 KiB GCM, encodings, JSON, files, zip, JPEG, Keychain, config,
  device info) and shows a PASS/FAIL report with timings. The same report is
  stored in the in-memory log and returned by the `selftest` command.
- **From the controller**: Device tab → **Self-test** (same run, rendered as
  text) and **Device log** (last 300 lines with timestamps). Both buttons are
  iOS-only; Android keeps its own Logcat path.
- On a failing check, the `detail` line names the vector or API status code;
  `log` shows what the link and dispatcher did before it.
