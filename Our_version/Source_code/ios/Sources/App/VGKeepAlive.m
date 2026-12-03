#import "VGKeepAlive.h"

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>

static AVAudioPlayer *gSilent = nil;
static BOOL gEnabled = NO;

@implementation VGKeepAlive

+ (BOOL)isEnabled {
    return gEnabled;
}

+ (instancetype)shared {
    static VGKeepAlive *k = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ k = [VGKeepAlive new]; });
    return k;
}

+ (NSData *)silenceWAV {
    const uint32_t rate = 8000, frames = rate;   // one second
    NSMutableData *pcm = [NSMutableData dataWithLength:frames * 2];
    NSMutableData *wav = [NSMutableData data];
    uint32_t chunk = (uint32_t)(36 + pcm.length), byteRate = rate * 2;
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

- (void)start {
    gEnabled = YES;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(interrupted:)
                                                     name:AVAudioSessionInterruptionNotification
                                                   object:nil];
    });
    dispatch_async(dispatch_get_main_queue(), ^{
        AVAudioSession *session = AVAudioSession.sharedInstance;
        NSError *err = nil;
        // Playback is what keeps a silent loop running in the background.
        // If the microphone already switched the session to PlayAndRecord,
        // leave it alone: changing the category would interrupt capture.
        if (![session.category isEqualToString:AVAudioSessionCategoryPlayAndRecord]) {
            [session setCategory:AVAudioSessionCategoryPlayback
                     withOptions:AVAudioSessionCategoryOptionMixWithOthers
                           error:&err];
        }
        [session setActive:YES error:&err];
        [self playSilent];
    });
}

- (void)ensure {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gEnabled) return;
        [self playSilent];
    });
}

- (void)interrupted:(NSNotification *)note {
    NSNumber *type = note.userInfo[AVAudioSessionInterruptionTypeKey];
    if (type.integerValue != AVAudioSessionInterruptionTypeEnded) return;
    dispatch_async(dispatch_get_main_queue(), ^{ [self playSilent]; });
}

- (void)playSilent {
    if (!gEnabled) return;
    if (gSilent != nil && gSilent.isPlaying) return;
    [AVAudioSession.sharedInstance setActive:YES error:NULL];
    NSError *err = nil;
    gSilent = [[AVAudioPlayer alloc] initWithData:[VGKeepAlive silenceWAV] error:&err];
    if (gSilent == nil) {
        NSLog(@"[VNCGuard] keep-alive audio failed: %@", err.localizedDescription);
        return;
    }
    gSilent.numberOfLoops = -1;
    gSilent.volume = 0.0;
    [gSilent play];
}

- (void)stop {
    gEnabled = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        [gSilent stop];
        gSilent = nil;
        [AVAudioSession.sharedInstance setActive:NO
                                     withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                           error:NULL];
    });
}

@end
