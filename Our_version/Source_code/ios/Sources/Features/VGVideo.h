#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/** Camera + microphone MP4 recording (mic_video_record). */
@interface VGVideo : NSObject

- (NSDictionary *)recordForSeconds:(double)seconds args:(NSDictionary *)args;
- (void)stop;

@property (nonatomic, readonly) BOOL isRecording;

@end

NS_ASSUME_NONNULL_END
