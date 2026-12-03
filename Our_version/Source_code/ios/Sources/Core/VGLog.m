//
//  VGLog.m
//  VNC Guard
//

#import "VGLog.h"

static const NSUInteger kVGLogMaxLines = 300;
static NSMutableArray<NSString *> *gLines = nil;
static NSLock *gLock = nil;
static NSDateFormatter *gStamp = nil;

@implementation VGLog

+ (void)initialize {
    if (self != VGLog.class) return;
    gLines = [NSMutableArray array];
    gLock = [NSLock new];
    gStamp = [NSDateFormatter new];
    gStamp.dateFormat = @"HH:mm:ss.SSS";
    gStamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
}

+ (void)add:(NSString *)line {
    if (line.length == 0) return;
    // +initialize ran before this message was dispatched, so gLock/gStamp are
    // set; never call it by hand (that would drop a lock another thread holds).
    // A runaway producer must never grow the ring; format first, then trim.
    NSString *stamped = [NSString stringWithFormat:@"%@ %@", [gStamp stringFromDate:NSDate.date], line];
    if (stamped.length > 4000) stamped = [stamped substringToIndex:4000];
    [gLock lock];
    [gLines addObject:stamped];
    if (gLines.count > kVGLogMaxLines) {
        [gLines removeObjectsInRange:NSMakeRange(0, gLines.count - kVGLogMaxLines)];
    }
    [gLock unlock];
    NSLog(@"[VNCGuard] %@", line);
}

+ (NSArray<NSString *> *)recent {
    if (gLines == nil) return @[];
    [gLock lock];
    NSArray<NSString *> *copy = [gLines copy];
    [gLock unlock];
    return copy;
}

+ (void)clear {
    if (gLines == nil) return;
    [gLock lock];
    [gLines removeAllObjects];
    [gLock unlock];
}

@end
