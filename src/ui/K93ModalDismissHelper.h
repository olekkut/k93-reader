#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/*
 * K93ModalDismissHelper
 * Reusable iOS 8 FormSheet / PageSheet / custom-card tap-outside-to-dismiss helper
 * and UIPopoverPresentationController passthroughViews guard.
 *
 * Typical usage inside any modal view controller:
 *   - (void)viewDidAppear:(BOOL)animated {
 *       [super viewDidAppear:animated];
 *       [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
 *   }
 *   - (void)viewWillDisappear:(BOOL)animated {
 *       [super viewWillDisappear:animated];
 *       [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
 *   }
 *
 * Walks up parentViewController all the way to the outermost modal container
 * (such as UINavigationController) so taps inside UINavigationBar, UIToolbar,
 * or UIControl descendants of the modal NEVER trigger outside-tap dismissal.
 */
@interface K93ModalDismissHelper : NSObject

+ (void)attachTapOutsideToDismissForViewController:(UIViewController *)viewController;

+ (void)attachTapOutsideToDismissForViewController:(UIViewController *)viewController
                                       contentView:(nullable UIView *)contentView;

+ (void)detachTapOutsideToDismissForViewController:(UIViewController *)viewController;

/* iOS 8.4.1 UINavigationBar passthroughViews guard (clears passthroughViews inside completion). */
+ (void)k93_presentPopover:(UIViewController *)popoverVC
                      from:(UIViewController *)presenter
             barButtonItem:(UIBarButtonItem *)barItem;

/* Exposed for unit/self-test verification of modalRoot traversal & nav bar touch guards. */
+ (nullable UIViewController *)modalRootForViewController:(nullable UIViewController *)viewController;
+ (BOOL)shouldIgnoreTouchView:(nullable UIView *)touchView
                  inModalRoot:(nullable UIViewController *)modalRoot
                  contentView:(nullable UIView *)contentView;

@end

NS_ASSUME_NONNULL_END
