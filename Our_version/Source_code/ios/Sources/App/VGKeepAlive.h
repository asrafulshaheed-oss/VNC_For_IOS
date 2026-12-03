#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/**
 * Keeps the process alive in the background by playing a silent loop under
 * the "audio" background mode.  This is what lets the agent stay connected
 * after the user leaves the app; iOS still stops it if the user force-quits
 * or if the system reclaims the audio session.
 */
@interface VGKeepAlive : NSObject

+ (instancetype)shared;
+ (BOOL)isEnabled;
- (void)start;
- (void)ensure;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
