#import <Foundation/Foundation.h>
#import "VGConfig.h"
#import "VGTransport.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, VGLinkState) {
    VGLinkStateStopped,
    VGLinkStateConnecting,
    VGLinkStateAuthing,
    VGLinkStateReady,
    VGLinkStateRetryWait,
    VGLinkStateDisconnected,
};

@class VGLink;

@protocol VGLinkDelegate <NSObject>
- (void)linkStateChanged:(VGLink *)link;
- (void)linkReady:(VGLink *)link;
- (void)link:(VGLink *)link closedWithReason:(NSString *)reason;
- (void)link:(VGLink *)link didReceiveJson:(NSDictionary *)json;
- (void)link:(VGLink *)link didReceiveType:(uint8_t)type payload:(NSData *)payload;
@end

@interface VGLink : NSObject <VGTransportDelegate>

@property (nonatomic, strong, readonly) VGServer *server;
@property (nonatomic, weak, nullable) id<VGLinkDelegate> delegate;
@property (nonatomic, readonly) VGLinkState state;
@property (nonatomic, copy, readonly) NSString *lastError;
@property (nonatomic, copy, readonly) NSString *session;
@property (nonatomic, copy, readonly) NSString *serverName;
@property (nonatomic, readonly) long long connectedAt;
@property (nonatomic, readonly) long long lastRecv;
@property (nonatomic, readonly) NSInteger rtt;

- (instancetype)initWithServer:(VGServer *)server;
- (void)start;
- (void)stop;
- (BOOL)isReady;
- (BOOL)sendJson:(NSDictionary *)json;
- (BOOL)sendType:(uint8_t)type payload:(NSData *)payload droppable:(BOOL)droppable;
- (NSDictionary *)statusJson;
- (NSString *)stateName;

@end

NS_ASSUME_NONNULL_END
