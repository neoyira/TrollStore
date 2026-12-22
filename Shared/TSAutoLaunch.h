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

static inline BOOL ts_isAutoLaunchDoneThisBoot(void)
{
    return access(TS_AUTOLAUNCH_DONE_PATH.UTF8String, F_OK) == 0;
}

static inline void ts_markAutoLaunchDone(NSString *reason)
{
    NSString *marker = [NSString stringWithFormat:@"%@ at %@\n", reason ?: @"done", [NSDate date]];
    [marker writeToFile:TS_AUTOLAUNCH_DONE_PATH atomically:YES encoding:NSUTF8StringEncoding error:nil];
    chmod(TS_AUTOLAUNCH_DONE_PATH.UTF8String, 0666);
}

static inline void ts_autoLaunchLog(NSString *format, ...)
{
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    NSLog(@"[TSAutoLaunch] %@", msg);

    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], msg];
    struct stat st;
    if (stat(TS_AUTOLAUNCH_LOG_PATH.UTF8String, &st) == 0 && st.st_size > 32768) {
        [line writeToFile:TS_AUTOLAUNCH_LOG_PATH atomically:YES encoding:NSUTF8StringEncoding error:nil];
        chmod(TS_AUTOLAUNCH_LOG_PATH.UTF8String, 0666);
        return;
    }

    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:TS_AUTOLAUNCH_LOG_PATH];
    if (!fh) {
        [line writeToFile:TS_AUTOLAUNCH_LOG_PATH atomically:YES encoding:NSUTF8StringEncoding error:nil];
        chmod(TS_AUTOLAUNCH_LOG_PATH.UTF8String, 0666);
    } else {
        @try {
            [fh seekToEndOfFile];
            [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        } @catch (NSException *e) {}
        [fh closeFile];
    }
}

static inline void ts_ensureCoreServicesLoaded(void)
{
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        if (!NSClassFromString(@"LSApplicationWorkspace")) {
            dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY);
        }
        if (!NSClassFromString(@"LSApplicationWorkspace")) {
            dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices", RTLD_LAZY);
        }
    });
}

static inline BOOL ts_isAppInstalled(NSString *bundleId)
{
    if (!bundleId.length) return NO;
    ts_ensureCoreServicesLoaded();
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
    ts_ensureCoreServicesLoaded();
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    if (wsClass) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        id ws = [wsClass performSelector:NSSelectorFromString(@"defaultWorkspace")];
        SEL allAppsSel = NSSelectorFromString(@"allInstalledApplications");
        if (ws && [ws respondsToSelector:allAppsSel]) {
            NSArray *allApps = [ws performSelector:allAppsSel];
            for (id app in allApps) {
                SEL appIdSel = NSSelectorFromString(@"applicationIdentifier");
                if ([app respondsToSelector:appIdSel]) {
                    NSString *bid = [app performSelector:appIdSel];
                    if (bid && [bid.lowercaseString containsString:@"dopamine"]) {
                        return bid;
                    }
                }
            }
        }
#pragma clang diagnostic pop
    }

    return nil;
}

static inline BOOL ts_openAppViaWorkspace(NSString *bundleId)
{
    if (!bundleId.length) return NO;
    ts_ensureCoreServicesLoaded();
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!wsClass) return NO;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    id ws = [wsClass performSelector:NSSelectorFromString(@"defaultWorkspace")];
    SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if (ws && [ws respondsToSelector:openSel]) {
        BOOL (*msgSendOpen)(id, SEL, NSString *) = (BOOL (*)(id, SEL, NSString *))objc_msgSend;
        return msgSendOpen(ws, openSel, bundleId);
    }
#pragma clang diagnostic pop
    return NO;
}

