//
//  VGSelfTest.h
//  VNC Guard
//
//  On-device diagnostics: known-answer tests for the wire crypto plus
//  file/zip/JSON/image plumbing.  No permissions are requested, no network
//  is used, and everything it writes is deleted again.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VGSelfTest : NSObject

/// { ok, passed, failed, tests: [{name, ok, ms, detail?}], log, device }
+ (NSDictionary *)run;

@end

NS_ASSUME_NONNULL_END
