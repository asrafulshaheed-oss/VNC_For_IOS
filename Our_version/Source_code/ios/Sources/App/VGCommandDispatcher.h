#import <Foundation/Foundation.h>

@class VGLink;

NS_ASSUME_NONNULL_BEGIN

/** Executes controller commands for one link, on a bounded worker pool. */
@interface VGCommandDispatcher : NSObject

- (instancetype)initWithLink:(VGLink *)link;
- (void)onJson:(NSDictionary *)json;
- (void)onBinary:(uint8_t)type payload:(NSData *)payload;
- (void)shutdown;

@property (nonatomic, readonly, weak) VGLink *link;

@end

NS_ASSUME_NONNULL_END
