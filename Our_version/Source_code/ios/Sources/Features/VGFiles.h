#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/**
 * File operations inside the app sandbox.
 *
 * iOS gives an app no access to other apps' data, so the file manager is
 * rooted at the app container.  Paths may be absolute (inside the container),
 * relative to Documents, or "~" for Documents.
 */
@interface VGFiles : NSObject

+ (NSString *)base;
+ (nullable NSString *)resolve:(NSString *)path forWrite:(BOOL)write error:(NSError **)error;

+ (NSDictionary *)list:(NSString *)path limit:(NSInteger)limit;
+ (NSDictionary *)stat:(NSString *)path;
+ (NSDictionary *)read:(NSString *)path offset:(long long)offset length:(NSInteger)length;
+ (NSDictionary *)write:(NSString *)path offset:(long long)offset data:(NSData *)data;
+ (NSDictionary *)deletePath:(NSString *)path recursive:(BOOL)recursive confirm:(BOOL)confirm;
+ (NSDictionary *)mkdirs:(NSString *)path;
+ (NSDictionary *)rename:(NSString *)from to:(NSString *)to;
+ (NSDictionary *)zip:(NSString *)path dest:(NSString *)dest;
+ (NSDictionary *)search:(NSString *)root query:(NSString *)query
                 content:(BOOL)content limit:(NSInteger)limit
              ignoreCase:(BOOL)ignoreCase maxSize:(NSInteger)maxSize;

+ (nullable NSString *)sha256OfFile:(NSString *)path;
+ (NSDictionary *)jsonError:(NSString *)message;

@end

NS_ASSUME_NONNULL_END
