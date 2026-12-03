#import "VGAudio.h"
#import "VGLink.h"
#import "VGKeepAlive.h"

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>

static const double kVGSampleRate = 16000.0;
static const NSInteger kVGSendBytes = 1280;   // 40 ms of 16-bit mono

@interface VGAudioSubscriber : NSObject
@property (nonatomic, weak) VGLink *link;
@end

@implementation VGAudioSubscriber
@end

@interface VGAudio ()
@property (nonatomic, strong) AVAudioEngine *engine;
@property (nonatomic, strong) AVAudioConverter *converter;
@property (nonatomic, strong) NSMutableArray<VGAudioSubscriber *> *subscribers;
@property (nonatomic, strong) NSMutableData *pending;
@property (nonatomic, assign) BOOL tapInstalled;
@property (nonatomic, assign) BOOL recording;
@property (nonatomic, strong) NSMutableData *recordPCM;
@property (nonatomic, assign) double recordSeconds;
@property (nonatomic, copy) NSString *recordPath;
@property (nonatomic, strong) dispatch_semaphore_t recordDone;
@property (nonatomic, strong) NSLock *lock;
- (BOOL)startEngine:(NSError **)error;
- (void)stopEngine;
- (void)handleBuffer:(AVAudioPCMBuffer *)buffer;
@end

@implementation VGAudio

- (instancetype)init {
    self = [super init];
    if (self) {
        _subscribers = [NSMutableArray array];
        _pending = [NSMutableData data];
        _lock = [NSLock new];
        // A phone call, Siri or another app taking the microphone stops the
        // engine; restart it when the system says the interruption is over.
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(sessionInterrupted:)
                                                     name:AVAudioSessionInterruptionNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)sessionInterrupted:(NSNotification *)note {
    NSNumber *type = note.userInfo[AVAudioSessionInterruptionTypeKey];
    if (type.integerValue != AVAudioSessionInterruptionTypeEnded) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        @synchronized (self) {
            if (self.subscribers.count == 0 && !self.recording) return;
            NSError *err = nil;
            if (![self startEngine:&err]) {
                NSLog(@"[VNCGuard] microphone restart after interruption failed: %@",
                      err.localizedDescription);
                return;
            }
        }
        [[VGKeepAlive shared] ensure];
    });
}

- (BOOL)isLive {
    return self.subscribers.count > 0;
}

- (BOOL)isRecording {
    return self.recording;
}

