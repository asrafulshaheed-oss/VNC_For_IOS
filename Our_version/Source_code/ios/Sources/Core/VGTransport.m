#import "VGTransport.h"
#import "VGCrypto.h"

#import <sys/socket.h>
#import <netinet/tcp.h>
#import <netdb.h>
#import <unistd.h>
#import <fcntl.h>
#import <errno.h>
#import <arpa/inet.h>

#pragma mark - WebSocket

@interface VGWebSocketTransport () <NSURLSessionWebSocketDelegate, NSURLSessionDelegate>
@property (nonatomic, copy) NSString *host;
@property (nonatomic, assign) NSInteger port;
@property (nonatomic, assign) BOOL tls;
@property (nonatomic, copy) NSString *pin;
@property (nonatomic, assign) BOOL insecure;
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSURLSessionWebSocketTask *task;
@property (nonatomic, assign) BOOL opened;
@property (nonatomic, assign) BOOL closed;
@property (nonatomic, assign) BOOL reported;
@property (nonatomic, strong) dispatch_block_t timeoutBlock;
@end

@implementation VGWebSocketTransport

@synthesize delegate = _delegate;
@synthesize isTLS = _isTLS;

- (instancetype)initWithHost:(NSString *)host port:(NSInteger)port
                        tls:(BOOL)tls pin:(NSString *)pin insecure:(BOOL)insecure {
    self = [super init];
    if (self) {
        _host = [host copy];
        _port = port;
        _tls = tls;
        _pin = [pin copy] ?: @"";
        _insecure = insecure;
        _isTLS = tls;
    }
    return self;
}

- (void)start {
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = 15;
    cfg.timeoutIntervalForResource = 0;
    self.session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:nil];

    NSString *h = self.host;
    if ([h containsString:@":"] && ![h hasPrefix:@"["]) h = [NSString stringWithFormat:@"[%@]", h];
    NSString *urlString = [NSString stringWithFormat:@"%@://%@:%ld/agent",
                           self.tls ? @"wss" : @"ws", h, (long)self.port];
    NSURL *url = [NSURL URLWithString:urlString];
    if (url == nil) {
        [self reportClose:@"bad server URL"];
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 15;
    [req setValue:@"vncguard.v1" forHTTPHeaderField:@"Sec-WebSocket-Protocol"];
    [req setValue:@"VNCGuard-iOS/1.0" forHTTPHeaderField:@"User-Agent"];
    self.task = [self.session webSocketTaskWithRequest:req];
    [self.task resume];

    __weak typeof(self) weakSelf = self;
    self.timeoutBlock = dispatch_block_create(0, ^{
        typeof(self) strongSelf = weakSelf;
        if (strongSelf && !strongSelf.opened) [strongSelf reportClose:@"connect timeout"];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), self.timeoutBlock);
    [self receiveNext];
}

- (void)receiveNext {
    if (self.closed) return;
    __weak typeof(self) weakSelf = self;
    [self.task receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *message, NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.closed) return;
        if (error) {
            [strongSelf reportClose:error.localizedDescription ?: @"websocket receive failed"];
            return;
        }
        if (message.type == NSURLSessionWebSocketMessageTypeString) {
            NSData *data = [message.string dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
            [strongSelf deliverType:1 payload:data];
        } else if (message.type == NSURLSessionWebSocketMessageTypeData) {
            NSData *data = message.data ?: [NSData data];
            if (data.length >= 1) {
                uint8_t type = ((const uint8_t *)data.bytes)[0];
                [strongSelf deliverType:type payload:[data subdataWithRange:NSMakeRange(1, data.length - 1)]];
            }
        }
        [strongSelf receiveNext];
    }];
}

- (void)deliverType:(uint8_t)type payload:(NSData *)payload {
    id<VGTransportDelegate> d = self.delegate;
    if (d) [d transport:self didReceiveType:type payload:payload];
}

- (void)sendType:(uint8_t)type payload:(NSData *)payload {
    if (!self.opened || self.closed || self.task == nil) return;
    NSMutableData *data = [NSMutableData dataWithCapacity:payload.length + 1];
    [data appendBytes:&type length:1];
    [data appendData:payload ?: [NSData data]];
    NSURLSessionWebSocketMessage *msg =
        [[NSURLSessionWebSocketMessage alloc] initWithData:data];
    __weak typeof(self) weakSelf = self;
    [self.task sendMessage:msg completionHandler:^(NSError *error) {
        if (error) [weakSelf reportClose:error.localizedDescription ?: @"websocket send failed"];
    }];
}

