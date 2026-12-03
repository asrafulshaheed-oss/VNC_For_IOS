#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/**
 * Keeps the agent reachable across suspension and reboot using the only
 * mechanisms iOS allows a normal app:
 *
 *  - BGTaskScheduler (fetch + processing): opportunistic relaunch/wake, the
 *    same "fetch"/"processing" background modes WhatsApp/Messenger declare.
 *  - Significant-location-change monitoring: a real relaunch point after a
 *    reboot or a long suspension, used by parental-control apps. Requires
 *    "Always" location permission.
 *  - Remote-notification registration: stores the APNs token so a controller
 *    with push infrastructure can wake the agent (the WhatsApp mechanism).
 *    Without an APNs key/server this is inert but harmless.
 *
 * iOS never auto-launches a third-party app at boot; these are the closest
 * legitimate substitutes and each is documented in test_progress/.
 */
@interface VGBackground : NSObject

+ (instancetype)shared;

/** Register task handlers + location/push. Call from didFinishLaunching. */
- (void)start;

/** Re-submit the BGTaskScheduler requests. Call on every background transition. */
- (void)schedule;

/** Re-arm location/push after setup completes (the Always prompt is gated on
 *  a saved password so it does not appear before the user finishes setup). */
- (void)refresh;

- (void)setPushToken:(NSData *)token;
- (nullable NSString *)pushToken;

/** One-line diagnostic for the setup screen / info command. */
- (NSString *)status;

/** Why BGTaskScheduler submission failed, or nil when it succeeded. */
@property (nonatomic, readonly, copy, nullable) NSString *submitError;

@end

NS_ASSUME_NONNULL_END