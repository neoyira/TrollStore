#import <Foundation/Foundation.h>
#import <NetworkExtension/NetworkExtension.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>
#import <unistd.h>
#import <stdlib.h>
#import <string.h>

FOUNDATION_EXTERN int NSExtensionMain(int argc, const char *argv[]);

@interface PacketTunnelProvider : NEPacketTunnelProvider
@end

static BOOL ts_isCurrentlyJailbroken(void)
{
    // 1. Check loaded dynamic libraries in current process (runtime-only, cleared on reboot)
    const char *jbDylibs[] = {
        "systemhook",
        "ellekit",
        "libhooker",
        "MobileSubstrate",
        "Substrate",
        "Substitute",
        "TweakInject",
        ".jbroot-"
    };
    uint32_t imageCount = _dyld_image_count();
    for (uint32_t i = 0; i < imageCount; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        for (size_t j = 0; j < sizeof(jbDylibs) / sizeof(jbDylibs[0]); j++) {
            if (strstr(name, jbDylibs[j]) != NULL) {
                NSLog(@"[TSAutoLaunch] Active jailbreak detected via loaded dylib: %s", name);
                return YES;
            }
        }
    }

    // 2. Check DYLD_INSERT_LIBRARIES environment variable
    const char *dyldInsert = getenv("DYLD_INSERT_LIBRARIES");
    if (dyldInsert && dyldInsert[0] != '\0') {
        NSLog(@"[TSAutoLaunch] Active jailbreak detected via DYLD_INSERT_LIBRARIES: %s", dyldInsert);
        return YES;
    }

    // 3. Check kern.bootargs (palera1n / checkra1n)
    char bootargs[512] = {0};
    size_t bootargsLen = sizeof(bootargs) - 1;
    if (sysctlbyname("kern.bootargs", bootargs, &bootargsLen, NULL, 0) == 0 && bootargs[0] != '\0') {
        if (strstr(bootargs, "rootdev=") != NULL ||
            strstr(bootargs, "amfi=") != NULL ||
            strstr(bootargs, "cs_enforcement_disable") != NULL) {
            NSLog(@"[TSAutoLaunch] Active jailbreak detected via kern.bootargs");
            return YES;
        }
    }

    // 4. Check runtime-only PID/marker files in /tmp and /var/run (wiped on reboot)
    const char *runtimeMarkers[] = {
        "/tmp/jailbreakd.pid",
        "/var/run/jailbreakd.pid",
        "/var/run/substitute.pid",
        "/tmp/.jailbroken"
    };
    for (size_t i = 0; i < sizeof(runtimeMarkers) / sizeof(runtimeMarkers[0]); i++) {
        if (access(runtimeMarkers[i], F_OK) == 0) {
            NSLog(@"[TSAutoLaunch] Active jailbreak detected via runtime marker: %s", runtimeMarkers[i]);
            return YES;
        }
    }

    // 5. Check active jailbreak-only daemons in process list
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t procSize = 0;
    if (sysctl(mib, 4, NULL, &procSize, NULL, 0) == 0 && procSize > 0) {
        struct kinfo_proc *procs = (struct kinfo_proc *)malloc(procSize);
        if (procs) {
            if (sysctl(mib, 4, procs, &procSize, NULL, 0) == 0) {
                size_t count = procSize / sizeof(struct kinfo_proc);
                const char *jbDaemons[] = {
                    "jailbreakd",
                    "amfidebilitate",
                    "substituded",
                    "jbd",
                    "roothided",
                    "ellekitd"
                };
                for (size_t i = 0; i < count; i++) {
                    const char *comm = procs[i].kp_proc.p_comm;
                    for (size_t j = 0; j < sizeof(jbDaemons) / sizeof(jbDaemons[0]); j++) {
                        if (strcmp(comm, jbDaemons[j]) == 0) {
                            NSLog(@"[TSAutoLaunch] Active jailbreak detected via running daemon: %s", comm);
                            free(procs);
                            return YES;
                        }
                    }
                }
            }
            free(procs);
        }
    }

    return NO;
}

