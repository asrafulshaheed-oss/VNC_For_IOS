#import "VGFind.h"
#import "VGKeepAlive.h"

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <UIKit/UIKit.h>

static AVAudioPlayer *gPlayer = nil;
static NSTimer *gStopTimer = nil;
static NSTimer *gVibrateTimer = nil;

static void VGFindReset(void) {
    [gStopTimer invalidate];
    gStopTimer = nil;
    [gVibrateTimer invalidate];
    gVibrateTimer = nil;
    [gPlayer stop];
    gPlayer = nil;
}

@implementation VGFind

+ (NSData *)sirenWAV {
    const uint32_t rate = 44100;
    const uint32_t seconds = 2;
    const uint32_t frames = rate * seconds;
    NSMutableData *pcm = [NSMutableData dataWithCapacity:frames * 2];
    for (uint32_t i = 0; i < frames; i++) {
        double t = (double)i / (double)rate;
        double freq = 800.0 + 700.0 * (0.5 - 0.5 * cos(2.0 * M_PI * t / (double)seconds));
        double env = 0.5 + 0.5 * sin(2.0 * M_PI * t * 2.0);
        int16_t sample = (int16_t)(sin(2.0 * M_PI * freq * t) * env * 26000.0);
        [pcm appendBytes:&sample length:2];
    }
    NSMutableData *wav = [NSMutableData dataWithCapacity:pcm.length + 44];
    uint32_t chunk = (uint32_t)(36 + pcm.length);
    uint32_t byteRate = rate * 2;
    uint16_t blockAlign = 2, bits = 16, channels = 1, fmt = 1;
    uint32_t fmtSize = 16, dataSize = (uint32_t)pcm.length;
    [wav appendBytes:"RIFF" length:4];
    [wav appendBytes:&chunk length:4];
    [wav appendBytes:"WAVEfmt " length:8];
    [wav appendBytes:&fmtSize length:4];
    [wav appendBytes:&fmt length:2];
    [wav appendBytes:&channels length:2];
    [wav appendBytes:&rate length:4];
    [wav appendBytes:&byteRate length:4];
    [wav appendBytes:&blockAlign length:2];
    [wav appendBytes:&bits length:2];
    [wav appendBytes:"data" length:4];
    [wav appendBytes:&dataSize length:4];
    [wav appendData:pcm];
    return wav;
}

+ (NSDictionary *)startForSeconds:(NSInteger)seconds {
    seconds = MAX(0, MIN(seconds, 86400));
    // Everything that touches the shared player runs on the main queue, so a
    // stop queued just before a start can never silence the new siren or
    // leave a stray vibrate timer behind.
    __block NSDictionary *result = nil;
    void (^work)(void) = ^{
        VGFindReset();
        NSError *err = nil;
        AVAudioSession *session = AVAudioSession.sharedInstance;
        // Do not steal a PlayAndRecord session: that would interrupt a live
        // microphone stream. Playback is still allowed in that category.
        if (![session.category isEqualToString:AVAudioSessionCategoryPlayAndRecord]) {
            [session setCategory:AVAudioSessionCategoryPlayback
                     withOptions:AVAudioSessionCategoryOptionDuckOthers
                           error:&err];
        }
        [session setActive:YES error:&err];

        AVAudioPlayer *player = [[AVAudioPlayer alloc] initWithData:[self sirenWAV] error:&err];
        if (player == nil) {
            result = @{@"ok": @NO, @"error": err.localizedDescription ?: @"cannot play siren"};
            return;
        }
        player.numberOfLoops = -1;
        player.volume = 1.0;
        if (![player play]) {
            result = @{@"ok": @NO, @"error": @"cannot play siren"};
            return;
        }
        gPlayer = player;
        gVibrateTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:YES block:^(NSTimer *t) {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate);
        }];
        if (seconds > 0) {
            gStopTimer = [NSTimer scheduledTimerWithTimeInterval:(NSTimeInterval)seconds
                                                         repeats:NO
                                                           block:^(NSTimer *t) {
                [VGFind stop];
            }];
        }
        result = @{@"ok": @YES, @"seconds": @(seconds), @"until_stopped": @(seconds == 0),
                   @"mode": @"siren", @"volume": @"max"};
    };
    if ([NSThread isMainThread]) work();
    else dispatch_sync(dispatch_get_main_queue(), work);
    return result ?: @{@"ok": @NO, @"error": @"cannot play siren"};
}

+ (NSDictionary *)stop {
    dispatch_async(dispatch_get_main_queue(), ^{
        VGFindReset();
        if ([VGKeepAlive isEnabled]) {
            // Keep the process alive: restart the silent loop under the
            // session the siren just used. Never deactivate the session
            // here: a live microphone may still be using it.
            [VGKeepAlive.shared ensure];
        }
    });
    return @{@"ok": @YES, @"stopped": @YES};
}

+ (BOOL)isRinging {
    return gPlayer != nil && gPlayer.isPlaying;
}

@end
