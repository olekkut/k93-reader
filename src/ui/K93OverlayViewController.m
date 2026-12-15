#import "K93OverlayViewController.h"
#import "K93GlassAssetFactory.h"
#import "K93FrostedBackdrop.h"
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
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return self.theme.statusBarStyle;
}

- (BOOL)usesPopoverGlassStyle {
    return NO;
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

    self.frostedBackdropImageView = [[UIImageView alloc] initWithFrame:self.view.bounds];
    self.frostedBackdropImageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.frostedBackdropImageView.contentMode = UIViewContentModeScaleToFill;
    self.frostedBackdropImageView.userInteractionEnabled = NO;
    self.frostedBackdropImageView.alpha = 0.0f;
    [self.view addSubview:self.frostedBackdropImageView];

    self.scrimControl = [[UIControl alloc] initWithFrame:self.view.bounds];
    self.scrimControl.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.scrimControl.alpha = 0.0f;
    [self.scrimControl addTarget:self action:@selector(handleScrimTap:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.scrimControl];

    self.cardContainerView = [[UIView alloc] initWithFrame:CGRectZero];
    self.cardContainerView.backgroundColor = [UIColor clearColor];
    self.cardContainerView.opaque = NO;
    self.cardContainerView.alpha = 0.0f;
    [self.view addSubview:self.cardContainerView];

    self.cardBackgroundImageView = [[UIImageView alloc] initWithFrame:self.cardContainerView.bounds];
    self.cardBackgroundImageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.cardBackgroundImageView.userInteractionEnabled = NO;
    [self.cardContainerView addSubview:self.cardBackgroundImageView];

    [self applyTheme:self.theme];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];

    if (self.pendingBackdropImage) {
        self.frostedBackdropImageView.image = self.pendingBackdropImage;
        self.frostedBackdropImageView.hidden = NO;
        self.pendingBackdropImage = nil;
    } else if (!self.frostedBackdropImageView.image) {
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

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.didAnimateIn) return;
    self.didAnimateIn = YES;

    [self layoutCardContainer];
    self.cardContainerView.transform = CGAffineTransformMakeScale(0.96f, 0.96f);
    self.cardContainerView.alpha = 0.0f;
    self.scrimControl.alpha = 0.0f;
    self.frostedBackdropImageView.alpha = 0.0f;

    [UIView animateWithDuration:kK93OverlayPresentDuration
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.frostedBackdropImageView.alpha = 1.0f;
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
    self.frostedBackdropImageView.image = nil;
    self.pendingBackdropImage = nil;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.frostedBackdropImageView.frame = self.view.bounds;
    self.scrimControl.frame = self.view.bounds;
    [self layoutCardContainer];
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    /* Blueprint Section 4.2: drop stale frosted backdrop immediately on rotation */
    self.frostedBackdropImageView.image = nil;
    self.frostedBackdropImageView.hidden = YES;
    [self updateScrimColor];

    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        [self layoutCardContainer];
    } completion:nil];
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
    self.cardBackgroundImageView.frame = self.cardContainerView.bounds;
    if (hasTransform) {
        self.cardContainerView.transform = saved;
    }
}

- (void)updateScrimColor {
    BOOL hasFrost = (self.frostedBackdropImageView.image != nil && !self.frostedBackdropImageView.hidden);
    CGFloat alpha;
    if (self.theme.isEInk) {
        alpha = 0.34f;
    } else if (hasFrost) {
        alpha = self.theme.isDark ? 0.28f : 0.14f;
    } else {
        alpha = self.theme.isDark ? 0.52f : 0.30f;
    }
    self.scrimControl.backgroundColor = [UIColor colorWithWhite:0.0f alpha:alpha];
}