- (void)close {
    if (self.closed) return;
    self.closed = YES;
    if (self.timeoutBlock) dispatch_block_cancel(self.timeoutBlock);
    [self.task cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
    [self.session invalidateAndCancel];
    self.session = nil;
    [self reportClose:@"closed"];
}

- (void)reportClose:(NSString *)reason {
    if (self.reported) return;
    self.reported = YES;
    self.closed = YES;
    if (self.timeoutBlock) dispatch_block_cancel(self.timeoutBlock);
    [self.task cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
    // The session retains its delegate (this object). Invalidate it on every
    // close path, otherwise each failed reconnect leaks a session.
    [self.session invalidateAndCancel];
    self.session = nil;
    id<VGTransportDelegate> d = self.delegate;
    if (d) [d transport:self didClose:reason ?: @"closed"];
}

#pragma mark NSURLSessionWebSocketDelegate

- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)webSocketTask
    didOpenWithProtocol:(NSString *)protocol {
    if (self.closed) return;
    self.opened = YES;
    if (self.timeoutBlock) dispatch_block_cancel(self.timeoutBlock);
    id<VGTransportDelegate> d = self.delegate;
    if (d) [d transportDidOpen:self];
}

- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)webSocketTask
    didCloseWithCode:(NSURLSessionWebSocketCloseCode)closeCode reason:(NSData *)reason {
    NSString *r = reason.length ? [[NSString alloc] initWithData:reason encoding:NSUTF8StringEncoding] : nil;
    [self reportClose:r.length ? r : [NSString stringWithFormat:@"websocket closed (%ld)", (long)closeCode]];
}

#pragma mark TLS

- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
 completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler {
    if (![challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust] ||
        challenge.protectionSpace.serverTrust == NULL) {
        completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
        return;
    }
    SecTrustRef trust = challenge.protectionSpace.serverTrust;
    // A pin is more specific than "accept anything": honour it first so a
    // configured pin is never silently bypassed by the insecure switch.
    if (self.pin.length) {
        NSString *want = [self normalizedPin:self.pin];
        NSArray *chain = CFBridgingRelease(SecTrustCopyCertificateChain(trust));
        if (chain.count > 0) {
            SecCertificateRef cert = (__bridge SecCertificateRef)chain[0];
            NSData *der = CFBridgingRelease(SecCertificateCopyData(cert));
            NSString *got = [VGCrypto hex:[VGCrypto sha256:der]];
            if ([got caseInsensitiveCompare:want] == NSOrderedSame) {
                completionHandler(NSURLSessionAuthChallengeUseCredential,
                                  [NSURLCredential credentialForTrust:trust]);
                return;
            }
        }
        completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
        return;
    }
    if (self.insecure) {
        completionHandler(NSURLSessionAuthChallengeUseCredential,
                          [NSURLCredential credentialForTrust:trust]);
        return;
    }
    completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}

- (NSString *)normalizedPin:(NSString *)pin {
    NSString *p = pin.lowercaseString;
    if ([p hasPrefix:@"sha256/"]) p = [p substringFromIndex:7];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < p.length; i++) {
        unichar c = [p characterAtIndex:i];
        if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) [out appendFormat:@"%C", c];
    }
    return out;
}

@end

#pragma mark - Raw TCP (BSD sockets)

@interface VGTCPTransport ()
@property (nonatomic, copy) NSString *host;
@property (nonatomic, assign) NSInteger port;
@property (nonatomic, assign) int fd;
@property (nonatomic, strong) NSMutableData *buffer;
@property (nonatomic, strong) NSLock *sendLock;
@property (nonatomic, strong) NSLock *fdLock;
@property (nonatomic, assign) BOOL opened;
@property (nonatomic, assign) BOOL closed;
@property (nonatomic, assign) BOOL reported;
@end

@implementation VGTCPTransport

@synthesize delegate = _delegate;
@synthesize isTLS = _isTLS;

- (instancetype)initWithHost:(NSString *)host port:(NSInteger)port {
    self = [super init];
    if (self) {
        _host = [host copy];
        _port = port;
        _isTLS = NO;
        _fd = -1;
        _buffer = [NSMutableData data];
        _sendLock = [NSLock new];
        _fdLock = [NSLock new];
    }
    return self;
}

- (void)start {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [weakSelf connectAndRead];
    });
}

