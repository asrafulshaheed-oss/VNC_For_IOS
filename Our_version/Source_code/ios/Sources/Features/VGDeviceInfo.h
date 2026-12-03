#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VGDeviceInfo : NSObject
+ (NSDictionary *)json;
+ (NSArray<NSString *> *)capabilities;
+ (NSDictionary *)limits;
+ (NSString *)modelIdentifier;
+ (NSString *)iosVersion;
+ (NSArray<NSString *> *)ipAddresses;
+ (NSDictionary *)networkJson;
@end

NS_ASSUME_NONNULL_END