static AVAudioApplicationRecordPermission VGRecordPermission(void) {
    if (@available(iOS 17.0, *)) {
        return AVAudioApplication.sharedInstance.recordPermission;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return (AVAudioApplicationRecordPermission)AVAudioSession.sharedInstance.recordPermission;
#pragma clang diagnostic pop
}

static void VGRequestRecordPermission(void) {
    if (@available(iOS 17.0, *)) {
        [AVAudioApplication requestRecordPermissionWithCompletionHandler:^(BOOL granted) {}];
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [AVAudioSession.sharedInstance requestRecordPermission:^(BOOL granted) {}];
#pragma clang diagnostic pop
    }
}

- (BOOL)hasPermission {
    return VGRecordPermission() == AVAudioApplicationRecordPermissionGranted;
}

- (NSDictionary *)startLiveForLink:(VGLink *)link {
    if (link == nil) return @{@"ok": @NO, @"error": @"no link"};
    if (VGRecordPermission() == AVAudioApplicationRecordPermissionDenied) {
        return @{@"ok": @NO, @"error": @"microphone permission not granted"};
    }
    if (VGRecordPermission() == AVAudioApplicationRecordPermissionUndetermined) {
        VGRequestRecordPermission();
        return @{@"ok": @NO, @"error": @"microphone permission requested; approve it on the device"};
    }
    if (self.recording) return @{@"ok": @NO, @"error": @"a recording is running; stop it first"};

    @synchronized (self) {
        BOOL already = self.subscribers.count > 0;
        if (![self subscriberForLink:link]) {
            VGAudioSubscriber *s = [VGAudioSubscriber new];
            s.link = link;
            [self.subscribers addObject:s];
        }
        // startEngine is idempotent, and it also revives an engine that an
        // audio interruption stopped.
        NSError *err = nil;
        if (![self startEngine:&err]) {
            // Only this link failed: another controller's live microphone
            // stream must keep running.
            VGAudioSubscriber *failed = [self subscriberForLink:link];
            if (failed) [self.subscribers removeObject:failed];
            return @{@"ok": @NO, @"error": err.localizedDescription ?: @"microphone start failed"};
        }
        return @{@"ok": @YES, @"mode": @"live", @"rate": @(16000), @"channels": @1,
                 @"bits": @16, @"already": @(already)};
    }
}

- (VGAudioSubscriber *)subscriberForLink:(VGLink *)link {
    @synchronized (self) {
        for (VGAudioSubscriber *s in self.subscribers) if (s.link == link) return s;
    }
    return nil;
}

- (BOOL)startEngine:(NSError **)error {
    if (self.engine.isRunning) return YES;
    // A stopped-but-retained engine still owns an installed tap; replacing it
    // without removing the tap leaks the old audio graph and can leave the
    // microphone busy. Tear it down first.
    if (self.engine != nil) [self stopEngine];
    AVAudioSession *session = AVAudioSession.sharedInstance;
    [session setCategory:AVAudioSessionCategoryPlayAndRecord
             withOptions:AVAudioSessionCategoryOptionMixWithOthers |
                         AVAudioSessionCategoryOptionAllowBluetoothHFP |
                         AVAudioSessionCategoryOptionDefaultToSpeaker
                   error:error];
    [session setActive:YES error:error];
    if (error && *error) return NO;

    AVAudioEngine *engine = [AVAudioEngine new];
    AVAudioInputNode *input = engine.inputNode;
    AVAudioFormat *inFormat = [input outputFormatForBus:0];
    if (inFormat.sampleRate <= 0 || inFormat.channelCount == 0) {
        if (error) *error = [NSError errorWithDomain:@"VGAudio" code:1
                                            userInfo:@{NSLocalizedDescriptionKey: @"no microphone input"}];
        return NO;
    }
    AVAudioFormat *outFormat = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatInt16
                                                               sampleRate:kVGSampleRate
                                                                 channels:1
                                                              interleaved:YES];
    AVAudioConverter *converter = [[AVAudioConverter alloc] initFromFormat:inFormat toFormat:outFormat];
    if (converter == nil) {
        if (error) *error = [NSError errorWithDomain:@"VGAudio" code:2
                                            userInfo:@{NSLocalizedDescriptionKey: @"cannot convert microphone audio"}];
        return NO;
    }
    self.engine = engine;
    self.converter = converter;

    __weak typeof(self) weakSelf = self;
    [input installTapOnBus:0 bufferSize:1024 format:inFormat
                     block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when __unused) {
        [weakSelf handleBuffer:buffer];
    }];
    self.tapInstalled = YES;
    NSError *startErr = nil;
    [engine prepare];
    if (![engine startAndReturnError:&startErr]) {
        [input removeTapOnBus:0];
        self.tapInstalled = NO;
        self.engine = nil;
        if (error) *error = startErr;
        return NO;
    }
    return YES;
}

