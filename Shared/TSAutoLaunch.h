#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <unistd.h>
#import <sys/stat.h>
#import "TSJBCheck.h"

#define TS_AUTOLAUNCH_CONFIG_PATH  @"/var/mobile/Library/Preferences/com.opa334.TrollStore.autolaunch.plist"
#define TS_PREFS_PLIST_PATH        @"/var/mobile/Library/Preferences/com.opa334.TrollStore.plist"
#define TS_AUTOLAUNCH_DONE_PATH    @"/tmp/ts_autolaunch_done"
#define TS_AUTOLAUNCH_LOG_PATH     @"/tmp/ts_autolaunch.log"

static inline NSDictionary *ts_loadAutoLaunchConfig(void)
{
    NSDictionary *cfg = [NSDictionary dictionaryWithContentsOfFile:TS_AUTOLAUNCH_CONFIG_PATH];
    if (cfg) return cfg;
    return [NSDictionary dictionaryWithContentsOfFile:TS_PREFS_PLIST_PATH];
}

static inline void ts_saveAutoLaunchConfig(BOOL enabled, NSString *bundleId)
{
    NSMutableDictionary *cfg = [NSMutableDictionary dictionary];
    cfg[@"autoLaunchEnabled"] = @(enabled);
    cfg[@"autoLaunchBundleId"] = (bundleId && bundleId.length > 0) ? bundleId : @"com.opa334.Dopamine";
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:cfg format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
    if (data) {
        [data writeToFile:TS_AUTOLAUNCH_CONFIG_PATH options:(NSDataWritingAtomic | NSDataWritingFileProtectionNone) error:nil];
        chmod(TS_AUTOLAUNCH_CONFIG_PATH.UTF8String, 0644);
    }
}

static inline void ts_autoLaunchLog(NSString *format, ...)
{
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    NSLog(@"[TSAutoLaunch] %@", msg);

    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], msg];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:TS_AUTOLAUNCH_LOG_PATH];
    if (!fh) {
        [line writeToFile:TS_AUTOLAUNCH_LOG_PATH atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } else {
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    }
}

static inline BOOL ts_isAppInstalled(NSString *bundleId)
{
    if (!bundleId.length) return NO;
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    if (!proxyClass) return NO;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    id proxy = [proxyClass performSelector:NSSelectorFromString(@"applicationProxyForIdentifier:") withObject:bundleId];
    if (!proxy) return NO;
    SEL isInstalledSel = NSSelectorFromString(@"isInstalled");
    if ([proxy respondsToSelector:isInstalledSel]) {
        BOOL (*msgSendBool)(id, SEL) = (BOOL (*)(id, SEL))objc_msgSend;
        return msgSendBool(proxy, isInstalledSel);
    }
#pragma clang diagnostic pop
    return NO;
}

// Hybrid resolver: automatically finds Dopamine RootHide OR Dopamine Rootless (or any Dopamine variant)
static inline NSString *ts_resolveDopamineBundleId(void)
{
    NSArray<NSString *> *candidates = @[
        @"com.opa334.Dopamine-roothide",
        @"com.opa334.Dopamine",
        @"com.opa334.Dopamine.roothide"
    ];

    for (NSString *candidate in candidates) {
        if (ts_isAppInstalled(candidate)) {
            return candidate;
        }
    }

    // Dynamic fallback: scan all installed apps for any Dopamine fork/bundle ID
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    if (wsClass) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        id ws = [wsClass performSelector:NSSelectorFromString(@"defaultWorkspace")];
        NSArray *allApps = [ws performSelector:NSSelectorFromString(@"allInstalledApplications")];
        for (id app in allApps) {
            NSString *bid = [app performSelector:NSSelectorFromString(@"applicationIdentifier")];
            if (bid && [bid.lowercaseString containsString:@"dopamine"]) {
                return bid;
            }
        }
#pragma clang diagnostic pop
    }

    return nil;
}

