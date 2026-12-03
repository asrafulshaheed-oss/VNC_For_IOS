//
//  VGPlatformVersion.m
//  VNC Guard
//
//  Replaces the compiler-rt builtin ___isPlatformVersionAtLeast on Linux
//  builds where libclang_rt.ios.a is unavailable. Backs @available(...)
//  runtime checks with NSProcessInfo, which reports the real OS version.
//

#import <Foundation/Foundation.h>

// Called by clang for every @available(iOS X, *) check.
// platform: 1=macOS 2=iOS 3=tvOS 4=watchOS 5=visionOS
int32_t __isPlatformVersionAtLeast(uint32_t platform,
                                   uint32_t major,
                                   uint32_t minor,
                                   uint32_t subminor) {
    (void)platform;
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    uint32_t curMajor = (uint32_t)v.majorVersion;
    uint32_t curMinor = (uint32_t)v.minorVersion;
    uint32_t curPatch = (uint32_t)v.patchVersion;
    if (curMajor != major) return curMajor > major;
    if (curMinor != minor) return curMinor > minor;
    return curPatch >= subminor;
}
