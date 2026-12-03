#import "VGTransfers.h"
#import "VGLink.h"
#import "VGFiles.h"
#import "VGCrypto.h"
#import "VGLog.h"

static const uint8_t kVGTFileDown = 4;
static const NSInteger kVGChunk = 256 * 1024;
static const NSInteger kVGWindow = 4;

@interface VGUpload : NSObject
@property (nonatomic, copy) NSString *tid;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *partPath;
@property (nonatomic, strong) NSFileHandle *handle;
@property (nonatomic, assign) long long size;
@property (nonatomic, assign) long long written;
@property (nonatomic, copy) NSString *sha;
@property (nonatomic, assign) BOOL closed;
@end

@implementation VGUpload
@end

@interface VGDownload : NSObject
@property (nonatomic, copy) NSString *tid;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, strong) NSFileHandle *handle;
@property (nonatomic, assign) long long size;
@property (nonatomic, assign) long long sent;
@property (nonatomic, assign) NSInteger sentChunks;
@property (nonatomic, assign) NSInteger ackedChunks;
@property (nonatomic, assign) BOOL canceled;
@property (nonatomic, strong) NSCondition *window;
@property (nonatomic, assign) NSInteger windowTokens;
@property (nonatomic, assign) BOOL finished;
@end

@implementation VGDownload
@end

@interface VGTransfers ()
@property (nonatomic, strong) VGLink *link;
@property (nonatomic, strong) NSMutableDictionary<NSString *, VGUpload *> *uploads;
@property (nonatomic, strong) NSMutableDictionary<NSString *, VGDownload *> *downloads;
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, strong) dispatch_queue_t ioQueue;
@end

@implementation VGTransfers

- (instancetype)initWithLink:(VGLink *)link {
    self = [super init];
    if (self) {
        _link = link;
        _uploads = [NSMutableDictionary dictionary];
        _downloads = [NSMutableDictionary dictionary];
        _lock = [NSLock new];
        _ioQueue = dispatch_queue_create("vncguard.transfer", DISPATCH_QUEUE_CONCURRENT);
    }
    return self;
}

#pragma mark - upload

- (NSDictionary *)beginUpload:(NSDictionary *)args {
    NSString *tid = args[@"tid"] ?: NSUUID.UUID.UUIDString;
    NSString *path = args[@"path"];
    if (![path isKindOfClass:[NSString class]] || path.length == 0) {
        return @{@"ok": @NO, @"error": @"path required"};
    }
    NSError *err = nil;
    NSString *dest = [VGFiles resolve:path forWrite:YES error:&err];
    if (dest == nil) return @{@"ok": @NO, @"error": err.localizedDescription ?: @"bad path"};

    // -1 means "unknown": only check the length when the caller declared one.
    // (A missing key used to default to 0 and fail every non-empty upload.)
    long long size = args[@"size"] ? [args[@"size"] longLongValue] : -1;
    long long offset = args[@"offset"] ? [args[@"offset"] longLongValue] : -1;
    NSString *part = [dest stringByAppendingString:@".vncguard-part"];
    if (![NSFileManager.defaultManager fileExistsAtPath:part]) {
        [NSFileManager.defaultManager createFileAtPath:part contents:nil attributes:nil];
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:part];
    if (fh == nil) return @{@"ok": @NO, @"error": @"cannot open upload file"};

    long long start = offset < 0 ? (long long)[fh seekToEndOfFile] : MIN(offset, (long long)[fh seekToEndOfFile]);
    if (offset == 0) {
        [fh truncateFileAtOffset:0];
        start = 0;
    }
    [fh seekToFileOffset:(unsigned long long)start];

    VGUpload *u = [VGUpload new];
    u.tid = tid;
    u.path = dest;
    u.partPath = part;
    u.handle = fh;
    u.size = size;
    u.written = start;
    u.sha = args[@"sha256"] ?: @"";
    [self.lock lock];
    VGUpload *old = self.uploads[tid];
    self.uploads[tid] = u;
    [self.lock unlock];
    if (old) [self closeUpload:old];

    return @{@"tid": tid, @"offset": @(start), @"path": dest, @"ok": @YES};
}

- (void)onChunk:(NSData *)payload {
    if (payload.length < 10) return;
    const uint8_t *p = payload.bytes;
    NSUInteger tl = p[0];
    if (payload.length < 1 + tl + 8) return;
    NSString *tid = [[NSString alloc] initWithBytes:p + 1 length:tl encoding:NSUTF8StringEncoding];
    if (tid.length == 0) return;
    long long offset = 0;
    for (int i = 0; i < 8; i++) offset = (offset << 8) | p[1 + tl + i];
    NSUInteger dataOff = 1 + tl + 8;
    NSData *data = [payload subdataWithRange:NSMakeRange(dataOff, payload.length - dataOff)];

    [self.lock lock];
    VGUpload *u = self.uploads[tid];
    [self.lock unlock];
    if (u == nil) return;

    @synchronized (u) {
        if (u.closed) return;
        @try {
            [u.handle seekToFileOffset:(unsigned long long)MAX(0, offset)];
            [u.handle writeData:data];
        } @catch (NSException *e) {
            return;
        }
        u.written = MAX(u.written, offset + (long long)data.length);
    }
    [self.link sendJson:@{@"t": @"ack", @"kind": @"up", @"tid": tid,
                          @"offset": @(offset + (long long)data.length)}];
}

