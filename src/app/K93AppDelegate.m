#import "K93AppDelegate.h"
#import "K93RootShellViewController.h"
#import "K93LibraryManager.h"
#import "K93ModuleRegistry.h"
#import "K93MemoryCoordinator.h"
#import "K93AudioPlayerViewController.h"
#import "K93WiFiServer.h"
#import "K93Theme.h"
#import "K93FontManager.h"

@interface K93AppDelegate ()
@property (nonatomic, strong) UINavigationController *navController;
@property (nonatomic, strong) K93RootShellViewController *rootShellVC;
@end

@implementation K93AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)launchOptions;

    /* Register bundled static OFL fonts via read-only mmap before UI creation. */
    [K93FontManager registerBundledFonts];

    /* Initialize module registry, library directories, and 3-tier memory coordinator. */
    [K93ModuleRegistry sharedRegistry];
    [[K93LibraryManager sharedManager] ensureDirectoriesExist];
    [[K93MemoryCoordinator sharedCoordinator] startObserving];

    /* Lazy custom fonts: register ZERO custom fonts at launch unless active default. */
    NSString *savedDefaultFont = [[NSUserDefaults standardUserDefaults] stringForKey:K93DefaultFontFamilyKey];
    [K93FontManager registerActiveCustomFontIfNeeded:savedDefaultFont];

    /* Prepare playback audio session category if audiobook module is enabled */
    if ([[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdAudiobook]) {
        [K93AudioPlayerViewController configurePlaybackAudioSession];
        [application beginReceivingRemoteControlEvents];
    }

    K93Theme *theme = [K93Theme currentGlobalTheme];
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.backgroundColor = theme.libraryBackgroundColor;
    self.window.tintColor = theme.accentColor;

    self.rootShellVC = [[K93RootShellViewController alloc] init];
    self.navController = [[UINavigationController alloc] initWithRootViewController:self.rootShellVC];
    self.navController.navigationBarHidden = YES;
    self.window.rootViewController = self.navController;
    [self.window makeKeyAndVisible];
    return YES;
}

- (BOOL)application:(UIApplication *)application
            openURL:(NSURL *)url
  sourceApplication:(NSString *)sourceApplication
         annotation:(id)annotation {
    (void)application;
    (void)sourceApplication;
    (void)annotation;

    if (!url || !url.isFileURL) {
        return NO;
    }

    NSString *srcPath = url.path;
    K93BookFormat fmt = K93BookFormatFromPath(srcPath);
    if (fmt == K93BookFormatUnknown) {
        return NO;
    }
    if (![[K93ModuleRegistry sharedRegistry] isBookFormatEnabled:fmt]) {
        return NO;
    }

    BOOL isInbox = ([srcPath rangeOfString:@"/Inbox/"].location != NSNotFound);
    NSError *err = nil;
    K93Book *imported = [[K93LibraryManager sharedManager] importFileAtPath:srcPath
                                                                   moveFile:isInbox
                                                                      error:&err];
    if (imported) {
        [self.navController popToRootViewControllerAnimated:NO];
        [self.rootShellVC handleExternalBookImport];
        return YES;
    }
    return NO;
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (void)remoteControlReceivedWithEvent:(UIEvent *)event {
    if (event.type == UIEventTypeRemoteControl) {
        [[K93AudioPlayerViewController activePlayer] handleRemoteControlEvent:event];
    }
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    (void)application;
    [[K93AudioPlayerViewController activePlayer] persistCurrentProgress];
    K93MemoryCoordinator *mc = [K93MemoryCoordinator sharedCoordinator];
    if (!mc.isObserving) {
        [mc notifyDidEnterBackground];
    }
}

- (void)applicationWillTerminate:(UIApplication *)application {
    (void)application;
    [[K93AudioPlayerViewController activePlayer] persistCurrentProgress];
}

- (void)applicationDidReceiveMemoryWarning:(UIApplication *)application {
    (void)application;
    K93MemoryCoordinator *mc = [K93MemoryCoordinator sharedCoordinator];
    if (!mc.isObserving) {
        [mc handleDidReceiveMemoryWarning];
    }
}

@end