- (void)connectAndRead {
    struct addrinfo hints = {0};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_protocol = IPPROTO_TCP;
    char portstr[16];
    snprintf(portstr, sizeof(portstr), "%ld", (long)self.port);
    struct addrinfo *res = NULL;
    int gai = getaddrinfo(self.host.UTF8String, portstr, &hints, &res);
    if (gai != 0 || res == NULL) {
        [self reportClose:[NSString stringWithFormat:@"resolve failed: %s", gai_strerror(gai)]];
        return;
    }
    int fd = -1;
    for (struct addrinfo *ai = res; ai != NULL; ai = ai->ai_next) {
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd < 0) continue;
        int flags = fcntl(fd, F_GETFL, 0);
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);
        int rc = connect(fd, ai->ai_addr, ai->ai_addrlen);
        if (rc == 0) break;
        if (errno == EINPROGRESS) {
            fd_set wfds;
            FD_ZERO(&wfds);
            FD_SET(fd, &wfds);
            struct timeval tv = {3, 0};
            rc = select(fd + 1, NULL, &wfds, NULL, &tv);
            if (rc > 0) {
                int err = 0;
                socklen_t len = sizeof(err);
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len);
                if (err == 0) break;
            }
        }
        close(fd);
        fd = -1;
    }
    freeaddrinfo(res);
    if (fd < 0) {
        [self reportClose:@"connect failed"];
        return;
    }
    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags & ~O_NONBLOCK);
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    // Interactive traffic (input acks, render frames) is many small writes:
    // Nagle would add up to 40 ms per round trip. Keep-alive lets the kernel
    // notice a dead peer even if the app is suspended mid-heartbeat.
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, sizeof(one));
    int keepIdle = 30, keepInterval = 5, keepCount = 3;
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPALIVE, &keepIdle, sizeof(keepIdle));
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &keepInterval, sizeof(keepInterval));
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &keepCount, sizeof(keepCount));
    // Bigger receive window for file pulls on high-latency links.
    int rcvbuf = 1 << 20;
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, sizeof(rcvbuf));
    // Symmetric send buffer: a 256 KiB file chunk plus the next few frames fit
    // without blocking the read loop that also carries screen acks.
    int sndbuf = 1 << 20;
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sndbuf, sizeof(sndbuf));
    // A peer that stops reading must not pin a sender (and the link lock)
    // forever: bound each blocking send and let the failed write trigger the
    // normal reconnect path.
    struct timeval sendTimeout = {15, 0};
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, sizeof(sendTimeout));
    // fd handoff is serialized with close(): a close that lands while connect
    // is still in flight must not leave the new socket open forever.
    [self.fdLock lock];
    if (self.closed) {
        [self.fdLock unlock];
        close(fd);
        return;
    }
    self.fd = fd;
    self.opened = YES;
    [self.fdLock unlock];
    if (self.closed) return;  // closed between the handoff and the callback
    if (self.delegate) [self.delegate transportDidOpen:self];

    uint8_t buf[65536];
    while (!self.closed) {
        @autoreleasepool {
            ssize_t n = recv(fd, buf, sizeof(buf), 0);
            if (n <= 0) break;
            [self.buffer appendBytes:buf length:(NSUInteger)n];
            [self drainBuffer];
        }
    }
    if (!self.closed) [self reportClose:@"peer closed"];
}

- (void)drainBuffer {
    const uint8_t *bytes = self.buffer.bytes;
    NSUInteger available = self.buffer.length;
    NSUInteger offset = 0;
    while (available - offset >= 4) {
        uint32_t len = 0;
        memcpy(&len, bytes + offset, 4);
        len = ntohl(len);
        if (len < 1 || len > 16 * 1024 * 1024) {
            [self reportClose:@"bad TCP frame length"];
            return;
        }
        if (available - offset < 4 + len) break;
        uint8_t type = bytes[offset + 4];
        NSData *payload = [NSData dataWithBytes:bytes + offset + 5 length:len - 1];
        offset += 4 + len;
        if (self.delegate) [self.delegate transport:self didReceiveType:type payload:payload];
    }
    if (offset > 0) [self.buffer replaceBytesInRange:NSMakeRange(0, offset) withBytes:NULL length:0];
}

- (void)sendType:(uint8_t)type payload:(NSData *)payload {
    if (!self.opened || self.closed) return;
    uint32_t len = (uint32_t)(1 + payload.length);
    NSMutableData *data = [NSMutableData dataWithCapacity:4 + len];
    uint32_t be = htonl(len);
    [data appendBytes:&be length:4];
    [data appendBytes:&type length:1];
    [data appendData:payload ?: [NSData data]];
    [self.sendLock lock];
    const uint8_t *p = data.bytes;
    NSUInteger left = data.length;
    while (left > 0 && !self.closed) {
        ssize_t n = send(self.fd, p, left, 0);
        if (n <= 0) {
            [self.sendLock unlock];
            [self reportClose:@"tcp send failed"];
            return;
        }
        p += n;
        left -= (NSUInteger)n;
    }
    [self.sendLock unlock];
}

- (void)close {
    if (self.closed) return;
    // Set the flag before taking the fd so a connect finishing concurrently
    // sees it and closes its own socket.
    self.closed = YES;
    [self.fdLock lock];
    int fd = self.fd;
    self.fd = -1;
    [self.fdLock unlock];
    if (fd >= 0) {
        shutdown(fd, SHUT_RDWR);
        close(fd);
    }
    [self reportClose:@"closed"];
}

- (void)reportClose:(NSString *)reason {
    if (self.reported) return;
    self.reported = YES;
    self.closed = YES;
    [self.fdLock lock];
    int fd = self.fd;
    self.fd = -1;
    [self.fdLock unlock];
    if (fd >= 0) {
        shutdown(fd, SHUT_RDWR);
        close(fd);
    }
    if (self.delegate) [self.delegate transport:self didClose:reason ?: @"closed"];
}

@end
