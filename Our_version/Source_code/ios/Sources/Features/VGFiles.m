#import "VGFiles.h"
#import "VGCrypto.h"

#import <zlib.h>
#import <CommonCrypto/CommonDigest.h>

static NSString *const kVGEscape = @"path escapes the app folder";

static NSDictionary *VGErr(NSString *message) {
    return @{@"ok": @NO, @"error": message ?: @"error"};
}

static uint32_t VGCDOSDate(NSDate *date) {
    NSCalendar *cal = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    NSDateComponents *c = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay |
                                          NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond)
                                 fromDate:date ?: [NSDate date]];
    NSInteger year = MAX(1980, c.year);
    return (uint32_t)(((year - 1980) << 25) | (c.month << 21) | (c.day << 16) |
                      (c.hour << 11) | (c.minute << 5) | (c.second / 2));
}

static void VGAppendU16(NSMutableData *d, uint16_t v) {
    uint8_t b[2] = {(uint8_t)(v & 0xff), (uint8_t)(v >> 8)};
    [d appendBytes:b length:2];
}

static void VGAppendU32(NSMutableData *d, uint32_t v) {
    uint8_t b[4] = {(uint8_t)(v & 0xff), (uint8_t)((v >> 8) & 0xff),
                    (uint8_t)((v >> 16) & 0xff), (uint8_t)(v >> 24)};
    [d appendBytes:b length:4];
}

/** Stored (uncompressed) ZIP writer: valid archives, no compression library
 *  dependency, and fast enough for the folder downloads the UI offers. */
@interface VGZipWriter : NSObject
@property (nonatomic, strong) NSFileHandle *handle;
@property (nonatomic, strong) NSMutableData *central;
@property (nonatomic, assign) uint64_t offset;
@property (nonatomic, assign) NSInteger files;
@property (nonatomic, assign) NSInteger dirs;
@property (nonatomic, assign) uint64_t rawSize;
@property (nonatomic, strong) NSMutableSet<NSString *> *seen;
@property (nonatomic, copy) NSString *skipPath;
@end

@implementation VGZipWriter

- (instancetype)initWithPath:(NSString *)path {
    self = [super init];
    if (self) {
        if (![NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:nil]) return nil;
        _handle = [NSFileHandle fileHandleForWritingAtPath:path];
        if (_handle == nil) return nil;
        _central = [NSMutableData data];
        _seen = [NSMutableSet set];
        // The archive itself must never be an input: when the destination is
        // inside the source folder (the default zips/ subfolder is) reading it
        // back would append bytes to the file while it is being walked and
        // grow without bound.
        _skipPath = path.stringByResolvingSymlinksInPath;
    }
    return self;
}

