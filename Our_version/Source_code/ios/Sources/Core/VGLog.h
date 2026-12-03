//
//  VGLog.h
//  VNC Guard
//
//  Small in-memory log ring so the controller can ask an iOS agent what
//  happened without a debugger or Console.  iOS has no logcat; the agent
//  keeps the last few hundred lines itself.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VGLog : NSObject

+ (void)add:(NSString *)line;
+ (NSArray<NSString *> *)recent;
+ (void)clear;

@end

/// Append one timestamped line to the in-memory ring (and NSLog).
#define VGLOG(fmt, ...) [VGLog add:[NSString stringWithFormat:fmt, ##__VA_ARGS__]]

NS_ASSUME_NONNULL_END
