#import "K93OverlayViewController.h"
#import "K93GlassAssetFactory.h"
#import "K93FrostedBackdrop.h"
#import <QuartzCore/QuartzCore.h>
#import <AudioToolbox/AudioToolbox.h>
#import <math.h>

static const NSTimeInterval kK93OverlayPresentDuration = 0.18;
static const NSTimeInterval kK93OverlayDismissDuration = 0.14;

static UIImage *k93_checkmarkImageWithColor(UIColor *color) {
    const CGFloat w = 16.0f;
    const CGFloat h = 16.0f;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(w, h), NO, 1.0f);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (ctx) {
        CGContextSetLineWidth(ctx, 2.0f);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextSetLineJoin(ctx, kCGLineJoinRound);
        [color setStroke];
        CGContextMoveToPoint(ctx, 2.5f, 8.5f);
        CGContextAddLineToPoint(ctx, 6.5f, 12.5f);
        CGContextAddLineToPoint(ctx, 13.5f, 4.0f);
        CGContextStrokePath(ctx);
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

static UIImage *k93_solidButtonImage(UIColor *fillColor, UIColor *borderColor, CGFloat radius) {
    const CGFloat w = 24.0f;
    const CGFloat h = 24.0f;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(w, h), NO, 1.0f);
    CGRect r = CGRectMake(0.5f, 0.5f, w - 1.0f, h - 1.0f);
    UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:MAX(1.0f, radius - 0.5f)];
    if (fillColor) {
        [fillColor setFill];
        [path fill];
    }
    if (borderColor) {
        [borderColor setStroke];
        path.lineWidth = 1.0f;
        [path stroke];
    }
    UIImage *raw = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    CGFloat cap = MIN(radius, 10.0f);
    return [raw resizableImageWithCapInsets:UIEdgeInsetsMake(cap, cap, cap, cap)
                               resizingMode:UIImageResizingModeStretch];
}

#pragma mark - K93OverlayViewController

@interface K93OverlayViewController ()
@property (nonatomic, strong, readwrite) UIImageView *frostedBackdropImageView;
@property (nonatomic, strong, readwrite) UIControl *scrimControl;
@property (nonatomic, strong, readwrite) UIView *cardContainerView;
@property (nonatomic, strong, readwrite) UIImageView *cardBackgroundImageView;
@property (nonatomic, strong, nullable) UIImage *pendingBackdropImage;
@property (nonatomic, strong, nullable) UIImage *capturedBackdropImage;
@property (nonatomic, assign) K93ThemeMode capturedBackdropThemeMode;
@property (nonatomic, assign) BOOL hasCapturedBackdrop;
@property (nonatomic, assign) CGRect lastCroppedCardFrame;
@property (nonatomic, assign) CGRect lastCroppedBounds;
@property (nonatomic, assign) BOOL didAnimateIn;
@property (nonatomic, assign) BOOL isDismissing;
@property (nonatomic, assign) CGFloat keyboardOverlap;
@end

@implementation K93OverlayViewController

- (instancetype)initWithTheme:(nullable K93Theme *)theme {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _theme = theme ?: [K93Theme currentGlobalTheme];
        _usesFrostedBackdrop = YES;
        _clearScrim = NO;
        _dismissesOnBackgroundTap = YES;
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    }
    return self;
}

- (instancetype)init {
    return [self initWithTheme:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    _frostedBackdropImageView.image = nil;
    _pendingBackdropImage = nil;
    _capturedBackdropImage = nil;
}

- (CGFloat)activeScrimAlpha {
    return self.clearScrim ? 0.0f : 0.14f;
}

- (void)setClearScrim:(BOOL)clearScrim {
    _clearScrim = clearScrim;
    if (self.isViewLoaded) {
        [self updateScrimColor];
    }
}

- (void)releaseFrostedBackdrop {
    self.pendingBackdropImage = nil;
    self.capturedBackdropImage = nil;
    self.hasCapturedBackdrop = NO;
    self.lastCroppedCardFrame = CGRectZero;
    self.lastCroppedBounds = CGRectZero;
    self.frostedBackdropImageView.image = nil;
    self.frostedBackdropImageView.hidden = YES;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return self.theme.statusBarStyle;
}

- (BOOL)usesPopoverGlassStyle {
    return NO;
}

- (CGFloat)cardCornerRadius {
    return [self usesPopoverGlassStyle] ? 16.0f : 18.0f;
}

- (CGRect)targetCardFrameForContainerBounds:(CGRect)bounds keyboardOverlap:(CGFloat)keyboardOverlap {
    CGFloat w = floorf((float)MIN(360.0f, bounds.size.width - 32.0f));
    CGFloat h = floorf((float)MIN(240.0f, bounds.size.height - keyboardOverlap - 48.0f));
    CGFloat availH = MAX(h + 24.0f, bounds.size.height - keyboardOverlap);
    CGFloat x = floorf((float)((bounds.size.width - w) * 0.5f));
    CGFloat y = floorf((float)MAX(28.0f, (availH - h) * 0.5f));
    return CGRectMake(x, y, w, h);
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    /* Background outside cardContainerView stays 100% sharp & unblurred: light dim or clear scrim only. */
    self.scrimControl = [[UIControl alloc] initWithFrame:self.view.bounds];
    self.scrimControl.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.scrimControl.alpha = 0.0f;
    [self.scrimControl addTarget:self action:@selector(handleScrimTap:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.scrimControl];

    self.cardContainerView = [[UIView alloc] initWithFrame:CGRectZero];
    self.cardContainerView.backgroundColor = [UIColor clearColor];
    self.cardContainerView.opaque = NO;
    self.cardContainerView.clipsToBounds = YES;
    self.cardContainerView.layer.cornerRadius = [self cardCornerRadius];
    self.cardContainerView.alpha = 0.0f;
    [self.view addSubview:self.cardContainerView];

    /* Clipped frosted backdrop lives STRICTLY inside cardContainerView behind the specular glass layer. */
    self.frostedBackdropImageView = [[UIImageView alloc] initWithFrame:self.cardContainerView.bounds];
    self.frostedBackdropImageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.frostedBackdropImageView.contentMode = UIViewContentModeScaleToFill;
    self.frostedBackdropImageView.userInteractionEnabled = NO;
    self.frostedBackdropImageView.hidden = YES;
    self.frostedBackdropImageView.alpha = 1.0f;
    [self.cardContainerView addSubview:self.frostedBackdropImageView];

    self.cardBackgroundImageView = [[UIImageView alloc] initWithFrame:self.cardContainerView.bounds];
    self.cardBackgroundImageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.cardBackgroundImageView.userInteractionEnabled = NO;
    [self.cardContainerView addSubview:self.cardBackgroundImageView];

    [self applyTheme:self.theme];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];

    if (self.pendingBackdropImage) {
        self.capturedBackdropImage = self.pendingBackdropImage;
        self.capturedBackdropThemeMode = self.theme.mode;
        self.hasCapturedBackdrop = YES;
        self.pendingBackdropImage = nil;
        self.lastCroppedCardFrame = CGRectZero;
        self.lastCroppedBounds = CGRectZero;
    } else if (!self.capturedBackdropImage) {
        self.frostedBackdropImageView.image = nil;
        self.frostedBackdropImageView.hidden = YES;
    }
    [self updateScrimColor];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc removeObserver:self name:UIKeyboardWillChangeFrameNotification object:nil];
    [nc removeObserver:self name:UIKeyboardWillHideNotification object:nil];
    [nc removeObserver:self name:K93ThemeDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(handleKeyboardNotification:) name:UIKeyboardWillChangeFrameNotification object:nil];
    [nc addObserver:self selector:@selector(handleKeyboardNotification:) name:UIKeyboardWillHideNotification object:nil];
    [nc addObserver:self selector:@selector(handleThemeDidChange:) name:K93ThemeDidChangeNotification object:nil];
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    [self releaseFrostedBackdrop];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.didAnimateIn) return;
    self.didAnimateIn = YES;

    [self layoutCardContainer];
    self.cardContainerView.transform = CGAffineTransformMakeScale(0.96f, 0.96f);
    self.cardContainerView.alpha = 0.0f;
    self.scrimControl.alpha = 0.0f;

    [UIView animateWithDuration:kK93OverlayPresentDuration
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.scrimControl.alpha = 1.0f;
        self.cardContainerView.alpha = 1.0f;
        self.cardContainerView.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:UIKeyboardWillChangeFrameNotification object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:UIKeyboardWillHideNotification object:nil];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self releaseFrostedBackdrop];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.scrimControl.frame = self.view.bounds;
    [self layoutCardContainer];
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    /* Blueprint Section 4.2: drop stale frosted backdrop immediately on rotation */
    [self releaseFrostedBackdrop];
    [self updateScrimColor];

    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        [self layoutCardContainer];
    } completion:nil];
}

- (void)updateCardFrostedBackdropForTargetFrame:(CGRect)target {
    if (!self.capturedBackdropImage ||
        [K93FrostedBackdrop isBypassedForTheme:self.theme] ||
        CGRectIsEmpty(target) ||
        CGRectIsEmpty(self.view.bounds)) {
        self.frostedBackdropImageView.image = nil;
        self.frostedBackdropImageView.hidden = YES;
        return;
    }
    if (self.frostedBackdropImageView.image != nil &&
        CGRectEqualToRect(target, self.lastCroppedCardFrame) &&
        CGRectEqualToRect(self.view.bounds, self.lastCroppedBounds)) {
        return;
    }
    UIImage *cropped = [K93FrostedBackdrop croppedBackdropImage:self.capturedBackdropImage
                                                   forCardFrame:target
                                              inContainerBounds:self.view.bounds];
    self.frostedBackdropImageView.image = cropped;
    self.frostedBackdropImageView.hidden = (cropped == nil);
    self.frostedBackdropImageView.alpha = 1.0f;
    self.lastCroppedCardFrame = target;
    self.lastCroppedBounds = self.view.bounds;
}

- (void)layoutCardContents {
    /* Subclasses override to lay out content inside cardContainerView.bounds. */
}

- (void)layoutCardContainer {
    CGAffineTransform saved = self.cardContainerView.transform;
    BOOL hasTransform = !CGAffineTransformIsIdentity(saved);
    if (hasTransform) {
        self.cardContainerView.transform = CGAffineTransformIdentity;
    }
    CGRect target = [self targetCardFrameForContainerBounds:self.view.bounds keyboardOverlap:self.keyboardOverlap];
    target.origin.x = floorf((float)target.origin.x);
    target.origin.y = floorf((float)target.origin.y);
    target.size.width = floorf((float)target.size.width);
    target.size.height = floorf((float)target.size.height);
    self.cardContainerView.frame = target;
    self.cardContainerView.clipsToBounds = YES;
    self.cardContainerView.layer.cornerRadius = [self cardCornerRadius];
    self.frostedBackdropImageView.frame = self.cardContainerView.bounds;
    self.cardBackgroundImageView.frame = self.cardContainerView.bounds;
    [self updateCardFrostedBackdropForTargetFrame:target];
    [self layoutCardContents];
    if (hasTransform) {
        self.cardContainerView.transform = saved;
    }
}

- (void)updateScrimColor {
    self.scrimControl.backgroundColor = [UIColor colorWithWhite:0.0f alpha:self.activeScrimAlpha];
}

- (void)applyTheme:(K93Theme *)theme {
    self.theme = theme ?: [K93Theme currentGlobalTheme];
    if (!self.isViewLoaded) return;

    if (self.hasCapturedBackdrop &&
        (self.capturedBackdropThemeMode != self.theme.mode || [K93FrostedBackdrop isBypassedForTheme:self.theme])) {
        [self releaseFrostedBackdrop];
    }

    self.cardContainerView.layer.cornerRadius = [self cardCornerRadius];
    if ([self usesPopoverGlassStyle]) {
        self.cardBackgroundImageView.image = [K93GlassAssetFactory popoverCardImageForTheme:self.theme];
    } else {
        self.cardBackgroundImageView.image = [K93GlassAssetFactory sheetCardImageForTheme:self.theme];
    }
    [self updateScrimColor];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)handleThemeDidChange:(NSNotification *)note {
    (void)note;
    [self applyTheme:[K93Theme currentGlobalTheme]];
}

- (void)handleScrimTap:(id)sender {
    (void)sender;
    if (!self.dismissesOnBackgroundTap) return;
    [self dismissOverlayWithCompletion:nil];
}

- (void)handleKeyboardNotification:(NSNotification *)note {
    if (!self.isViewLoaded || !self.view.window) return;
    CGRect endFrame = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    NSTimeInterval duration = [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    if (duration <= 0.0) duration = 0.22;

    CGFloat overlap = 0.0f;
    if (![note.name isEqualToString:UIKeyboardWillHideNotification]) {
        CGRect localEnd = [self.view convertRect:endFrame fromView:nil];
        overlap = MAX(0.0f, CGRectGetMaxY(self.view.bounds) - CGRectGetMinY(localEnd));
    }
    if (fabs((double)(overlap - self.keyboardOverlap)) < 0.5) return;
    self.keyboardOverlap = overlap;

    [UIView animateWithDuration:duration
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        [self layoutCardContainer];
    } completion:nil];
}

- (void)captureBackdropFromView:(nullable UIView *)sourceView {
    if (!self.usesFrostedBackdrop || !sourceView || [K93FrostedBackdrop isBypassedForTheme:self.theme]) {
        [self releaseFrostedBackdrop];
        return;
    }
    UIImage *captured = [K93FrostedBackdrop captureFrostedBackdropFromView:sourceView theme:self.theme];
    if (!captured) {
        [self releaseFrostedBackdrop];
        return;
    }
    if (self.isViewLoaded) {
        self.pendingBackdropImage = nil;
        self.capturedBackdropImage = captured;
        self.capturedBackdropThemeMode = self.theme.mode;
        self.hasCapturedBackdrop = YES;
        self.lastCroppedCardFrame = CGRectZero;
        self.lastCroppedBounds = CGRectZero;
        [self layoutCardContainer];
    } else {
        self.pendingBackdropImage = captured;
    }
}

- (void)presentFromViewController:(UIViewController *)presenter {
    [self presentFromViewController:presenter completion:nil];
}

- (void)presentFromViewController:(UIViewController *)presenter
                       completion:(nullable void (^)(void))completion {
    if (!presenter) return;

    self.modalPresentationStyle = UIModalPresentationOverFullScreen;
    UIView *srcView = self.backdropSourceView ?: presenter.view.window ?: presenter.view;
    [self captureBackdropFromView:srcView];

    [presenter presentViewController:self animated:NO completion:completion];
}

- (void)dismissOverlayWithCompletion:(nullable void (^)(void))completion {
    if (self.isDismissing) return;
    self.isDismissing = YES;
    [self.view endEditing:YES];

    void (^onDismissCopy)(void) = [self.onDismiss copy];
    self.onDismiss = nil;

    void (^finishBlock)(void) = ^{
        [self releaseFrostedBackdrop];
        if (self.presentingViewController) {
            [self dismissViewControllerAnimated:NO completion:^{
                if (onDismissCopy) onDismissCopy();
                if (completion) completion();
            }];
        } else {
            if (onDismissCopy) onDismissCopy();
            if (completion) completion();
        }
    };

    if (!self.isViewLoaded || !self.view.window) {
        finishBlock();
        return;
    }

    [UIView animateWithDuration:kK93OverlayDismissDuration
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseIn
                     animations:^{
        self.scrimControl.alpha = 0.0f;
        self.cardContainerView.alpha = 0.0f;
        self.cardContainerView.transform = CGAffineTransformMakeScale(0.97f, 0.97f);
    } completion:^(BOOL finished) {
        (void)finished;
        finishBlock();
    }];
}