// Stored (method 0): a folder of photos/videos zips at disk speed and costs
// almost no CPU or battery. Each file is read exactly once in 1 MiB chunks and
// its CRC goes into a trailing data descriptor, so zipping costs one disk pass
// instead of two and a multi-gigabyte file never has to fit in memory. Classic
// ZIP entries are limited to 4 GiB; refuse those instead of writing a corrupt
// archive.
- (BOOL)writeEntry:(NSString *)name path:(NSString *)source date:(NSDate *)date isDir:(BOOL)isDir {
    NSData *nameData = [name dataUsingEncoding:NSUTF8StringEncoding];
    if (nameData.length == 0 || nameData.length > 0xffff) return NO;
    uint64_t size = 0;
    if (!isDir) {
        NSDictionary *a = [NSFileManager.defaultManager attributesOfItemAtPath:source error:NULL];
        if (a == nil) return NO;
        size = [a[NSFileSize] unsignedLongLongValue];
        if (size > 0xFFFFFFFFULL) return NO;
    }
    BOOL descriptor = (size > 0);
    uint16_t flags = (uint16_t)(0x0800 | (descriptor ? 0x0008 : 0));
    uint32_t dostime = VGCDOSDate(date);
    uint64_t localOffset = self.offset;

    NSMutableData *h = [NSMutableData dataWithCapacity:30 + nameData.length];
    VGAppendU32(h, 0x04034b50);
    VGAppendU16(h, 20);            // version needed
    VGAppendU16(h, flags);         // UTF-8 names, sizes follow the data
    VGAppendU16(h, 0);             // stored
    VGAppendU16(h, (uint16_t)(dostime & 0xffff));
    VGAppendU16(h, (uint16_t)(dostime >> 16));
    VGAppendU32(h, 0);             // CRC/sizes come in the data descriptor
    VGAppendU32(h, 0);
    VGAppendU32(h, 0);
    VGAppendU16(h, (uint16_t)nameData.length);
    VGAppendU16(h, 0);
    [h appendData:nameData];
    [self.handle writeData:h];
    self.offset += h.length;

    uint32_t crc = 0;
    uint64_t copied = 0;
    if (descriptor) {
        NSFileHandle *in = [NSFileHandle fileHandleForReadingAtPath:source];
        if (in == nil) return NO;
        while (YES) {
            @autoreleasepool {
                NSData *chunk = [in readDataOfLength:1024 * 1024];
                if (chunk.length == 0) break;
                crc = (uint32_t)crc32(crc, chunk.bytes, (uInt)chunk.length);
                [self.handle writeData:chunk];
                copied += chunk.length;
            }
        }
        [in closeFile];
        self.offset += copied;
        if (copied != size) return NO;   // file changed while zipping
        NSMutableData *d = [NSMutableData dataWithCapacity:16];
        VGAppendU32(d, 0x08074b50);      // data descriptor signature
        VGAppendU32(d, crc);
        VGAppendU32(d, (uint32_t)copied);
        VGAppendU32(d, (uint32_t)copied);
        [self.handle writeData:d];
        self.offset += d.length;
    }

    NSMutableData *c = [NSMutableData dataWithCapacity:46 + nameData.length];
    VGAppendU32(c, 0x02014b50);
    VGAppendU16(c, 20);            // version made by
    VGAppendU16(c, 20);            // version needed
    VGAppendU16(c, flags);
    VGAppendU16(c, 0);
    VGAppendU16(c, (uint16_t)(dostime & 0xffff));
    VGAppendU16(c, (uint16_t)(dostime >> 16));
    VGAppendU32(c, crc);
    VGAppendU32(c, (uint32_t)size);
    VGAppendU32(c, (uint32_t)size);
    VGAppendU16(c, (uint16_t)nameData.length);
    VGAppendU16(c, 0);             // extra
    VGAppendU16(c, 0);             // comment
    VGAppendU16(c, 0);             // disk
    VGAppendU16(c, 0);             // internal attrs
    VGAppendU32(c, isDir ? 0x10 : 0);
    VGAppendU32(c, (uint32_t)localOffset);
    [c appendData:nameData];
    [self.central appendData:c];
    return YES;
}

- (BOOL)addDirectory:(NSString *)dir prefix:(NSString *)prefix error:(NSError **)error {
    NSString *canonical = dir.stringByResolvingSymlinksInPath;
    if ([self.seen containsObject:canonical]) return YES;
    [self.seen addObject:canonical];
    NSArray<NSString *> *names = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:error]
                                  sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    if (names == nil) return NO;
    for (NSString *name in names) {
        NSString *full = [dir stringByAppendingPathComponent:name];
        if (self.skipPath.length && [full.stringByResolvingSymlinksInPath isEqualToString:self.skipPath]) {
            continue;
        }
        NSString *rel = prefix.length ? [prefix stringByAppendingPathComponent:name] : name;
        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:full error:NULL];
        if (attrs == nil) continue;
        NSString *kind = attrs[NSFileType];
        if ([kind isEqualToString:NSFileTypeDirectory]) {
            if (![self writeEntry:[rel stringByAppendingString:@"/"] path:nil
                             date:attrs[NSFileModificationDate] isDir:YES]) return NO;
            self.dirs++;
            if (![self addDirectory:full prefix:rel error:error]) return NO;
        } else if ([kind isEqualToString:NSFileTypeRegular]) {
            unsigned long long fsize = [attrs[NSFileSize] unsignedLongLongValue];
            if (fsize > 0xFFFFFFFFULL) {
                if (error) {
                    *error = [NSError errorWithDomain:@"VGFiles" code:1
                                             userInfo:@{NSLocalizedDescriptionKey:
                                             [NSString stringWithFormat:@"%@ is larger than 4 GB", rel]}];
                }
                return NO;
            }
            if (![self writeEntry:rel path:full date:attrs[NSFileModificationDate] isDir:NO]) return NO;
            self.files++;
            self.rawSize += fsize;
        }
    }
    return YES;
}

