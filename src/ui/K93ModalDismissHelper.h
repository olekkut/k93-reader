#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/*
 * K93ModalDismissHelper
 * Reusable iOS 8 FormSheet / PageSheet / custom-card tap-outside-to-dismiss helper.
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
 * Safe if called from viewDidLoad or viewDidAppear:, idempotent across repeated calls,
 * ignores taps inside the modal (including navigation bars) or while a child modal/alert
 * is presented, and automatically detaches on dismiss or deallocation.
 */
@interface K93ModalDismissHelper : NSObject

+ (void)attachTapOutsideToDismissForViewController:(UIViewController *)viewController;

+ (void)attachTapOutsideToDismissForViewController:(UIViewController *)viewController
                                       contentView:(nullable UIView *)contentView;

+ (void)detachTapOutsideToDismissForViewController:(UIViewController *)viewController;

@end

NS_ASSUME_NONNULL_END
