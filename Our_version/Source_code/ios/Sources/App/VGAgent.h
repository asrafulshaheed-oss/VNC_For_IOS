#import <Foundation/Foundation.h>
#import "VGLink.h"
#import "VGScreen.h"
#import "VGCamera.h"
#import "VGAudio.h"
#import "VGVideo.h"

NS_ASSUME_NONNULL_BEGIN

/** Owns every link and the device-wide capture features. */
@interface VGAgent : NSObject <VGLinkDelegate>

+ (instancetype)shared;

- (void)start;
- (void)stop;
- (void)reload;

- (NSArray<VGLink *> *)links;
- (nullable VGLink *)linkForServerId:(NSString *)sid;

- (void)broadcastEvent:(NSString *)event data:(nullable id)data;

@property (nonatomic, strong, readonly) VGScreen *screen;
@property (nonatomic, strong, readonly) VGCamera *camera;
@property (nonatomic, strong, readonly) VGAudio *audio;
@property (nonatomic, strong, readonly) VGVideo *video;

@end

NS_ASSUME_NONNULL_END
