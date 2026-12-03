#import <Foundation/Foundation.h>

@class VGLink;

NS_ASSUME_NONNULL_BEGIN

/**
 * Microphone: live PCM (16 kHz, mono, 16-bit) and WAV recording.
 *
 * Live audio is sent as T_AUDIO frames [rate:2][channels:1][bits:1][pcm],
 * the same layout the Android agent and the controller use.
 */
@interface VGAudio : NSObject

- (NSDictionary *)startLiveForLink:(VGLink *)link;
- (NSDictionary *)stopForLink:(VGLink *)link;
- (void)stopAll;
- (NSDictionary *)recordForSeconds:(double)seconds;
- (NSDictionary *)info;

@property (nonatomic, readonly) BOOL isLive;
@property (nonatomic, readonly) BOOL isRecording;

@end

NS_ASSUME_NONNULL_END
