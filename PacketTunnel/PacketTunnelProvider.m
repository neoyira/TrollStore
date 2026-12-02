#import <Foundation/Foundation.h>
#import <NetworkExtension/NetworkExtension.h>
#import <objc/message.h>
#import "TSAutoLaunch.h"

FOUNDATION_EXTERN int NSExtensionMain(int argc, const char *argv[]);

@interface PacketTunnelProvider : NEPacketTunnelProvider
@end

@implementation PacketTunnelProvider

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

    [self setTunnelNetworkSettings:settings completionHandler:^(NSError *error) {
        completionHandler(error);
        if (!error) {
            int delaySeconds = 5;
            NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:TS_PREFS_PLIST_PATH];
            if (prefs[@"autoLaunchDelay"]) {
                delaySeconds = [prefs[@"autoLaunchDelay"] intValue];
                if (delaySeconds < 2) delaySeconds = 2;
            }

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delaySeconds * NSEC_PER_SEC),
                           dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                ts_performAutoLaunchIfNeeded(@"PacketTunnel");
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
    completionHandler();
}

@end

int main(int argc, char *argv[])
{
    @autoreleasepool {
        return NSExtensionMain(argc, (const char **)argv);
    }
}