@end

#pragma mark - K93MenuAction

@implementation K93MenuAction

- (instancetype)init {
    self = [super init];
    if (self) {
        _title = @"";
        _style = K93MenuActionStyleDefault;
        _enabled = YES;
    }
    return self;
}

+ (instancetype)actionWithTitle:(NSString *)title
                          style:(K93MenuActionStyle)style
                        handler:(nullable void (^)(void))handler {
    return [self actionWithTitle:title subtitle:nil detailText:nil iconName:nil style:style checked:NO handler:handler];
}

+ (instancetype)actionWithTitle:(NSString *)title
                       iconName:(nullable NSString *)iconName
                          style:(K93MenuActionStyle)style
                        handler:(nullable void (^)(void))handler {
    return [self actionWithTitle:title subtitle:nil detailText:nil iconName:iconName style:style checked:NO handler:handler];
}

+ (instancetype)actionWithTitle:(NSString *)title
                       subtitle:(nullable NSString *)subtitle
                          style:(K93MenuActionStyle)style
                        checked:(BOOL)checked
                        handler:(nullable void (^)(void))handler {
    return [self actionWithTitle:title subtitle:subtitle detailText:nil iconName:nil style:style checked:checked handler:handler];
}

+ (instancetype)actionWithTitle:(NSString *)title
                       subtitle:(nullable NSString *)subtitle
                     detailText:(nullable NSString *)detailText
                          style:(K93MenuActionStyle)style
                        checked:(BOOL)checked
                        handler:(nullable void (^)(void))handler {
    return [self actionWithTitle:title subtitle:subtitle detailText:detailText iconName:nil style:style checked:checked handler:handler];
}

+ (instancetype)actionWithTitle:(NSString *)title
                       subtitle:(nullable NSString *)subtitle
                     detailText:(nullable NSString *)detailText
                       iconName:(nullable NSString *)iconName
                          style:(K93MenuActionStyle)style
                        checked:(BOOL)checked
                        handler:(nullable void (^)(void))handler {
    K93MenuAction *a = [[K93MenuAction alloc] init];
    a.title = title ?: @"";
    a.subtitle = subtitle;
    a.detailText = detailText;
    a.iconName = iconName;
    a.style = style;
    a.checked = checked;
    a.enabled = YES;
    a.handler = handler;
    return a;
}

+ (instancetype)cancelActionWithTitle:(nullable NSString *)title
                              handler:(nullable void (^)(void))handler {
    K93MenuAction *a = [[K93MenuAction alloc] init];
    a.title = (title.length > 0) ? title : @"Cancel";
    a.style = K93MenuActionStyleCancel;
    a.enabled = YES;
    a.handler = handler;
    return a;
}

+ (instancetype)sectionHeaderWithTitle:(NSString *)title {
    K93MenuAction *a = [[K93MenuAction alloc] init];
    a.title = title ?: @"";
    a.sectionHeader = YES;
    a.enabled = NO;
    return a;
}

@end

#pragma mark - K93MenuRowCell (Aligned Left Vector Icon + Exact 36 px Text Inset)

@interface K93MenuRowCell : UITableViewCell
@property (nonatomic, strong) UIImageView *leadingIconView;
@property (nonatomic, assign) BOOL hasLeadingIconColumn;
@property (nonatomic, assign) BOOL isSectionHeaderRow;
@property (nonatomic, assign) BOOL hasSubtitleStyle;
@end

@implementation K93MenuRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(nullable NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];
        self.selectedBackgroundView = [[UIView alloc] initWithFrame:CGRectZero];

        _leadingIconView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _leadingIconView.contentMode = UIViewContentModeCenter;
        _leadingIconView.userInteractionEnabled = NO;
        _leadingIconView.hidden = YES;
        [self.contentView addSubview:_leadingIconView];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];

    CGFloat w = floorf((float)CGRectGetWidth(self.contentView.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.contentView.bounds));
    if (w < 40.0f || h < 16.0f) return;

    if (self.isSectionHeaderRow) {
        self.leadingIconView.hidden = YES;
        self.textLabel.frame = CGRectMake(16.0f, floorf((float)((h - 16.0f) * 0.5f)), MAX(40.0f, w - 32.0f), 16.0f);
        self.detailTextLabel.frame = CGRectZero;
        return;
    }

    const CGFloat textX = self.hasLeadingIconColumn ? 36.0f : 16.0f;
    if (self.leadingIconView.image != nil) {
        self.leadingIconView.hidden = NO;
        self.leadingIconView.frame = CGRectMake(14.0f, floorf((float)((h - 16.0f) * 0.5f)), 16.0f, 16.0f);
    } else {
        self.leadingIconView.hidden = YES;
    }

    CGFloat rightPad = (self.accessoryView != nil) ? 8.0f : 16.0f;
    CGFloat availW = MAX(40.0f, w - textX - rightPad);

    if (self.hasSubtitleStyle) {
        self.textLabel.frame = CGRectMake(textX, 9.0f, availW, 20.0f);
        self.detailTextLabel.frame = CGRectMake(textX, 31.0f, availW, 16.0f);
    } else if (self.detailTextLabel.text.length > 0) {
        CGSize dsz = [self.detailTextLabel sizeThatFits:CGSizeMake(availW * 0.50f, 20.0f)];
        CGFloat detailW = ceilf((float)MIN(availW * 0.48f, dsz.width));
        CGFloat titleW = MAX(40.0f, availW - detailW - 8.0f);
        self.textLabel.frame = CGRectMake(textX, floorf((float)((h - 20.0f) * 0.5f)), titleW, 20.0f);
        self.detailTextLabel.frame = CGRectMake(w - rightPad - detailW, floorf((float)((h - 18.0f) * 0.5f)), detailW, 18.0f);
    } else {
        self.textLabel.frame = CGRectMake(textX, floorf((float)((h - 20.0f) * 0.5f)), availW, 20.0f);
        self.detailTextLabel.frame = CGRectZero;
    }
}

@end

#pragma mark - K93ThemedMenuController

@interface K93ThemedMenuController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) NSMutableArray<K93MenuAction *> *mutableActions;
@property (nonatomic, strong) NSMutableArray<K93MenuAction *> *bodyActions;
@property (nonatomic, strong, nullable) K93MenuAction *cancelAction;
@property (nonatomic, weak, nullable) UIView *anchorView;
@property (nonatomic, assign) CGRect anchorRect;
@property (nonatomic, assign) BOOL hasAnchor;

@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) UIView *headerDivider;
@property (nonatomic, strong, readwrite) UITableView *tableView;
@property (nonatomic, strong) UIView *cancelDivider;
@property (nonatomic, strong) UIButton *cancelButton;
@property (nonatomic, strong, nullable) UIImage *checkmarkImage;
@end

@implementation K93ThemedMenuController

- (instancetype)initWithTitle:(nullable NSString *)title
                      message:(nullable NSString *)message
                        theme:(nullable K93Theme *)theme {
    self = [super initWithTheme:theme];
    if (self) {
        _menuTitle = [title copy];
        _menuMessage = [message copy];
        _mutableActions = [NSMutableArray array];
        _bodyActions = [NSMutableArray array];
        _preferredWidth = 320.0f;
        _maxHeight = 640.0f; /* Fits up to 9 rows cleanly on 768 landscape & 1024 portrait */
    }
    return self;
}

- (BOOL)hasAnyActionIcon {
    for (K93MenuAction *a in self.bodyActions) {
        if (!a.isSectionHeader && a.iconName.length > 0) {
            return YES;
        }
    }
    return NO;
}

- (NSArray<K93MenuAction *> *)actions {
    return [self.mutableActions copy];
}

- (void)addAction:(K93MenuAction *)action {
    if (!action) return;
    [self.mutableActions addObject:action];
    if (action.style == K93MenuActionStyleCancel && !self.cancelAction) {
        self.cancelAction = action;
    } else {
        [self.bodyActions addObject:action];
    }
    if (self.isViewLoaded) {
        [self.tableView reloadData];
        [self layoutCardContainer];
        [self layoutMenuContents];
    }
}

- (void)setAnchorView:(nullable UIView *)sourceView rect:(CGRect)sourceRect {
    self.anchorView = sourceView;
    self.anchorRect = sourceRect;
    self.hasAnchor = (sourceView != nil);
}

- (void)setAnchorBarButtonItem:(nullable UIBarButtonItem *)barButtonItem {
    if (!barButtonItem) {
        self.anchorView = nil;
        self.anchorRect = CGRectZero;
        self.hasAnchor = NO;
        return;
    }
    UIView *itemView = barButtonItem.customView;
    if (!itemView) {
        @try {
            id candidate = [barButtonItem valueForKey:@"view"];
            if ([candidate isKindOfClass:[UIView class]]) {
                itemView = (UIView *)candidate;
            }
        } @catch (NSException *ex) {
            (void)ex;
            itemView = nil;
        }
    }
    if (itemView) {
        [self setAnchorView:itemView rect:itemView.bounds];
    } else {
        self.anchorView = nil;
        self.anchorRect = CGRectZero;
        self.hasAnchor = NO;
    }
}

- (BOOL)usesPopoverGlassStyle {
    return self.hasAnchor;
}

+ (instancetype)presentMenuFrom:(UIViewController *)presenter
                          title:(nullable NSString *)title
                        message:(nullable NSString *)message
                        actions:(NSArray<K93MenuAction *> *)actions
                     sourceView:(nullable UIView *)sourceView
                     sourceRect:(CGRect)sourceRect
                          theme:(nullable K93Theme *)theme {
    K93ThemedMenuController *menu = [[K93ThemedMenuController alloc] initWithTitle:title message:message theme:theme];
    for (K93MenuAction *a in actions) {
        [menu addAction:a];
    }
    if (sourceView) {
        CGRect rect = CGRectIsEmpty(sourceRect) ? sourceView.bounds : sourceRect;
        [menu setAnchorView:sourceView rect:rect];
    }
    [menu presentFromViewController:presenter];
    return menu;
}

+ (instancetype)presentMenuFrom:(UIViewController *)presenter
                          title:(nullable NSString *)title
                        message:(nullable NSString *)message
                        actions:(NSArray<K93MenuAction *> *)actions
                  barButtonItem:(nullable UIBarButtonItem *)barButtonItem
                          theme:(nullable K93Theme *)theme {
    K93ThemedMenuController *menu = [[K93ThemedMenuController alloc] initWithTitle:title message:message theme:theme];
    for (K93MenuAction *a in actions) {
        [menu addAction:a];
    }
    [menu setAnchorBarButtonItem:barButtonItem];
    [menu presentFromViewController:presenter];
    return menu;
}

- (void)dealloc {
    _tableView.dataSource = nil;
    _tableView.delegate = nil;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.headerView = [[UIView alloc] initWithFrame:CGRectZero];
    self.headerView.backgroundColor = [UIColor clearColor];
    [self.cardContainerView addSubview:self.headerView];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:16.0f] ?: [UIFont boldSystemFontOfSize:16.0f];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.numberOfLines = 2;
    self.titleLabel.text = self.menuTitle;
    [self.headerView addSubview:self.titleLabel];

    self.messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.messageLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:13.0f] ?: [UIFont systemFontOfSize:13.0f];
    self.messageLabel.textAlignment = NSTextAlignmentCenter;
    self.messageLabel.numberOfLines = 3;
    self.messageLabel.text = self.menuMessage;
    [self.headerView addSubview:self.messageLabel];

    self.headerDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.cardContainerView addSubview:self.headerDivider];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.backgroundColor = [UIColor clearColor];
    self.tableView.opaque = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
    self.tableView.separatorInset = UIEdgeInsetsMake(0.0f, [self hasAnyActionIcon] ? 36.0f : 16.0f, 0.0f, 16.0f);
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    self.tableView.showsHorizontalScrollIndicator = NO;
    self.tableView.showsVerticalScrollIndicator = YES;
    [self.cardContainerView addSubview:self.tableView];

    self.cancelDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.cardContainerView addSubview:self.cancelDivider];

    self.cancelButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.cancelButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:15.0f] ?: [UIFont systemFontOfSize:15.0f];
    [self.cancelButton addTarget:self action:@selector(handleCancelTap:) forControlEvents:UIControlEventTouchUpInside];
    [self.cardContainerView addSubview:self.cancelButton];

    [self applyTheme:self.theme];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self layoutMenuContents];
    if (self.tableView.scrollEnabled) {
        self.tableView.showsVerticalScrollIndicator = YES;
        [self.tableView flashScrollIndicators];
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(220 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            if (weakSelf && weakSelf.tableView.scrollEnabled) {
                [weakSelf.tableView flashScrollIndicators];
            }
        });
    }
}

- (void)applyTheme:(K93Theme *)theme {
    [super applyTheme:theme];
    if (!self.isViewLoaded) return;

    self.titleLabel.textColor = self.theme.primaryOnGlassColor;
    self.messageLabel.textColor = self.theme.secondaryOnGlassColor;
    self.headerDivider.backgroundColor = self.theme.hairlineColor;
    self.tableView.separatorColor = self.theme.hairlineColor;
    self.tableView.separatorInset = UIEdgeInsetsMake(0.0f, [self hasAnyActionIcon] ? 36.0f : 16.0f, 0.0f, 16.0f);
    self.tableView.indicatorStyle = self.theme.isDark ? UIScrollViewIndicatorStyleWhite : UIScrollViewIndicatorStyleBlack;
    self.cancelDivider.backgroundColor = self.theme.hairlineColor;
    [self.cancelButton setTitleColor:self.theme.secondaryOnGlassColor forState:UIControlStateNormal];
    [self.cancelButton setTitleColor:self.theme.primaryOnGlassColor forState:UIControlStateHighlighted];
    self.checkmarkImage = [K93GlassAssetFactory vectorIconNamed:@"check" color:self.theme.accentOnGlassColor]
        ?: k93_checkmarkImageWithColor(self.theme.accentOnGlassColor);
    [self.tableView reloadData];
}

- (CGFloat)rowHeightForAction:(K93MenuAction *)action {
    if (action.isSectionHeader) return 30.0f;
    if (action.subtitle.length > 0) return 56.0f;
    return 46.0f;
}

- (CGFloat)computedHeaderHeightForWidth:(CGFloat)width {
    if (self.menuTitle.length == 0 && self.menuMessage.length == 0) {
        return 0.0f;
    }
    CGFloat innerW = MAX(80.0f, width - 32.0f);
    CGFloat h = 12.0f;
    if (self.menuTitle.length > 0) {
        CGSize sz = [self.titleLabel sizeThatFits:CGSizeMake(innerW, 60.0f)];
        h += ceilf((float)sz.height);
    }
    if (self.menuMessage.length > 0) {
        if (self.menuTitle.length > 0) h += 4.0f;
        CGSize sz = [self.messageLabel sizeThatFits:CGSizeMake(innerW, 80.0f)];
        h += ceilf((float)sz.height);
    }
    h += 12.0f;
    return h;
}