- (void)handleBuffer:(AVAudioPCMBuffer *)buffer {
    // Hold the converter for the whole call: stopEngine nils the property on
    // another thread and a half-released converter would abort the audio tap.
    AVAudioConverter *converter = self.converter;
    if (converter == nil) return;
    AVAudioFormat *outFormat = converter.outputFormat;
    AVAudioFrameCount capacity = (AVAudioFrameCount)(buffer.frameLength * kVGSampleRate /
                                                     MAX(1.0, buffer.format.sampleRate)) + 64;
    AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:outFormat frameCapacity:capacity];
    if (out == nil) return;
    __block BOOL supplied = NO;
    NSError *err = nil;
    [converter convertToBuffer:out error:&err
                 withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount packets __unused, AVAudioConverterInputStatus *status) {
        if (supplied) {
            *status = AVAudioConverterInputStatus_NoDataNow;
            return nil;
        }
        supplied = YES;
        *status = AVAudioConverterInputStatus_HaveData;
        return buffer;
    }];
    if (out.frameLength == 0) return;
    NSData *pcm = [NSData dataWithBytes:out.int16ChannelData[0]
                                 length:out.frameLength * sizeof(int16_t)];
    if (pcm.length == 0) return;

    // Take the subscriber snapshot before self.lock: startEngine (under
    // @synchronized(self)) also takes self.lock, and the two must never be
    // acquired in opposite orders.
    NSArray<VGAudioSubscriber *> *subs = nil;
    @synchronized (self) {
        if (self.subscribers.count > 0) subs = [self.subscribers copy];
    }

    [self.lock lock];
    dispatch_semaphore_t finished = nil;
    if (self.recording && self.recordPCM != nil) {
        [self.recordPCM appendData:pcm];
        double recorded = (double)self.recordPCM.length / (kVGSampleRate * 2.0);
        if (self.recordSeconds > 0 && recorded >= self.recordSeconds) {
            self.recording = NO;
            finished = self.recordDone;
        }
    }
    NSMutableArray<NSData *> *chunks = nil;
    if (subs.count > 0) {
        [self.pending appendData:pcm];
        chunks = [NSMutableArray array];
        while (self.pending.length >= kVGSendBytes) {
            NSData *chunk = [self.pending subdataWithRange:NSMakeRange(0, kVGSendBytes)];
            [self.pending replaceBytesInRange:NSMakeRange(0, kVGSendBytes) withBytes:NULL length:0];
            [chunks addObject:chunk];
        }
    }
    [self.lock unlock];
    // Signal and send outside the lock: the waiter may clear recordDone as
    // soon as it wakes up, and a socket write must not block recording state.
    if (finished) dispatch_semaphore_signal(finished);
    for (NSData *chunk in chunks) [self sendPCM:chunk to:subs];
}

- (void)sendPCM:(NSData *)pcm to:(NSArray<VGAudioSubscriber *> *)subs {
    uint8_t head[4];
    head[0] = (uint8_t)(16000 >> 8);
    head[1] = (uint8_t)(16000 & 0xff);
    head[2] = 1;
    head[3] = 16;
    NSMutableData *payload = [NSMutableData dataWithCapacity:4 + pcm.length];
    [payload appendBytes:head length:4];
    [payload appendData:pcm];
    for (VGAudioSubscriber *s in subs) {
        VGLink *link = s.link;
        if (link == nil || !link.isReady) continue;
        [link sendType:8 payload:payload droppable:YES];
    }
}

- (NSDictionary *)stopForLink:(VGLink *)link {
    BOOL empty = NO;
    @synchronized (self) {
        if (link) {
            VGAudioSubscriber *s = [self subscriberForLink:link];
            if (s) [self.subscribers removeObject:s];
        }
        empty = self.subscribers.count == 0;
    }
    if (empty && !self.recording) [self stopAll];
    return @{@"ok": @YES};
}

- (void)stopAll {
    dispatch_semaphore_t finished = nil;
    [self.lock lock];
    if (self.recording) {
        self.recording = NO;
        finished = self.recordDone;
    }
    [self.lock unlock];
    @synchronized (self) { [self.subscribers removeAllObjects]; }
    [self stopEngine];
    if (finished) dispatch_semaphore_signal(finished);
}

- (void)stopEngine {
    if (self.tapInstalled && self.engine != nil) {
        @try { [self.engine.inputNode removeTapOnBus:0]; } @catch (NSException *ignored) {}
        self.tapInstalled = NO;
    }
    if (self.engine.isRunning) [self.engine stop];
    self.engine = nil;
    self.converter = nil;
    // The tap callback may still be running; the pending buffer is shared.
    [self.lock lock];
    [self.pending setLength:0];
    [self.lock unlock];
}

