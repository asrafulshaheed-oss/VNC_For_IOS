#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/** Device features that map onto the shared protocol's JSON commands. */
@interface VGSystem : NSObject

+ (NSDictionary *)locationWithTimeout:(NSTimeInterval)timeout;
+ (NSDictionary *)locationStatus;

+ (NSDictionary *)contactsWithLimit:(NSInteger)limit query:(NSString *)query;
+ (NSDictionary *)appsWithLimit:(NSInteger)limit;
+ (NSDictionary *)appDetails:(NSString *)bundleId;

+ (NSDictionary *)clipboardGet;
+ (NSDictionary *)clipboardSet:(NSString *)text;

+ (NSDictionary *)openURL:(NSString *)url;
+ (NSDictionary *)battery;
+ (NSDictionary *)permissions;
+ (NSDictionary *)vibrate:(NSInteger)milliseconds;

+ (NSDictionary *)photoLibrarySummary;
+ (NSDictionary *)exportPhoto:(NSString *)identifier toPath:(NSString *)path;

@end

NS_ASSUME_NONNULL_END
