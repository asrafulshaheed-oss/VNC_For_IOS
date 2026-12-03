#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/**
 * Crypto primitives shared with the Android agent and vnc_controll.py.
 *
 * Password -> auth key: PBKDF2-HMAC-SHA256, salt "vncguard-auth-v1",
 * 120000 iterations, 32 bytes.
 * Handshake: HMAC-SHA256(authKey, serverNonce).
 * Session: HKDF-SHA256(authKey, clientNonce || serverNonce,
 * "vncguard-session-v1", 32).
 * Transport encryption: AES-256-GCM, AAD "vncguard-frame-v1", nonce is
 * [direction:4 big-endian][counter:8 big-endian].
 */
@interface VGCrypto : NSObject

+ (NSData *)randomBytes:(NSUInteger)count;
+ (NSData *)sha256:(NSData *)data;
+ (NSData *)hmacSHA256:(NSData *)key data:(NSData *)data;
+ (NSData *)pbkdf2:(NSData *)password salt:(NSData *)salt
        iterations:(NSUInteger)iterations length:(NSUInteger)length;
+ (NSData *)authKeyForPassword:(NSString *)password;
+ (NSData *)hkdf:(NSData *)ikm salt:(nullable NSData *)salt
           info:(NSData *)info length:(NSUInteger)length;

+ (NSString *)hex:(NSData *)data;
+ (nullable NSData *)dataFromHex:(NSString *)hex;
+ (NSString *)base64:(NSData *)data;
+ (nullable NSData *)dataFromBase64:(NSString *)base64;
+ (BOOL)constantTimeEqual:(NSData *)a b:(NSData *)b;

/** Returns nonce || ciphertext || tag (12 + n + 16 bytes). */
+ (nullable NSData *)aesGCMSeal:(NSData *)key nonce:(NSData *)nonce
                      plaintext:(NSData *)plaintext aad:(nullable NSData *)aad;
/** Accepts nonce || ciphertext || tag; returns nil when authentication fails. */
+ (nullable NSData *)aesGCMOpen:(NSData *)key sealed:(NSData *)sealed
                            aad:(nullable NSData *)aad;

/**
 * Precomputes the GHASH table for a session key (8192 bytes, keyed by
 * H = E_K(0)).  Building it costs ~128 shifts+XORs; reusing it makes every
 * following frame's GHASH 32 table XORs per block instead.  Returns nil when
 * the key is not 32 bytes.
 */
+ (nullable NSData *)ghashTableForKey:(NSData *)key;
/** Variants that reuse a table from ghashTableForKey: (nil builds one). */
+ (nullable NSData *)aesGCMSeal:(NSData *)key nonce:(NSData *)nonce
                      plaintext:(NSData *)plaintext aad:(nullable NSData *)aad
                          table:(nullable NSData *)table;
+ (nullable NSData *)aesGCMOpen:(NSData *)key sealed:(NSData *)sealed
                            aad:(nullable NSData *)aad
                          table:(nullable NSData *)table;

@end

NS_ASSUME_NONNULL_END
