#import <Foundation/Foundation.h>
#import <NetworkExtension/NetworkExtension.h>
#import <objc/message.h>
#import <notify.h>
#import "TSAutoLaunch.h"

FOUNDATION_EXTERN int NSExtensionMain(int argc, const char *argv[]);

@interface PacketTunnelProvider : NEPacketTunnelProvider {
    int _lockNotifyToken;
    int _keybagNotifyToken;
    BOOL _finishedThisSession;
}
@end

@implementation PacketTunnelProvider

- (instancetype)init
{
    self = [super init];
    if (self) {
        _lockNotifyToken = NOTIFY_TOKEN_INVALID;
        _keybagNotifyToken = NOTIFY_TOKEN_INVALID;
        _finishedThisSession = NO;
    }
    return self;
}

- (void)dealloc
{
    [self cancelUnlockObservers];
}

- (void)cancelUnlockObservers
{
    @synchronized (self) {
        if (_lockNotifyToken != NOTIFY_TOKEN_INVALID) {
            notify_cancel(_lockNotifyToken);
            _lockNotifyToken = NOTIFY_TOKEN_INVALID;
        }
        if (_keybagNotifyToken != NOTIFY_TOKEN_INVALID) {
            notify_cancel(_keybagNotifyToken);
            _keybagNotifyToken = NOTIFY_TOKEN_INVALID;
        }
    }
}

- (BOOL)attemptAutoLaunchWithSource:(NSString *)source
{
    @synchronized (self) {
        if (_finishedThisSession) return YES;
    }

    BOOL finished = ts_performAutoLaunchIfNeeded(source);
    if (finished) {
        @synchronized (self) {
            _finishedThisSession = YES;
        }
        [self cancelUnlockObservers];
    }
    return finished;
}

- (void)registerUnlockObserversIfNeeded
{
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    __weak typeof(self) weakSelf = self;

    @synchronized (self) {
        if (_finishedThisSession) return;

        if (_lockNotifyToken == NOTIFY_TOKEN_INVALID) {
            notify_register_dispatch("com.apple.springboard.lockstate", &_lockNotifyToken, q, ^(int token) {
                uint64_t state = 1;
                notify_get_state(token, &state);
                if (state == 0) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), q, ^{
                        [weakSelf attemptAutoLaunchWithSource:@"PacketTunnel-Unlock"];
                    });
                }
            });
        }

        if (_keybagNotifyToken == NOTIFY_TOKEN_INVALID) {
            notify_register_dispatch("com.apple.mobile.keybagd.lock_status", &_keybagNotifyToken, q, ^(int token) {
                uint64_t state = 1;
                notify_get_state(token, &state);
                if (state == 0) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), q, ^{
                        [weakSelf attemptAutoLaunchWithSource:@"PacketTunnel-KeybagUnlock"];
                    });
                }
            });
        }
    }
}

- (void)startTunnelWithOptions:(NSDictionary<NSString *, NSObject *> *)options
             completionHandler:(void (^)(NSError *error))completionHandler
{
    ts_autoLaunchLog(@"[PacketTunnel] startTunnelWithOptions called");

    NEPacketTunnelNetworkSettings *settings =
        [[NEPacketTunnelNetworkSettings alloc] initWithTunnelRemoteAddress:@"192.0.2.1"];
    NEIPv4Settings *ipv4 = [[NEIPv4Settings alloc] initWithAddresses:@[ @"192.0.2.2" ]
                                                          subnetMasks:@[ @"255.255.255.255" ]];
    ipv4.includedRoutes = @[]; // No routes -> does not route or intercept traffic
    settings.IPv4Settings = ipv4;

    __weak typeof(self) weakSelf = self;
    [self setTunnelNetworkSettings:settings completionHandler:^(NSError *error) {
        completionHandler(error);
        if (!error) {
            if (ts_isAutoLaunchDoneThisBoot()) {
                ts_autoLaunchLog(@"[PacketTunnel] Already completed for this boot session");
                return;
            }

            int delaySeconds = 3;
            NSDictionary *prefs = ts_loadAutoLaunchConfig();
            if (prefs[@"autoLaunchDelay"]) {
                delaySeconds = [prefs[@"autoLaunchDelay"] intValue];
                if (delaySeconds < 2) delaySeconds = 2;
            }

            dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);

            // Attempt 1 (default 3s after tunnel up)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySeconds * NSEC_PER_SEC)), q, ^{
                if ([weakSelf attemptAutoLaunchWithSource:@"PacketTunnel"]) return;

                // Register one-shot unlock observers in case the device is still locked (BFU / Lock Screen)
                [weakSelf registerUnlockObserversIfNeeded];

                // Short bounded retries in case SpringBoard was still booting
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), q, ^{
                    if ([weakSelf attemptAutoLaunchWithSource:@"PacketTunnel-Retry1"]) return;

                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), q, ^{
                        [weakSelf attemptAutoLaunchWithSource:@"PacketTunnel-Retry2"];
                    });
                });
            });
        } else {
            ts_autoLaunchLog(@"[PacketTunnel] setTunnelNetworkSettings error: %@", error);
        }
    }];
}

- (void)stopTunnelWithReason:(NEProviderStopReason)reason
           completionHandler:(void (^)(void))completionHandler
{
    ts_autoLaunchLog(@"[PacketTunnel] stopTunnelWithReason: %ld", (long)reason);
    [self cancelUnlockObservers];
    completionHandler();
}

@end

int main(int argc, char *argv[])
{
    @autoreleasepool {
        return NSExtensionMain(argc, (const char **)argv);
    }
}
