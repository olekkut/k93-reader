#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93WiFiServer.h"

NS_ASSUME_NONNULL_BEGIN

@class K93WiFiTransferViewController;

@protocol K93WiFiTransferViewControllerDelegate <NSObject>
@optional
- (void)wifiTransferViewController:(K93WiFiTransferViewController *)controller
              serverDidChangeState:(K93WiFiServer *)server;
- (void)wifiTransferViewController:(K93WiFiTransferViewController *)controller
              didReceiveBookAtPath:(nullable NSString *)filePath;
- (void)wifiTransferViewControllerDidDismiss:(K93WiFiTransferViewController *)controller
                          serverStillRunning:(BOOL)stillRunning;
@end

@interface K93WiFiTransferViewController : UIViewController

@property (nonatomic, strong, readonly, nullable) K93WiFiServer *wifiServer;
@property (nonatomic, assign, readonly) BOOL isServerRunning;
@property (nonatomic, assign) uint16_t preferredPort; /* Defaults to 8080 */
@property (nonatomic, assign) K93ThemeMode themeMode;
@property (nonatomic, assign) BOOL embeddedInShell;
@property (nonatomic, assign) CGFloat bottomContentInset;
@property (nonatomic, weak, nullable) id<K93WiFiTransferViewControllerDelegate> delegate;

/* Read-only endpoint labels & Local KOReader Sync switch for UI inspection and self-tests. */
@property (nonatomic, copy, readonly) NSString *dashboardURLDisplayString;
@property (nonatomic, copy, readonly) NSString *localOPDSURLDisplayString;
@property (nonatomic, copy, readonly) NSString *localKoSyncURLDisplayString;
@property (nonatomic, strong, readonly, nullable) UISwitch *localKOReaderSyncSwitch;

/* Quick toggle between Off and saved/Full Control mode (for floating shell left pill). */
- (void)toggleServerQuick;
- (void)refreshUIState;

/* Pass an existing K93WiFiServer to keep sharing its lifecycle, or nil to create & start one
 * targeting K93LibraryManager.sharedManager.rootDirectory automatically on viewDidLoad. */
- (instancetype)initWithWiFiServer:(nullable K93WiFiServer *)server
                         themeMode:(K93ThemeMode)themeMode;

- (instancetype)initWithRootDirectory:(NSString *)rootDirectory
                            themeMode:(K93ThemeMode)themeMode;

/* Convenience factory returning a form-sheet UINavigationController ready for presentation. */
+ (UINavigationController *)modalNavigationControllerWithServer:(nullable K93WiFiServer *)server
                                                      themeMode:(K93ThemeMode)themeMode
                                                       delegate:(nullable id<K93WiFiTransferViewControllerDelegate>)delegate;

/* Persisted "Keep screen awake while Web Server is open" preference (idleTimerDisabled). */
+ (BOOL)savedKeepScreenAwake;
+ (void)setSavedKeepScreenAwake:(BOOL)keepAwake;

@end

NS_ASSUME_NONNULL_END
