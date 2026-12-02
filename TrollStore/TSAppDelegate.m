#import "TSAppDelegate.h"
#import "TSRootViewController.h"
#import <TSUtil.h>
#import <NetworkExtension/NetworkExtension.h>
#import "TSAPIServer.h"
#import "TSAutoLaunch.h"

extern NSUserDefaults* trollStoreUserDefaults(void);

@implementation TSAppDelegate

- (void)registerHotspotWake
{
	NSDictionary *options = @{ kNEHotspotHelperOptionDisplayName : @"TrollStore" };
	[NEHotspotHelper registerWithOptions:options queue:dispatch_get_global_queue(QOS_CLASS_UTILITY, 0) handler:^(NEHotspotHelperCommand * _Nonnull cmd) {
		if (cmd.commandType != kNEHotspotHelperCommandTypeNone) {
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
						   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
				ts_performAutoLaunchIfNeeded(@"HotspotHelper");
			});
		}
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

	// Auto start Remote API Server (always ON by default)
	if([tsDefaults objectForKey:@"enableAPIServer"] == nil)
	{
		[tsDefaults setObject:@YES forKey:@"enableAPIServer"];
	}
	if([[tsDefaults objectForKey:@"enableAPIServer"] boolValue])
	{
		[[TSAPIServer sharedInstance] start];
	}

	// Mirror Auto Launch settings to shared plist readable by PacketTunnel extension
	ts_saveAutoLaunchConfig([tsDefaults boolForKey:@"autoLaunchEnabled"], [tsDefaults stringForKey:@"autoLaunchBundleId"]);

	// Register NEHotspotHelper for Wi-Fi boot wake (works without VPN on Wi-Fi)
	[self registerHotspotWake];

	// If launched in background on boot (e.g. via HotspotHelper or PacketTunnel), run hybrid auto-launch check
	if (application.applicationState == UIApplicationStateBackground)
	{
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
					   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
			ts_performAutoLaunchIfNeeded(@"TrollStore");
		});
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
