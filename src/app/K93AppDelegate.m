#import "K93AppDelegate.h"
#import "K93LibraryViewController.h"
#import "K93LibraryManager.h"
#import "K93Theme.h"

@interface K93AppDelegate ()
@property (nonatomic, strong) UINavigationController *navController;
@property (nonatomic, strong) K93LibraryViewController *libraryVC;
@end

@implementation K93AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application;
    (void)launchOptions;

    [[K93LibraryManager sharedManager] ensureDirectoriesExist];

    K93Theme *theme = [K93Theme currentGlobalTheme];
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.backgroundColor = theme.libraryBackgroundColor;
    self.window.tintColor = theme.accentColor;

    self.libraryVC = [[K93LibraryViewController alloc] init];
    self.navController = [[UINavigationController alloc] initWithRootViewController:self.libraryVC];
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

    BOOL isInbox = ([srcPath rangeOfString:@"/Inbox/"].location != NSNotFound);
    NSError *err = nil;
    K93Book *imported = [[K93LibraryManager sharedManager] importFileAtPath:srcPath
                                                                   moveFile:isInbox
                                                                      error:&err];
    if (imported) {
        [self.navController popToRootViewControllerAnimated:NO];
        [self.libraryVC reloadLibraryFromDisk];
        return YES;
    }
    return NO;
}

- (void)applicationDidReceiveMemoryWarning:(UIApplication *)application {
    (void)application;
    [[K93LibraryManager sharedManager] clearMemoryCache];
}

@end
