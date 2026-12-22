#import "TSAppDelegate.h"
#import "TSRootViewController.h"
#import <TSUtil.h>
#import <NetworkExtension/NetworkExtension.h>
#import "TSAPIServer.h"
#import "TSAutoLaunch.h"

extern NSUserDefaults* trollStoreUserDefaults(void);

@implementation TSAppDelegate

- (void)registerHotspotWakeIfEnabled
{
	static BOOL s_hotspotRegistered = NO;
	NSUserDefaults *tsDefaults = trollStoreUserDefaults();
	if (![tsDefaults boolForKey:@"autoLaunchEnabled"] || s_hotspotRegistered)
	{
		return;
	}
	s_hotspotRegistered = YES;

	NSDictionary *options = @{ kNEHotspotHelperOptionDisplayName : @"TrollStore" };
	[NEHotspotHelper registerWithOptions:options queue:dispatch_get_global_queue(QOS_CLASS_UTILITY, 0) handler:^(NEHotspotHelperCommand * _Nonnull cmd) {
		// Deliver response immediately so nehelper never holds a background assertion on TrollStore.
		NEHotspotHelperResponse *response = [cmd createResponse:kNEHotspotHelperResultUnsupportedNetwork];
		[response deliver];

		if (cmd.commandType == kNEHotspotHelperCommandTypeNone) return;
		if (ts_isAutoLaunchDoneThisBoot()) return;

		NSDictionary *cfg = ts_loadAutoLaunchConfig();
		if (![cfg[@"autoLaunchEnabled"] boolValue]) return;

		dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
			ts_performAutoLaunchIfNeeded(@"HotspotHelper");
		});
	}];
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
	// Auto migrate installAlertConfiguration to Never (2)
	NSUserDefaults* tsDefaults = trollStoreUserDefaults();
	if(![tsDefaults boolForKey:@"hasConfiguredInstallAlert_v2"])
	{
		[tsDefaults setObject:@2 forKey:@"installAlertConfiguration"];
		[tsDefaults setBool:YES forKey:@"hasConfiguredInstallAlert_v2"];
	}

	// Auto enable URL Scheme if disabled
	if(![NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleURLTypes"])
	{
		dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
		{
			spawnRoot(rootHelperPath(), @[@"url-scheme", @"enable"], nil, nil);
			spawnRoot(rootHelperPath(), @[@"refresh-all"], nil, nil);
		});
	}

	// Default Remote API Server to ON (only active in foreground unless background persistence is enabled)
	if([tsDefaults objectForKey:@"enableAPIServer"] == nil)
	{
		[tsDefaults setObject:@YES forKey:@"enableAPIServer"];
	}

	BOOL isBackgroundLaunch = (application.applicationState == UIApplicationStateBackground);
	BOOL keepAPIBackground = [tsDefaults boolForKey:@"keepAPIServerInBackground"];
	if([[tsDefaults objectForKey:@"enableAPIServer"] boolValue] && (!isBackgroundLaunch || keepAPIBackground))
	{
		[[TSAPIServer sharedInstance] start];
	}

	// Mirror Auto Launch settings to shared plist readable by PacketTunnel extension
	BOOL autoLaunchEnabled = [tsDefaults boolForKey:@"autoLaunchEnabled"];
	ts_saveAutoLaunchConfig(autoLaunchEnabled, [tsDefaults stringForKey:@"autoLaunchBundleId"]);

	// Only register NEHotspotHelper when Auto Launch is enabled
	if (autoLaunchEnabled)
	{
		[self registerHotspotWakeIfEnabled];

		// If woken in background on boot (e.g. via HotspotHelper), perform Auto Launch without starting API keepalive
		if (isBackgroundLaunch && !ts_isAutoLaunchDoneThisBoot())
		{
			dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), q, ^{
				if (!ts_performAutoLaunchIfNeeded(@"TrollStore-BG"))
				{
					dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), q, ^{
						ts_performAutoLaunchIfNeeded(@"TrollStore-BG-Retry");
					});
				}
			});
		}
	}

	return YES;
}

- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {
    // Called when a new scene session is being created.
    // Use this method to select a configuration to create the new scene with.
    return [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:connectingSceneSession.role];
}


- (void)application:(UIApplication *)application didDiscardSceneSessions:(NSSet<UISceneSession *> *)sceneSessions {
    // Called when the user discards a scene session.
    // If any sessions were discarded while the application was not running, this will be called shortly after application:didFinishLaunchingWithOptions.
    // Use this method to release any resources that were specific to the discarded scenes, as they will not return.
}

@end