- (NSDictionary *)endUpload:(NSString *)tid args:(NSDictionary *)args {
    [self.lock lock];
    VGUpload *u = self.uploads[tid];
    [self.uploads removeObjectForKey:tid];
    [self.lock unlock];
    if (u == nil) return @{@"ok": @NO, @"error": @"unknown transfer"};

    [self closeUpload:u];
    unsigned long long partSize = [[NSFileManager.defaultManager attributesOfItemAtPath:u.partPath error:NULL][NSFileSize] unsignedLongLongValue];
    NSString *sha = [VGFiles sha256OfFile:u.partPath] ?: @"";
    NSString *want = args[@"sha256"] ?: u.sha;
    if (want.length && ![want.lowercaseString isEqualToString:sha.lowercaseString]) {
        [NSFileManager.defaultManager removeItemAtPath:u.partPath error:NULL];
        return @{@"ok": @NO, @"error": @"sha256 mismatch"};
    }
    if (u.size >= 0 && (long long)partSize != u.size) {
        // Keep the partial file: the controller can resume with file_put.
        return @{@"ok": @NO, @"error": @"size mismatch", @"size": @(partSize),
                 @"expected": @(u.size), @"tid": tid};
    }
    NSError *err = nil;
    [NSFileManager.defaultManager removeItemAtPath:u.path error:NULL];
    if (![NSFileManager.defaultManager moveItemAtPath:u.partPath toPath:u.path error:&err]) {
        return @{@"ok": @NO, @"error": err.localizedDescription ?: @"cannot finalize upload"};
    }
    return @{@"ok": @YES, @"path": u.path, @"size": @(partSize), @"sha256": sha};
}

- (void)closeUpload:(VGUpload *)u {
    @synchronized (u) {
        if (u.closed) return;
        u.closed = YES;
        @try { [u.handle synchronizeFile]; } @catch (NSException *ignored) {}
        @try { [u.handle closeFile]; } @catch (NSException *ignored) {}
    }
}

#pragma mark - download

- (NSDictionary *)beginDownload:(NSString *)rid args:(NSDictionary *)args {
    NSString *path = args[@"path"];
    if (![path isKindOfClass:[NSString class]] || path.length == 0) {
        return @{@"ok": @NO, @"error": @"path required"};
    }
    NSError *err = nil;
    NSString *file = [VGFiles resolve:path forWrite:NO error:&err];
    if (file == nil) return @{@"ok": @NO, @"error": err.localizedDescription ?: @"bad path"};
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:file error:NULL];
    if (attrs == nil || ![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) {
        return @{@"ok": @NO, @"error": @"not a file"};
    }
    long long size = [attrs[NSFileSize] longLongValue];
    long long offset = args[@"offset"] ? [args[@"offset"] longLongValue] : 0;
    if (offset < 0 || offset > size) offset = 0;
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:file];
    if (fh == nil) return @{@"ok": @NO, @"error": @"cannot open file"};
    [fh seekToFileOffset:(unsigned long long)offset];

    NSString *tid = rid.length ? rid : NSUUID.UUID.UUIDString;
    VGDownload *d = [VGDownload new];
    d.tid = tid;
    d.path = file;
    d.handle = fh;
    d.size = size;
    d.sent = offset;
    d.window = [NSCondition new];
    d.windowTokens = kVGWindow;

    [self.lock lock];
    VGDownload *old = self.downloads[tid];
    self.downloads[tid] = d;
    [self.lock unlock];
    if (old) [self cancelDownload:old];

    VGLOG(@"download begin tid=%@ size=%lld offset=%lld name=%@", tid, size, offset, file.lastPathComponent);
    dispatch_async(self.ioQueue, ^{ [self runDownload:d]; });

    return @{@"tid": tid, @"name": file.lastPathComponent ?: @"file",
             @"path": file, @"size": @(size), @"offset": @(offset), @"ok": @YES};
}