- (NSDictionary *)info {
    return @{@"ok": @YES, @"live": @(self.isLive), @"recording": @(self.recording),
             @"rate": @(16000), @"channels": @1, @"bits": @16,
             @"subscribers": @(self.subscribers.count)};
}

#pragma mark - recording

- (NSDictionary *)recordForSeconds:(double)seconds {
    if (seconds <= 0) seconds = 5;
    seconds = MIN(seconds, 3600);
    if (![self hasPermission]) {
        if (VGRecordPermission() == AVAudioApplicationRecordPermissionUndetermined) {
            VGRequestRecordPermission();
        }
        return @{@"ok": @NO, @"error": @"microphone permission not granted"};
    }
    @synchronized (self) {
        if (self.recording) return @{@"ok": @NO, @"error": @"a recording is already running"};
        NSError *err = nil;
        if (![self startEngine:&err]) {
            return @{@"ok": @NO, @"error": err.localizedDescription ?: @"microphone start failed"};
        }
        self.recordPCM = [NSMutableData data];
        self.recordSeconds = seconds;
        self.recordDone = dispatch_semaphore_create(0);
        self.recording = YES;
    }
    dispatch_semaphore_t done = self.recordDone;

    long wait = dispatch_semaphore_wait(done,
                                        dispatch_time(DISPATCH_TIME_NOW, (int64_t)((seconds + 20) * NSEC_PER_SEC)));
    NSDictionary *result = nil;
    NSData *pcm = nil;
    [self.lock lock];
    self.recording = NO;
    pcm = self.recordPCM ? [self.recordPCM copy] : [NSData data];
    self.recordPCM = nil;
    self.recordDone = nil;
    [self.lock unlock];

    if (wait != 0) {
        result = @{@"ok": @NO, @"error": @"recording timed out"};
    } else {
        // Documents keeps recordings visible in the Files app and downloadable
        // after a relaunch; Caches may be purged at any time. The folder is
        // excluded from iCloud backup so long MP4s do not bloat the account.
        NSString *dir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject
                         stringByAppendingPathComponent:@"recordings"];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        [[NSURL fileURLWithPath:dir] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
        NSString *name = [NSString stringWithFormat:@"mic-%lld.wav",
                          (long long)(NSDate.date.timeIntervalSince1970 * 1000)];
        NSString *path = [dir stringByAppendingPathComponent:name];
        NSData *wav = [self wavFromPCM:pcm];
        if (![wav writeToFile:path atomically:YES]) {
            result = @{@"ok": @NO, @"error": @"cannot save recording"};
        } else {
            result = @{@"ok": @YES, @"path": path, @"name": name, @"size": @(wav.length),
                       @"seconds": @(seconds),
                       @"recorded": @((double)pcm.length / (kVGSampleRate * 2.0)),
                       @"rate": @(16000), @"channels": @1, @"bits": @16};
        }
    }
    if (self.subscribers.count == 0) [self stopEngine];
    return result;
}

- (NSData *)wavFromPCM:(NSData *)pcm {
    NSMutableData *wav = [NSMutableData dataWithCapacity:pcm.length + 44];
    uint32_t chunkSize = (uint32_t)(36 + pcm.length);
    uint32_t byteRate = 16000 * 1 * 2;
    uint16_t blockAlign = 2;
    uint16_t bits = 16;
    uint16_t channels = 1;
    uint32_t rate = 16000;
    uint32_t dataSize = (uint32_t)pcm.length;
    [wav appendBytes:"RIFF" length:4];
    [wav appendBytes:&chunkSize length:4];
    [wav appendBytes:"WAVEfmt " length:8];
    uint32_t fmtSize = 16;
    uint16_t pcmFormat = 1;
    [wav appendBytes:&fmtSize length:4];
    [wav appendBytes:&pcmFormat length:2];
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

@end