- (CGRect)targetCardFrameForContainerBounds:(CGRect)bounds keyboardOverlap:(CGFloat)keyboardOverlap {
    CGFloat w = floorf((float)MIN(self.preferredWidth, bounds.size.width - 32.0f));
    CGFloat headerH = [self computedHeaderHeightForWidth:w];
    CGFloat rowsH = 0.0f;
    for (K93MenuAction *a in self.bodyActions) {
        rowsH += [self rowHeightForAction:a];
    }
    CGFloat cancelH = self.cancelAction ? 47.0f : 0.0f;
    CGFloat padBottom = self.cancelAction ? 4.0f : 8.0f;
    CGFloat padTop = (headerH > 0.0f) ? 2.0f : 6.0f;
    CGFloat naturalH = padTop + headerH + (headerH > 0.0f ? 1.0f : 0.0f) + rowsH + cancelH + padBottom;
    CGFloat maxAllowedH = floorf((float)MIN(self.maxHeight, bounds.size.height - keyboardOverlap - 44.0f));
    CGFloat h = floorf((float)MAX(88.0f, MIN(naturalH, maxAllowedH)));

    if (self.hasAnchor && self.anchorView &&
        (self.anchorView.window || self.anchorView == self.view.superview)) {
        CGRect anchorInSelf = [self.view convertRect:self.anchorRect fromView:self.anchorView];
        CGFloat x = floorf((float)(CGRectGetMidX(anchorInSelf) - w * 0.5f));
        x = MAX(16.0f, MIN(x, bounds.size.width - w - 16.0f));

        CGFloat yBelow = floorf((float)(CGRectGetMaxY(anchorInSelf) + 8.0f));
        CGFloat yAbove = floorf((float)(CGRectGetMinY(anchorInSelf) - h - 8.0f));
        CGFloat maxY = bounds.size.height - keyboardOverlap - h - 16.0f;
        CGFloat y;
        if (yBelow <= maxY) {
            y = yBelow;
        } else if (yAbove >= 28.0f) {
            y = yAbove;
        } else {
            y = MAX(28.0f, MIN(yBelow, maxY));
        }
        return CGRectMake(floorf((float)x), floorf((float)y), w, h);
    }

    CGFloat availH = MAX(h + 32.0f, bounds.size.height - keyboardOverlap);
    CGFloat x = floorf((float)((bounds.size.width - w) * 0.5f));
    CGFloat y = floorf((float)MAX(28.0f, (availH - h) * 0.5f));
    return CGRectMake(x, y, w, h);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutMenuContents];
}

- (void)layoutMenuContents {
    if (!self.isViewLoaded) return;
    CGRect b = self.cardContainerView.bounds;
    CGFloat w = b.size.width;
    CGFloat h = b.size.height;
    CGFloat y = 0.0f;

    CGFloat headerH = [self computedHeaderHeightForWidth:w];
    if (headerH > 0.0f) {
        y = 2.0f;
        self.headerView.hidden = NO;
        self.headerDivider.hidden = NO;
        self.headerView.frame = CGRectMake(0.0f, y, w, headerH);

        CGFloat innerW = MAX(80.0f, w - 32.0f);
        CGFloat hy = 12.0f;
        if (self.menuTitle.length > 0) {
            self.titleLabel.hidden = NO;
            CGSize sz = [self.titleLabel sizeThatFits:CGSizeMake(innerW, 60.0f)];
            self.titleLabel.frame = CGRectMake(16.0f, hy, innerW, ceilf((float)sz.height));
            hy += ceilf((float)sz.height);
        } else {
            self.titleLabel.hidden = YES;
        }
        if (self.menuMessage.length > 0) {
            self.messageLabel.hidden = NO;
            if (self.menuTitle.length > 0) hy += 4.0f;
            CGSize sz = [self.messageLabel sizeThatFits:CGSizeMake(innerW, 80.0f)];
            self.messageLabel.frame = CGRectMake(16.0f, hy, innerW, ceilf((float)sz.height));
        } else {
            self.messageLabel.hidden = YES;
        }
        y += headerH;
        self.headerDivider.frame = CGRectMake(1.0f, y, w - 2.0f, 1.0f);
        y += 1.0f;
    } else {
        self.headerView.hidden = YES;
        self.headerDivider.hidden = YES;
        y = 6.0f;
    }

    CGFloat cancelH = self.cancelAction ? 47.0f : 0.0f;
    CGFloat bottomPad = self.cancelAction ? 4.0f : 8.0f;
    CGFloat tableH = MAX(0.0f, h - y - cancelH - bottomPad);
    self.tableView.frame = CGRectMake(1.0f, y, w - 2.0f, tableH);

    CGFloat totalRowsH = 0.0f;
    for (K93MenuAction *a in self.bodyActions) {
        totalRowsH += [self rowHeightForAction:a];
    }
    BOOL needsScroll = (totalRowsH > tableH + 1.0f);
    self.tableView.scrollEnabled = needsScroll;
    self.tableView.showsVerticalScrollIndicator = needsScroll;
    self.tableView.separatorInset = UIEdgeInsetsMake(0.0f, [self hasAnyActionIcon] ? 36.0f : 16.0f, 0.0f, 16.0f);

    if (self.cancelAction) {
        self.cancelDivider.hidden = NO;
        self.cancelButton.hidden = NO;
        CGFloat cy = h - cancelH - bottomPad;
        self.cancelDivider.frame = CGRectMake(1.0f, cy, w - 2.0f, 1.0f);
        self.cancelButton.frame = CGRectMake(1.0f, cy + 1.0f, w - 2.0f, 46.0f);
        [self.cancelButton setTitle:self.cancelAction.title forState:UIControlStateNormal];
    } else {
        self.cancelDivider.hidden = YES;
        self.cancelButton.hidden = YES;
    }
}

- (void)handleCancelTap:(id)sender {
    (void)sender;
    void (^handler)(void) = [self.cancelAction.handler copy];
    [self dismissOverlayWithCompletion:^{
        if (handler) handler();
    }];
}

#pragma mark - UITableViewDataSource / Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.bodyActions.count;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (indexPath.row < 0 || indexPath.row >= (NSInteger)self.bodyActions.count) return 46.0f;
    return [self rowHeightForAction:self.bodyActions[(NSUInteger)indexPath.row]];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    K93MenuAction *action = self.bodyActions[(NSUInteger)indexPath.row];
    NSString *reuseId = action.isSectionHeader ? @"K93MenuSectionCell"
                                               : (action.subtitle.length > 0 ? @"K93MenuSubCell" : @"K93MenuRowCell");
    K93MenuRowCell *cell = (K93MenuRowCell *)[tableView dequeueReusableCellWithIdentifier:reuseId];
    if (!cell) {
        UITableViewCellStyle cellStyle = action.subtitle.length > 0 ? UITableViewCellStyleSubtitle
                                                                    : UITableViewCellStyleValue1;
        cell = [[K93MenuRowCell alloc] initWithStyle:cellStyle reuseIdentifier:reuseId];
    }

    cell.selectedBackgroundView.backgroundColor = self.theme.activePillFillColor;
    cell.hasLeadingIconColumn = [self hasAnyActionIcon];
    cell.isSectionHeaderRow = action.isSectionHeader;
    cell.hasSubtitleStyle = (action.subtitle.length > 0);

    if (action.isSectionHeader) {
        cell.leadingIconView.image = nil;
        cell.leadingIconView.hidden = YES;
        cell.textLabel.text = action.title;
        cell.textLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:12.0f] ?: [UIFont boldSystemFontOfSize:12.0f];
        cell.textLabel.textColor = self.theme.secondaryOnGlassColor;
        cell.detailTextLabel.text = nil;
        cell.accessoryView = nil;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.userInteractionEnabled = NO;
        [cell setNeedsLayout];
        return cell;
    }

    cell.userInteractionEnabled = action.enabled;
    cell.selectionStyle = action.enabled ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;

    cell.textLabel.text = action.title;
    cell.textLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:15.0f] ?: [UIFont systemFontOfSize:15.0f];
    UIColor *titleColor = (action.style == K93MenuActionStyleDestructive)
                              ? self.theme.destructiveOnGlassColor
                              : self.theme.primaryOnGlassColor;
    if (!action.enabled) {
        titleColor = [titleColor colorWithAlphaComponent:0.45f];
    }
    cell.textLabel.textColor = titleColor;

    if (action.iconName.length > 0) {
        UIColor *iconColor = (action.style == K93MenuActionStyleDestructive)
            ? self.theme.destructiveOnGlassColor
            : (action.checked ? self.theme.accentOnGlassColor : self.theme.secondaryOnGlassColor);
        if (!action.enabled) {
            iconColor = [iconColor colorWithAlphaComponent:0.45f];
        }
        cell.leadingIconView.image = [K93GlassAssetFactory vectorIconNamed:action.iconName size:16.0f color:iconColor];
        cell.leadingIconView.hidden = (cell.leadingIconView.image == nil);
    } else {
        cell.leadingIconView.image = nil;
        cell.leadingIconView.hidden = YES;
    }

    if (action.subtitle.length > 0) {
        cell.detailTextLabel.text = action.subtitle;
        cell.detailTextLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:12.0f] ?: [UIFont systemFontOfSize:12.0f];
        cell.detailTextLabel.textColor = self.theme.secondaryOnGlassColor;
    } else {
        cell.detailTextLabel.text = action.detailText;
        cell.detailTextLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:13.0f] ?: [UIFont systemFontOfSize:13.0f];
        cell.detailTextLabel.textColor = self.theme.secondaryOnGlassColor;
    }

    if (action.checked) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:self.checkmarkImage];
        iv.frame = CGRectMake(0.0f, 0.0f, 16.0f, 16.0f);
        cell.accessoryView = iv;
    } else {
        cell.accessoryView = nil;
    }
    [cell setNeedsLayout];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row < 0 || indexPath.row >= (NSInteger)self.bodyActions.count) return;
    K93MenuAction *action = self.bodyActions[(NSUInteger)indexPath.row];
    if (action.isSectionHeader || !action.enabled) return;

    void (^handler)(void) = [action.handler copy];
    [self dismissOverlayWithCompletion:^{
        if (handler) handler();
    }];
}

@end

#pragma mark - K93AlertButton

@implementation K93AlertButton

+ (instancetype)buttonWithTitle:(NSString *)title
                          style:(K93AlertButtonStyle)style
                        handler:(nullable void (^)(void))handler {
    K93AlertButton *b = [[K93AlertButton alloc] init];
    b.title = title ?: @"OK";
    b.style = style;
    b.handler = handler;
    return b;
}

@end

#pragma mark - K93ThemedAlertController

@interface K93ThemedAlertController ()
@property (nonatomic, strong) NSMutableArray<K93AlertButton *> *mutableButtons;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIScrollView *messageScrollView;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) UIView *buttonDivider;
@property (nonatomic, strong) NSMutableArray<UIButton *> *buttonViews;
@property (nonatomic, strong) NSMutableArray<UIView *> *buttonSeparators;
@end

@implementation K93ThemedAlertController

- (instancetype)initWithTitle:(nullable NSString *)title
                      message:(nullable NSString *)message
                        theme:(nullable K93Theme *)theme {
    self = [super initWithTheme:theme];
    if (self) {
        _alertTitle = [title copy];
        _alertMessage = [message copy];
        _mutableButtons = [NSMutableArray array];
        _buttonViews = [NSMutableArray array];
        _buttonSeparators = [NSMutableArray array];
        _preferredWidth = 360.0f;
    }
    return self;
}

- (NSArray<K93AlertButton *> *)buttons {
    return [self.mutableButtons copy];
}

- (void)addButton:(K93AlertButton *)button {
    if (!button) return;
    [self.mutableButtons addObject:button];
    if (self.isViewLoaded) {
        [self rebuildButtons];
        [self layoutCardContainer];
        [self layoutAlertContents];
    }
}

+ (instancetype)presentAlertFrom:(UIViewController *)presenter
                           title:(nullable NSString *)title
                         message:(nullable NSString *)message
                         buttons:(NSArray<K93AlertButton *> *)buttons
                           theme:(nullable K93Theme *)theme {
    K93ThemedAlertController *alert = [[K93ThemedAlertController alloc] initWithTitle:title message:message theme:theme];
    for (K93AlertButton *b in buttons) {
        [alert addButton:b];
    }
    if (alert.buttons.count == 0) {
        [alert addButton:[K93AlertButton buttonWithTitle:@"OK" style:K93AlertButtonStylePrimary handler:nil]];
    }
    [alert presentFromViewController:presenter];
    return alert;
}

+ (instancetype)presentNoticeFrom:(UIViewController *)presenter
                            title:(nullable NSString *)title
                          message:(nullable NSString *)message
                          okTitle:(nullable NSString *)okTitle
                            theme:(nullable K93Theme *)theme
                       completion:(nullable void (^)(void))completion {
    NSString *ok = (okTitle.length > 0) ? okTitle : @"OK";
    K93AlertButton *btn = [K93AlertButton buttonWithTitle:ok style:K93AlertButtonStylePrimary handler:completion];
    return [self presentAlertFrom:presenter title:title message:message buttons:@[btn] theme:theme];
}

+ (instancetype)presentConfirmFrom:(UIViewController *)presenter
                             title:(nullable NSString *)title
                           message:(nullable NSString *)message
                      confirmTitle:(NSString *)confirmTitle
                       destructive:(BOOL)destructive
                       cancelTitle:(nullable NSString *)cancelTitle
                             theme:(nullable K93Theme *)theme
                         onConfirm:(nullable void (^)(void))onConfirm {
    NSString *cancelStr = (cancelTitle.length > 0) ? cancelTitle : @"Cancel";
    K93AlertButton *cancelBtn = [K93AlertButton buttonWithTitle:cancelStr style:K93AlertButtonStyleCancel handler:nil];
    K93AlertButton *confirmBtn = [K93AlertButton buttonWithTitle:(confirmTitle.length > 0 ? confirmTitle : @"Confirm")
                                                           style:(destructive ? K93AlertButtonStyleDestructive : K93AlertButtonStylePrimary)
                                                         handler:onConfirm];
    return [self presentAlertFrom:presenter title:title message:message buttons:@[cancelBtn, confirmBtn] theme:theme];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:17.0f] ?: [UIFont boldSystemFontOfSize:17.0f];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.numberOfLines = 0;
    self.titleLabel.text = self.alertTitle;
    [self.cardContainerView addSubview:self.titleLabel];

    self.messageScrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.messageScrollView.backgroundColor = [UIColor clearColor];
    self.messageScrollView.showsHorizontalScrollIndicator = NO;
    [self.cardContainerView addSubview:self.messageScrollView];

    self.messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.messageLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
    self.messageLabel.textAlignment = NSTextAlignmentCenter;
    self.messageLabel.numberOfLines = 0;
    self.messageLabel.text = self.alertMessage;
    [self.messageScrollView addSubview:self.messageLabel];

    self.buttonDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.cardContainerView addSubview:self.buttonDivider];

    [self rebuildButtons];
    [self applyTheme:self.theme];
}

- (BOOL)usesHorizontalButtonRow {
    if (self.mutableButtons.count != 2) return NO;
    K93AlertButton *b0 = self.mutableButtons[0];
    K93AlertButton *b1 = self.mutableButtons[1];
    return (b0.title.length <= 16 && b1.title.length <= 16);
}

