#import <Foundation/Foundation.h>

@class VGLink;

NS_ASSUME_NONNULL_BEGIN

/**
 * Screen capture.
 *
 * iOS 27+ uses ScreenCaptureKit (SCStream).  The user approves the display
 * once through the system content picker; after that frames flow to every
 * subscribed link.
 *
 * iOS 18-26 has no public whole-screen capture API for an app.  The
 * ReplayKit broadcast extension (Broadcast.appex) writes frames into the
 * shared App Group container and this class relays them.
 */
@interface VGScreen : NSObject

+ (BOOL)available;

- (NSDictionary *)start:(NSDictionary *)args forLink:(VGLink *)link;
- (NSDictionary *)stopForLink:(VGLink *)link;
- (void)stopAll;

- (NSDictionary *)startRender:(NSDictionary *)args forLink:(VGLink *)link;
- (NSDictionary *)stopRenderForLink:(VGLink *)link;

- (NSDictionary *)info;
- (NSDictionary *)screenshot:(NSInteger)quality;
- (void)ack:(long long)seq forLink:(VGLink *)link;

@property (nonatomic, readonly) BOOL isCapturing;
@property (nonatomic, readonly) BOOL isRendering;

@end

NS_ASSUME_NONNULL_END