- (BOOL)finish {
    uint64_t cdOffset = self.offset;
    [self.handle writeData:self.central];
    self.offset += self.central.length;
    NSMutableData *e = [NSMutableData data];
    VGAppendU32(e, 0x06054b50);
    VGAppendU16(e, 0);
    VGAppendU16(e, 0);
    VGAppendU16(e, (uint16_t)MIN(self.files + self.dirs, 0xffff));
    VGAppendU16(e, (uint16_t)MIN(self.files + self.dirs, 0xffff));
    VGAppendU32(e, (uint32_t)self.central.length);
    VGAppendU32(e, (uint32_t)cdOffset);
    VGAppendU16(e, 0);
    [self.handle writeData:e];
    [self.handle closeFile];
    return YES;
}

@end

@implementation VGFiles

+ (NSString *)base {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (docs.length == 0) docs = NSHomeDirectory();
    [NSFileManager.defaultManager createDirectoryAtPath:docs withIntermediateDirectories:YES attributes:nil error:NULL];
    return docs;
}

+ (NSString *)container {
    return NSHomeDirectory();
}

+ (NSString *)resolve:(NSString *)path forWrite:(BOOL)write error:(NSError **)error {
    NSString *p = [path stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (p.length == 0 || [p isEqualToString:@"~"] || [p isEqualToString:@"/"]) {
        return [self base];
    }
    if ([p hasPrefix:@"~/"]) p = [[self base] stringByAppendingPathComponent:[p substringFromIndex:2]];
    if (![p isAbsolutePath]) p = [[self base] stringByAppendingPathComponent:p];

    NSString *canonical = p.stringByResolvingSymlinksInPath.stringByStandardizingPath;
    NSString *root = [self container].stringByResolvingSymlinksInPath.stringByStandardizingPath;
    if (![canonical isEqualToString:root] &&
        ![canonical hasPrefix:[root stringByAppendingString:@"/"]]) {
        if (error) *error = [NSError errorWithDomain:@"VGFiles" code:1
                                            userInfo:@{NSLocalizedDescriptionKey: kVGEscape}];
        return nil;
    }
    if (write) {
        NSString *parent = canonical.stringByDeletingLastPathComponent;
        if (![NSFileManager.defaultManager fileExistsAtPath:parent]) {
            [NSFileManager.defaultManager createDirectoryAtPath:parent
                                    withIntermediateDirectories:YES attributes:nil error:NULL];
        }
    }
    return canonical;
}

+ (NSDictionary *)jsonError:(NSString *)message {
    return VGErr(message);
}

+ (NSDictionary *)list:(NSString *)path limit:(NSInteger)limit {
    NSError *err = nil;
    NSString *dir = [self resolve:path forWrite:NO error:&err];
    if (dir == nil) return VGErr(err.localizedDescription);
    BOOL isDir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:dir isDirectory:&isDir]) return VGErr(@"not found");
    if (!isDir) return VGErr(@"not a directory");

    NSArray<NSString *> *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:&err];
    if (names == nil) return VGErr(err.localizedDescription ?: @"cannot list");
    names = [names sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    NSInteger max = MAX(1, MIN(limit, 5000));
    NSMutableArray *entries = [NSMutableArray array];
    for (NSString *name in names) {
        if ((NSInteger)entries.count >= max) break;
        NSString *full = [dir stringByAppendingPathComponent:name];
        NSDictionary *a = [NSFileManager.defaultManager attributesOfItemAtPath:full error:NULL];
        if (a == nil) continue;
        BOOL d = [a[NSFileType] isEqualToString:NSFileTypeDirectory];
        [entries addObject:@{
            @"name": name,
            @"path": full,
            @"dir": @(d),
            @"size": d ? @0 : @([a[NSFileSize] longLongValue]),
            @"mtime": @((long long)([a[NSFileModificationDate] timeIntervalSince1970] * 1000)),
            @"readable": @([NSFileManager.defaultManager isReadableFileAtPath:full]),
            @"writable": @([NSFileManager.defaultManager isWritableFileAtPath:full]),
            @"link": @([a[NSFileType] isEqualToString:NSFileTypeSymbolicLink]),
        }];
    }
    NSString *parent = dir.stringByDeletingLastPathComponent;
    if ([dir isEqualToString:[self base]]) parent = [self container];
    return @{@"path": dir, @"parent": parent ?: @"", @"entries": entries,
             @"count": @(entries.count), @"ok": @YES};
}

