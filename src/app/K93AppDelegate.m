#import "K93AppDelegate.h"
#import "K93RootShellViewController.h"
#import "K93LibraryManager.h"
#import "K93ModuleRegistry.h"
#import "K93MemoryCoordinator.h"
#import "K93ReaderTelemetry.h"
#import "K93OPDSClient.h"
#import "K93KoSyncClient.h"
#import "K93AudioPlayerViewController.h"
#import "K93WiFiServer.h"
#import "K93Theme.h"
#import "K93FontManager.h"
#import "K93SelfTest.h"
#import <stdlib.h>

@interface K93SelfTest (V100PreviewRenderer)
+ (int)renderPreviewsToDirectory:(NSString *)outDir
                        booksDir:(nullable NSString *)booksDir
                          window:(nullable UIWindow *)window;
@end

static NSString * _Nullable k93_app_cli_value_for_flag(NSArray<NSString *> *args, NSString *flag) {
    NSString *prefix = [flag stringByAppendingString:@"="];
    for (NSUInteger i = 1; i < args.count; i++) {
        NSString *arg = args[i];
        if ([arg isEqualToString:flag] && i + 1 < args.count) {
            return args[i + 1];
        }
        if ([arg hasPrefix:prefix]) {
            return [arg substringFromIndex:prefix.length];
        }
    }
    return nil;
}

@interface K93AppDelegate ()
@property (nonatomic, strong) UINavigationController *navController;
@property (nonatomic, strong) K93RootShellViewController *rootShellVC;
@end

@implementation K93AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)launchOptions;

    /* Register bundled static OFL fonts via read-only mmap before UI creation. */
    [K93FontManager registerBundledFonts];

    /* Initialize module registry, library directories, flight recorder telemetry, and 3-tier memory coordinator. */
    [K93ModuleRegistry sharedRegistry];
    [[K93LibraryManager sharedManager] ensureDirectoriesExist];
    [K93ReaderTelemetry startFlightRecorder];
    [[K93MemoryCoordinator sharedCoordinator] startObserving];

    /* Transparent, non-destructive migration of OPDS & KOReader sync credentials into K93SecretStore. */
    [[K93OPDSClient sharedClient] migrateLegacyCredentialsIfNeeded];
    [[K93KoSyncClient sharedClient] migrateLegacyCredentialsIfNeeded];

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

    NSArray<NSString *> *args = [[NSProcessInfo processInfo] arguments];
    NSString *previewDir = k93_app_cli_value_for_flag(args, @"--render-previews");
    if (previewDir.length > 0) {
        NSString *booksDir = k93_app_cli_value_for_flag(args, @"--books-dir");
        if (CGRectGetWidth(self.window.bounds) < 320.0f || CGRectGetHeight(self.window.bounds) < 320.0f) {
            self.window.frame = CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            int rc = [K93SelfTest renderPreviewsToDirectory:previewDir
                                                  booksDir:booksDir
                                                    window:self.window];
            exit(rc);
        });
    }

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
    [K93ReaderTelemetry flush];
}

- (void)applicationWillTerminate:(UIApplication *)application {
    (void)application;
    [[K93AudioPlayerViewController activePlayer] persistCurrentProgress];
    [K93ReaderTelemetry endSessionWithReason:@"applicationWillTerminate"];
}

- (void)applicationDidReceiveMemoryWarning:(UIApplication *)application {
    (void)application;
    K93MemoryCoordinator *mc = [K93MemoryCoordinator sharedCoordinator];
    if (!mc.isObserving) {
        [mc handleDidReceiveMemoryWarning];
    }
}

@end
