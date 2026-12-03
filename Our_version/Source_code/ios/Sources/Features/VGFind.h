#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/** Loud repeating siren for the "find my device" command. */
@interface VGFind : NSObject

+ (NSDictionary *)startForSeconds:(NSInteger)seconds;
+ (NSDictionary *)stop;
+ (BOOL)isRinging;

@end

NS_ASSUME_NONNULL_END