- (void)runDownload:(VGDownload *)d {
    NSString *error = nil;
    @try {
        while (!d.canceled && d.sent < d.size) {
            @autoreleasepool {
            if (![self takeWindow:d]) {
                @throw [NSException exceptionWithName:@"VGTransfer" reason:@"ack timeout" userInfo:nil];
            }
            if (d.canceled) break;
            NSInteger want = (NSInteger)MIN((long long)kVGChunk, d.size - d.sent);
            NSData *chunk = nil;
            @synchronized (d) {
                if (d.canceled) break;
                [d.handle seekToFileOffset:(unsigned long long)d.sent];
                chunk = [d.handle readDataOfLength:(NSUInteger)want];
            }
            if (chunk.length == 0) {
                @throw [NSException exceptionWithName:@"VGTransfer" reason:@"file changed while sending" userInfo:nil];
            }
            VGLOG(@"download read tid=%@ off=%lld len=%lu", d.tid, d.sent, (unsigned long)chunk.length);
            NSData *tidData = [d.tid dataUsingEncoding:NSUTF8StringEncoding];
            if (tidData.length == 0 || tidData.length > 255) {
                @throw [NSException exceptionWithName:@"VGTransfer" reason:@"bad transfer id" userInfo:nil];
            }
            NSMutableData *payload = [NSMutableData dataWithCapacity:1 + tidData.length + 8 + chunk.length];
            uint8_t tl = (uint8_t)tidData.length;
            [payload appendBytes:&tl length:1];
            [payload appendData:tidData];
            uint8_t off[8];
            long long v = d.sent;
            for (int i = 0; i < 8; i++) off[i] = (uint8_t)(v >> (56 - 8 * i));
            [payload appendBytes:off length:8];
            [payload appendData:chunk];
            d.sentChunks++;
            VGLOG(@"download send tid=%@ off=%lld len=%lu", d.tid, d.sent, (unsigned long)payload.length);
            if (![self.link sendType:kVGTFileDown payload:payload droppable:NO]) {
                @throw [NSException exceptionWithName:@"VGTransfer" reason:@"link closed" userInfo:nil];
            }
            d.sent += chunk.length;
            }
        }
        if (d.canceled) {
            [self sendFileError:d.tid message:@"canceled"];
        } else {
            VGLOG(@"download done tid=%@ size=%lld", d.tid, d.size);
            [self.link sendJson:@{@"t": @"file_done", @"tid": d.tid,
                                  @"size": @(d.size), @"path": d.path}];
        }
    } @catch (NSException *e) {
        error = d.canceled ? @"canceled" : (e.reason ?: @"download failed");
        [self sendFileError:d.tid message:error];
    } @finally {
        [self.lock lock];
        if (self.downloads[d.tid] == d) [self.downloads removeObjectForKey:d.tid];
        [self.lock unlock];
        [self closeDownload:d];
    }
}

- (void)sendFileError:(NSString *)tid message:(NSString *)message {
    [self.link sendJson:@{@"t": @"file_error", @"tid": tid, @"error": message ?: @"error"}];
}

- (void)onJson:(NSDictionary *)json {
    NSString *t = json[@"t"];
    if (![t isEqualToString:@"ack"]) return;
    if (![json[@"kind"] isEqualToString:@"down"]) return;
    NSString *tid = json[@"tid"];
    if (![tid isKindOfClass:[NSString class]]) return;
    [self.lock lock];
    VGDownload *d = self.downloads[tid];
    [self.lock unlock];
    if (d == nil) return;
    d.ackedChunks++;
    if (d.ackedChunks <= d.sentChunks) {
        [d.window lock];
        if (d.windowTokens < kVGWindow) d.windowTokens++;
        [d.window broadcast];
        [d.window unlock];
    }
}

// Wait for one in-flight chunk slot.
//
// This uses NSCondition rather than dispatch_semaphore_t on purpose: the
// semaphore was released when a download finished with unacknowledged chunk
// slots still outstanding, and libdispatch deliberately terminates the process
// ("Semaphore object deallocated while in use") when a semaphore is freed with
// a value below its initial count. A condvar has no such teardown assertion,
// and late acks are already ignored because the transfer leaves `downloads`.
- (BOOL)takeWindow:(VGDownload *)d {
    [d.window lock];
    while (d.windowTokens <= 0 && !d.canceled) {
        if (![d.window waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:30]]) {
            [d.window unlock];
            return NO;
        }
    }
    BOOL ok = d.windowTokens > 0;
    if (ok) d.windowTokens--;
    [d.window unlock];
    return ok;
}

- (void)cancel:(NSString *)tid {
    [self.lock lock];
    VGUpload *u = self.uploads[tid];
    [self.uploads removeObjectForKey:tid];
    VGDownload *d = self.downloads[tid];
    [self.downloads removeObjectForKey:tid];
    [self.lock unlock];
    if (u) {
        [self closeUpload:u];
        [NSFileManager.defaultManager removeItemAtPath:u.partPath error:NULL];
    }
    if (d) [self cancelDownload:d];
}

- (void)cancelDownload:(VGDownload *)d {
    [d.window lock];
    d.canceled = YES;
    d.windowTokens = kVGWindow;
    [d.window broadcast];
    [d.window unlock];
    [self closeDownload:d];
}

- (void)closeDownload:(VGDownload *)d {
    @synchronized (d) {
        @try { [d.handle closeFile]; } @catch (NSException *ignored) {}
    }
}

- (void)shutdown {
    [self.lock lock];
    NSArray *uploads = self.uploads.allValues;
    NSArray *downloads = self.downloads.allValues;
    [self.uploads removeAllObjects];
    [self.downloads removeAllObjects];
    [self.lock unlock];
    for (VGUpload *u in uploads) [self closeUpload:u];
    for (VGDownload *d in downloads) [self cancelDownload:d];
}

@end
