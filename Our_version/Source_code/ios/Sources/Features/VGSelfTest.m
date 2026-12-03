//
//  VGSelfTest.m
//  VNC Guard
//

#import "VGSelfTest.h"
#import "VGLog.h"
#import "VGCrypto.h"
#import "VGFiles.h"
#import "VGImage.h"
#import "VGConfig.h"
#import "VGDeviceInfo.h"

#import <Security/Security.h>
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>

static BOOL VGHexEquals(NSData *data, NSString *want) {
    if (data == nil || want.length == 0) return NO;
    return [[VGCrypto hex:data].lowercaseString isEqualToString:want.lowercaseString];
}

static NSData *VGZeroBytes(NSUInteger count) {
    return [NSMutableData dataWithLength:count];
}

// UIDevice/UIScreen are main-thread API. The self-test runs on a background
// queue (and on a dispatcher worker when the controller asks for it), so take
// the one device snapshot on main and use it for both the check and the reply.
static NSDictionary *VGDeviceSummary(void) {
    __block NSDictionary *info = nil;
    dispatch_block_t gather = ^{
        info = @{@"model": [VGDeviceInfo modelIdentifier] ?: @"",
                 @"ios": [VGDeviceInfo iosVersion] ?: @"",
                 @"app": [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @""};
    };
    if (NSThread.isMainThread) {
        gather();
    } else {
        dispatch_sync(dispatch_get_main_queue(), gather);
    }
    return info;
}

@implementation VGSelfTest

+ (NSDictionary *)run {
    NSMutableArray *tests = [NSMutableArray array];
    CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
    NSDictionary *device = VGDeviceSummary();

    [self check:@"sha256" tests:tests block:^BOOL(NSString **why) {
        NSData *d = [VGCrypto sha256:[@"abc" dataUsingEncoding:NSUTF8StringEncoding]];
        if (!VGHexEquals(d, @"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")) {
            *why = @"RFC 6234 vector mismatch";
            return NO;
        }
        return YES;
    }];

    [self check:@"hmac-sha256" tests:tests block:^BOOL(NSString **why) {
        NSData *mac = [VGCrypto hmacSHA256:[@"Jefe" dataUsingEncoding:NSUTF8StringEncoding]
                                       data:[@"what do ya want for nothing?" dataUsingEncoding:NSUTF8StringEncoding]];
        if (!VGHexEquals(mac, @"5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")) {
            *why = @"RFC 4231 case 2 mismatch";
            return NO;
        }
        return YES;
    }];

    [self check:@"pbkdf2-sha256" tests:tests block:^BOOL(NSString **why) {
        NSData *out = [VGCrypto pbkdf2:[@"password" dataUsingEncoding:NSUTF8StringEncoding]
                                   salt:[@"salt" dataUsingEncoding:NSUTF8StringEncoding]
                             iterations:4096 length:32];
        if (!VGHexEquals(out, @"c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")) {
            *why = @"published PBKDF2-HMAC-SHA256 vector mismatch";
            return NO;
        }
        return YES;
    }];

    [self check:@"auth-key-derivation" tests:tests block:^BOOL(NSString **why) {
        NSData *key = [VGCrypto authKeyForPassword:@"vncguard-selftest"];
        if (key.length != 32) {
            *why = [NSString stringWithFormat:@"expected 32 bytes, got %lu", (unsigned long)key.length];
            return NO;
        }
        // Deriving twice must be identical (salt is fixed by the protocol).
        if (![key isEqualToData:[VGCrypto authKeyForPassword:@"vncguard-selftest"]]) {
            *why = @"derivation is not deterministic";
            return NO;
        }
        return YES;
    }];

    [self check:@"hkdf-sha256" tests:tests block:^BOOL(NSString **why) {
        NSMutableData *ikm = [NSMutableData dataWithLength:22];
        memset(ikm.mutableBytes, 0x0b, 22);
        NSData *okm = [VGCrypto hkdf:ikm
                                salt:[VGCrypto dataFromHex:@"000102030405060708090a0b0c"]
                                info:[VGCrypto dataFromHex:@"f0f1f2f3f4f5f6f7f8f9"]
                              length:42];
        if (!VGHexEquals(okm, @"3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")) {
            *why = @"RFC 5869 test case 1 mismatch";
            return NO;
        }
        return YES;
    }];

    [self check:@"aes-256-gcm" tests:tests block:^BOOL(NSString **why) {
        NSData *key = VGZeroBytes(32);
        NSData *nonce = VGZeroBytes(12);
        NSData *empty = [NSData data];
        // GCM specification, AES-256 test case 13.
        NSData *sealed = [VGCrypto aesGCMSeal:key nonce:nonce plaintext:empty aad:empty];
        if (!VGHexEquals(sealed, @"000000000000000000000000530f8afbc74536b9a963b4f1c4cb738b")) {
            *why = @"empty-message tag mismatch";
            return NO;
        }
        // Test case 14: one zero block.
        NSData *block = VGZeroBytes(16);
        sealed = [VGCrypto aesGCMSeal:key nonce:nonce plaintext:block aad:empty];
        if (!VGHexEquals(sealed, @"000000000000000000000000cea7403d4d606b6e074ec5d3baf39d18d0d1c8a799996bf0265b98b5d48ab919")) {
            *why = @"one-block ciphertext/tag mismatch";
            return NO;
        }
        NSData *opened = [VGCrypto aesGCMOpen:key sealed:sealed aad:empty];
        if (![opened isEqualToData:block]) {
            *why = @"round trip mismatch";
            return NO;
        }
        // Tampering must be rejected, not silently decrypted.
        NSMutableData *bad = [sealed mutableCopy];
        ((uint8_t *)bad.mutableBytes)[bad.length - 1] ^= 0x01;
        if ([VGCrypto aesGCMOpen:key sealed:bad aad:empty] != nil) {
            *why = @"tampered tag was accepted";
            return NO;
        }
        if ([VGCrypto aesGCMOpen:key sealed:sealed aad:[@"other" dataUsingEncoding:NSUTF8StringEncoding]] != nil) {
            *why = @"wrong AAD was accepted";
            return NO;
        }
        return YES;
    }];

    [self check:@"aes-gcm-bulk" tests:tests block:^BOOL(NSString **why) {
        NSData *key = [VGCrypto randomBytes:32];
        NSData *nonce = [VGCrypto randomBytes:12];
        NSData *plain = [VGCrypto randomBytes:256 * 1024];
        NSData *sealed = [VGCrypto aesGCMSeal:key nonce:nonce plaintext:plain aad:nil];
        if (sealed.length != plain.length + 28) {
            *why = [NSString stringWithFormat:@"sealed length %lu", (unsigned long)sealed.length];
            return NO;
        }
        NSData *opened = [VGCrypto aesGCMOpen:key sealed:sealed aad:nil];
        if (![opened isEqualToData:plain]) {
            *why = @"256 KiB round trip mismatch";
            return NO;
        }
        return YES;
    }];

    [self check:@"encoding" tests:tests block:^BOOL(NSString **why) {
        NSData *raw = [VGCrypto randomBytes:257];
        if (![[VGCrypto dataFromBase64:[VGCrypto base64:raw]] isEqualToData:raw]) {
            *why = @"base64 round trip";
            return NO;
        }
        if (![[VGCrypto dataFromHex:[VGCrypto hex:raw]] isEqualToData:raw]) {
            *why = @"hex round trip";
            return NO;
        }
        if (![VGCrypto constantTimeEqual:raw b:[raw copy]]) {
            *why = @"constant-time compare of equal data failed";
            return NO;
        }
        return YES;
    }];

    [self check:@"json" tests:tests block:^BOOL(NSString **why) {
        id source = @{@"hello": @"wörld ✓", @"n": @(42), @"list": @[@1, @2, @3], @"flag": @YES};
        NSData *data = [NSJSONSerialization dataWithJSONObject:source options:0 error:NULL];
        if (data.length == 0) { *why = @"encode failed"; return NO; }
        id back = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![back isEqual:source]) { *why = @"round trip mismatch"; return NO; }
        return YES;
    }];

    [self check:@"files" tests:tests block:^BOOL(NSString **why) {
        NSData *payload = [VGCrypto randomBytes:4096];
        NSString *path = @"~/.vncguard-selftest.bin";
        // VGFiles write: does not truncate, so clear an older run first.
        [VGFiles deletePath:path recursive:NO confirm:YES];
        NSDictionary *w = [VGFiles write:path offset:0 data:payload];
        if (![w[@"ok"] boolValue]) { *why = w[@"error"]; return NO; }
        NSDictionary *st = [VGFiles stat:path];
        if ([st[@"size"] longLongValue] != 4096) {
            *why = [NSString stringWithFormat:@"size %@", st[@"size"]];
            return NO;
        }
        NSDictionary *rd = [VGFiles read:path offset:0 length:4096];
        NSData *got = [VGCrypto dataFromBase64:rd[@"data_b64"]];
        if (![got isEqualToData:payload]) { *why = @"content mismatch"; return NO; }
        NSString *sha = [VGFiles sha256OfFile:path];
        if (![sha.lowercaseString isEqualToString:[VGCrypto hex:[VGCrypto sha256:payload]]]) {
            *why = @"sha256 mismatch";
            return NO;
        }
        NSDictionary *rm = [VGFiles deletePath:path recursive:NO confirm:YES];
        if (![rm[@"ok"] boolValue]) { *why = rm[@"error"]; return NO; }
        return YES;
    }];

    [self check:@"zip" tests:tests block:^BOOL(NSString **why) {
        NSString *dir = @"~/.vncguard-selftest-dir";
        NSString *zip = @"~/.vncguard-selftest.zip";
        [VGFiles deletePath:zip recursive:NO confirm:YES];
        [VGFiles deletePath:dir recursive:YES confirm:YES];
        if (![[VGFiles mkdirs:dir][@"ok"] boolValue]) { *why = @"mkdir failed"; return NO; }
        for (int i = 0; i < 3; i++) {
            NSData *part = [[NSString stringWithFormat:@"file %d with some text to compress\n", i]
                            dataUsingEncoding:NSUTF8StringEncoding];
            NSDictionary *w = [VGFiles write:[dir stringByAppendingFormat:@"/f%d.txt", i] offset:0 data:part];
            if (![w[@"ok"] boolValue]) { *why = w[@"error"]; return NO; }
        }
        NSDictionary *z = [VGFiles zip:dir dest:zip];
        if (![z[@"ok"] boolValue]) { *why = z[@"error"]; return NO; }
        NSString *out = z[@"path"];
        NSData *blob = [NSData dataWithContentsOfFile:out];
        if (blob.length < 4) { *why = @"zip is empty"; return NO; }
        const uint8_t *b = blob.bytes;
        if (!(b[0] == 'P' && b[1] == 'K' && b[2] == 3 && b[3] == 4)) {
            *why = @"missing local file header";
            return NO;
        }
        // Trust the end-of-central-directory record (a raw scan for the
        // central header signature could match compressed payload bytes).
        NSInteger entries = -1;
        for (NSUInteger i = 0; i + 22 <= blob.length; i++) {
            if (b[i] == 'P' && b[i + 1] == 'K' && b[i + 2] == 5 && b[i + 3] == 6) {
                entries = (NSInteger)(b[i + 10] | ((NSInteger)b[i + 11] << 8));
            }
        }
        if (entries != 3) {
            *why = [NSString stringWithFormat:@"%ld entries in central directory", (long)entries];
            return NO;
        }
        for (int i = 0; i < 3; i++) {
            NSData *needle = [[NSString stringWithFormat:@"f%d.txt", i] dataUsingEncoding:NSUTF8StringEncoding];
            if ([blob rangeOfData:needle options:0 range:NSMakeRange(0, blob.length)].location == NSNotFound) {
                *why = [NSString stringWithFormat:@"f%d.txt missing from archive", i];
                return NO;
            }
        }
        [VGFiles deletePath:zip recursive:NO confirm:YES];
        [VGFiles deletePath:dir recursive:YES confirm:YES];
        return YES;
    }];

    [self check:@"image-encode" tests:tests block:^BOOL(NSString **why) {
        const size_t w = 64, h = 40;
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, 0, space,
                                                 kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
        CGColorSpaceRelease(space);
        if (ctx == NULL) { *why = @"bitmap context"; return NO; }
        CGContextSetRGBFillColor(ctx, 0.2, 0.6, 0.9, 1.0);
        CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
        CGContextSetRGBFillColor(ctx, 0.9, 0.1, 0.2, 1.0);
        CGContextFillRect(ctx, CGRectMake(8, 8, 20, 20));
        CGImageRef image = CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
        if (image == NULL) { *why = @"image"; return NO; }
        NSInteger ow = 0, oh = 0;
        NSData *jpeg = [VGImage jpegFromImage:image maxWidth:64 quality:80 outWidth:&ow outHeight:&oh];
        CGImageRelease(image);
        if (jpeg.length < 200) { *why = @"jpeg too small"; return NO; }
        const uint8_t *b = jpeg.bytes;
        if (!(b[0] == 0xFF && b[1] == 0xD8 && b[jpeg.length - 2] == 0xFF && b[jpeg.length - 1] == 0xD9)) {
            *why = @"missing JPEG markers";
            return NO;
        }
        if (ow != 64 || oh != 40) {
            *why = [NSString stringWithFormat:@"%ldx%ld", (long)ow, (long)oh];
            return NO;
        }
        return YES;
    }];

    [self check:@"keychain" tests:tests block:^BOOL(NSString **why) {
        NSString *service = @"com.vncguard.ios.selftest";
        NSString *account = @"probe";
        NSData *secret = [VGCrypto randomBytes:16];
        NSDictionary *base = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService: service,
            (__bridge id)kSecAttrAccount: account,
        };
        SecItemDelete((__bridge CFDictionaryRef)base);
        NSMutableDictionary *add = [base mutableCopy];
        add[(__bridge id)kSecValueData] = secret;
        add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
        OSStatus st = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
        if (st != errSecSuccess) {
            *why = [NSString stringWithFormat:@"SecItemAdd %ld", (long)st];
            return NO;
        }
        NSMutableDictionary *query = [base mutableCopy];
        query[(__bridge id)kSecReturnData] = @YES;
        query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
        CFTypeRef result = NULL;
        st = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
        NSData *read = (result != NULL) ? (__bridge_transfer NSData *)result : nil;
        BOOL ok = (st == errSecSuccess && [read isEqualToData:secret]);
        SecItemDelete((__bridge CFDictionaryRef)base);
        if (!ok) {
            *why = [NSString stringWithFormat:@"SecItemCopyMatching %ld", (long)st];
            return NO;
        }
        return YES;
    }];

    [self check:@"config" tests:tests block:^BOOL(NSString **why) {
        VGConfig *config = [VGConfig shared];
        NSData *key = [config authKey];
        if (key != nil && key.length != 32) {
            *why = @"stored auth key is not 32 bytes";
            return NO;
        }
        if (config.instanceId.length < 8) {
            *why = @"instance id missing";
            return NO;
        }
        return YES;
    }];

    [self check:@"device-info" tests:tests block:^BOOL(NSString **why) {
        NSString *model = device[@"model"];
        NSString *os = device[@"ios"];
        if (model.length == 0 || os.length == 0) {
            *why = @"model or OS version missing";
            return NO;
        }
        return YES;
    }];

    NSInteger passed = 0, failed = 0;
    for (NSDictionary *t in tests) {
        if ([t[@"ok"] boolValue]) passed++; else failed++;
    }
    double elapsed = (CFAbsoluteTimeGetCurrent() - started) * 1000.0;
    VGLOG(@"selftest finished: %ld passed, %ld failed in %.0f ms",
          (long)passed, (long)failed, elapsed);
    return @{@"ok": @(failed == 0),
             @"passed": @(passed),
             @"failed": @(failed),
             @"ms": @((long long)lround(elapsed)),
             @"tests": tests,
             @"device": device,
             @"password_set": @([[VGConfig shared] hasPassword]),
             @"log": [VGLog recent]};
}

#pragma mark - harness

+ (void)check:(NSString *)name tests:(NSMutableArray *)tests
         block:(BOOL (^)(NSString **why))block {
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    NSString *why = nil;
    BOOL ok = NO;
    @try {
        ok = block(&why);
    } @catch (NSException *e) {
        ok = NO;
        why = e.reason.length ? e.reason : @"exception";
    }
    NSMutableDictionary *entry = [@{
        @"name": name,
        @"ok": @(ok),
        @"ms": @((long long)lround((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)),
    } mutableCopy];
    if (why.length) entry[@"detail"] = why;
    [tests addObject:entry];
    VGLOG(@"selftest %@ %@%@", ok ? @"PASS" : @"FAIL", name,
          why.length ? [NSString stringWithFormat:@" — %@", why] : @"");
}

@end