- (void)rebuildButtons {
    for (UIButton *b in self.buttonViews) {
        [b removeFromSuperview];
    }
    [self.buttonViews removeAllObjects];
    for (UIView *s in self.buttonSeparators) {
        [s removeFromSuperview];
    }
    [self.buttonSeparators removeAllObjects];

    NSUInteger count = self.mutableButtons.count;
    for (NSUInteger i = 0; i < count; i++) {
        K93AlertButton *model = self.mutableButtons[i];
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = (NSInteger)i;
        [btn setTitle:model.title forState:UIControlStateNormal];
        BOOL bold = (model.style == K93AlertButtonStylePrimary || model.style == K93AlertButtonStyleDestructive);
        btn.titleLabel.font = bold
            ? ([UIFont fontWithName:@"HelveticaNeue-Bold" size:15.0f] ?: [UIFont boldSystemFontOfSize:15.0f])
            : ([UIFont fontWithName:@"HelveticaNeue-Medium" size:15.0f] ?: [UIFont systemFontOfSize:15.0f]);
        [btn addTarget:self action:@selector(handleAlertButtonTap:) forControlEvents:UIControlEventTouchUpInside];
        [self.cardContainerView addSubview:btn];
        [self.buttonViews addObject:btn];

        if (i + 1 < count) {
            UIView *sep = [[UIView alloc] initWithFrame:CGRectZero];
            [self.cardContainerView addSubview:sep];
            [self.buttonSeparators addObject:sep];
        }
    }
    [self applyButtonStyles];
}

- (void)applyButtonStyles {
    UIImage *primaryBg = k93_solidButtonImage(self.theme.accentOnGlassColor, nil, 10.0f);
    UIImage *primaryHl = k93_solidButtonImage([self.theme.accentOnGlassColor colorWithAlphaComponent:0.80f], nil, 10.0f);
    UIImage *subtleHl = k93_solidButtonImage(self.theme.activePillFillColor, nil, 10.0f);

    NSUInteger count = MIN(self.mutableButtons.count, self.buttonViews.count);
    for (NSUInteger i = 0; i < count; i++) {
        K93AlertButton *model = self.mutableButtons[i];
        UIButton *btn = self.buttonViews[i];
        if (model.style == K93AlertButtonStylePrimary) {
            [btn setBackgroundImage:primaryBg forState:UIControlStateNormal];
            [btn setBackgroundImage:primaryHl forState:UIControlStateHighlighted];
            [btn setTitleColor:self.theme.onAccentButtonColor forState:UIControlStateNormal];
        } else if (model.style == K93AlertButtonStyleDestructive) {
            [btn setBackgroundImage:nil forState:UIControlStateNormal];
            [btn setBackgroundImage:subtleHl forState:UIControlStateHighlighted];
            [btn setTitleColor:self.theme.destructiveOnGlassColor forState:UIControlStateNormal];
        } else if (model.style == K93AlertButtonStyleCancel) {
            [btn setBackgroundImage:nil forState:UIControlStateNormal];
            [btn setBackgroundImage:subtleHl forState:UIControlStateHighlighted];
            [btn setTitleColor:self.theme.secondaryOnGlassColor forState:UIControlStateNormal];
        } else {
            [btn setBackgroundImage:nil forState:UIControlStateNormal];
            [btn setBackgroundImage:subtleHl forState:UIControlStateHighlighted];
            [btn setTitleColor:self.theme.primaryOnGlassColor forState:UIControlStateNormal];
        }
    }
    for (UIView *sep in self.buttonSeparators) {
        sep.backgroundColor = self.theme.hairlineColor;
    }
}

- (void)applyTheme:(K93Theme *)theme {
    [super applyTheme:theme];
    if (!self.isViewLoaded) return;
    self.titleLabel.textColor = self.theme.primaryOnGlassColor;
    self.messageLabel.textColor = self.theme.secondaryOnGlassColor;
    self.buttonDivider.backgroundColor = self.theme.hairlineColor;
    self.messageScrollView.indicatorStyle = self.theme.isDark ? UIScrollViewIndicatorStyleWhite : UIScrollViewIndicatorStyleBlack;
    [self applyButtonStyles];
}

- (CGRect)targetCardFrameForContainerBounds:(CGRect)bounds keyboardOverlap:(CGFloat)keyboardOverlap {
    CGFloat w = floorf((float)MIN(self.preferredWidth, bounds.size.width - 32.0f));
    CGFloat innerW = MAX(100.0f, w - 40.0f);

    CGFloat topH = 20.0f;
    if (self.alertTitle.length > 0) {
        CGSize sz = [self.titleLabel sizeThatFits:CGSizeMake(innerW, 120.0f)];
        topH += ceilf((float)sz.height);
    }
    CGFloat msgH = 0.0f;
    if (self.alertMessage.length > 0) {
        if (self.alertTitle.length > 0) topH += 8.0f;
        CGSize sz = [self.messageLabel sizeThatFits:CGSizeMake(innerW, 1200.0f)];
        msgH = MIN(ceilf((float)sz.height), 260.0f);
        topH += msgH;
    }
    topH += 20.0f;

    BOOL horiz = [self usesHorizontalButtonRow];
    NSUInteger count = MAX((NSUInteger)1, self.mutableButtons.count);
    CGFloat btnAreaH = horiz ? (12.0f + 44.0f + 12.0f) : (10.0f + (CGFloat)count * 46.0f + (CGFloat)(count - 1) * 8.0f + 12.0f);
    CGFloat maxH = floorf((float)(bounds.size.height - keyboardOverlap - 56.0f));
    CGFloat h = floorf((float)MIN(topH + 1.0f + btnAreaH, maxH));
    CGFloat availH = MAX(h + 24.0f, bounds.size.height - keyboardOverlap);
    CGFloat x = floorf((float)((bounds.size.width - w) * 0.5f));
    CGFloat y = floorf((float)MAX(28.0f, (availH - h) * 0.5f));
    return CGRectMake(x, y, w, h);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutAlertContents];
}

- (void)layoutAlertContents {
    if (!self.isViewLoaded) return;
    CGRect b = self.cardContainerView.bounds;
    CGFloat w = b.size.width;
    CGFloat h = b.size.height;
    CGFloat innerW = MAX(100.0f, w - 40.0f);

    BOOL horiz = [self usesHorizontalButtonRow];
    NSUInteger count = self.buttonViews.count;
    CGFloat btnAreaH = (count == 0) ? 0.0f
                                    : (horiz ? 68.0f : (10.0f + (CGFloat)count * 46.0f + (CGFloat)(count - 1) * 8.0f + 12.0f));

    CGFloat y = 20.0f;
    if (self.alertTitle.length > 0) {
        self.titleLabel.hidden = NO;
        CGSize sz = [self.titleLabel sizeThatFits:CGSizeMake(innerW, 120.0f)];
        self.titleLabel.frame = CGRectMake(20.0f, y, innerW, ceilf((float)sz.height));
        y += ceilf((float)sz.height);
    } else {
        self.titleLabel.hidden = YES;
    }

    CGFloat dividerY = h - btnAreaH - 1.0f;
    if (self.alertMessage.length > 0) {
        self.messageScrollView.hidden = NO;
        if (self.alertTitle.length > 0) y += 8.0f;
        CGFloat availMsgH = MAX(20.0f, dividerY - y - 16.0f);
        CGSize fullSz = [self.messageLabel sizeThatFits:CGSizeMake(innerW, 2000.0f)];
        CGFloat fullH = ceilf((float)fullSz.height);
        self.messageScrollView.frame = CGRectMake(20.0f, y, innerW, MIN(availMsgH, fullH));
        self.messageLabel.frame = CGRectMake(0.0f, 0.0f, innerW, fullH);
        self.messageScrollView.contentSize = CGSizeMake(innerW, fullH);
        self.messageScrollView.scrollEnabled = (fullH > availMsgH + 1.0f);
    } else {
        self.messageScrollView.hidden = YES;
    }

    self.buttonDivider.frame = CGRectMake(1.0f, dividerY, w - 2.0f, 1.0f);

    CGFloat by = dividerY + 1.0f;
    if (horiz && count == 2) {
        CGFloat pad = 16.0f;
        CGFloat gap = 12.0f;
        CGFloat bw = floorf((float)((w - pad * 2.0f - gap) * 0.5f));
        self.buttonViews[0].frame = CGRectMake(pad, by + 12.0f, bw, 44.0f);
        self.buttonViews[1].frame = CGRectMake(pad + bw + gap, by + 12.0f, w - pad * 2.0f - bw - gap, 44.0f);
        for (UIView *sep in self.buttonSeparators) {
            sep.hidden = YES;
        }
    } else {
        CGFloat pad = 16.0f;
        CGFloat curY = by + 10.0f;
        for (NSUInteger i = 0; i < count; i++) {
            self.buttonViews[i].frame = CGRectMake(pad, curY, w - pad * 2.0f, 46.0f);
            curY += 46.0f;
            if (i < self.buttonSeparators.count) {
                UIView *sep = self.buttonSeparators[i];
                sep.hidden = NO;
                sep.frame = CGRectMake(pad, curY + 3.0f, w - pad * 2.0f, 1.0f);
            }
            curY += 8.0f;
        }
    }
}

- (void)handleAlertButtonTap:(UIButton *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || idx >= (NSInteger)self.mutableButtons.count) return;
    K93AlertButton *model = self.mutableButtons[(NSUInteger)idx];
    void (^handler)(void) = [model.handler copy];
    [self dismissOverlayWithCompletion:^{
        if (handler) handler();
    }];
}

@end

#pragma mark - K93PromptFieldConfig

@implementation K93PromptFieldConfig

- (instancetype)init {
    self = [super init];
    if (self) {
        _keyboardType = UIKeyboardTypeDefault;
        _autocapitalizationType = UITextAutocapitalizationTypeSentences;
        _autocorrectionType = UITextAutocorrectionTypeDefault;
        _secureTextEntry = NO;
        _clearButtonMode = UITextFieldViewModeWhileEditing;
    }
    return self;
}

+ (instancetype)fieldWithPlaceholder:(nullable NSString *)placeholder
                         initialText:(nullable NSString *)initialText
                        keyboardType:(UIKeyboardType)keyboardType {
    K93PromptFieldConfig *cfg = [[K93PromptFieldConfig alloc] init];
    cfg.placeholder = placeholder;
    cfg.initialText = initialText;
    cfg.keyboardType = keyboardType;
    if (keyboardType == UIKeyboardTypeURL || keyboardType == UIKeyboardTypeEmailAddress ||
        keyboardType == UIKeyboardTypeNumberPad || keyboardType == UIKeyboardTypeDecimalPad) {
        cfg.autocapitalizationType = UITextAutocapitalizationTypeNone;
        cfg.autocorrectionType = UITextAutocorrectionTypeNo;
    }
    return cfg;
}

@end

#pragma mark - K93ThemedPromptController

@interface K93ThemedPromptController () <UITextFieldDelegate>
@property (nonatomic, copy) NSArray<K93PromptFieldConfig *> *fieldConfigs;
@property (nonatomic, strong) NSMutableArray<UILabel *> *fieldLabels;
@property (nonatomic, strong) NSMutableArray<UITextField *> *mutableTextFields;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) UIView *buttonDivider;
@property (nonatomic, strong) UIButton *cancelButton;
@property (nonatomic, strong) UIButton *confirmButton;
@property (nonatomic, assign) BOOL didFocusFirstField;
@end

@implementation K93ThemedPromptController

- (instancetype)initWithTitle:(nullable NSString *)title
                      message:(nullable NSString *)message
                       fields:(NSArray<K93PromptFieldConfig *> *)fields
                 confirmTitle:(nullable NSString *)confirmTitle
                  cancelTitle:(nullable NSString *)cancelTitle
                        theme:(nullable K93Theme *)theme {
    self = [super initWithTheme:theme];
    if (self) {
        _promptTitle = [title copy];
        _promptMessage = [message copy];
        if (fields.count > 2) {
            _fieldConfigs = [[fields subarrayWithRange:NSMakeRange(0, 2)] copy];
        } else if (fields.count == 0) {
            _fieldConfigs = @[[K93PromptFieldConfig fieldWithPlaceholder:nil initialText:nil keyboardType:UIKeyboardTypeDefault]];
        } else {
            _fieldConfigs = [fields copy];
        }
        _confirmTitle = (confirmTitle.length > 0) ? [confirmTitle copy] : @"OK";
        _cancelTitle = (cancelTitle.length > 0) ? [cancelTitle copy] : @"Cancel";
        _preferredWidth = 380.0f;
        _fieldLabels = [NSMutableArray array];
        _mutableTextFields = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc {
    for (UITextField *tf in _mutableTextFields) {
        tf.delegate = nil;
    }
}

- (NSArray<UITextField *> *)textFields {
    return [self.mutableTextFields copy];
}

+ (instancetype)presentPromptFrom:(UIViewController *)presenter
                            title:(nullable NSString *)title
                          message:(nullable NSString *)message
                      placeholder:(nullable NSString *)placeholder
                      initialText:(nullable NSString *)initialText
                     keyboardType:(UIKeyboardType)keyboardType
                     confirmTitle:(nullable NSString *)confirmTitle
                            theme:(nullable K93Theme *)theme
                         onSubmit:(void (^)(NSString *value))onSubmit {
    K93PromptFieldConfig *cfg = [K93PromptFieldConfig fieldWithPlaceholder:placeholder
                                                               initialText:initialText
                                                              keyboardType:keyboardType];
    K93ThemedPromptController *prompt = [[K93ThemedPromptController alloc] initWithTitle:title
                                                                                 message:message
                                                                                  fields:@[cfg]
                                                                            confirmTitle:confirmTitle
                                                                             cancelTitle:@"Cancel"
                                                                                   theme:theme];
    prompt.onSubmit = ^(NSArray<NSString *> *values) {
        if (onSubmit) {
            onSubmit(values.count > 0 ? values[0] : @"");
        }
    };
    [prompt presentFromViewController:presenter];
    return prompt;
}

+ (instancetype)presentTwoFieldPromptFrom:(UIViewController *)presenter
                                    title:(nullable NSString *)title
                                  message:(nullable NSString *)message
                               firstField:(K93PromptFieldConfig *)firstField
                              secondField:(K93PromptFieldConfig *)secondField
                             confirmTitle:(nullable NSString *)confirmTitle
                                    theme:(nullable K93Theme *)theme
                                 onSubmit:(void (^)(NSString *firstValue, NSString *secondValue))onSubmit {
    K93PromptFieldConfig *f1 = firstField ?: [K93PromptFieldConfig fieldWithPlaceholder:nil initialText:nil keyboardType:UIKeyboardTypeDefault];
    K93PromptFieldConfig *f2 = secondField ?: [K93PromptFieldConfig fieldWithPlaceholder:nil initialText:nil keyboardType:UIKeyboardTypeDefault];
    K93ThemedPromptController *prompt = [[K93ThemedPromptController alloc] initWithTitle:title
                                                                                 message:message
                                                                                  fields:@[f1, f2]
                                                                            confirmTitle:confirmTitle
                                                                             cancelTitle:@"Cancel"
                                                                                   theme:theme];
    prompt.onSubmit = ^(NSArray<NSString *> *values) {
        if (onSubmit) {
            NSString *v1 = values.count > 0 ? values[0] : @"";
            NSString *v2 = values.count > 1 ? values[1] : @"";
            onSubmit(v1, v2);
        }
    };
    [prompt presentFromViewController:presenter];
    return prompt;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:17.0f] ?: [UIFont boldSystemFontOfSize:17.0f];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.numberOfLines = 0;
    self.titleLabel.text = self.promptTitle;
    [self.cardContainerView addSubview:self.titleLabel];

    self.messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.messageLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
    self.messageLabel.textAlignment = NSTextAlignmentCenter;
    self.messageLabel.numberOfLines = 0;
    self.messageLabel.text = self.promptMessage;
    [self.cardContainerView addSubview:self.messageLabel];

    NSUInteger count = self.fieldConfigs.count;
    for (NSUInteger i = 0; i < count; i++) {
        K93PromptFieldConfig *cfg = self.fieldConfigs[i];

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
        lbl.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:12.0f] ?: [UIFont systemFontOfSize:12.0f];
        lbl.text = cfg.label;
        lbl.hidden = (cfg.label.length == 0);
        [self.cardContainerView addSubview:lbl];
        [self.fieldLabels addObject:lbl];

        UITextField *tf = [[UITextField alloc] initWithFrame:CGRectZero];
        tf.tag = (NSInteger)i;
        tf.delegate = self;
        tf.font = [UIFont fontWithName:@"HelveticaNeue" size:15.0f] ?: [UIFont systemFontOfSize:15.0f];
        tf.borderStyle = UITextBorderStyleNone;
        tf.layer.cornerRadius = 8.0f;
        tf.layer.borderWidth = 1.0f;
        tf.leftView = [[UIView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 10.0f, 44.0f)];
        tf.leftViewMode = UITextFieldViewModeAlways;
        tf.rightView = [[UIView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 8.0f, 44.0f)];
        tf.rightViewMode = UITextFieldViewModeUnlessEditing;
        tf.text = cfg.initialText;
        tf.keyboardType = cfg.keyboardType;
        tf.autocapitalizationType = cfg.autocapitalizationType;
        tf.autocorrectionType = cfg.autocorrectionType;
        tf.secureTextEntry = cfg.secureTextEntry;
        tf.clearButtonMode = cfg.clearButtonMode;
        tf.returnKeyType = (i + 1 < count) ? UIReturnKeyNext : UIReturnKeyDone;
        tf.keyboardAppearance = self.theme.isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
        [self.cardContainerView addSubview:tf];
        [self.mutableTextFields addObject:tf];
    }

    self.buttonDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.cardContainerView addSubview:self.buttonDivider];

    self.cancelButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.cancelButton setTitle:self.cancelTitle forState:UIControlStateNormal];
    self.cancelButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:15.0f] ?: [UIFont systemFontOfSize:15.0f];
    [self.cancelButton addTarget:self action:@selector(handleCancelTap:) forControlEvents:UIControlEventTouchUpInside];
    [self.cardContainerView addSubview:self.cancelButton];

    self.confirmButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.confirmButton setTitle:self.confirmTitle forState:UIControlStateNormal];
    self.confirmButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:15.0f] ?: [UIFont boldSystemFontOfSize:15.0f];
    [self.confirmButton addTarget:self action:@selector(handleConfirmTap:) forControlEvents:UIControlEventTouchUpInside];
    [self.cardContainerView addSubview:self.confirmButton];

    [self applyTheme:self.theme];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!self.didFocusFirstField && self.mutableTextFields.count > 0 && self.view.window != nil) {
        self.didFocusFirstField = YES;
        [self.mutableTextFields[0] becomeFirstResponder];
    }
}

