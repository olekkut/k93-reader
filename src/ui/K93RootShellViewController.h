#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, K93ShellTab) {
    K93ShellTabHome    = 0,
    K93ShellTabLibrary = 1,
    K93ShellTabOPDS    = 2,
    K93ShellTabCenter  = 3
};

@class K93HomeViewController;
@class K93LibraryViewController;
@class K93OPDSViewController;
@class K93WiFiTransferViewController;

@interface K93RootShellViewController : UIViewController

@property (nonatomic, assign, readonly) K93ShellTab activeTab;
@property (nonatomic, strong, readonly) K93HomeViewController *homeViewController;
@property (nonatomic, strong, readonly) K93LibraryViewController *libraryViewController;
@property (nonatomic, strong, readonly) K93OPDSViewController *opdsViewController;
@property (nonatomic, strong, readonly) K93WiFiTransferViewController *centerViewController;

- (void)selectTab:(K93ShellTab)tab;
- (void)handleExternalBookImport;

@end

NS_ASSUME_NONNULL_END
