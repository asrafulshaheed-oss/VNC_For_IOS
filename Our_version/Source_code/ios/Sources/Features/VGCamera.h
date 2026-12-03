#import <Foundation/Foundation.h>

@class VGLink;

NS_ASSUME_NONNULL_BEGIN

/**
 * Camera streaming and stills.
 *
 * A camera session runs only while the app is in the foreground (iOS stops
 * camera capture in the background).  Frames travel as normal T_SCREEN
 * frames, exactly like the Android agent.
 */
@interface VGCamera : NSObject

- (NSDictionary *)start:(NSDictionary *)args forLink:(VGLink *)link;
- (NSDictionary *)stopForLink:(VGLink *)link;
- (void)stopAll;
- (NSDictionary *)capture:(NSString *)facing quality:(NSInteger)quality;
- (NSDictionary *)info;

@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly) NSString *facing;

@end

NS_ASSUME_NONNULL_END