+ (NSDictionary *)stat:(NSString *)path {
    NSError *err = nil;
    NSString *p = [self resolve:path forWrite:NO error:&err];
    if (p == nil) return VGErr(err.localizedDescription);
    NSDictionary *a = [NSFileManager.defaultManager attributesOfItemAtPath:p error:NULL];
    BOOL exists = a != nil;
    BOOL d = exists && [a[NSFileType] isEqualToString:NSFileTypeDirectory];
    return @{
        @"path": p,
        @"name": p.lastPathComponent ?: @"",
        @"exists": @(exists),
        @"dir": @(d),
        @"file": @(exists && !d),
        @"size": (exists && !d) ? @([a[NSFileSize] longLongValue]) : @0,
        @"mtime": exists ? @((long long)([a[NSFileModificationDate] timeIntervalSince1970] * 1000)) : @0,
        @"readable": @([NSFileManager.defaultManager isReadableFileAtPath:p]),
        @"writable": @([NSFileManager.defaultManager isWritableFileAtPath:p]),
        @"link": @(exists && [a[NSFileType] isEqualToString:NSFileTypeSymbolicLink]),
        @"ok": @YES,
    };
}

+ (NSDictionary *)read:(NSString *)path offset:(long long)offset length:(NSInteger)length {
    NSError *err = nil;
    NSString *p = [self resolve:path forWrite:NO error:&err];
    if (p == nil) return VGErr(err.localizedDescription);
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:p];
    if (fh == nil) return VGErr(@"not a file");
    @try {
        unsigned long long size = [fh seekToEndOfFile];
        long long off = MAX(0, offset);
        if ((unsigned long long)off > size) off = (long long)size;
        NSInteger want = length <= 0 ? 0 : MIN(length, 4 * 1024 * 1024);
        want = (NSInteger)MIN((unsigned long long)want, size - (unsigned long long)off);
        [fh seekToFileOffset:(unsigned long long)off];
        NSData *data = [fh readDataOfLength:(NSUInteger)want] ?: [NSData data];
        [fh closeFile];
        return @{
            @"ok": @YES,
            @"path": p,
            @"offset": @(off),
            @"length": @(data.length),
            @"size": @(size),
            @"data_b64": [VGCrypto base64:data] ?: @"",
            @"eof": @((unsigned long long)off + data.length >= size),
        };
    } @catch (NSException *e) {
        [fh closeFile];
        return VGErr(e.reason ?: @"read failed");
    }
}

+ (NSDictionary *)write:(NSString *)path offset:(long long)offset data:(NSData *)data {
    NSError *err = nil;
    NSString *p = [self resolve:path forWrite:YES error:&err];
    if (p == nil) return VGErr(err.localizedDescription);
    if (data.length > 4 * 1024 * 1024) return VGErr(@"chunk too large");
    if (![NSFileManager.defaultManager fileExistsAtPath:p]) {
        if (![NSFileManager.defaultManager createFileAtPath:p contents:nil attributes:nil]) {
            return VGErr(@"cannot create file");
        }
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:p];
    if (fh == nil) return VGErr(@"cannot open for writing");
    @try {
        [fh seekToFileOffset:(unsigned long long)MAX(0, offset)];
        [fh writeData:data];
        unsigned long long size = [fh seekToEndOfFile];
        [fh closeFile];
        return @{@"ok": @YES, @"written": @(data.length), @"offset": @(MAX(0, offset)),
                 @"size": @(size), @"path": p};
    } @catch (NSException *e) {
        [fh closeFile];
        return VGErr(e.reason ?: @"write failed");
    }
}

+ (NSDictionary *)deletePath:(NSString *)path recursive:(BOOL)recursive confirm:(BOOL)confirm {
    if (!confirm) return VGErr(@"confirmation required");
    NSError *err = nil;
    NSString *p = [self resolve:path forWrite:NO error:&err];
    if (p == nil) return VGErr(err.localizedDescription);
    if ([p isEqualToString:[self base]] || [p isEqualToString:[self container]]) {
        return VGErr(@"refusing to delete the app root");
    }
    BOOL isDir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:p isDirectory:&isDir]) return VGErr(@"not found");
    if (isDir && !recursive) return VGErr(@"folder: set recursive=true");
    NSError *rmErr = nil;
    BOOL ok = [NSFileManager.defaultManager removeItemAtPath:p error:&rmErr];
    if (!ok) return VGErr(rmErr.localizedDescription ?: @"delete failed");
    return @{@"ok": @YES, @"path": p};
}