static void ts_launchApp(NSString *bundleId, BOOL suspended)
{
    if (!bundleId || bundleId.length == 0) return;

    void *handle = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    if (!handle) {
        NSLog(@"[TSAutoLaunch] Failed to dlopen SpringBoardServices");
        return;
    }

    typedef int (*SBSLaunchFn)(CFStringRef, CFURLRef, CFDictionaryRef, CFDictionaryRef, BOOL);
    SBSLaunchFn launchFn = (SBSLaunchFn)dlsym(handle, "SBSLaunchApplicationWithIdentifierAndURLAndLaunchOptions");
    if (!launchFn) {
        NSLog(@"[TSAutoLaunch] Failed to resolve SBSLaunchApplicationWithIdentifierAndURLAndLaunchOptions");
        dlclose(handle);
        return;
    }

    NSDictionary *launchOptions = nil;
    if (!suspended) {
        launchOptions = @{ @"SBSApplicationLaunchOptionUnlockDeviceKey": @YES };
    }

    NSLog(@"[TSAutoLaunch] Launching app: %@ (suspended=%d)", bundleId, suspended);
    int ret = launchFn((__bridge CFStringRef)bundleId, NULL, NULL, (__bridge CFDictionaryRef)launchOptions, suspended);
    NSLog(@"[TSAutoLaunch] SBSLaunch returned: %d for %@", ret, bundleId);
    dlclose(handle);
}

static void ts_autoLaunch(void)
{
    NSString *plistPath = @"/var/mobile/Library/Preferences/com.opa334.TrollStore.plist";
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:plistPath];

    if (![prefs[@"autoLaunchEnabled"] boolValue]) {
        NSLog(@"[TSAutoLaunch] Auto launch is disabled (default OFF)");
        return;
    }

    if (ts_isCurrentlyJailbroken()) {
        NSLog(@"[TSAutoLaunch] Device is already in jailbroken state, skipping Auto Launch");
        return;
    }

    // Always wake TrollStore in background so its Remote API Server is listening
    ts_launchApp(@"com.opa334.TrollStore", YES);

    NSString *targetId = prefs[@"autoLaunchBundleId"];
    if (!targetId || targetId.length == 0) {
        targetId = @"com.opa334.Dopamine";
    }

    NSArray *targets = [targetId componentsSeparatedByString:@","];
    for (NSString *target in targets) {
        NSString *cleanId = [target stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (cleanId.length == 0 || [cleanId isEqualToString:@"com.opa334.TrollStore"]) continue;

        if ([cleanId isEqualToString:@"com.opa334.Dopamine"]) {
            // Attempt standard Dopamine and Dopamine-roothide
            ts_launchApp(@"com.opa334.Dopamine", NO);
            ts_launchApp(@"com.opa334.Dopamine-roothide", NO);
        } else {
            ts_launchApp(cleanId, NO);
        }
    }
}

@implementation PacketTunnelProvider

- (void)startTunnelWithOptions:(NSDictionary<NSString *, NSObject *> *)options
             completionHandler:(void (^)(NSError *error))completionHandler
{
    NSLog(@"[TSAutoLaunch] startTunnelWithOptions called");

    NEPacketTunnelNetworkSettings *settings =
        [[NEPacketTunnelNetworkSettings alloc] initWithTunnelRemoteAddress:@"192.0.2.1"];
    NEIPv4Settings *ipv4 = [[NEIPv4Settings alloc] initWithAddresses:@[ @"192.0.2.2" ]
                                                          subnetMasks:@[ @"255.255.255.255" ]];
    ipv4.includedRoutes = @[]; // No routes -> does not route or intercept traffic
    settings.IPv4Settings = ipv4;

    [self setTunnelNetworkSettings:settings completionHandler:^(NSError *error) {
        completionHandler(error);
        if (!error) {
            int delaySeconds = 2;
            NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/Library/Preferences/com.opa334.TrollStore.plist"];
            if (prefs[@"autoLaunchDelay"]) {
                delaySeconds = [prefs[@"autoLaunchDelay"] intValue];
                if (delaySeconds < 1) delaySeconds = 1;
            }

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delaySeconds * NSEC_PER_SEC),
                           dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                ts_autoLaunch();
            });
        } else {
            NSLog(@"[TSAutoLaunch] setTunnelNetworkSettings error: %@", error);
        }
    }];
}

- (void)stopTunnelWithReason:(NEProviderStopReason)reason
           completionHandler:(void (^)(void))completionHandler
{
    NSLog(@"[TSAutoLaunch] stopTunnelWithReason: %ld", (long)reason);
    completionHandler();
}

@end

int main(int argc, char *argv[])
{
    @autoreleasepool {
        return NSExtensionMain(argc, (const char **)argv);
    }
}