- (void)applyTheme:(K93Theme *)theme {
    [super applyTheme:theme];
    if (!self.isViewLoaded) return;

    self.titleLabel.textColor = self.theme.primaryOnGlassColor;
    self.messageLabel.textColor = self.theme.secondaryOnGlassColor;
    self.buttonDivider.backgroundColor = self.theme.hairlineColor;

    UIKeyboardAppearance kbApp = self.theme.isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    UIColor *fieldBg = self.theme.isEInk
        ? [UIColor whiteColor]
        : (self.theme.isDark ? [UIColor colorWithWhite:1.0f alpha:0.08f] : [UIColor colorWithWhite:0.0f alpha:0.05f]);
    UIColor *fieldBorder = self.theme.isEInk ? [UIColor blackColor] : self.theme.hairlineColor;

    for (NSUInteger i = 0; i < self.mutableTextFields.count; i++) {
        UITextField *tf = self.mutableTextFields[i];
        K93PromptFieldConfig *cfg = self.fieldConfigs[i];
        UILabel *lbl = self.fieldLabels[i];
        lbl.textColor = self.theme.secondaryOnGlassColor;

        tf.keyboardAppearance = kbApp;
        tf.textColor = self.theme.primaryOnGlassColor;
        tf.tintColor = self.theme.accentOnGlassColor;
        tf.backgroundColor = fieldBg;
        tf.layer.borderColor = fieldBorder.CGColor;
        if (cfg.placeholder.length > 0) {
            tf.attributedPlaceholder = [[NSAttributedString alloc] initWithString:cfg.placeholder
                                                                       attributes:@{
                NSForegroundColorAttributeName: self.theme.secondaryOnGlassColor
            }];
        } else {
            tf.attributedPlaceholder = nil;
        }
    }

    UIImage *subtleHl = k93_solidButtonImage(self.theme.activePillFillColor, nil, 10.0f);
    [self.cancelButton setTitleColor:self.theme.secondaryOnGlassColor forState:UIControlStateNormal];
    [self.cancelButton setBackgroundImage:subtleHl forState:UIControlStateHighlighted];

    if (self.destructiveConfirm) {
        UIImage *destrBg = k93_solidButtonImage(self.theme.destructiveOnGlassColor, nil, 10.0f);
        [self.confirmButton setBackgroundImage:destrBg forState:UIControlStateNormal];
        [self.confirmButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else {
        UIImage *primaryBg = k93_solidButtonImage(self.theme.accentOnGlassColor, nil, 10.0f);
        UIImage *primaryHl = k93_solidButtonImage([self.theme.accentOnGlassColor colorWithAlphaComponent:0.80f], nil, 10.0f);
        [self.confirmButton setBackgroundImage:primaryBg forState:UIControlStateNormal];
        [self.confirmButton setBackgroundImage:primaryHl forState:UIControlStateHighlighted];
        [self.confirmButton setTitleColor:self.theme.onAccentButtonColor forState:UIControlStateNormal];
    }
}

- (CGRect)targetCardFrameForContainerBounds:(CGRect)bounds keyboardOverlap:(CGFloat)keyboardOverlap {
    CGFloat w = floorf((float)MIN(self.preferredWidth, bounds.size.width - 32.0f));
    CGFloat innerW = MAX(120.0f, w - 40.0f);

    CGFloat h = 20.0f;
    if (self.promptTitle.length > 0) {
        CGSize sz = [self.titleLabel sizeThatFits:CGSizeMake(innerW, 80.0f)];
        h += ceilf((float)sz.height);
    }
    if (self.promptMessage.length > 0) {
        if (self.promptTitle.length > 0) h += 6.0f;
        CGSize sz = [self.messageLabel sizeThatFits:CGSizeMake(innerW, 120.0f)];
        h += ceilf((float)sz.height);
    }
    h += 14.0f;

    for (NSUInteger i = 0; i < self.fieldConfigs.count; i++) {
        if (i > 0) h += 10.0f;
        if (self.fieldConfigs[i].label.length > 0) {
            h += 18.0f;
        }
        h += 44.0f;
    }
    h += 18.0f + 1.0f + 68.0f; /* bottom pad + divider + button row */

    CGFloat availH = MAX(h + 24.0f, bounds.size.height - keyboardOverlap);
    CGFloat x = floorf((float)((bounds.size.width - w) * 0.5f));
    CGFloat y = floorf((float)MAX(28.0f, (availH - h) * 0.5f));
    return CGRectMake(x, y, w, floorf((float)h));
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutPromptContents];
}

- (void)layoutPromptContents {
    if (!self.isViewLoaded) return;
    CGRect b = self.cardContainerView.bounds;
    CGFloat w = b.size.width;
    CGFloat h = b.size.height;
    CGFloat innerW = MAX(120.0f, w - 40.0f);
    CGFloat y = 20.0f;

    if (self.promptTitle.length > 0) {
        self.titleLabel.hidden = NO;
        CGSize sz = [self.titleLabel sizeThatFits:CGSizeMake(innerW, 80.0f)];
        self.titleLabel.frame = CGRectMake(20.0f, y, innerW, ceilf((float)sz.height));
        y += ceilf((float)sz.height);
    } else {
        self.titleLabel.hidden = YES;
    }

    if (self.promptMessage.length > 0) {
        self.messageLabel.hidden = NO;
        if (self.promptTitle.length > 0) y += 6.0f;
        CGSize sz = [self.messageLabel sizeThatFits:CGSizeMake(innerW, 120.0f)];
        self.messageLabel.frame = CGRectMake(20.0f, y, innerW, ceilf((float)sz.height));
        y += ceilf((float)sz.height);
    } else {
        self.messageLabel.hidden = YES;
    }
    y += 14.0f;

    for (NSUInteger i = 0; i < self.mutableTextFields.count; i++) {
        if (i > 0) y += 10.0f;
        UILabel *lbl = self.fieldLabels[i];
        if (!lbl.hidden) {
            lbl.frame = CGRectMake(20.0f, y, innerW, 16.0f);
            y += 18.0f;
        }
        UITextField *tf = self.mutableTextFields[i];
        tf.frame = CGRectMake(20.0f, y, innerW, 44.0f);
        y += 44.0f;
    }

    CGFloat dividerY = h - 69.0f;
    self.buttonDivider.frame = CGRectMake(1.0f, dividerY, w - 2.0f, 1.0f);

    CGFloat pad = 16.0f;
    CGFloat gap = 12.0f;
    CGFloat bw = floorf((float)((w - pad * 2.0f - gap) * 0.5f));
    self.cancelButton.frame = CGRectMake(pad, dividerY + 13.0f, bw, 44.0f);
    self.confirmButton.frame = CGRectMake(pad + bw + gap, dividerY + 13.0f, w - pad * 2.0f - bw - gap, 44.0f);
}

- (void)handleCancelTap:(id)sender {
    (void)sender;
    void (^cancelBlock)(void) = [self.onCancel copy];
    [self dismissOverlayWithCompletion:^{
        if (cancelBlock) cancelBlock();
    }];
}

- (void)handleConfirmTap:(id)sender {
    (void)sender;
    NSMutableArray<NSString *> *values = [NSMutableArray arrayWithCapacity:self.mutableTextFields.count];
    for (UITextField *tf in self.mutableTextFields) {
        [values addObject:tf.text ?: @""];
    }
    void (^submitBlock)(NSArray<NSString *> *) = [self.onSubmit copy];
    [self dismissOverlayWithCompletion:^{
        if (submitBlock) submitBlock(values);
    }];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    NSUInteger idx = (NSUInteger)textField.tag;
    if (idx + 1 < self.mutableTextFields.count) {
        [self.mutableTextFields[idx + 1] becomeFirstResponder];
    } else {
        [self handleConfirmTap:textField];
    }
    return YES;
}

@end

#pragma mark - K93WheelRollerView

static const CGFloat kK93WheelRollerRowHeight = 36.0f;
static NSString * const kK93WheelRollerCellReuseID = @"K93WheelRollerCell";

@interface K93WheelRollerCell : UITableViewCell
@property (nonatomic, strong, readonly) UILabel *valueLabel;
@property (nonatomic, assign) NSInteger rowIndex;
@property (nonatomic, assign) NSInteger styleBucket;
@end

@implementation K93WheelRollerCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(nullable NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.contentView.backgroundColor = [UIColor clearColor];
        self.contentView.opaque = NO;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _rowIndex = -1;
        _styleBucket = -1;

        _valueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _valueLabel.textAlignment = NSTextAlignmentCenter;
        _valueLabel.backgroundColor = [UIColor clearColor];
        _valueLabel.opaque = NO;
        _valueLabel.numberOfLines = 1;
        _valueLabel.adjustsFontSizeToFitWidth = YES;
        _valueLabel.minimumScaleFactor = 0.8f;
        [self.contentView addSubview:_valueLabel];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.rowIndex = -1;
    self.styleBucket = -1;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.contentView.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.contentView.bounds));
    if (w < 16.0f || h < 8.0f) return;
    self.valueLabel.frame = CGRectMake(8.0f, 0.0f, MAX(16.0f, w - 16.0f), h);
}

@end

@interface K93WheelRollerView () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong, readwrite) UITableView *tableView;
@property (nonatomic, strong, readwrite) UIView *pickerSelectionHighlightView;
@property (nonatomic, assign, readwrite) NSInteger selectedRow;
@property (nonatomic, assign) NSInteger cachedRowCount;
@property (nonatomic, assign) CGFloat lastLayoutHeight;
@property (nonatomic, assign) BOOL suppressScrollCallbacks;
@property (nonatomic, assign) BOOL isProgrammaticAnimatedScroll;
@property (nonatomic, assign) CFTimeInterval lastTickSoundTime;
@property (nonatomic, strong) UIFont *centerRowFont;
@property (nonatomic, strong) UIFont *adjacentRowFont;
@property (nonatomic, strong) UIFont *outerRowFont;
@property (nonatomic, strong) UIColor *centerRowColor;
@property (nonatomic, strong) UIColor *secondaryRowColor;
@end

@implementation K93WheelRollerView

- (instancetype)initWithFrame:(CGRect)frame theme:(nullable K93Theme *)theme {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.clipsToBounds = YES;

        _theme = theme ?: [K93Theme currentGlobalTheme];
        _selectedRow = 0;
        _cachedRowCount = 0;
        _lastLayoutHeight = -1.0f;
        _soundFeedbackEnabled = YES;

        _centerRowFont = [UIFont fontWithName:@"HelveticaNeue-Bold" size:19.0f]
            ?: [UIFont boldSystemFontOfSize:19.0f];
        _adjacentRowFont = [UIFont fontWithName:@"HelveticaNeue" size:16.0f]
            ?: [UIFont systemFontOfSize:16.0f];
        _outerRowFont = [UIFont fontWithName:@"HelveticaNeue" size:14.0f]
            ?: [UIFont systemFontOfSize:14.0f];

        _pickerSelectionHighlightView = [[UIView alloc] initWithFrame:CGRectZero];
        _pickerSelectionHighlightView.userInteractionEnabled = NO;
        _pickerSelectionHighlightView.layer.cornerRadius = 9.0f;
        _pickerSelectionHighlightView.layer.borderWidth = 0.75f;
        [self addSubview:_pickerSelectionHighlightView];

        _tableView = [[UITableView alloc] initWithFrame:self.bounds style:UITableViewStylePlain];
        _tableView.backgroundColor = [UIColor clearColor];
        _tableView.backgroundView = nil;
        _tableView.opaque = NO;
        _tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
        _tableView.showsVerticalScrollIndicator = NO;
        _tableView.showsHorizontalScrollIndicator = NO;
        _tableView.decelerationRate = UIScrollViewDecelerationRateFast;
        _tableView.rowHeight = kK93WheelRollerRowHeight;
        _tableView.estimatedRowHeight = 0.0f;
        _tableView.estimatedSectionHeaderHeight = 0.0f;
        _tableView.estimatedSectionFooterHeight = 0.0f;
        _tableView.sectionHeaderHeight = 0.0f;
        _tableView.sectionFooterHeight = 0.0f;
        _tableView.tableHeaderView = nil;
        _tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
        _tableView.scrollsToTop = NO;
        _tableView.bounces = YES;
        _tableView.allowsSelection = YES;
        _tableView.allowsMultipleSelection = NO;
        _tableView.dataSource = self;
        _tableView.delegate = self;
        [self addSubview:_tableView];

        [self syncTableGeometryToCurrentBounds];
        [self applyTheme:_theme];
    }
    return self;
}