+ (NSDictionary *)mkdirs:(NSString *)path {
    NSError *err = nil;
    NSString *p = [self resolve:path forWrite:YES error:&err];
    if (p == nil) return VGErr(err.localizedDescription);
    NSError *mkErr = nil;
    BOOL ok = [NSFileManager.defaultManager createDirectoryAtPath:p
                                      withIntermediateDirectories:YES attributes:nil error:&mkErr];
    if (!ok && ![NSFileManager.defaultManager fileExistsAtPath:p]) {
        return VGErr(mkErr.localizedDescription ?: @"mkdir failed");
    }
    return @{@"ok": @YES, @"path": p};
}

+ (NSDictionary *)rename:(NSString *)from to:(NSString *)to {
    NSError *err = nil;
    NSString *a = [self resolve:from forWrite:NO error:&err];
    if (a == nil) return VGErr(err.localizedDescription);
    NSString *b = [self resolve:to forWrite:YES error:&err];
    if (b == nil) return VGErr(err.localizedDescription);
    NSError *mvErr = nil;
    if (![NSFileManager.defaultManager moveItemAtPath:a toPath:b error:&mvErr]) {
        return VGErr(mvErr.localizedDescription ?: @"rename failed");
    }
    return @{@"ok": @YES, @"from": a, @"to": b};
}

+ (NSDictionary *)zip:(NSString *)path dest:(NSString *)dest {
    NSError *err = nil;
    NSString *src = [self resolve:path forWrite:NO error:&err];
    if (src == nil) return VGErr(err.localizedDescription);
    BOOL isDir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:src isDirectory:&isDir] || !isDir) {
        return VGErr(@"not a folder");
    }
    NSString *name = src.lastPathComponent.length ? src.lastPathComponent : @"folder";
    NSString *safe = [[name componentsSeparatedByCharactersInSet:
                       [[NSCharacterSet alphanumericCharacterSet] invertedSet]] componentsJoinedByString:@"_"];
    if (safe.length == 0) safe = @"folder";
    NSString *outPath = nil;
    if (dest.length) {
        outPath = [self resolve:dest forWrite:YES error:&err];
        if (outPath == nil) return VGErr(err.localizedDescription);
    } else {
        NSString *dir = [[self base] stringByAppendingPathComponent:@"zips"];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        outPath = [dir stringByAppendingPathComponent:
                   [NSString stringWithFormat:@"%@-%lld.zip", safe, (long long)(NSDate.date.timeIntervalSince1970 * 1000)]];
    }
    VGZipWriter *w = [[VGZipWriter alloc] initWithPath:outPath];
    if (w == nil) return VGErr(@"cannot create zip");
    NSError *walkErr = nil;
    if (![w addDirectory:src prefix:@"" error:&walkErr]) {
        [w.handle closeFile];
        // Never leave a truncated archive behind; the controller would happily
        // download it and every extracted file would fail its CRC check.
        [NSFileManager.defaultManager removeItemAtPath:outPath error:NULL];
        return VGErr(walkErr.localizedDescription ?: @"zip failed");
    }
    [w finish];
    unsigned long long size = [[NSFileManager.defaultManager attributesOfItemAtPath:outPath error:NULL][NSFileSize] unsignedLongLongValue];
    return @{@"ok": @YES, @"path": outPath, @"size": @(size), @"files": @(w.files),
             @"dirs": @(w.dirs), @"raw_size": @(w.rawSize), @"source": src,
             @"name": outPath.lastPathComponent ?: @"archive.zip"};
}