static inline int ts_launchAppByBundleId(NSString *bundleId, BOOL suspended)
{
    if (!bundleId || bundleId.length == 0) return -1;

    void *handle = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    if (!handle) {
        ts_autoLaunchLog(@"Failed to dlopen SpringBoardServices");
        return -2;
    }

    typedef int (*SBSLaunchFn)(CFStringRef, CFURLRef, CFDictionaryRef, CFDictionaryRef, BOOL);
    SBSLaunchFn launchFn = (SBSLaunchFn)dlsym(handle, "SBSLaunchApplicationWithIdentifierAndURLAndLaunchOptions");
    if (!launchFn) {
        ts_autoLaunchLog(@"Failed to resolve SBSLaunchApplicationWithIdentifierAndURLAndLaunchOptions");
        dlclose(handle);
        return -3;
    }

    NSDictionary *launchOptions = nil;
    if (!suspended) {
        // Resolve the REAL constant value for SBSApplicationLaunchOptionUnlockDeviceKey ("__UnlockDevice")
        CFStringRef *unlockKeyPtr = (CFStringRef *)dlsym(handle, "SBSApplicationLaunchOptionUnlockDeviceKey");
        NSString *unlockKey = (unlockKeyPtr && *unlockKeyPtr) ? (__bridge NSString *)(*unlockKeyPtr) : @"__UnlockDevice";
        launchOptions = @{ unlockKey : @YES };
    }

    ts_autoLaunchLog(@"Launching %@ (suspended=%d)", bundleId, suspended);
    int ret = launchFn((__bridge CFStringRef)bundleId, NULL, NULL, (__bridge CFDictionaryRef)launchOptions, suspended);
    ts_autoLaunchLog(@"SBSLaunch returned %d for %@", ret, bundleId);
    dlclose(handle);
    return ret;
}

static inline void ts_performAutoLaunchIfNeeded(NSString *triggerSource)
{
    NSDictionary *prefs = ts_loadAutoLaunchConfig();
    if (![prefs[@"autoLaunchEnabled"] boolValue]) {
        ts_autoLaunchLog(@"[%@] Auto Launch is OFF (prefs=%@)", triggerSource, prefs ? @"loaded" : @"nil");
        return;
    }

    // 1. Check if device is ALREADY in an active jailbroken state (RootHide / Rootless / Other)
    NSString *jbType = ts_detectActiveJailbreakType();
    if (jbType) {
        ts_autoLaunchLog(@"[%@] Already jailbroken (%@), skipping Auto Launch", triggerSource, jbType);
        return;
    }

    // 2. Only launch once per boot (/tmp is automatically wiped on reboot)
    if (access(TS_AUTOLAUNCH_DONE_PATH.UTF8String, F_OK) == 0) {
        ts_autoLaunchLog(@"[%@] Already auto-launched in this boot session, skipping", triggerSource);
        return;
    }

    // 3. Launch only the selected target. Never wake TrollStore as a side effect:
    // doing so starts its optional persistent Remote API keepalive (audio/BKS) and
    // leaves the host app running in the background. PacketTunnel can launch the
    // target directly and does not need the TrollStore process.

    // 4. Resolve target app(s) — hybrid RootHide + Rootless Dopamine support
    NSString *targetId = prefs[@"autoLaunchBundleId"];
    if (!targetId || targetId.length == 0) {
        targetId = @"com.opa334.Dopamine";
    }

    BOOL anySuccess = NO;
    NSArray *targets = [targetId componentsSeparatedByString:@","];
    for (NSString *target in targets) {
        NSString *cleanId = [target stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (cleanId.length == 0) continue;

        if ([cleanId isEqualToString:@"com.opa334.TrollStore"]) {
            int ret = ts_launchAppByBundleId(@"com.opa334.TrollStore", YES);
            if (ret == 0) anySuccess = YES;
            continue;
        }

        if ([cleanId isEqualToString:@"com.opa334.Dopamine"] || [cleanId isEqualToString:@"com.opa334.Dopamine-roothide"]) {
            NSString *resolved = ts_resolveDopamineBundleId();
            if (resolved) {
                ts_autoLaunchLog(@"[%@] Resolved installed Dopamine bundle: %@", triggerSource, resolved);
                int ret = ts_launchAppByBundleId(resolved, NO);
                if (ret == 0) anySuccess = YES;
            } else {
                // Fallback: try both if LSApplicationProxy failed
                int r1 = ts_launchAppByBundleId(@"com.opa334.Dopamine-roothide", NO);
                int r2 = (r1 != 0) ? ts_launchAppByBundleId(@"com.opa334.Dopamine", NO) : -1;
                if (r1 == 0 || r2 == 0) anySuccess = YES;
            }
        } else {
            int ret = ts_launchAppByBundleId(cleanId, NO);
            if (ret == 0) anySuccess = YES;
        }
    }

    if (anySuccess) {
        NSString *marker = [NSString stringWithFormat:@"%@ at %@\n", triggerSource, [NSDate date]];
        [marker writeToFile:TS_AUTOLAUNCH_DONE_PATH atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}