- (instancetype)initWithFrame:(CGRect)frame {
    return [self initWithFrame:frame theme:nil];
}

- (void)dealloc {
    _tableView.dataSource = nil;
    _tableView.delegate = nil;
}

- (CGFloat)rowHeight {
    return kK93WheelRollerRowHeight;
}

- (void)setDataSource:(nullable id<K93WheelRollerViewDataSource>)dataSource {
    if (_dataSource == dataSource) return;
    _dataSource = dataSource;
    if (_dataSource != nil) {
        [self reloadData];
    } else {
        self.cachedRowCount = 0;
    }
}

- (CGFloat)topInsetForHeight:(CGFloat)height {
    return MAX(0.0f, floorf((float)((height - kK93WheelRollerRowHeight) * 0.5f)));
}

- (CGFloat)bottomInsetForHeight:(CGFloat)height {
    CGFloat top = [self topInsetForHeight:height];
    return MAX(0.0f, floorf((float)(height - kK93WheelRollerRowHeight - top)));
}

- (NSInteger)clampedRow:(NSInteger)row {
    if (self.cachedRowCount <= 0) return 0;
    if (row < 0) return 0;
    if (row >= self.cachedRowCount) return self.cachedRowCount - 1;
    return row;
}

- (CGFloat)contentOffsetYForRow:(NSInteger)row {
    NSInteger clamped = [self clampedRow:row];
    CGFloat topInset = self.tableView.contentInset.top;
    return (CGFloat)clamped * kK93WheelRollerRowHeight - topInset;
}

- (NSInteger)nearestRowForContentOffsetY:(CGFloat)offsetY {
    if (self.cachedRowCount <= 0) return 0;
    CGFloat topInset = self.tableView.contentInset.top;
    CGFloat rawRow = roundf((float)((offsetY + topInset) / kK93WheelRollerRowHeight));
    return [self clampedRow:(NSInteger)rawRow];
}

- (NSInteger)currentVisualCenterRow {
    if (self.cachedRowCount <= 0) return 0;
    if (CGRectGetHeight(self.bounds) < kK93WheelRollerRowHeight) {
        return [self clampedRow:self.selectedRow];
    }
    return [self nearestRowForContentOffsetY:self.tableView.contentOffset.y];
}

- (void)playTickSoundIfAllowed {
    if (!self.soundFeedbackEnabled || self.window == nil) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - self.lastTickSoundTime < 0.035) return;
    self.lastTickSoundTime = now;
    AudioServicesPlaySystemSound((SystemSoundID)1157);
}

- (void)applyTheme:(K93Theme *)theme {
    self.theme = theme ?: [K93Theme currentGlobalTheme];

    self.centerRowColor = self.theme.primaryOnGlassColor ?: [UIColor blackColor];
    self.secondaryRowColor = self.theme.secondaryOnGlassColor ?: [UIColor grayColor];

    self.pickerSelectionHighlightView.backgroundColor = self.theme.activePillFillColor;
    self.pickerSelectionHighlightView.layer.borderWidth = self.theme.isEInk ? 1.0f : 0.75f;
    self.pickerSelectionHighlightView.layer.borderColor =
        (self.theme.isEInk ? [UIColor blackColor] : [self.theme.primaryOnGlassColor colorWithAlphaComponent:0.18f]).CGColor;

    [self updateVisibleCellStylesForCenterRow:[self currentVisualCenterRow] force:YES];
}

- (void)applyStyleToCell:(K93WheelRollerCell *)cell
                  forRow:(NSInteger)row
             centeredRow:(NSInteger)centerRow
                   force:(BOOL)force {
    if (!cell) return;
    NSInteger dist = labs((long)(row - centerRow));
    NSInteger bucket = (dist == 0) ? 0 : ((dist == 1) ? 1 : 2);
    if (!force && cell.styleBucket == bucket) {
        return;
    }
    cell.styleBucket = bucket;
    UILabel *lbl = cell.valueLabel;
    if (bucket == 0) {
        lbl.font = self.centerRowFont;
        lbl.textColor = self.centerRowColor;
        lbl.alpha = 1.0f;
    } else if (bucket == 1) {
        lbl.font = self.adjacentRowFont;
        lbl.textColor = self.secondaryRowColor;
        lbl.alpha = 0.65f;
    } else {
        lbl.font = self.outerRowFont;
        lbl.textColor = self.secondaryRowColor;
        lbl.alpha = 0.32f;
    }
}

- (void)updateVisibleCellStylesForCenterRow:(NSInteger)centerRow force:(BOOL)force {
    NSArray<UITableViewCell *> *visible = [self.tableView visibleCells];
    for (UITableViewCell *cell in visible) {
        if (![cell isKindOfClass:[K93WheelRollerCell class]]) continue;
        K93WheelRollerCell *rc = (K93WheelRollerCell *)cell;
        NSInteger row = rc.rowIndex;
        if (row < 0) {
            NSIndexPath *ip = [self.tableView indexPathForCell:cell];
            if (!ip) continue;
            row = ip.row;
            rc.rowIndex = row;
        }
        [self applyStyleToCell:rc forRow:row centeredRow:centerRow force:force];
    }
}

- (BOOL)syncTableGeometryToCurrentBounds {
    CGFloat w = floorf((float)CGRectGetWidth(self.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.bounds));
    if (w < 20.0f || h < kK93WheelRollerRowHeight) return NO;

    CGFloat topInset = [self topInsetForHeight:h];
    CGFloat bottomInset = [self bottomInsetForHeight:h];

    self.pickerSelectionHighlightView.frame = CGRectMake(4.0f, topInset, MAX(20.0f, w - 8.0f), kK93WheelRollerRowHeight);

    CGRect targetTableFrame = CGRectMake(0.0f, 0.0f, w, h);
    BOOL heightChanged = (fabs((double)(h - self.lastLayoutHeight)) > 0.5);
    BOOL frameChanged = !CGRectEqualToRect(self.tableView.frame, targetTableFrame);
    BOOL insetChanged = (fabs((double)(self.tableView.contentInset.top - topInset)) > 0.5 ||
                         fabs((double)(self.tableView.contentInset.bottom - bottomInset)) > 0.5);

    if (frameChanged || heightChanged || insetChanged) {
        BOOL wasSuppressing = self.suppressScrollCallbacks;
        self.suppressScrollCallbacks = YES;
        self.tableView.frame = targetTableFrame;
        self.tableView.contentInset = UIEdgeInsetsMake(topInset, 0.0f, bottomInset, 0.0f);
        self.lastLayoutHeight = h;
        self.suppressScrollCallbacks = wasSuppressing;
        return YES;
    }
    return NO;
}

- (void)layoutSubviews {
    [super layoutSubviews];

    BOOL geometryChanged = [self syncTableGeometryToCurrentBounds];
    if (geometryChanged) {
        BOOL wasSuppressing = self.suppressScrollCallbacks;
        self.suppressScrollCallbacks = YES;

        if (!self.tableView.isDragging && !self.tableView.isDecelerating && self.cachedRowCount > 0) {
            NSInteger clamped = [self clampedRow:self.selectedRow];
            self.selectedRow = clamped;
            self.isProgrammaticAnimatedScroll = NO;
            CGFloat targetY = [self contentOffsetYForRow:clamped];
            [self.tableView setContentOffset:CGPointMake(0.0f, targetY) animated:NO];
        }

        self.suppressScrollCallbacks = wasSuppressing;
        [self.tableView layoutIfNeeded];
    }

    [self updateVisibleCellStylesForCenterRow:[self currentVisualCenterRow] force:NO];
}

- (void)reloadData {
    NSInteger count = 0;
    id<K93WheelRollerViewDataSource> ds = self.dataSource;
    if (ds) {
        count = MAX(0, [ds numberOfRowsInWheelRollerView:self]);
    }
    self.cachedRowCount = count;
    self.selectedRow = (count > 0) ? [self clampedRow:self.selectedRow] : 0;

    BOOL wasSuppressing = self.suppressScrollCallbacks;
    self.suppressScrollCallbacks = YES;
    self.isProgrammaticAnimatedScroll = NO;

    [self syncTableGeometryToCurrentBounds];
    [self.tableView reloadData];
    if (count > 0 && CGRectGetHeight(self.bounds) >= kK93WheelRollerRowHeight) {
        CGFloat targetY = [self contentOffsetYForRow:self.selectedRow];
        [self.tableView setContentOffset:CGPointMake(0.0f, targetY) animated:NO];
    }

    self.suppressScrollCallbacks = wasSuppressing;

    if (CGRectGetWidth(self.bounds) >= 20.0f && CGRectGetHeight(self.bounds) >= kK93WheelRollerRowHeight) {
        [self.tableView layoutIfNeeded];
    }
    [self updateVisibleCellStylesForCenterRow:self.selectedRow force:YES];
}

- (void)selectRow:(NSInteger)row animated:(BOOL)animated {
    [self selectRow:row animated:animated playClick:NO notifyDelegate:NO];
}

- (void)selectRow:(NSInteger)row
         animated:(BOOL)animated
        playClick:(BOOL)playClick
   notifyDelegate:(BOOL)notifyDelegate {
    NSInteger count = self.cachedRowCount;
    if (count <= 0 && self.dataSource) {
        count = MAX(0, [self.dataSource numberOfRowsInWheelRollerView:self]);
        self.cachedRowCount = count;
    }
    if (count <= 0) {
        self.selectedRow = 0;
        return;
    }

    NSInteger clamped = [self clampedRow:row];
    self.selectedRow = clamped;

    if (playClick) {
        [self playTickSoundIfAllowed];
    }

    if (CGRectGetHeight(self.bounds) >= kK93WheelRollerRowHeight) {
        [self syncTableGeometryToCurrentBounds];
        CGFloat targetY = [self contentOffsetYForRow:clamped];
        CGFloat curY = self.tableView.contentOffset.y;
        BOOL shouldAnimate = (animated && self.window != nil && fabs((double)(curY - targetY)) >= 0.5);
        if (shouldAnimate) {
            self.isProgrammaticAnimatedScroll = YES;
            [self.tableView setContentOffset:CGPointMake(0.0f, targetY) animated:YES];
        } else {
            BOOL wasSuppressing = self.suppressScrollCallbacks;
            self.suppressScrollCallbacks = YES;
            self.isProgrammaticAnimatedScroll = NO;
            [self.tableView setContentOffset:CGPointMake(0.0f, targetY) animated:NO];
            self.suppressScrollCallbacks = wasSuppressing;
            if (CGRectGetWidth(self.bounds) >= 20.0f) {
                [self.tableView layoutIfNeeded];
            }
            [self updateVisibleCellStylesForCenterRow:clamped force:NO];
        }
    }

    if (notifyDelegate && [self.delegate respondsToSelector:@selector(wheelRollerView:didSelectRow:)]) {
        [self.delegate wheelRollerView:self didSelectRow:clamped];
    }
}

- (void)snapToNearestRowAnimated:(BOOL)animated {
    if (self.cachedRowCount <= 0) return;
    NSInteger row = [self nearestRowForContentOffsetY:self.tableView.contentOffset.y];
    CGFloat snappedY = [self contentOffsetYForRow:row];
    BOOL changed = (row != self.selectedRow);
    self.selectedRow = row;

    if (fabs((double)(self.tableView.contentOffset.y - snappedY)) >= 0.5) {
        if (animated && self.window != nil) {
            self.isProgrammaticAnimatedScroll = YES;
            [self.tableView setContentOffset:CGPointMake(0.0f, snappedY) animated:YES];
        } else {
            BOOL wasSuppressing = self.suppressScrollCallbacks;
            self.suppressScrollCallbacks = YES;
            self.isProgrammaticAnimatedScroll = NO;
            [self.tableView setContentOffset:CGPointMake(0.0f, snappedY) animated:NO];
            self.suppressScrollCallbacks = wasSuppressing;
        }
    }
    [self updateVisibleCellStylesForCenterRow:row force:NO];
    if (changed && [self.delegate respondsToSelector:@selector(wheelRollerView:didSelectRow:)]) {
        [self.delegate wheelRollerView:self didSelectRow:row];
    }
}

/* Compatible helper API */
- (NSInteger)numberOfComponents {
    return 1;
}

- (NSInteger)numberOfRowsInComponent:(NSInteger)component {
    (void)component;
    return self.cachedRowCount;
}

- (NSInteger)selectedRowInComponent:(NSInteger)component {
    (void)component;
    return self.selectedRow;
}

- (void)reloadAllComponents {
    [self reloadData];
}

- (void)selectRow:(NSInteger)row inComponent:(NSInteger)component animated:(BOOL)animated {
    (void)component;
    [self selectRow:row animated:animated];
}

#pragma mark - K93WheelRollerView UITableViewDataSource / Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    id<K93WheelRollerViewDataSource> ds = self.dataSource;
    self.cachedRowCount = ds ? MAX(0, [ds numberOfRowsInWheelRollerView:self]) : 0;
    return self.cachedRowCount;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    (void)indexPath;
    return kK93WheelRollerRowHeight;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    K93WheelRollerCell *cell = (K93WheelRollerCell *)[tableView dequeueReusableCellWithIdentifier:kK93WheelRollerCellReuseID];
    if (!cell) {
        cell = [[K93WheelRollerCell alloc] initWithStyle:UITableViewCellStyleDefault
                                         reuseIdentifier:kK93WheelRollerCellReuseID];
    }
    cell.backgroundColor = [UIColor clearColor];
    cell.contentView.backgroundColor = [UIColor clearColor];
    cell.rowIndex = indexPath.row;

    NSString *title = @"";
    id<K93WheelRollerViewDataSource> ds = self.dataSource;
    if (ds && indexPath.row >= 0 && indexPath.row < self.cachedRowCount) {
        title = [ds wheelRollerView:self titleForRow:indexPath.row] ?: @"";
    }
    cell.valueLabel.text = title;
    cell.accessibilityLabel = title;
    [self applyStyleToCell:cell forRow:indexPath.row centeredRow:[self currentVisualCenterRow] force:YES];
    return cell;
}

- (void)tableView:(UITableView *)tableView
  willDisplayCell:(UITableViewCell *)cell
forRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    cell.backgroundColor = [UIColor clearColor];
    cell.contentView.backgroundColor = [UIColor clearColor];
    if ([cell isKindOfClass:[K93WheelRollerCell class]]) {
        K93WheelRollerCell *rc = (K93WheelRollerCell *)cell;
        rc.rowIndex = indexPath.row;
        [self applyStyleToCell:rc forRow:indexPath.row centeredRow:[self currentVisualCenterRow] force:NO];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
    NSInteger row = indexPath.row;
    if (row < 0 || row >= self.cachedRowCount) return;
    BOOL changed = (row != self.selectedRow);
    [self selectRow:row animated:(self.window != nil) playClick:changed notifyDelegate:YES];
}

#pragma mark - K93WheelRollerView UIScrollViewDelegate

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    (void)scrollView;
    self.isProgrammaticAnimatedScroll = NO;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (self.suppressScrollCallbacks || self.cachedRowCount <= 0) return;

    NSInteger visualRow = [self nearestRowForContentOffsetY:scrollView.contentOffset.y];
    [self updateVisibleCellStylesForCenterRow:visualRow force:NO];

    if (self.isProgrammaticAnimatedScroll) {
        return;
    }

    if (visualRow != self.selectedRow) {
        self.selectedRow = visualRow;
        if (scrollView.isDragging || scrollView.isDecelerating) {
            [self playTickSoundIfAllowed];
        }
        if ([self.delegate respondsToSelector:@selector(wheelRollerView:didSelectRow:)]) {
            [self.delegate wheelRollerView:self didSelectRow:visualRow];
        }
    }
}