+ (NSDictionary *)search:(NSString *)root query:(NSString *)query
                 content:(BOOL)content limit:(NSInteger)limit
              ignoreCase:(BOOL)ignoreCase maxSize:(NSInteger)maxSize {
    NSString *q = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (q.length == 0) return VGErr(@"empty query");
    NSError *err = nil;
    NSString *start = [self resolve:root forWrite:NO error:&err];
    if (start == nil) return VGErr(err.localizedDescription);
    if (![NSFileManager.defaultManager fileExistsAtPath:start]) return VGErr(@"not found");

    NSInteger max = MAX(1, MIN(limit <= 0 ? 300 : limit, 2000));
    NSDate *started = [NSDate date];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:25];
    NSMutableArray *results = [NSMutableArray array];
    NSMutableArray *stack = [NSMutableArray arrayWithObject:start];
    NSMutableSet *seen = [NSMutableSet set];
    NSInteger scanned = 0;
    BOOL truncated = NO;
    NSData *needle = nil;
    if (content) {
        NSString *n = ignoreCase ? q.lowercaseString : q;
        needle = [n dataUsingEncoding:NSUTF8StringEncoding];
    }
    NSUInteger cap = maxSize > 0 ? (NSUInteger)MIN(maxSize, 8 * 1024 * 1024) : 8 * 1024 * 1024;

    while (stack.count > 0) {
        if ((NSInteger)results.count >= max) { truncated = YES; break; }
        if ([deadline timeIntervalSinceNow] < 0) { truncated = YES; break; }
        NSString *dir = stack.lastObject;
        [stack removeLastObject];
        if ([seen containsObject:dir]) continue;
        [seen addObject:dir];
        NSArray<NSString *> *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:NULL];
        for (NSString *name in names) {
            if ((NSInteger)results.count >= max) { truncated = YES; break; }
            if ([deadline timeIntervalSinceNow] < 0) { truncated = YES; break; }
            NSString *full = [dir stringByAppendingPathComponent:name];
            NSDictionary *a = [NSFileManager.defaultManager attributesOfItemAtPath:full error:NULL];
            if (a == nil) continue;
            BOOL d = [a[NSFileType] isEqualToString:NSFileTypeDirectory];
            scanned++;
            if (d) [stack addObject:full];
            NSString *hay = ignoreCase ? name.lowercaseString : name;
            BOOL nameHit = [hay containsString:(ignoreCase ? q.lowercaseString : q)];
            BOOL contentHit = NO;
            NSInteger line = 0;
            NSString *snippet = nil;
            if (!nameHit && content && !d) {
                unsigned long long size = [a[NSFileSize] unsignedLongLongValue];
                if (size > 0 && size <= cap) {
                    NSData *data = [NSData dataWithContentsOfFile:full options:NSDataReadingMappedIfSafe error:NULL];
                    if (data.length && needle.length) {
                        NSRange r = [data rangeOfData:needle options:0 range:NSMakeRange(0, data.length)];
                        if (r.location != NSNotFound) {
                            contentHit = YES;
                            NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                            if (text.length) {
                                NSUInteger upto = MIN(text.length, r.location + needle.length);
                                line = 1;
                                for (NSUInteger i = 0; i < upto; i++) if ([text characterAtIndex:i] == '\n') line++;
                                NSUInteger s = r.location > 100 ? r.location - 100 : 0;
                                NSUInteger len = MIN(text.length - s, 220);
                                snippet = [text substringWithRange:NSMakeRange(s, len)];
                            }
                        }
                    }
                }
            }
            if (!nameHit && !contentHit) continue;
            NSMutableDictionary *e = [@{
                @"path": full, @"name": name, @"dir": @(d),
                @"size": d ? @0 : @([a[NSFileSize] longLongValue]),
                @"mtime": @((long long)([a[NSFileModificationDate] timeIntervalSince1970] * 1000)),
                @"kind": contentHit ? @"content" : (d ? @"dir" : @"name"),
            } mutableCopy];
            if (line > 0) e[@"line"] = @(line);
            if (snippet.length) e[@"snippet"] = snippet;
            [results addObject:e];
        }
    }
    return @{@"ok": @YES, @"root": start, @"query": q, @"results": results,
             @"count": @(results.count), @"files": @(scanned),
             @"elapsed_ms": @((long long)(-[started timeIntervalSinceNow] * 1000)),
             @"truncated": @(truncated)};
}

+ (NSString *)sha256OfFile:(NSString *)path {
    NSError *err = nil;
    NSString *p = [self resolve:path forWrite:NO error:&err];
    if (p == nil) return nil;
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:p];
    if (fh == nil) return nil;
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    while (YES) {
        @autoreleasepool {
            NSData *chunk = [fh readDataOfLength:1024 * 1024];
            if (chunk.length == 0) break;
            CC_SHA256_Update(&ctx, chunk.bytes, (CC_LONG)chunk.length);
        }
    }
    [fh closeFile];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    return [VGCrypto hex:[NSData dataWithBytes:digest length:sizeof(digest)]];
}

@end