- (void)applyTheme:(K93Theme *)theme {
    self.theme = theme ?: [K93Theme currentGlobalTheme];
    if (!self.isViewLoaded) return;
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

- (void)presentFromViewController:(UIViewController *)presenter {
    [self presentFromViewController:presenter completion:nil];
}

- (void)presentFromViewController:(UIViewController *)presenter
                       completion:(nullable void (^)(void))completion {
    if (!presenter) return;

    self.modalPresentationStyle = UIModalPresentationOverFullScreen;
    if (self.usesFrostedBackdrop && ![K93FrostedBackdrop isBypassedForTheme:self.theme]) {
        UIView *srcView = self.backdropSourceView ?: presenter.view.window ?: presenter.view;
        self.pendingBackdropImage = [K93FrostedBackdrop captureFrostedBackdropFromView:srcView theme:self.theme];
    } else {
        self.pendingBackdropImage = nil;
    }

    [presenter presentViewController:self animated:NO completion:completion];
}

- (void)dismissOverlayWithCompletion:(nullable void (^)(void))completion {
    if (self.isDismissing) return;
    self.isDismissing = YES;
    [self.view endEditing:YES];

    void (^onDismissCopy)(void) = [self.onDismiss copy];
    self.onDismiss = nil;

    void (^finishBlock)(void) = ^{
        self.frostedBackdropImageView.image = nil;
        self.pendingBackdropImage = nil;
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
        self.frostedBackdropImageView.alpha = 0.0f;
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
    return [self actionWithTitle:title subtitle:nil detailText:nil style:style checked:NO handler:handler];
}

+ (instancetype)actionWithTitle:(NSString *)title
                       subtitle:(nullable NSString *)subtitle
                          style:(K93MenuActionStyle)style
                        checked:(BOOL)checked
                        handler:(nullable void (^)(void))handler {
    return [self actionWithTitle:title subtitle:subtitle detailText:nil style:style checked:checked handler:handler];
}

+ (instancetype)actionWithTitle:(NSString *)title
                       subtitle:(nullable NSString *)subtitle
                     detailText:(nullable NSString *)detailText
                          style:(K93MenuActionStyle)style
                        checked:(BOOL)checked
                        handler:(nullable void (^)(void))handler {
    K93MenuAction *a = [[K93MenuAction alloc] init];
    a.title = title ?: @"";
    a.subtitle = subtitle;
    a.detailText = detailText;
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
@property (nonatomic, strong) UITableView *tableView;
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
        _maxHeight = 460.0f;
    }
    return self;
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
    self.tableView.separatorInset = UIEdgeInsetsMake(0.0f, 16.0f, 0.0f, 16.0f);
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    self.tableView.showsHorizontalScrollIndicator = NO;
    [self.cardContainerView addSubview:self.tableView];

    self.cancelDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.cardContainerView addSubview:self.cancelDivider];

    self.cancelButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.cancelButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:15.0f] ?: [UIFont systemFontOfSize:15.0f];
    [self.cancelButton addTarget:self action:@selector(handleCancelTap:) forControlEvents:UIControlEventTouchUpInside];
    [self.cardContainerView addSubview:self.cancelButton];

    [self applyTheme:self.theme];
}

- (void)applyTheme:(K93Theme *)theme {
    [super applyTheme:theme];
    if (!self.isViewLoaded) return;

    self.titleLabel.textColor = self.theme.primaryOnGlassColor;
    self.messageLabel.textColor = self.theme.secondaryOnGlassColor;
    self.headerDivider.backgroundColor = self.theme.hairlineColor;
    self.tableView.separatorColor = self.theme.hairlineColor;
    self.tableView.indicatorStyle = self.theme.isDark ? UIScrollViewIndicatorStyleWhite : UIScrollViewIndicatorStyleBlack;
    self.cancelDivider.backgroundColor = self.theme.hairlineColor;
    [self.cancelButton setTitleColor:self.theme.secondaryOnGlassColor forState:UIControlStateNormal];
    [self.cancelButton setTitleColor:self.theme.primaryOnGlassColor forState:UIControlStateHighlighted];
    self.checkmarkImage = k93_checkmarkImageWithColor(self.theme.accentOnGlassColor);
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
    CGFloat maxAllowedH = floorf((float)MIN(self.maxHeight, bounds.size.height - keyboardOverlap - 56.0f));
    CGFloat h = floorf((float)MAX(88.0f, MIN(naturalH, maxAllowedH)));

    if (self.hasAnchor && self.anchorView && self.anchorView.window) {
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
    self.tableView.scrollEnabled = (totalRowsH > tableH + 1.0f);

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
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseId];
    if (!cell) {
        UITableViewCellStyle cellStyle = action.subtitle.length > 0 ? UITableViewCellStyleSubtitle
                                                                    : UITableViewCellStyleValue1;
        cell = [[UITableViewCell alloc] initWithStyle:cellStyle reuseIdentifier:reuseId];
        cell.backgroundColor = [UIColor clearColor];
        cell.contentView.backgroundColor = [UIColor clearColor];
        UIView *selBg = [[UIView alloc] initWithFrame:CGRectZero];
        cell.selectedBackgroundView = selBg;
    }

    cell.selectedBackgroundView.backgroundColor = self.theme.activePillFillColor;

    if (action.isSectionHeader) {
        cell.textLabel.text = action.title;
        cell.textLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:12.0f] ?: [UIFont boldSystemFontOfSize:12.0f];
        cell.textLabel.textColor = self.theme.secondaryOnGlassColor;
        cell.detailTextLabel.text = nil;
        cell.accessoryView = nil;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.userInteractionEnabled = NO;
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
