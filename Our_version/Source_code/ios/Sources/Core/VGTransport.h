#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@protocol VGTransport;

@protocol VGTransportDelegate <NSObject>
- (void)transportDidOpen:(id<VGTransport>)transport;
- (void)transport:(id<VGTransport>)transport didReceiveType:(uint8_t)type payload:(NSData *)payload;
- (void)transport:(id<VGTransport>)transport didClose:(NSString *)reason;
@end

@protocol VGTransport <NSObject>
@property (nonatomic, weak, nullable) id<VGTransportDelegate> delegate;
@property (nonatomic, readonly) BOOL isTLS;
- (void)start;
- (void)sendType:(uint8_t)type payload:(NSData *)payload;
- (void)close;
@end

/** RFC 6455 client over URLSession; handles TLS, pinning and ws/wss. */
@interface VGWebSocketTransport : NSObject <VGTransport>
- (instancetype)initWithHost:(NSString *)host port:(NSInteger)port
                        tls:(BOOL)tls pin:(NSString *)pin insecure:(BOOL)insecure;
@end

/** Raw TCP with [len:4][type:1][payload] framing. */
@interface VGTCPTransport : NSObject <VGTransport>
- (instancetype)initWithHost:(NSString *)host port:(NSInteger)port;
@end

NS_ASSUME_NONNULL_END