static inline int ts_launchAppByBundleId(NSString *bundleId, BOOL suspended)
{
    if (!bundleId || bundleId.length == 0) return -1;

    int ret = -2;
    void *handle = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    if (handle) {
        typedef int (*SBSLaunchFn)(CFStringRef, CFURLRef, CFDictionaryRef, CFDictionaryRef, BOOL);
        SBSLaunchFn launchFn = (SBSLaunchFn)dlsym(handle, "SBSLaunchApplicationWithIdentifierAndURLAndLaunchOptions");
        if (launchFn) {
            NSDictionary *launchOptions = nil;
            if (!suspended) {
                CFStringRef *unlockKeyPtr = (CFStringRef *)dlsym(handle, "SBSApplicationLaunchOptionUnlockDeviceKey");
                NSString *unlockKey = (unlockKeyPtr && *unlockKeyPtr) ? (__bridge NSString *)(*unlockKeyPtr) : @"__UnlockDevice";
                launchOptions = @{ unlockKey : @YES };
            }

            ts_autoLaunchLog(@"Launching %@ (suspended=%d, opts=%@)", bundleId, suspended, launchOptions ? @"unlock" : @"nil");
            ret = launchFn((__bridge CFStringRef)bundleId, NULL, NULL, (__bridge CFDictionaryRef)launchOptions, suspended);
            ts_autoLaunchLog(@"SBSLaunch(unlock) returned %d for %@", ret, bundleId);

            // If UnlockDevice option was rejected or failed (other than 7 = not installed), retry with nil options.
            if (ret != 0 && ret != 7 && !suspended && launchOptions != nil) {
                ret = launchFn((__bridge CFStringRef)bundleId, NULL, NULL, NULL, NO);
                ts_autoLaunchLog(@"SBSLaunch(nil) returned %d for %@", ret, bundleId);
            }
        } else {
            ts_autoLaunchLog(@"Failed to resolve SBSLaunchApplicationWithIdentifierAndURLAndLaunchOptions");
            ret = -3;
        }
        dlclose(handle);
    } else {
        ts_autoLaunchLog(@"Failed to dlopen SpringBoardServices");
    }

    // Fallback to LSApplicationWorkspace if SBSLaunch failed for a foreground launch
    if (ret != 0 && ret != 7 && !suspended) {
        BOOL wsOpened = ts_openAppViaWorkspace(bundleId);
        ts_autoLaunchLog(@"LSApplicationWorkspace openApplicationWithBundleID(%@) returned %d", bundleId, wsOpened);
        if (wsOpened) {
            ret = 0;
        }
    }

    return ret;
}

static inline BOOL ts_launchTargetsFromString(NSString *targetId, NSString *triggerSource)
{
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
            NSMutableArray<NSString *> *orderedCandidates = [NSMutableArray array];
            NSString *resolved = ts_resolveDopamineBundleId();
            if (resolved) {
                ts_autoLaunchLog(@"[%@] Resolved installed Dopamine bundle: %@", triggerSource, resolved);
                [orderedCandidates addObject:resolved];
            }
            for (NSString *fallback in @[ @"com.opa334.Dopamine-roothide", @"com.opa334.Dopamine" ]) {
                if (![orderedCandidates containsObject:fallback]) {
                    [orderedCandidates addObject:fallback];
                }
            }

            for (NSString *candidate in orderedCandidates) {
                int ret = ts_launchAppByBundleId(candidate, NO);
                if (ret == 0) {
                    anySuccess = YES;
                    break;
                }
            }
        } else {
            int ret = ts_launchAppByBundleId(cleanId, NO);
            if (ret == 0) anySuccess = YES;
        }
    }

    return anySuccess;
}

// Returns YES when no further retries are needed in this boot session
// (already launched, OFF, already jailbroken, or launched successfully).
// Returns NO when a launch attempt failed temporarily (e.g. device locked / SpringBoard not ready)
// so the caller may retry briefly or on first unlock.
static inline BOOL ts_performAutoLaunchIfNeeded(NSString *triggerSource)
{
    @synchronized (@"com.opa334.TrollStore.AutoLaunchLock") {
        // 0. Fast-path: already completed or skipped for this boot session
        if (ts_isAutoLaunchDoneThisBoot()) {
            return YES;
        }

        NSDictionary *prefs = ts_loadAutoLaunchConfig();
        if (![prefs[@"autoLaunchEnabled"] boolValue]) {
            ts_autoLaunchLog(@"[%@] Auto Launch is OFF (prefs=%@)", triggerSource, prefs ? @"loaded" : @"nil");
            return YES;
        }

        // 1. Check if device is ALREADY in an active jailbroken state (RootHide / Rootless / Other)
        NSString *jbType = ts_detectActiveJailbreakType();
        if (jbType) {
            ts_autoLaunchLog(@"[%@] Already jailbroken (%@), skipping Auto Launch", triggerSource, jbType);
            ts_markAutoLaunchDone([NSString stringWithFormat:@"skipped-jb:%@", jbType]);
            return YES;
        }

        // 2. Launch only the selected target (never wake TrollStore as a side effect)
        BOOL anySuccess = ts_launchTargetsFromString(prefs[@"autoLaunchBundleId"], triggerSource);

        if (anySuccess) {
            ts_autoLaunchLog(@"[%@] Auto Launch succeeded", triggerSource);
            ts_markAutoLaunchDone(triggerSource);
            return YES;
        }

        ts_autoLaunchLog(@"[%@] Auto Launch attempt did not succeed yet (device may be locked or SpringBoard busy)", triggerSource);
        return NO;
    }
}
