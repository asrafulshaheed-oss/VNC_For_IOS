#import <Foundation/Foundation.h>

@class VGLink;

NS_ASSUME_NONNULL_BEGIN

/**
 * Resumable upload (controller -> app) and download (app -> controller).
 *
 * Upload: JSON file_put -> reply offset -> binary T_FILE_UP chunks -> ack each
 * chunk -> JSON file_end verifies size/hash.
 * Download: JSON file_get -> reply tid/size -> binary T_FILE_DOWN chunks with
 * a 4-chunk window -> controller acks each chunk -> JSON file_done.
 */
@interface VGTransfers : NSObject

- (instancetype)initWithLink:(VGLink *)link;

- (NSDictionary *)beginUpload:(NSDictionary *)args;
- (void)onChunk:(NSData *)payload;
- (NSDictionary *)endUpload:(NSString *)tid args:(NSDictionary *)args;
- (NSDictionary *)beginDownload:(NSString *)rid args:(NSDictionary *)args;
- (void)onJson:(NSDictionary *)json;
- (void)cancel:(NSString *)tid;
- (void)shutdown;

@end

NS_ASSUME_NONNULL_END
