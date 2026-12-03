#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VGServer : NSObject
@property (nonatomic, copy) NSString *sid;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *type;   // https | http | tcp
@property (nonatomic, copy) NSString *host;
@property (nonatomic, assign) NSInteger port;
@property (nonatomic, copy) NSString *pin;    // SHA-256 cert pin, optional
@property (nonatomic, assign) BOOL insecure;  // accept any certificate
@property (nonatomic, assign) BOOL enabled;

+ (instancetype)serverWithType:(NSString *)type host:(NSString *)host
                          port:(NSInteger)port pin:(NSString *)pin
                      insecure:(BOOL)insecure;
+ (nullable instancetype)parseType:(NSString *)type host:(NSString *)host
                              port:(NSString *)port pin:(NSString *)pin
                          insecure:(BOOL)insecure;
+ (instancetype)fromDictionary:(NSDictionary *)d;
- (NSDictionary *)dictionary;
- (NSString *)display;
- (NSString *)endpoint;
/** Primary endpoint first, then the same fallbacks the Android agent tries. */
- (NSArray<NSDictionary *> *)endpointCandidates;
+ (NSInteger)defaultPortForType:(NSString *)type;
@end

@interface VGConfig : NSObject

+ (instancetype)shared;

@property (nonatomic, copy) NSString *deviceName;
@property (nonatomic, assign) BOOL keepAlive;
@property (nonatomic, assign) BOOL autoStart;
@property (nonatomic, readonly) NSString *instanceId;

- (BOOL)hasPassword;
- (nullable NSData *)authKey;
- (BOOL)setPassword:(NSString *)password error:(NSError **)error;
- (void)clearPassword;

- (NSArray<VGServer *> *)servers;
- (void)saveServers:(NSArray<VGServer *> *)servers;
- (nullable VGServer *)serverWithId:(NSString *)sid;
- (NSString *)addServer:(VGServer *)server;
- (void)updateServer:(VGServer *)server;
- (void)removeServer:(NSString *)sid;

@end

NS_ASSUME_NONNULL_END
