#import "K93ModalDismissHelper.h"
#import <objc/runtime.h>

static const void *kK93ModalDismissHelperAssocKey = &kK93ModalDismissHelperAssocKey;

@interface K93ModalDismissSession : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIViewController *viewController;
@property (nonatomic, weak) UIView *explicitContentView;
@property (nonatomic, weak) UIWindow *attachedWindow;
@property (nonatomic, strong, nullable) UITapGestureRecognizer *tapRecognizer;
@property (nonatomic, assign) BOOL detached;
@end

@implementation K93ModalDismissSession

- (instancetype)initWithViewController:(UIViewController *)vc contentView:(nullable UIView *)contentView {
    self = [super init];
    if (self) {
        _viewController = vc;
        _explicitContentView = contentView;
        _detached = NO;
    }
    return self;
}

- (void)dealloc {
    [self detach];
}

- (nullable UIViewController *)modalRootViewController {
    UIViewController *cur = self.viewController;
    if (!cur) return nil;
    while (cur.presentingViewController == nil && cur.parentViewController != nil) {
        cur = cur.parentViewController;
    }
    return cur;
}

- (nullable UIView *)hitTargetViewForModalRoot:(UIViewController *)modalRoot {
    if (self.explicitContentView && self.explicitContentView.window) {
        return self.explicitContentView;
    }
    return modalRoot.view;
}

- (void)attachToWindowIfAvailable {
    if (self.detached) return;
    UIViewController *vc = self.viewController;
    if (!vc || !vc.isViewLoaded) return;
    UIWindow *win = vc.view.window;
    if (!win) return;

    if (self.tapRecognizer && self.attachedWindow == win) {
        return;
    }
    [self detachRecognizerOnly];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleOutsideTap:)];
    tap.numberOfTapsRequired = 1;
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesBegan = NO;
    tap.delaysTouchesEnded = NO;
    tap.delegate = self;
    [win addGestureRecognizer:tap];

    self.tapRecognizer = tap;
    self.attachedWindow = win;
}

- (void)detachRecognizerOnly {
    if (self.tapRecognizer) {
        self.tapRecognizer.delegate = nil;
        UIView *v = self.tapRecognizer.view;
        if (v) {
            [v removeGestureRecognizer:self.tapRecognizer];
        }
        self.tapRecognizer = nil;
    }
    self.attachedWindow = nil;
}

- (void)detach {
    self.detached = YES;
    [self detachRecognizerOnly];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    (void)gestureRecognizer;
    (void)otherGestureRecognizer;
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    (void)gestureRecognizer;
    UIViewController *vc = self.viewController;
    if (self.detached || !vc || !vc.isViewLoaded || !vc.view.window) {
        [self detachRecognizerOnly];
        return NO;
    }
    if (touch.window && self.attachedWindow && touch.window != self.attachedWindow) {
        return NO;
    }

    UIViewController *modalRoot = [self modalRootViewController];
    if (!modalRoot || !modalRoot.presentingViewController) {
        return NO;
    }
    if (modalRoot.isBeingDismissed || modalRoot.isBeingPresented) {
        return NO;
    }
    if (modalRoot.presentedViewController != nil || vc.presentedViewController != nil) {
        return NO;
    }
    if (vc.navigationController && vc.navigationController.topViewController != vc) {
        return NO;
    }

    UIView *targetView = [self hitTargetViewForModalRoot:modalRoot];
    if (!targetView || !targetView.window) {
        return NO;
    }
    if (touch.view && [touch.view isDescendantOfView:targetView]) {
        return NO;
    }
    CGPoint pt = [touch locationInView:targetView];
    if (CGRectContainsPoint(targetView.bounds, pt)) {
        return NO;
    }
    return YES;
}

- (void)handleOutsideTap:(UITapGestureRecognizer *)tap {
    if (tap.state != UIGestureRecognizerStateEnded) return;
    UIViewController *vc = self.viewController;
    if (self.detached || !vc || !vc.isViewLoaded || !vc.view.window) {
        [self detachRecognizerOnly];
        return;
    }

    UIViewController *modalRoot = [self modalRootViewController];
    if (!modalRoot || !modalRoot.presentingViewController) return;
    if (modalRoot.isBeingDismissed || modalRoot.isBeingPresented) return;
    if (modalRoot.presentedViewController != nil || vc.presentedViewController != nil) return;

    UIView *targetView = [self hitTargetViewForModalRoot:modalRoot];
    if (!targetView || !targetView.window) return;

    CGPoint pt = [tap locationInView:targetView];
    if (CGRectContainsPoint(targetView.bounds, pt)) {
        return;
    }

    [self detach];
    [modalRoot.view endEditing:YES];
    [modalRoot dismissViewControllerAnimated:YES completion:nil];
}

@end

@implementation K93ModalDismissHelper

+ (void)attachTapOutsideToDismissForViewController:(UIViewController *)viewController {
    [self attachTapOutsideToDismissForViewController:viewController contentView:nil];
}

+ (void)attachTapOutsideToDismissForViewController:(UIViewController *)viewController
                                       contentView:(nullable UIView *)contentView {
    if (!viewController) return;

    K93ModalDismissSession *existing = objc_getAssociatedObject(viewController, kK93ModalDismissHelperAssocKey);
    if (existing) {
        [existing detach];
    }

    K93ModalDismissSession *session = [[K93ModalDismissSession alloc] initWithViewController:viewController
                                                                                 contentView:contentView];
    objc_setAssociatedObject(viewController,
                             kK93ModalDismissHelperAssocKey,
                             session,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if (viewController.isViewLoaded && viewController.view.window) {
        [session attachToWindowIfAvailable];
    } else {
        __weak K93ModalDismissSession *weakSession = session;
        dispatch_async(dispatch_get_main_queue(), ^{
            K93ModalDismissSession *strongSession = weakSession;
            if (!strongSession || strongSession.detached) return;
            [strongSession attachToWindowIfAvailable];
            if (!strongSession.tapRecognizer && !strongSession.detached) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    K93ModalDismissSession *laterSession = weakSession;
                    if (!laterSession || laterSession.detached) return;
                    [laterSession attachToWindowIfAvailable];
                });
            }
        });
    }
}

+ (void)detachTapOutsideToDismissForViewController:(UIViewController *)viewController {
    if (!viewController) return;
    K93ModalDismissSession *existing = objc_getAssociatedObject(viewController, kK93ModalDismissHelperAssocKey);
    if (existing) {
        [existing detach];
        objc_setAssociatedObject(viewController,
                                 kK93ModalDismissHelperAssocKey,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

@end