- (void)scrollViewWillEndDragging:(UIScrollView *)scrollView
                     withVelocity:(CGPoint)velocity
              targetContentOffset:(inout CGPoint *)targetContentOffset {
    (void)velocity;
    if (!targetContentOffset || self.cachedRowCount <= 0) return;
    CGFloat topInset = scrollView.contentInset.top;
    CGFloat y = targetContentOffset->y;
    NSInteger targetRow = (NSInteger)roundf((float)((y + topInset) / kK93WheelRollerRowHeight));
    targetRow = [self clampedRow:targetRow];
    targetContentOffset->y = (CGFloat)targetRow * kK93WheelRollerRowHeight - topInset;
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    (void)scrollView;
    if (!decelerate) {
        [self snapToNearestRowAnimated:(self.window != nil)];
    }
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    (void)scrollView;
    [self snapToNearestRowAnimated:NO];
}

- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    if (self.cachedRowCount <= 0) {
        self.isProgrammaticAnimatedScroll = NO;
        return;
    }
    CGFloat targetY = [self contentOffsetYForRow:self.selectedRow];
    if (fabs((double)(scrollView.contentOffset.y - targetY)) < 1.0) {
        self.isProgrammaticAnimatedScroll = NO;
    }
    [self updateVisibleCellStylesForCenterRow:[self currentVisualCenterRow] force:NO];
}

@end

#pragma mark - K93ThemedNumberPickerController

@interface K93ThemedNumberPickerController () <K93WheelRollerViewDataSource, K93WheelRollerViewDelegate, UITextFieldDelegate>
@property (nonatomic, assign, readwrite) BOOL isKeyboardMode;
@property (nonatomic, strong, readwrite) K93WheelRollerView *pickerView;
@property (nonatomic, strong, readwrite) UIButton *decrementButton;
@property (nonatomic, strong, readwrite) UIButton *incrementButton;
@property (nonatomic, strong, readwrite) UIButton *keyboardToggleButton;
@property (nonatomic, strong, readwrite) UITextField *numericTextField;
@property (nonatomic, strong, readwrite) UILabel *valueReadoutLabel;

@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) UIView *headerDivider;
@property (nonatomic, strong) UIView *buttonDivider;
@property (nonatomic, strong) UIButton *cancelButton;
@property (nonatomic, strong) UIButton *confirmButton;
@end

@implementation K93ThemedNumberPickerController

- (instancetype)initWithTitle:(nullable NSString *)title
                      message:(nullable NSString *)message
                 minimumValue:(NSInteger)minimumValue
                 maximumValue:(NSInteger)maximumValue
                 initialValue:(NSInteger)initialValue
                  stepperStep:(NSInteger)stepperStep
                    unitLabel:(nullable NSString *)unitLabel
                 confirmTitle:(nullable NSString *)confirmTitle
                        theme:(nullable K93Theme *)theme {
    self = [super initWithTheme:theme];
    if (self) {
        _pickerTitle = [title copy];
        _pickerMessage = [message copy];
        if (minimumValue > maximumValue) {
            NSInteger tmp = minimumValue;
            minimumValue = maximumValue;
            maximumValue = tmp;
        }
        _minimumValue = minimumValue;
        _maximumValue = maximumValue;
        _stepperStep = MAX(1, stepperStep);
        _wheelStep = 1;
        _currentValue = MAX(_minimumValue, MIN(_maximumValue, initialValue));
        _unitLabel = [unitLabel copy];
        if (_unitLabel.length > 1 && [_unitLabel hasSuffix:@"s"]) {
            _singularUnitLabel = [_unitLabel substringToIndex:_unitLabel.length - 1];
        } else {
            _singularUnitLabel = [_unitLabel copy];
        }
        _confirmTitle = (confirmTitle.length > 0) ? [confirmTitle copy] : @"Set";
        _cancelTitle = @"Cancel";
        _preferredWidth = 360.0f;
        _isKeyboardMode = NO;
        self.automaticallyAdjustsScrollViewInsets = NO;
    }
    return self;
}

- (void)dealloc {
    _pickerView.dataSource = nil;
    _pickerView.delegate = nil;
    _numericTextField.delegate = nil;
}

+ (instancetype)presentNumberPickerFrom:(UIViewController *)presenter
                                  title:(nullable NSString *)title
                                message:(nullable NSString *)message
                           minimumValue:(NSInteger)minimumValue
                           maximumValue:(NSInteger)maximumValue
                           initialValue:(NSInteger)initialValue
                            stepperStep:(NSInteger)stepperStep
                              unitLabel:(nullable NSString *)unitLabel
                           confirmTitle:(nullable NSString *)confirmTitle
                                  theme:(nullable K93Theme *)theme
                              onConfirm:(void (^)(NSInteger value))onConfirm {
    K93ThemedNumberPickerController *picker =
        [[K93ThemedNumberPickerController alloc] initWithTitle:title
                                                       message:message
                                                  minimumValue:minimumValue
                                                  maximumValue:maximumValue
                                                  initialValue:initialValue
                                                   stepperStep:stepperStep
                                                     unitLabel:unitLabel
                                                  confirmTitle:confirmTitle
                                                         theme:theme];
    picker.onConfirm = onConfirm;
    [picker presentFromViewController:presenter];
    return picker;
}

- (NSInteger)clampedValue:(NSInteger)value {
    NSInteger lo = MIN(self.minimumValue, self.maximumValue);
    NSInteger hi = MAX(self.minimumValue, self.maximumValue);
    return MAX(lo, MIN(hi, value));
}

- (NSInteger)wheelRowCount {
    NSInteger lo = MIN(self.minimumValue, self.maximumValue);
    NSInteger hi = MAX(self.minimumValue, self.maximumValue);
    NSInteger step = MAX(1, self.wheelStep);
    return ((hi - lo) / step) + 1;
}

- (NSInteger)valueForWheelRow:(NSInteger)row {
    NSInteger lo = MIN(self.minimumValue, self.maximumValue);
    NSInteger step = MAX(1, self.wheelStep);
    return [self clampedValue:(lo + row * step)];
}

- (NSInteger)wheelRowForValue:(NSInteger)value {
    NSInteger clamped = [self clampedValue:value];
    NSInteger lo = MIN(self.minimumValue, self.maximumValue);
    NSInteger step = MAX(1, self.wheelStep);
    NSInteger count = [self wheelRowCount];
    NSInteger row = (clamped - lo) / step;
    if (row < 0) row = 0;
    if (row >= count) row = count - 1;
    return row;
}

- (NSString *)formattedValueText:(NSInteger)value {
    NSString *unit = (value == 1 && self.singularUnitLabel.length > 0)
        ? self.singularUnitLabel
        : self.unitLabel;
    if (unit.length > 0) {
        return [NSString stringWithFormat:@"%ld %@", (long)value, unit];
    }
    return [NSString stringWithFormat:@"%ld", (long)value];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    UIView *card = self.cardContainerView;

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:17.0f] ?: [UIFont boldSystemFontOfSize:17.0f];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.numberOfLines = 2;
    self.titleLabel.text = self.pickerTitle;
    [card addSubview:self.titleLabel];

    self.messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.messageLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:13.0f] ?: [UIFont systemFontOfSize:13.0f];
    self.messageLabel.textAlignment = NSTextAlignmentCenter;
    self.messageLabel.numberOfLines = 2;
    self.messageLabel.text = self.pickerMessage;
    [card addSubview:self.messageLabel];

    self.headerDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [card addSubview:self.headerDivider];

    NSString *decTitle = (self.stepperStep > 1)
        ? [NSString stringWithFormat:@"-%ld", (long)self.stepperStep]
        : @"-";
    NSString *incTitle = (self.stepperStep > 1)
        ? [NSString stringWithFormat:@"+%ld", (long)self.stepperStep]
        : @"+";

    self.decrementButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.decrementButton setTitle:decTitle forState:UIControlStateNormal];
    self.decrementButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:(self.stepperStep > 1 ? 15.0f : 22.0f)]
        ?: [UIFont boldSystemFontOfSize:18.0f];
    self.decrementButton.layer.cornerRadius = 10.0f;
    self.decrementButton.layer.borderWidth = 1.0f;
    self.decrementButton.accessibilityLabel = [NSString stringWithFormat:@"Decrease by %ld", (long)self.stepperStep];
    [self.decrementButton addTarget:self action:@selector(handleDecrementTap:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:self.decrementButton];

    self.valueReadoutLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.valueReadoutLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:21.0f] ?: [UIFont boldSystemFontOfSize:21.0f];
    self.valueReadoutLabel.textAlignment = NSTextAlignmentCenter;
    self.valueReadoutLabel.adjustsFontSizeToFitWidth = YES;
    self.valueReadoutLabel.minimumScaleFactor = 0.75f;
    [card addSubview:self.valueReadoutLabel];

    self.incrementButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.incrementButton setTitle:incTitle forState:UIControlStateNormal];
    self.incrementButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:(self.stepperStep > 1 ? 15.0f : 22.0f)]
        ?: [UIFont boldSystemFontOfSize:18.0f];
    self.incrementButton.layer.cornerRadius = 10.0f;
    self.incrementButton.layer.borderWidth = 1.0f;
    self.incrementButton.accessibilityLabel = [NSString stringWithFormat:@"Increase by %ld", (long)self.stepperStep];
    [self.incrementButton addTarget:self action:@selector(handleIncrementTap:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:self.incrementButton];

    self.pickerView = [[K93WheelRollerView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 320.0f, 162.0f)
                                                          theme:self.theme];
    self.pickerView.dataSource = self;
    self.pickerView.delegate = self;
    [card addSubview:self.pickerView];

    self.numericTextField = [[UITextField alloc] initWithFrame:CGRectZero];
    self.numericTextField.delegate = self;
    self.numericTextField.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:20.0f] ?: [UIFont boldSystemFontOfSize:20.0f];
    self.numericTextField.textAlignment = NSTextAlignmentCenter;
    self.numericTextField.borderStyle = UITextBorderStyleNone;
    self.numericTextField.layer.cornerRadius = 10.0f;
    self.numericTextField.layer.borderWidth = 1.0f;
    self.numericTextField.keyboardType = UIKeyboardTypeNumberPad;
    self.numericTextField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.numericTextField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.numericTextField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.numericTextField.returnKeyType = UIReturnKeyDone;
    self.numericTextField.hidden = YES;
    [self.numericTextField addTarget:self action:@selector(handleNumericFieldChanged:) forControlEvents:UIControlEventEditingChanged];
    [card addSubview:self.numericTextField];

    self.keyboardToggleButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.keyboardToggleButton setTitle:@"Keyboard" forState:UIControlStateNormal];
    self.keyboardToggleButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.5f] ?: [UIFont systemFontOfSize:13.5f];
    self.keyboardToggleButton.layer.cornerRadius = 8.0f;
    self.keyboardToggleButton.layer.borderWidth = 1.0f;
    self.keyboardToggleButton.contentEdgeInsets = UIEdgeInsetsMake(0.0f, 14.0f, 0.0f, 14.0f);
    [self.keyboardToggleButton addTarget:self action:@selector(handleToggleKeyboardMode:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:self.keyboardToggleButton];

    self.buttonDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [card addSubview:self.buttonDivider];

    self.cancelButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.cancelButton setTitle:self.cancelTitle forState:UIControlStateNormal];
    self.cancelButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:15.0f] ?: [UIFont systemFontOfSize:15.0f];
    [self.cancelButton addTarget:self action:@selector(handleCancelTap:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:self.cancelButton];

    self.confirmButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.confirmButton setTitle:self.confirmTitle forState:UIControlStateNormal];
    self.confirmButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:15.0f] ?: [UIFont boldSystemFontOfSize:15.0f];
    [self.confirmButton addTarget:self action:@selector(handleConfirmTap:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:self.confirmButton];

    [self applyTheme:self.theme];
    [self syncControlsToCurrentValueAnimated:NO];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self syncControlsToCurrentValueAnimated:NO];
}

- (void)applyTheme:(K93Theme *)theme {
    [super applyTheme:theme];
    if (!self.isViewLoaded) return;

    self.titleLabel.textColor = self.theme.primaryOnGlassColor;
    self.messageLabel.textColor = self.theme.secondaryOnGlassColor;
    self.headerDivider.backgroundColor = self.theme.hairlineColor;
    self.buttonDivider.backgroundColor = self.theme.hairlineColor;
    self.valueReadoutLabel.textColor = self.theme.primaryOnGlassColor;

    UIColor *pillBg = self.theme.activePillFillColor;
    UIColor *borderCol = self.theme.outerBorderColor;
    self.decrementButton.backgroundColor = pillBg;
    self.decrementButton.layer.borderColor = borderCol.CGColor;
    [self.decrementButton setTitleColor:self.theme.primaryOnGlassColor forState:UIControlStateNormal];

    self.incrementButton.backgroundColor = pillBg;
    self.incrementButton.layer.borderColor = borderCol.CGColor;
    [self.incrementButton setTitleColor:self.theme.primaryOnGlassColor forState:UIControlStateNormal];

    self.keyboardToggleButton.backgroundColor = [UIColor clearColor];
    self.keyboardToggleButton.layer.borderColor = self.theme.hairlineColor.CGColor;
    [self.keyboardToggleButton setTitleColor:self.theme.accentOnGlassColor forState:UIControlStateNormal];

    UIKeyboardAppearance kbApp = self.theme.isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    UIColor *fieldBg = self.theme.isEInk
        ? [UIColor whiteColor]
        : (self.theme.isDark ? [UIColor colorWithWhite:1.0f alpha:0.08f] : [UIColor colorWithWhite:0.0f alpha:0.05f]);
    UIColor *fieldBorder = self.theme.isEInk ? [UIColor blackColor] : self.theme.hairlineColor;
    self.numericTextField.keyboardAppearance = kbApp;
    self.numericTextField.textColor = self.theme.primaryOnGlassColor;
    self.numericTextField.tintColor = self.theme.accentOnGlassColor;
    self.numericTextField.backgroundColor = fieldBg;
    self.numericTextField.layer.borderColor = fieldBorder.CGColor;
    NSString *rangePh = [NSString stringWithFormat:@"%ld to %ld", (long)self.minimumValue, (long)self.maximumValue];
    self.numericTextField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:rangePh
                                                                                  attributes:@{
        NSForegroundColorAttributeName: self.theme.secondaryOnGlassColor
    }];

    UIImage *subtleHl = k93_solidButtonImage(self.theme.activePillFillColor, nil, 10.0f);
    [self.cancelButton setTitleColor:self.theme.secondaryOnGlassColor forState:UIControlStateNormal];
    [self.cancelButton setBackgroundImage:subtleHl forState:UIControlStateHighlighted];

    UIImage *primaryBg = k93_solidButtonImage(self.theme.accentOnGlassColor, nil, 10.0f);
    UIImage *primaryHl = k93_solidButtonImage([self.theme.accentOnGlassColor colorWithAlphaComponent:0.80f], nil, 10.0f);
    [self.confirmButton setBackgroundImage:primaryBg forState:UIControlStateNormal];
    [self.confirmButton setBackgroundImage:primaryHl forState:UIControlStateHighlighted];
    [self.confirmButton setTitleColor:self.theme.onAccentButtonColor forState:UIControlStateNormal];

    [self.pickerView applyTheme:self.theme];
    [self.pickerView reloadData];
    [self syncControlsToCurrentValueAnimated:NO];
}

- (void)syncControlsToCurrentValueAnimated:(BOOL)animated {
    self.currentValue = [self clampedValue:self.currentValue];
    self.valueReadoutLabel.text = [self formattedValueText:self.currentValue];

    BOOL canDec = (self.currentValue > self.minimumValue);
    BOOL canInc = (self.currentValue < self.maximumValue);
    self.decrementButton.enabled = canDec;
    self.decrementButton.alpha = canDec ? 1.0f : 0.35f;
    self.incrementButton.enabled = canInc;
    self.incrementButton.alpha = canInc ? 1.0f : 0.35f;

    NSInteger row = [self wheelRowForValue:self.currentValue];
    if (row >= 0 && row < [self wheelRowCount]) {
        [self.pickerView selectRow:row animated:animated];
    }
    if (!self.numericTextField.isFirstResponder) {
        self.numericTextField.text = [NSString stringWithFormat:@"%ld", (long)self.currentValue];
    }
}

- (void)setKeyboardModeEnabled:(BOOL)enabled animated:(BOOL)animated {
    if (self.isKeyboardMode == enabled) return;
    if (!enabled) {
        /* Commit any typed number before returning to wheel */
        NSString *raw = [self.numericTextField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (raw.length > 0) {
            self.currentValue = [self clampedValue:[raw integerValue]];
        }
        [self.numericTextField resignFirstResponder];
    }

    self.isKeyboardMode = enabled;
    self.pickerView.hidden = enabled;
    self.numericTextField.hidden = !enabled;
    [self.keyboardToggleButton setTitle:(enabled ? @"Scroll Wheel" : @"Keyboard")
                               forState:UIControlStateNormal];

    if (enabled) {
        self.numericTextField.text = [NSString stringWithFormat:@"%ld", (long)self.currentValue];
    } else {
        [self syncControlsToCurrentValueAnimated:NO];
    }

    void (^applyLayout)(void) = ^{
        [self layoutCardContainer];
    };
    if (animated) {
        [UIView animateWithDuration:0.20 animations:applyLayout];
    } else {
        applyLayout();
    }

    if (enabled && self.view.window != nil) {
        [self.numericTextField becomeFirstResponder];
    }
}

- (CGFloat)computedHeaderHeightForWidth:(CGFloat)width {
    CGFloat innerW = MAX(120.0f, width - 40.0f);
    CGFloat h = 16.0f;
    if (self.pickerTitle.length > 0) {
        CGSize sz = [self.titleLabel sizeThatFits:CGSizeMake(innerW, 60.0f)];
        h += ceilf((float)sz.height);
    }
    if (self.pickerMessage.length > 0) {
        if (self.pickerTitle.length > 0) h += 4.0f;
        CGSize sz = [self.messageLabel sizeThatFits:CGSizeMake(innerW, 60.0f)];
        h += ceilf((float)sz.height);
    }
    h += 14.0f;
    return h;
}

- (CGRect)targetCardFrameForContainerBounds:(CGRect)bounds keyboardOverlap:(CGFloat)keyboardOverlap {
    CGFloat w = floorf((float)MIN(self.preferredWidth, bounds.size.width - 32.0f));
    CGFloat headerH = [self computedHeaderHeightForWidth:w];
    CGFloat stepperAreaH = 60.0f;
    CGFloat middleH = self.isKeyboardMode ? 64.0f : 162.0f;
    CGFloat toggleRowH = 44.0f;
    CGFloat buttonAreaH = 68.0f;
    CGFloat totalH = headerH + 1.0f + stepperAreaH + middleH + toggleRowH + 1.0f + buttonAreaH;
    CGFloat maxH = floorf((float)(bounds.size.height - keyboardOverlap - 44.0f));
    CGFloat h = floorf((float)MIN(totalH, maxH));
    CGFloat availH = MAX(h + 24.0f, bounds.size.height - keyboardOverlap);
    CGFloat x = floorf((float)((bounds.size.width - w) * 0.5f));
    CGFloat y = floorf((float)MAX(28.0f, (availH - h) * 0.5f));
    return CGRectMake(x, y, w, h);
}

- (void)layoutCardContents {
    [self layoutPickerContents];
}

- (void)layoutPickerContents {
    if (!self.isViewLoaded) return;
    CGRect b = self.cardContainerView.bounds;
    CGFloat w = floorf((float)b.size.width);
    CGFloat h = floorf((float)b.size.height);
    if (w < 120.0f || h < 120.0f) return;

    CGFloat innerW = MAX(100.0f, w - 40.0f);
    CGFloat y = 16.0f;

    if (self.pickerTitle.length > 0) {
        self.titleLabel.hidden = NO;
        CGSize sz = [self.titleLabel sizeThatFits:CGSizeMake(innerW, 60.0f)];
        self.titleLabel.frame = CGRectMake(20.0f, y, innerW, ceilf((float)sz.height));
        y += ceilf((float)sz.height);
    } else {
        self.titleLabel.hidden = YES;
    }

    if (self.pickerMessage.length > 0) {
        self.messageLabel.hidden = NO;
        if (self.pickerTitle.length > 0) y += 4.0f;
        CGSize sz = [self.messageLabel sizeThatFits:CGSizeMake(innerW, 60.0f)];
        self.messageLabel.frame = CGRectMake(20.0f, y, innerW, ceilf((float)sz.height));
        y += ceilf((float)sz.height);
    } else {
        self.messageLabel.hidden = YES;
    }

    y += 14.0f;
    self.headerDivider.frame = CGRectMake(1.0f, y, w - 2.0f, 1.0f);
    y += 1.0f;

    /* Stepper & Live Readout Row */
    CGFloat stepBtnW = 56.0f;
    CGFloat stepBtnH = 44.0f;
    CGFloat stepY = y + 10.0f;
    self.decrementButton.frame = CGRectMake(20.0f, stepY, stepBtnW, stepBtnH);
    self.incrementButton.frame = CGRectMake(w - 20.0f - stepBtnW, stepY, stepBtnW, stepBtnH);
    self.valueReadoutLabel.frame = CGRectMake(20.0f + stepBtnW + 8.0f, stepY,
                                              MAX(60.0f, w - 40.0f - stepBtnW * 2.0f - 16.0f), stepBtnH);
    y += 60.0f;

    CGFloat dividerY = h - 69.0f;
    CGFloat toggleH = 36.0f;
    CGFloat toggleY = dividerY - toggleH - 6.0f;
    CGFloat middleAvailH = MAX(48.0f, toggleY - y);

    if (self.isKeyboardMode) {
        CGFloat tfH = 46.0f;
        CGFloat tfY = y + floorf((float)((middleAvailH - tfH) * 0.5f));
        self.numericTextField.frame = CGRectMake(32.0f, tfY, MAX(80.0f, w - 64.0f), tfH);
        self.pickerView.frame = CGRectMake(16.0f, y, w - 32.0f, 162.0f);
    } else {
        CGFloat pH = floorf((float)MIN(162.0f, MAX(108.0f, middleAvailH)));
        CGFloat pY = y + floorf((float)((middleAvailH - pH) * 0.5f));
        self.pickerView.frame = CGRectMake(16.0f, pY, w - 32.0f, pH);
        self.numericTextField.frame = CGRectMake(32.0f, y + 8.0f, MAX(80.0f, w - 64.0f), 46.0f);
    }

    CGFloat toggleW = 132.0f;
    self.keyboardToggleButton.frame = CGRectMake(floorf((float)((w - toggleW) * 0.5f)), toggleY, toggleW, toggleH);

    self.buttonDivider.frame = CGRectMake(1.0f, dividerY, w - 2.0f, 1.0f);
    CGFloat pad = 16.0f;
    CGFloat gap = 12.0f;
    CGFloat bw = floorf((float)((w - pad * 2.0f - gap) * 0.5f));
    self.cancelButton.frame = CGRectMake(pad, dividerY + 13.0f, bw, 44.0f);
    self.confirmButton.frame = CGRectMake(pad + bw + gap, dividerY + 13.0f, w - pad * 2.0f - bw - gap, 44.0f);
}

#pragma mark - Number Picker Actions

- (void)decrementValue {
    NSInteger next = [self clampedValue:(self.currentValue - MAX(1, self.stepperStep))];
    self.currentValue = next;
    [self syncControlsToCurrentValueAnimated:(self.view.window != nil)];
    if (self.isKeyboardMode) {
        self.numericTextField.text = [NSString stringWithFormat:@"%ld", (long)next];
    }
}

- (void)incrementValue {
    NSInteger next = [self clampedValue:(self.currentValue + MAX(1, self.stepperStep))];
    self.currentValue = next;
    [self syncControlsToCurrentValueAnimated:(self.view.window != nil)];
    if (self.isKeyboardMode) {
        self.numericTextField.text = [NSString stringWithFormat:@"%ld", (long)next];
    }
}

- (void)handleDecrementTap:(id)sender {
    (void)sender;
    [self decrementValue];
}

- (void)handleIncrementTap:(id)sender {
    (void)sender;
    [self incrementValue];
}

- (void)handleToggleKeyboardMode:(id)sender {
    (void)sender;
    [self setKeyboardModeEnabled:!self.isKeyboardMode animated:YES];
}

- (void)handleNumericFieldChanged:(UITextField *)textField {
    NSString *raw = [textField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (raw.length == 0) return;
    NSInteger parsed = [self clampedValue:[raw integerValue]];
    self.currentValue = parsed;
    self.valueReadoutLabel.text = [self formattedValueText:parsed];
    BOOL canDec = (parsed > self.minimumValue);
    BOOL canInc = (parsed < self.maximumValue);
    self.decrementButton.enabled = canDec;
    self.decrementButton.alpha = canDec ? 1.0f : 0.35f;
    self.incrementButton.enabled = canInc;
    self.incrementButton.alpha = canInc ? 1.0f : 0.35f;
}

- (void)handleCancelTap:(id)sender {
    (void)sender;
    void (^cancelBlock)(void) = [self.onCancel copy];
    [self dismissOverlayWithCompletion:^{
        if (cancelBlock) cancelBlock();
    }];
}

- (void)handleConfirmTap:(id)sender {
    (void)sender;
    if (self.isKeyboardMode) {
        NSString *raw = [self.numericTextField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (raw.length > 0) {
            self.currentValue = [self clampedValue:[raw integerValue]];
        }
    }
    NSInteger finalValue = [self clampedValue:self.currentValue];
    void (^confirmBlock)(NSInteger) = [self.onConfirm copy];
    [self dismissOverlayWithCompletion:^{
        if (confirmBlock) confirmBlock(finalValue);
    }];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    (void)textField;
    [self handleConfirmTap:textField];
    return YES;
}

#pragma mark - K93WheelRollerViewDataSource / Delegate

- (NSInteger)numberOfRowsInWheelRollerView:(K93WheelRollerView *)wheelView {
    (void)wheelView;
    return [self wheelRowCount];
}

- (NSString *)wheelRollerView:(K93WheelRollerView *)wheelView titleForRow:(NSInteger)row {
    (void)wheelView;
    return [self formattedValueText:[self valueForWheelRow:row]];
}

- (void)wheelRollerView:(K93WheelRollerView *)wheelView didSelectRow:(NSInteger)row {
    (void)wheelView;
    self.currentValue = [self valueForWheelRow:row];
    self.valueReadoutLabel.text = [self formattedValueText:self.currentValue];
    if (!self.numericTextField.isFirstResponder) {
        self.numericTextField.text = [NSString stringWithFormat:@"%ld", (long)self.currentValue];
    }
    BOOL canDec = (self.currentValue > self.minimumValue);
    BOOL canInc = (self.currentValue < self.maximumValue);
    self.decrementButton.enabled = canDec;
    self.decrementButton.alpha = canDec ? 1.0f : 0.35f;
    self.incrementButton.enabled = canInc;
    self.incrementButton.alpha = canInc ? 1.0f : 0.35f;
}

@end

#pragma mark - K93ApplianceKit v2.0.0 Overlay Bridge Subclasses & Toast

@implementation K93MenuSheetController
@end

@implementation K93AlertSheetController
@end

@interface K93ToastView ()
@property (nonatomic, copy, readwrite) NSString *message;
@property (nonatomic, copy, readwrite, nullable) NSString *iconName;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, assign) BOOL dismissed;
@end

@implementation K93ToastView

+ (K93ToastView *)showInView:(UIView *)parentView
                     message:(NSString *)message
                       theme:(nullable K93Theme *)theme {
    return [self showInView:parentView message:message iconName:nil theme:theme duration:2.2];
}

+ (K93ToastView *)showInView:(UIView *)parentView
                     message:(NSString *)message
                    iconName:(nullable NSString *)iconName
                       theme:(nullable K93Theme *)theme
                    duration:(NSTimeInterval)duration {
    K93Theme *t = theme ?: [K93Theme currentGlobalTheme];
    K93ToastView *toast = [[K93ToastView alloc] initWithFrame:CGRectZero];
    toast.message = message ?: @"";
    toast.iconName = iconName;
    toast.userInteractionEnabled = NO;
    toast.backgroundColor = t.reduceTransparencyFillColor;
    toast.layer.cornerRadius = 18.0f;
    toast.layer.borderWidth = 1.0f;
    toast.layer.borderColor = t.borderColor.CGColor;

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.font = [UIFont boldSystemFontOfSize:13.0f];
    lbl.textColor = t.primaryOnGlassColor;
    lbl.textAlignment = NSTextAlignmentCenter;
    lbl.numberOfLines = 2;
    lbl.text = toast.message;
    [toast addSubview:lbl];
    toast.messageLabel = lbl;

    if (parentView) {
        CGFloat maxW = MAX(200.0f, MIN(480.0f, CGRectGetWidth(parentView.bounds) - 48.0f));
        CGSize textSz = [lbl sizeThatFits:CGSizeMake(maxW - 32.0f, 64.0f)];
        CGFloat w = ceilf(MIN(maxW, MAX(140.0f, textSz.width + 32.0f)));
        CGFloat h = ceilf(MAX(36.0f, textSz.height + 16.0f));
        CGFloat x = floorf((CGRectGetWidth(parentView.bounds) - w) * 0.5f);
        CGFloat y = floorf(CGRectGetHeight(parentView.bounds) - h - 28.0f);
        if (y < 24.0f) y = 24.0f;
        toast.frame = CGRectMake(x, y, w, h);
        lbl.frame = CGRectInset(toast.bounds, 14.0f, 6.0f);
        toast.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin;
        toast.alpha = 0.0f;
        [parentView addSubview:toast];
        [UIView animateWithDuration:0.16 animations:^{
            toast.alpha = 1.0f;
        }];

        NSTimeInterval waitSec = (duration > 0.2) ? duration : 2.2;
        __weak K93ToastView *weakToast = toast;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waitSec * (double)NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [weakToast dismissAnimated:YES];
        });
    }
    return toast;
}

- (void)dismissAnimated:(BOOL)animated {
    if (self.dismissed) return;
    self.dismissed = YES;
    if (!animated) {
        [self removeFromSuperview];
        return;
    }
    [UIView animateWithDuration:0.18 animations:^{
        self.alpha = 0.0f;
    } completion:^(BOOL finished) {
        (void)finished;
        [self removeFromSuperview];
    }];
}

@end
