#import "K93ReaderChrome.h"
#import <math.h>

static const CGFloat kK93TopBarHeight     = 68.0;
static const CGFloat kK93ScrubBarHeight   = 94.0;
static const CGFloat kK93FooterHeight     = 24.0;
static const CGFloat kK93LeftEdgeFraction = 0.16;

#pragma mark - Crisp CoreGraphics Vector Icons (iOS 8.0+)

static UIImage *k93_iconBackChevron(void) {
    CGSize sz = CGSizeMake(12.0, 20.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 2.0);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    CGContextMoveToPoint(ctx, 9.5, 2.5);
    CGContextAddLineToPoint(ctx, 2.5, 10.0);
    CGContextAddLineToPoint(ctx, 9.5, 17.5);
    CGContextStrokePath(ctx);
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconTOC(void) {
    CGSize sz = CGSizeMake(22.0, 22.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.8);
    CGContextSetLineCap(ctx, kCGLineCapRound);

    CGFloat ys[3] = {5.5, 11.0, 16.5};
    for (int i = 0; i < 3; i++) {
        CGContextFillEllipseInRect(ctx, CGRectMake(2.0, ys[i] - 1.3, 2.6, 2.6));
        CGContextMoveToPoint(ctx, 7.5, ys[i]);
        CGContextAddLineToPoint(ctx, 19.5, ys[i]);
        CGContextStrokePath(ctx);
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconSearch(void) {
    CGSize sz = CGSizeMake(22.0, 22.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.8);
    CGContextSetLineCap(ctx, kCGLineCapRound);

    CGContextStrokeEllipseInRect(ctx, CGRectMake(3.0, 3.0, 12.0, 12.0));
    CGContextMoveToPoint(ctx, 13.6, 13.6);
    CGContextAddLineToPoint(ctx, 19.0, 19.0);
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconBookmark(BOOL filled) {
    CGSize sz = CGSizeMake(20.0, 22.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.7);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    CGMutablePathRef path = CGPathCreateMutable();
    CGPathMoveToPoint(path, NULL, 4.5, 3.0);
    CGPathAddLineToPoint(path, NULL, 15.5, 3.0);
    CGPathAddLineToPoint(path, NULL, 15.5, 19.0);
    CGPathAddLineToPoint(path, NULL, 10.0, 14.5);
    CGPathAddLineToPoint(path, NULL, 4.5, 19.0);
    CGPathCloseSubpath(path);

    CGContextAddPath(ctx, path);
    if (filled) {
        CGContextFillPath(ctx);
    } else {
        CGContextStrokePath(ctx);
    }
    CGPathRelease(path);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconHighlight(void) {
    CGSize sz = CGSizeMake(22.0, 22.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.6);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    /* Slanted marker tip */
    CGContextMoveToPoint(ctx, 13.5, 3.5);
    CGContextAddLineToPoint(ctx, 18.0, 8.0);
    CGContextAddLineToPoint(ctx, 8.5, 17.5);
    CGContextAddLineToPoint(ctx, 4.0, 17.5);
    CGContextAddLineToPoint(ctx, 4.0, 13.0);
    CGContextClosePath(ctx);
    CGContextStrokePath(ctx);

    /* Underline bar */
    CGContextMoveToPoint(ctx, 3.5, 19.8);
    CGContextAddLineToPoint(ctx, 18.5, 19.8);
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconDictionary(void) {
    CGSize sz = CGSizeMake(22.0, 22.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.6);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    /* Open book left and right pages */
    CGContextMoveToPoint(ctx, 11.0, 6.0);
    CGContextAddLineToPoint(ctx, 3.0, 4.5);
    CGContextAddLineToPoint(ctx, 3.0, 16.5);
    CGContextAddLineToPoint(ctx, 11.0, 18.0);
    CGContextAddLineToPoint(ctx, 19.0, 16.5);
    CGContextAddLineToPoint(ctx, 19.0, 4.5);
    CGContextAddLineToPoint(ctx, 11.0, 6.0);
    CGContextStrokePath(ctx);

    /* Center spine */
    CGContextMoveToPoint(ctx, 11.0, 6.0);
    CGContextAddLineToPoint(ctx, 11.0, 18.0);
    CGContextStrokePath(ctx);

    /* Subtle text lines on pages */
    CGContextSetLineWidth(ctx, 1.2);
    CGContextMoveToPoint(ctx, 5.2, 8.8);
    CGContextAddLineToPoint(ctx, 8.8, 9.4);
    CGContextMoveToPoint(ctx, 5.2, 12.2);
    CGContextAddLineToPoint(ctx, 8.8, 12.8);
    CGContextMoveToPoint(ctx, 13.2, 9.4);
    CGContextAddLineToPoint(ctx, 16.8, 8.8);
    CGContextMoveToPoint(ctx, 13.2, 12.8);
    CGContextAddLineToPoint(ctx, 16.8, 12.2);
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconSync(void) {
    CGSize sz = CGSizeMake(22.0, 22.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.7);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    /* Top arc */
    CGContextAddArc(ctx, 11.0, 11.0, 6.5, (CGFloat)(-M_PI * 0.85), (CGFloat)(-M_PI * 0.10), 0);
    CGContextStrokePath(ctx);
    /* Top arrowhead */
    CGContextMoveToPoint(ctx, 15.0, 6.2);
    CGContextAddLineToPoint(ctx, 17.5, 8.8);
    CGContextAddLineToPoint(ctx, 18.8, 5.4);
    CGContextStrokePath(ctx);

    /* Bottom arc */
    CGContextAddArc(ctx, 11.0, 11.0, 6.5, (CGFloat)(M_PI * 0.15), (CGFloat)(M_PI * 0.90), 0);
    CGContextStrokePath(ctx);
    /* Bottom arrowhead */
    CGContextMoveToPoint(ctx, 7.0, 15.8);
    CGContextAddLineToPoint(ctx, 4.5, 13.2);
    CGContextAddLineToPoint(ctx, 3.2, 16.6);
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconSun(CGFloat size) {
    CGSize sz = CGSizeMake(size, size);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(ctx, [UIColor whiteColor].CGColor);
    CGContextSetStrokeColorWithColor(ctx, [UIColor whiteColor].CGColor);
    CGContextSetLineWidth(ctx, 1.7);
    CGContextSetLineCap(ctx, kCGLineCapRound);

    CGFloat c = size * 0.5;
    CGFloat r = size * 0.20;
    CGContextFillEllipseInRect(ctx, CGRectMake(c - r, c - r, r * 2.0, r * 2.0));

    CGFloat innerR = size * 0.30;
    CGFloat outerR = size * 0.43;
    for (int i = 0; i < 8; i++) {
        CGFloat angle = (CGFloat)i * (CGFloat)(M_PI / 4.0);
        CGFloat dx = cos(angle);
        CGFloat dy = sin(angle);
        CGContextMoveToPoint(ctx, c + dx * innerR, c + dy * innerR);
        CGContextAddLineToPoint(ctx, c + dx * outerR, c + dy * outerR);
    }
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

#pragma mark - Brightness OSD Pill

@interface K93BrightnessOSDView : UIView
@property (nonatomic, strong) UIImageView *sunIconView;
@property (nonatomic, strong) UIView *trackView;
@property (nonatomic, strong) UIView *fillView;
@property (nonatomic, strong) UILabel *percentLabel;
@property (nonatomic, assign) CGFloat value;
- (void)updateBrightness:(CGFloat)brightness;
@end

@implementation K93BrightnessOSDView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.86];
        self.layer.cornerRadius = 22.0;
        self.layer.borderWidth = 0.5;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
        self.clipsToBounds = YES;
        self.userInteractionEnabled = NO;

        _sunIconView = [[UIImageView alloc] initWithImage:k93_iconSun(22.0)];
        _sunIconView.tintColor = [UIColor colorWithRed:1.0 green:0.84 blue:0.35 alpha:1.0];
        _sunIconView.contentMode = UIViewContentModeCenter;
        [self addSubview:_sunIconView];

        _trackView = [[UIView alloc] initWithFrame:CGRectZero];
        _trackView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.24];
        _trackView.layer.cornerRadius = 3.0;
        _trackView.clipsToBounds = YES;
        [self addSubview:_trackView];

        _fillView = [[UIView alloc] initWithFrame:CGRectZero];
        _fillView.backgroundColor = [UIColor whiteColor];
        _fillView.layer.cornerRadius = 3.0;
        [_trackView addSubview:_fillView];

        _percentLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _percentLabel.textColor = [UIColor whiteColor];
        _percentLabel.font = [UIFont boldSystemFontOfSize:13.0];
        _percentLabel.textAlignment = NSTextAlignmentRight;
        [self addSubview:_percentLabel];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    self.sunIconView.frame = CGRectMake(14.0, (h - 22.0) * 0.5, 22.0, 22.0);
    CGFloat lblW = 42.0;
    self.percentLabel.frame = CGRectMake(w - lblW - 14.0, 0.0, lblW, h);
    CGFloat trackX = CGRectGetMaxX(self.sunIconView.frame) + 10.0;
    CGFloat trackW = MAX(40.0, CGRectGetMinX(self.percentLabel.frame) - trackX - 10.0);
    self.trackView.frame = CGRectMake(trackX, (h - 6.0) * 0.5, trackW, 6.0);
    CGFloat clamped = MAX(0.0, MIN(1.0, self.value));
    self.fillView.frame = CGRectMake(0.0, 0.0, trackW * clamped, 6.0);
}

- (void)updateBrightness:(CGFloat)brightness {
    self.value = MAX(0.0, MIN(1.0, brightness));
    self.percentLabel.text = [NSString stringWithFormat:@"%d%%", (int)round(self.value * 100.0)];
    [self setNeedsLayout];
}

@end

#pragma mark - K93ReaderChrome

@interface K93ReaderChrome ()
@property (nonatomic, weak) UIView *hostView;
@property (nonatomic, assign, readwrite, getter=isHUDVisible) BOOL hudVisible;

@property (nonatomic, strong, readwrite) UIView *topBar;
@property (nonatomic, strong, nullable) UIVisualEffectView *topBlurView;
@property (nonatomic, strong) UIView *topTintView;
@property (nonatomic, strong) UIView *topBorder;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIButton *highlightButton;
@property (nonatomic, strong) UIButton *searchButton;
@property (nonatomic, strong, readwrite, nullable) UIButton *dictionaryButton;
@property (nonatomic, strong) UIButton *bookmarkButton;
@property (nonatomic, strong) UIButton *tocButton;
@property (nonatomic, strong, readwrite, nullable) UIButton *syncButton;
@property (nonatomic, strong, readwrite, nullable) UIButton *settingsButton;

@property (nonatomic, strong, readwrite) UIView *bottomScrubBar;
@property (nonatomic, strong, nullable) UIVisualEffectView *scrubBlurView;
@property (nonatomic, strong) UIView *scrubTintView;
@property (nonatomic, strong) UIView *scrubBorder;
@property (nonatomic, strong) UISlider *pageSlider;
@property (nonatomic, strong) UIButton *pageJumpButton;
@property (nonatomic, strong) NSMutableArray<UIButton *> *themeQuickButtons;

@property (nonatomic, strong) UIView *scrubPreviewPill;
@property (nonatomic, strong) UILabel *scrubPreviewPageLabel;
@property (nonatomic, strong) UILabel *scrubPreviewChapterLabel;
@property (nonatomic, assign) BOOL isScrubbing;

@property (nonatomic, strong, readwrite) UIView *footerBar;
@property (nonatomic, strong) UIView *footerBorder;
@property (nonatomic, strong) UIView *progressTrackView;
@property (nonatomic, strong) UIView *progressFillView;
@property (nonatomic, strong) UILabel *footerChapterLabel;
@property (nonatomic, strong) UILabel *footerStatusLabel;

@property (nonatomic, strong) UILabel *pillHUD;
@property (nonatomic, strong) K93BrightnessOSDView *brightnessOSD;

@property (nonatomic, strong, readwrite, nullable) UITapGestureRecognizer *tapRecognizer;
@property (nonatomic, strong) UISwipeGestureRecognizer *swipeLeftRecognizer;
@property (nonatomic, strong) UISwipeGestureRecognizer *swipeRightRecognizer;
@property (nonatomic, strong) UIPanGestureRecognizer *brightnessPanRecognizer;

@property (nonatomic, assign) CGFloat brightnessStartValue;
@property (nonatomic, assign) NSInteger currentPageIndex;
@property (nonatomic, assign) NSInteger totalPageCount;
@property (nonatomic, copy) NSString *bookTitleString;
@property (nonatomic, copy) NSString *currentChapterTitle;
@property (nonatomic, strong, nullable) NSTimer *clockTimer;
@property (nonatomic, strong) NSDateFormatter *timeFormatter;
@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, assign) UIBlurEffectStyle activeBlurStyle;
@end

@implementation K93ReaderChrome

- (instancetype)init {
    self = [super init];
    if (self) {
        _footerVisible = YES;
        _showProgressBar = YES;
        _showSyncButton = YES;
        _hudVisible = NO;
        _theme = [K93Theme themeForMode:K93ThemeModeDay];
        _activeBlurStyle = _theme.blurEffectStyle;
        _timeFormatter = [[NSDateFormatter alloc] init];
        _timeFormatter.dateFormat = @"HH:mm";
        _bookTitleString = @"";
        _currentChapterTitle = @"";
        _themeQuickButtons = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc {
    [self detach];
}

- (UIButton *)makeIconButtonWithImage:(UIImage *)image action:(SEL)action accessibilityLabel:(NSString *)label {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setImage:image forState:UIControlStateNormal];
    btn.accessibilityLabel = label;
    btn.contentEdgeInsets = UIEdgeInsetsMake(6.0, 8.0, 6.0, 8.0);
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (BOOL)shouldUseBlurEffectForTheme:(K93Theme *)theme {
    if (UIAccessibilityIsReduceTransparencyEnabled()) {
        return NO;
    }
    if (theme.mode == K93ThemeModeEInk) {
        return NO;
    }
    return ([UIVisualEffectView class] != nil && [UIBlurEffect class] != nil);
}

- (void)rebuildBlurViewsForTheme:(K93Theme *)theme {
    BOOL useBlur = [self shouldUseBlurEffectForTheme:theme];
    if (!useBlur) {
        self.topBlurView.hidden = YES;
        self.scrubBlurView.hidden = YES;
        self.topBar.backgroundColor = theme.chromeBackgroundColor;
        self.bottomScrubBar.backgroundColor = theme.chromeBackgroundColor;
        self.topTintView.backgroundColor = [UIColor clearColor];
        self.scrubTintView.backgroundColor = [UIColor clearColor];
        return;
    }

    if (!self.topBlurView || self.activeBlurStyle != theme.blurEffectStyle) {
        [self.topBlurView removeFromSuperview];
        [self.scrubBlurView removeFromSuperview];

        UIBlurEffect *topEffect = [UIBlurEffect effectWithStyle:theme.blurEffectStyle];
        self.topBlurView = [[UIVisualEffectView alloc] initWithEffect:topEffect];
        self.topBlurView.userInteractionEnabled = NO;
        [self.topBar insertSubview:self.topBlurView atIndex:0];

        UIBlurEffect *scrubEffect = [UIBlurEffect effectWithStyle:theme.blurEffectStyle];
        self.scrubBlurView = [[UIVisualEffectView alloc] initWithEffect:scrubEffect];
        self.scrubBlurView.userInteractionEnabled = NO;
        [self.bottomScrubBar insertSubview:self.scrubBlurView atIndex:0];

        self.activeBlurStyle = theme.blurEffectStyle;
        if (self.hostView) {
            self.topBlurView.frame = self.topBar.bounds;
            self.scrubBlurView.frame = self.bottomScrubBar.bounds;
        }
    }

    self.topBlurView.hidden = NO;
    self.scrubBlurView.hidden = NO;
    self.topBar.backgroundColor = [UIColor clearColor];
    self.bottomScrubBar.backgroundColor = [UIColor clearColor];
    /* Subtle tint wash over frosted blur so Sepia/Day/Night feel rich and cohesive */
    CGFloat tintAlpha = (theme.mode == K93ThemeModeSepia) ? 0.52 : (theme.isDark ? 0.45 : 0.36);
    UIColor *wash = [theme.chromeBackgroundColor colorWithAlphaComponent:tintAlpha];
    self.topTintView.backgroundColor = wash;
    self.scrubTintView.backgroundColor = wash;
}

- (void)attachToView:(UIView *)hostView {
    [self detach];
    self.hostView = hostView;

    [UIDevice currentDevice].batteryMonitoringEnabled = YES;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleReduceTransparencyChanged)
                                                 name:UIAccessibilityReduceTransparencyStatusDidChangeNotification
                                               object:nil];

    /* Top HUD Bar */
    self.topBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.topBar.clipsToBounds = YES;

    self.topTintView = [[UIView alloc] initWithFrame:CGRectZero];
    self.topTintView.userInteractionEnabled = NO;
    [self.topBar addSubview:self.topTintView];

    self.topBorder = [[UIView alloc] initWithFrame:CGRectZero];
    [self.topBar addSubview:self.topBorder];

    self.backButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.backButton setImage:k93_iconBackChevron() forState:UIControlStateNormal];
    [self.backButton setTitle:@" Library" forState:UIControlStateNormal];
    self.backButton.titleLabel.font = [UIFont systemFontOfSize:15.0];
    self.backButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    self.backButton.contentEdgeInsets = UIEdgeInsetsMake(4.0, 4.0, 4.0, 6.0);
    [self.backButton addTarget:self action:@selector(handleBack) forControlEvents:UIControlEventTouchUpInside];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.font = [UIFont boldSystemFontOfSize:14.5];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.subtitleLabel.font = [UIFont systemFontOfSize:11.5];
    self.subtitleLabel.textAlignment = NSTextAlignmentCenter;
    self.subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.highlightButton = [self makeIconButtonWithImage:k93_iconHighlight() action:@selector(handleHighlight) accessibilityLabel:@"Highlight"];
    self.searchButton = [self makeIconButtonWithImage:k93_iconSearch() action:@selector(handleSearch) accessibilityLabel:@"Search"];
    self.dictionaryButton = [self makeIconButtonWithImage:k93_iconDictionary() action:@selector(handleDictionary) accessibilityLabel:@"Dictionary Lookup"];
    self.tocButton = [self makeIconButtonWithImage:k93_iconTOC() action:@selector(handleTOC) accessibilityLabel:@"Contents"];
    self.bookmarkButton = [self makeIconButtonWithImage:k93_iconBookmark(NO) action:@selector(handleBookmark) accessibilityLabel:@"Bookmark"];
    self.syncButton = [self makeIconButtonWithImage:k93_iconSync() action:@selector(handleSync) accessibilityLabel:@"Sync"];

    self.settingsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.settingsButton setTitle:@"Aa" forState:UIControlStateNormal];
    UIFont *aaFont = [UIFont fontWithName:@"Georgia-Bold" size:16.5] ?: [UIFont boldSystemFontOfSize:16.5];
    self.settingsButton.titleLabel.font = aaFont;
    self.settingsButton.accessibilityLabel = @"Appearance and Layout";
    self.settingsButton.contentEdgeInsets = UIEdgeInsetsMake(4.0, 8.0, 4.0, 8.0);
    [self.settingsButton addTarget:self action:@selector(handleSettings) forControlEvents:UIControlEventTouchUpInside];

    [self.topBar addSubview:self.backButton];
    [self.topBar addSubview:self.titleLabel];
    [self.topBar addSubview:self.subtitleLabel];
    [self.topBar addSubview:self.highlightButton];
    [self.topBar addSubview:self.dictionaryButton];
    [self.topBar addSubview:self.searchButton];
    [self.topBar addSubview:self.tocButton];
    [self.topBar addSubview:self.bookmarkButton];
    [self.topBar addSubview:self.syncButton];
    [self.topBar addSubview:self.settingsButton];
    self.topBar.alpha = 0.0;
    self.topBar.hidden = YES;

    /* Bottom Scrubber Bar */
    self.bottomScrubBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.bottomScrubBar.clipsToBounds = YES;

    self.scrubTintView = [[UIView alloc] initWithFrame:CGRectZero];
    self.scrubTintView.userInteractionEnabled = NO;
    [self.bottomScrubBar addSubview:self.scrubTintView];

    self.scrubBorder = [[UIView alloc] initWithFrame:CGRectZero];
    [self.bottomScrubBar addSubview:self.scrubBorder];

    self.pageSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.pageSlider.minimumValue = 0.0f;
    self.pageSlider.maximumValue = 1.0f;
    self.pageSlider.continuous = YES;
    [self.pageSlider addTarget:self action:@selector(handleSliderBegan:) forControlEvents:UIControlEventTouchDown];
    [self.pageSlider addTarget:self action:@selector(handleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [self.pageSlider addTarget:self action:@selector(handleSliderFinished:)
              forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];

    self.pageJumpButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.pageJumpButton.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    self.pageJumpButton.layer.cornerRadius = 13.0;
    self.pageJumpButton.layer.borderWidth = 0.75;
    self.pageJumpButton.contentEdgeInsets = UIEdgeInsetsMake(3.0, 10.0, 3.0, 10.0);
    [self.pageJumpButton addTarget:self action:@selector(handleGoToPage) forControlEvents:UIControlEventTouchUpInside];

    [self.bottomScrubBar addSubview:self.pageSlider];
    [self.bottomScrubBar addSubview:self.pageJumpButton];

    /* Theme quick-pills inside bottom HUD bar */
    [self.themeQuickButtons removeAllObjects];
    NSArray<K93Theme *> *allThemes = [K93Theme allThemes];
    for (K93Theme *t in allThemes) {
        UIButton *pill = [UIButton buttonWithType:UIButtonTypeCustom];
        pill.tag = (NSInteger)t.mode;
        [pill setTitle:t.displayName forState:UIControlStateNormal];
        [pill setTitleColor:t.textColor forState:UIControlStateNormal];
        pill.backgroundColor = t.backgroundColor;
        pill.titleLabel.font = [UIFont boldSystemFontOfSize:12.5];
        pill.layer.cornerRadius = 14.0;
        pill.layer.borderWidth = 1.0;
        [pill addTarget:self action:@selector(handleThemePillTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.bottomScrubBar addSubview:pill];
        [self.themeQuickButtons addObject:pill];
    }

    self.bottomScrubBar.alpha = 0.0;
    self.bottomScrubBar.hidden = YES;

    /* Live Floating Scrubber Preview Tooltip Pill */
    self.scrubPreviewPill = [[UIView alloc] initWithFrame:CGRectZero];
    self.scrubPreviewPill.layer.cornerRadius = 12.0;
    self.scrubPreviewPill.layer.borderWidth = 0.75;
    self.scrubPreviewPill.layer.shadowColor = [UIColor blackColor].CGColor;
    self.scrubPreviewPill.layer.shadowOpacity = 0.18;
    self.scrubPreviewPill.layer.shadowRadius = 8.0;
    self.scrubPreviewPill.layer.shadowOffset = CGSizeMake(0.0, 3.0);
    self.scrubPreviewPill.alpha = 0.0;
    self.scrubPreviewPill.userInteractionEnabled = NO;

    self.scrubPreviewPageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.scrubPreviewPageLabel.font = [UIFont boldSystemFontOfSize:13.0];
    self.scrubPreviewPageLabel.textAlignment = NSTextAlignmentCenter;
    [self.scrubPreviewPill addSubview:self.scrubPreviewPageLabel];

    self.scrubPreviewChapterLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.scrubPreviewChapterLabel.font = [UIFont systemFontOfSize:11.0];
    self.scrubPreviewChapterLabel.textAlignment = NSTextAlignmentCenter;
    self.scrubPreviewChapterLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.scrubPreviewPill addSubview:self.scrubPreviewChapterLabel];

    /* Slim KOReader Footer Bar with Optional Thin Progress Bar */
    self.footerBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.footerBorder = [[UIView alloc] initWithFrame:CGRectZero];
    [self.footerBar addSubview:self.footerBorder];

    self.progressTrackView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.footerBar addSubview:self.progressTrackView];

    self.progressFillView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.progressTrackView addSubview:self.progressFillView];

    self.footerChapterLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.footerChapterLabel.font = [UIFont systemFontOfSize:11.0];
    self.footerChapterLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.footerStatusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.footerStatusLabel.font = [UIFont systemFontOfSize:11.0];
    self.footerStatusLabel.textAlignment = NSTextAlignmentRight;

    [self.footerBar addSubview:self.footerChapterLabel];
    [self.footerBar addSubview:self.footerStatusLabel];
    self.footerBar.hidden = !self.footerVisible;

    /* Translucent Status Toast Pill */
    self.pillHUD = [[UILabel alloc] initWithFrame:CGRectZero];
    self.pillHUD.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.86];
    self.pillHUD.textColor = [UIColor whiteColor];
    self.pillHUD.font = [UIFont boldSystemFontOfSize:13.5];
    self.pillHUD.textAlignment = NSTextAlignmentCenter;
    self.pillHUD.layer.cornerRadius = 17.0;
    self.pillHUD.clipsToBounds = YES;
    self.pillHUD.alpha = 0.0;
    self.pillHUD.userInteractionEnabled = NO;

    /* Brightness Drag Visual OSD Pill */
    self.brightnessOSD = [[K93BrightnessOSDView alloc] initWithFrame:CGRectZero];
    self.brightnessOSD.alpha = 0.0;

    [hostView addSubview:self.footerBar];
    [hostView addSubview:self.bottomScrubBar];
    [hostView addSubview:self.topBar];
    [hostView addSubview:self.scrubPreviewPill];
    [hostView addSubview:self.pillHUD];
    [hostView addSubview:self.brightnessOSD];

    /* Gestures: Tap Zones, Swipes, Left-Edge Brightness Drag */
    self.tapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    self.tapRecognizer.delegate = self;
    [hostView addGestureRecognizer:self.tapRecognizer];

    self.swipeLeftRecognizer = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(handleSwipeLeft:)];
    self.swipeLeftRecognizer.direction = UISwipeGestureRecognizerDirectionLeft;
    self.swipeLeftRecognizer.delegate = self;
    [hostView addGestureRecognizer:self.swipeLeftRecognizer];

    self.swipeRightRecognizer = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(handleSwipeRight:)];
    self.swipeRightRecognizer.direction = UISwipeGestureRecognizerDirectionRight;
    self.swipeRightRecognizer.delegate = self;
    [hostView addGestureRecognizer:self.swipeRightRecognizer];

    self.brightnessPanRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleBrightnessPan:)];
    self.brightnessPanRecognizer.maximumNumberOfTouches = 1;
    self.brightnessPanRecognizer.delegate = self;
    [hostView addGestureRecognizer:self.brightnessPanRecognizer];

    [self applyTheme:self.theme];
    [self refreshFooterStatusText];

    self.clockTimer = [NSTimer scheduledTimerWithTimeInterval:30.0
                                                       target:self
                                                     selector:@selector(refreshFooterStatusText)
                                                     userInfo:nil
                                                      repeats:YES];
}

- (void)detach {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self.clockTimer invalidate];
    self.clockTimer = nil;

    if (self.hostView) {
        if (self.tapRecognizer) [self.hostView removeGestureRecognizer:self.tapRecognizer];
        if (self.swipeLeftRecognizer) [self.hostView removeGestureRecognizer:self.swipeLeftRecognizer];
        if (self.swipeRightRecognizer) [self.hostView removeGestureRecognizer:self.swipeRightRecognizer];
        if (self.brightnessPanRecognizer) [self.hostView removeGestureRecognizer:self.brightnessPanRecognizer];
    }

    [self.topBar removeFromSuperview];
    [self.bottomScrubBar removeFromSuperview];
    [self.scrubPreviewPill removeFromSuperview];
    [self.footerBar removeFromSuperview];
    [self.pillHUD removeFromSuperview];
    [self.brightnessOSD removeFromSuperview];
    self.topBlurView = nil;
    self.scrubBlurView = nil;
    self.hostView = nil;
}

- (void)handleReduceTransparencyChanged {
    [self rebuildBlurViewsForTheme:self.theme];
}

- (void)setFooterVisible:(BOOL)footerVisible {
    _footerVisible = footerVisible;
    self.footerBar.hidden = !footerVisible;
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (void)setShowProgressBar:(BOOL)showProgressBar {
    _showProgressBar = showProgressBar;
    self.progressTrackView.hidden = !showProgressBar;
    self.footerBorder.hidden = showProgressBar;
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (void)setShowHighlightButton:(BOOL)showHighlightButton {
    _showHighlightButton = showHighlightButton;
    self.highlightButton.hidden = !showHighlightButton;
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (void)setShowSearchButton:(BOOL)showSearchButton {
    _showSearchButton = showSearchButton;
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (void)setShowDictionaryButton:(BOOL)showDictionaryButton {
    _showDictionaryButton = showDictionaryButton;
    self.dictionaryButton.hidden = !showDictionaryButton;
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (void)setShowSyncButton:(BOOL)showSyncButton {
    _showSyncButton = showSyncButton;
    self.syncButton.hidden = !showSyncButton;
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (void)setCurrentPageBookmarked:(BOOL)currentPageBookmarked {
    _currentPageBookmarked = currentPageBookmarked;
    [self.bookmarkButton setImage:k93_iconBookmark(currentPageBookmarked) forState:UIControlStateNormal];
    self.bookmarkButton.tintColor = currentPageBookmarked ? self.theme.accentColor : self.theme.textColor;
}

- (BOOL)effectiveSearchButtonVisible {
    if (self.showSearchButton) return YES;
    return [self.delegate respondsToSelector:@selector(readerChromeDidTapSearch:)];
}

- (void)layoutInBounds:(CGRect)bounds {
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat h = CGRectGetHeight(bounds);
    CGFloat statusInset = 20.0;

    /* Top HUD Bar */
    self.topBar.frame = CGRectMake(0.0, 0.0, w, kK93TopBarHeight);
    self.topBlurView.frame = self.topBar.bounds;
    self.topTintView.frame = self.topBar.bounds;
    self.topBorder.frame = CGRectMake(0.0, kK93TopBarHeight - 0.5, w, 0.5);

    CGFloat btnY = statusInset + 5.0;
    CGFloat btnH = kK93TopBarHeight - statusInset - 10.0;
    self.backButton.frame = CGRectMake(12.0, btnY, 92.0, btnH);

    CGFloat rightX = w - 12.0;
    CGFloat iconW = 40.0;
    CGFloat gap = 4.0;

    /* Right-to-left: [Aa] [Sync?] [Bookmark] [TOC] [Search?] [Dictionary?] [Highlight?] */
    CGFloat aaW = 44.0;
    rightX -= aaW;
    self.settingsButton.frame = CGRectMake(rightX, btnY, aaW, btnH);

    self.syncButton.hidden = !self.showSyncButton;
    if (self.showSyncButton) {
        rightX -= (iconW + gap);
        self.syncButton.frame = CGRectMake(rightX, btnY, iconW, btnH);
    }

    rightX -= (iconW + gap);
    self.bookmarkButton.frame = CGRectMake(rightX, btnY, iconW, btnH);

    rightX -= (iconW + gap);
    self.tocButton.frame = CGRectMake(rightX, btnY, iconW, btnH);

    BOOL showSearch = [self effectiveSearchButtonVisible];
    self.searchButton.hidden = !showSearch;
    if (showSearch) {
        rightX -= (iconW + gap);
        self.searchButton.frame = CGRectMake(rightX, btnY, iconW, btnH);
    }

    self.dictionaryButton.hidden = !self.showDictionaryButton;
    if (self.showDictionaryButton) {
        rightX -= (iconW + gap);
        self.dictionaryButton.frame = CGRectMake(rightX, btnY, iconW, btnH);
    }

    self.highlightButton.hidden = !self.showHighlightButton;
    if (self.showHighlightButton) {
        rightX -= (iconW + gap);
        self.highlightButton.frame = CGRectMake(rightX, btnY, iconW, btnH);
    }

    /* Centered book title + subtle chapter subtitle */
    CGFloat leftLimit = CGRectGetMaxX(self.backButton.frame) + 10.0;
    CGFloat rightLimit = rightX - 10.0;
    CGFloat availW = MAX(40.0, rightLimit - leftLimit);
    /* Try to center symmetrically if space allows */
    CGFloat maxSymHalf = MIN(w * 0.5 - leftLimit, rightLimit - w * 0.5);
    CGFloat titleX = leftLimit;
    CGFloat titleW = availW;
    if (maxSymHalf >= 120.0) {
        titleW = maxSymHalf * 2.0;
        titleX = w * 0.5 - maxSymHalf;
    }

    BOOL hasSubtitle = (self.currentChapterTitle.length > 0 &&
                        ![self.currentChapterTitle isEqualToString:self.bookTitleString]);
    self.subtitleLabel.hidden = !hasSubtitle;
    if (hasSubtitle) {
        self.titleLabel.frame = CGRectMake(titleX, statusInset + 5.0, titleW, 20.0);
        self.subtitleLabel.frame = CGRectMake(titleX, statusInset + 25.0, titleW, 16.0);
    } else {
        self.titleLabel.frame = CGRectMake(titleX, btnY, titleW, btnH);
        self.subtitleLabel.frame = CGRectZero;
    }

    /* Footer Bar */
    self.footerBar.frame = CGRectMake(0.0, h - kK93FooterHeight, w, kK93FooterHeight);
    self.footerBorder.frame = CGRectMake(0.0, 0.0, w, 0.5);
    self.footerBorder.hidden = self.showProgressBar;

    self.progressTrackView.hidden = !self.showProgressBar;
    self.progressTrackView.frame = CGRectMake(0.0, 0.0, w, 2.0);
    [self updateProgressBarFill];

    CGFloat statusW = MIN(320.0, w * 0.58);
    self.footerStatusLabel.frame = CGRectMake(w - statusW - 14.0, 3.0, statusW, kK93FooterHeight - 5.0);
    self.footerChapterLabel.frame = CGRectMake(14.0, 3.0, MAX(40.0, w - statusW - 36.0), kK93FooterHeight - 5.0);

    /* Bottom Scrubber Bar */
    CGFloat scrubBottom = self.footerVisible ? (h - kK93FooterHeight) : h;
    self.bottomScrubBar.frame = CGRectMake(0.0, scrubBottom - kK93ScrubBarHeight, w, kK93ScrubBarHeight);
    self.scrubBlurView.frame = self.bottomScrubBar.bounds;
    self.scrubTintView.frame = self.bottomScrubBar.bounds;
    self.scrubBorder.frame = CGRectMake(0.0, 0.0, w, 0.5);

    CGFloat jumpW = 104.0;
    self.pageJumpButton.frame = CGRectMake(w - jumpW - 18.0, 12.0, jumpW, 28.0);
    self.pageSlider.frame = CGRectMake(20.0, 10.0, MAX(80.0, w - jumpW - 52.0), 32.0);

    /* Theme quick-pills centered in row 2 */
    NSUInteger pillCount = self.themeQuickButtons.count;
    if (pillCount > 0) {
        CGFloat pillGap = 10.0;
        CGFloat maxRowW = MIN(w - 40.0, 380.0);
        CGFloat pillW = floor((maxRowW - pillGap * (CGFloat)(pillCount - 1)) / (CGFloat)pillCount);
        CGFloat totalRowW = pillW * (CGFloat)pillCount + pillGap * (CGFloat)(pillCount - 1);
        CGFloat startX = floor((w - totalRowW) * 0.5);
        for (NSUInteger i = 0; i < pillCount; i++) {
            self.themeQuickButtons[i].frame = CGRectMake(startX + (CGFloat)i * (pillW + pillGap), 52.0, pillW, 28.0);
        }
    }

    /* Update floating scrubber preview pill if active */
    [self positionScrubPreviewPill];

    /* Centered Status Toast Pill */
    CGFloat pillW = MIN(260.0, w - 40.0);
    CGFloat pillH = 34.0;
    self.pillHUD.frame = CGRectMake((w - pillW) * 0.5, kK93TopBarHeight + 16.0, pillW, pillH);

    /* Brightness OSD Pill */
    CGFloat osdW = 224.0;
    CGFloat osdH = 44.0;
    self.brightnessOSD.frame = CGRectMake((w - osdW) * 0.5, kK93TopBarHeight + 16.0, osdW, osdH);
}

- (void)updateProgressBarFill {
    CGFloat w = CGRectGetWidth(self.progressTrackView.bounds);
    if (w <= 0.0 || self.totalPageCount <= 0) {
        self.progressFillView.frame = CGRectZero;
        return;
    }
    CGFloat frac = (CGFloat)(self.currentPageIndex + 1) / (CGFloat)MAX(1, self.totalPageCount);
    frac = MAX(0.0, MIN(1.0, frac));
    self.progressFillView.frame = CGRectMake(0.0, 0.0, w * frac, CGRectGetHeight(self.progressTrackView.bounds));
}

- (void)positionScrubPreviewPill {
    if (!self.hostView) return;
    CGFloat w = CGRectGetWidth(self.hostView.bounds);
    CGFloat pillW = MIN(250.0, w - 32.0);
    BOOL hasSub = (self.scrubPreviewChapterLabel.text.length > 0);
    CGFloat pillH = hasSub ? 48.0 : 32.0;

    CGRect sliderFrame = self.pageSlider.frame;
    CGFloat frac = 0.0;
    if (self.pageSlider.maximumValue > self.pageSlider.minimumValue) {
        frac = (self.pageSlider.value - self.pageSlider.minimumValue) /
               (self.pageSlider.maximumValue - self.pageSlider.minimumValue);
    }
    CGFloat thumbX = CGRectGetMinX(sliderFrame) + 14.0 + frac * MAX(0.0, CGRectGetWidth(sliderFrame) - 28.0);
    CGFloat pillX = thumbX - pillW * 0.5;
    pillX = MAX(16.0, MIN(pillX, w - pillW - 16.0));
    CGFloat pillY = CGRectGetMinY(self.bottomScrubBar.frame) - pillH - 10.0;

    self.scrubPreviewPill.frame = CGRectMake(pillX, pillY, pillW, pillH);
    if (hasSub) {
        self.scrubPreviewPageLabel.frame = CGRectMake(12.0, 6.0, pillW - 24.0, 18.0);
        self.scrubPreviewChapterLabel.frame = CGRectMake(12.0, 25.0, pillW - 24.0, 16.0);
    } else {
        self.scrubPreviewPageLabel.frame = CGRectMake(12.0, 0.0, pillW - 24.0, pillH);
        self.scrubPreviewChapterLabel.frame = CGRectZero;
    }
}

- (void)applyTheme:(K93Theme *)theme {
    self.theme = theme;
    [self rebuildBlurViewsForTheme:theme];

    self.footerBar.backgroundColor = theme.backgroundColor;
    self.topBorder.backgroundColor = theme.borderColor;
    self.scrubBorder.backgroundColor = theme.borderColor;
    self.footerBorder.backgroundColor = theme.borderColor;

    self.progressTrackView.backgroundColor = theme.progressTrackColor;
    self.progressFillView.backgroundColor = theme.accentColor;

    self.titleLabel.textColor = theme.textColor;
    self.subtitleLabel.textColor = theme.secondaryTextColor;
    self.footerChapterLabel.textColor = theme.secondaryTextColor;
    self.footerStatusLabel.textColor = theme.secondaryTextColor;

    self.backButton.tintColor = theme.accentColor;
    [self.backButton setTitleColor:theme.accentColor forState:UIControlStateNormal];

    self.settingsButton.tintColor = theme.textColor;
    [self.settingsButton setTitleColor:theme.textColor forState:UIControlStateNormal];

    NSArray<UIButton *> *iconButtons = @[
        self.highlightButton, self.dictionaryButton, self.searchButton, self.tocButton, self.syncButton
    ];
    for (UIButton *b in iconButtons) {
        b.tintColor = theme.textColor;
    }
    self.bookmarkButton.tintColor = self.currentPageBookmarked ? theme.accentColor : theme.textColor;

    self.pageSlider.minimumTrackTintColor = theme.accentColor;
    self.pageSlider.maximumTrackTintColor = theme.borderColor;

    self.pageJumpButton.backgroundColor = theme.isDark
        ? [UIColor colorWithWhite:1.0 alpha:0.08]
        : [UIColor colorWithWhite:0.0 alpha:0.05];
    self.pageJumpButton.layer.borderColor = theme.borderColor.CGColor;
    [self.pageJumpButton setTitleColor:theme.textColor forState:UIControlStateNormal];

    for (UIButton *pill in self.themeQuickButtons) {
        BOOL sel = (pill.tag == (NSInteger)theme.mode);
        pill.layer.borderWidth = sel ? 2.2 : 1.0;
        pill.layer.borderColor = sel ? theme.accentColor.CGColor : theme.borderColor.CGColor;
    }

    self.scrubPreviewPill.backgroundColor = theme.surfaceColor;
    self.scrubPreviewPill.layer.borderColor = theme.borderColor.CGColor;
    self.scrubPreviewPageLabel.textColor = theme.textColor;
    self.scrubPreviewChapterLabel.textColor = theme.secondaryTextColor;
}

- (void)setBookTitle:(NSString *)title {
    self.bookTitleString = title ?: @"";
    self.titleLabel.text = self.bookTitleString;
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (NSString *)formattedPageRatioForIndex:(NSInteger)idx {
    if (self.totalPagesApproximate) {
        return [NSString stringWithFormat:@"%ld / ~%ld", (long)(idx + 1), (long)self.totalPageCount];
    }
    return [NSString stringWithFormat:@"%ld / %ld", (long)(idx + 1), (long)self.totalPageCount];
}

- (void)updatePageIndex:(NSInteger)pageIndex
             totalPages:(NSInteger)totalPages
           chapterTitle:(nullable NSString *)chapterTitle {
    [self updatePageIndex:pageIndex
               totalPages:totalPages
            isApproximate:self.totalPagesApproximate
             chapterTitle:chapterTitle];
}

- (void)updatePageIndex:(NSInteger)pageIndex
             totalPages:(NSInteger)totalPages
          isApproximate:(BOOL)approximate
           chapterTitle:(nullable NSString *)chapterTitle {
    self.currentPageIndex = MAX(0, pageIndex);
    self.totalPageCount = MAX(1, totalPages);
    self.totalPagesApproximate = approximate;
    self.currentChapterTitle = chapterTitle ?: @"";

    self.pageSlider.minimumValue = 0.0f;
    self.pageSlider.maximumValue = (float)MAX(0, self.totalPageCount - 1);
    if (!self.isScrubbing) {
        self.pageSlider.value = (float)MIN(self.currentPageIndex, self.totalPageCount - 1);
    }

    [self.pageJumpButton setTitle:[self formattedPageRatioForIndex:self.currentPageIndex]
                         forState:UIControlStateNormal];
    self.subtitleLabel.text = self.currentChapterTitle;
    self.footerChapterLabel.text = self.currentChapterTitle;
    [self updateProgressBarFill];
    [self refreshFooterStatusText];
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (void)refreshFooterStatusText {
    NSInteger dispPage = MIN(self.currentPageIndex + 1, self.totalPageCount);
    double pct = (self.totalPageCount > 0) ? ((double)dispPage * 100.0 / (double)self.totalPageCount) : 0.0;
    NSString *clock = [self.timeFormatter stringFromDate:[NSDate date]] ?: @"";

    float bat = [UIDevice currentDevice].batteryLevel;
    NSString *batStr = (bat >= 0.0f) ? [NSString stringWithFormat:@"%d%%", (int)roundf(bat * 100.0f)] : @"--";

    NSString *totalPrefix = self.totalPagesApproximate ? @"~" : @"";
    self.footerStatusLabel.text = [NSString stringWithFormat:@"Page %ld / %@%ld (%.0f%%)  %@  Bat %@",
                                   (long)dispPage, totalPrefix, (long)self.totalPageCount, pct, clock, batStr];
}

- (CGRect)settingsButtonRectInHostView {
    if (!self.hostView || !self.settingsButton) {
        CGFloat w = self.hostView ? CGRectGetWidth(self.hostView.bounds) : 768.0;
        return CGRectMake(w - 56.0, 24.0, 44.0, 40.0);
    }
    return [self.topBar convertRect:self.settingsButton.frame toView:self.hostView];
}

- (void)setHUDVisible:(BOOL)visible animated:(BOOL)animated {
    self.hudVisible = visible;
    if (visible) {
        self.topBar.hidden = NO;
        self.bottomScrubBar.hidden = NO;
        [self.hostView bringSubviewToFront:self.footerBar];
        [self.hostView bringSubviewToFront:self.bottomScrubBar];
        [self.hostView bringSubviewToFront:self.topBar];
        [self.hostView bringSubviewToFront:self.scrubPreviewPill];
        [self.hostView bringSubviewToFront:self.pillHUD];
        [self.hostView bringSubviewToFront:self.brightnessOSD];
    } else {
        self.scrubPreviewPill.alpha = 0.0;
    }

    void (^changes)(void) = ^{
        self.topBar.alpha = visible ? 1.0 : 0.0;
        self.bottomScrubBar.alpha = visible ? 1.0 : 0.0;
    };
    void (^done)(BOOL) = ^(BOOL finished) {
        (void)finished;
        if (!self.hudVisible) {
            self.topBar.hidden = YES;
            self.bottomScrubBar.hidden = YES;
        }
    };

    if (animated) {
        [UIView animateWithDuration:0.2 animations:changes completion:done];
    } else {
        changes();
        done(YES);
    }

    if ([self.delegate respondsToSelector:@selector(readerChrome:didToggleHUD:)]) {
        [self.delegate readerChrome:self didToggleHUD:visible];
    }
}

- (void)toggleHUDAnimated:(BOOL)animated {
    [self setHUDVisible:!self.hudVisible animated:animated];
}

- (void)showToastMessage:(NSString *)message {
    self.pillHUD.text = message;
    self.brightnessOSD.alpha = 0.0;
    [self.hostView bringSubviewToFront:self.pillHUD];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hidePillHUD) object:nil];
    [UIView animateWithDuration:0.15 animations:^{
        self.pillHUD.alpha = 1.0;
    }];
    [self performSelector:@selector(hidePillHUD) withObject:nil afterDelay:1.15];
}

- (void)hidePillHUD {
    [UIView animateWithDuration:0.25 animations:^{
        self.pillHUD.alpha = 0.0;
    }];
}

- (void)showBrightnessOSD:(CGFloat)brightness {
    self.pillHUD.alpha = 0.0;
    [self.brightnessOSD updateBrightness:brightness];
    [self.hostView bringSubviewToFront:self.brightnessOSD];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideBrightnessOSD) object:nil];
    if (self.brightnessOSD.alpha < 0.99) {
        [UIView animateWithDuration:0.12 animations:^{
            self.brightnessOSD.alpha = 1.0;
        }];
    }
}

- (void)scheduleHideBrightnessOSD {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideBrightnessOSD) object:nil];
    [self performSelector:@selector(hideBrightnessOSD) withObject:nil afterDelay:0.85];
}

- (void)hideBrightnessOSD {
    [UIView animateWithDuration:0.28 animations:^{
        self.brightnessOSD.alpha = 0.0;
    }];
}

+ (UIAlertController *)goToPageAlertWithCurrentPage:(NSInteger)currentPage
                                         totalPages:(NSInteger)totalPages
                                          onConfirm:(void (^)(NSInteger pageIndex))onConfirm {
    NSInteger safeTotal = MAX(1, totalPages);
    NSString *msg = [NSString stringWithFormat:@"Enter a page number between 1 and %ld.", (long)safeTotal];
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Go to Page"
                                            message:msg
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.placeholder = [NSString stringWithFormat:@"%ld", (long)(currentPage + 1)];
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Jump" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        NSString *raw = alert.textFields.firstObject.text ?: @"";
        NSInteger entered = [raw integerValue];
        if (entered >= 1) {
            NSInteger idx = MAX(0, MIN(entered - 1, safeTotal - 1));
            if (onConfirm) {
                onConfirm(idx);
            }
        }
    }]];
    return alert;
}

#pragma mark - Gestures

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if ([self.delegate respondsToSelector:@selector(readerChromeShouldHandleGestures:)]) {
        if (![self.delegate readerChromeShouldHandleGestures:self]) {
            return (gestureRecognizer == self.tapRecognizer);
        }
    }

    CGPoint pt = [gestureRecognizer locationInView:self.hostView];
    if (self.hudVisible) {
        if (CGRectContainsPoint(self.topBar.frame, pt) ||
            CGRectContainsPoint(self.bottomScrubBar.frame, pt)) {
            return NO;
        }
    }

    if (gestureRecognizer == self.brightnessPanRecognizer) {
        CGFloat edgeWidth = CGRectGetWidth(self.hostView.bounds) * kK93LeftEdgeFraction;
        if (pt.x > edgeWidth) {
            return NO;
        }
        CGPoint vel = [self.brightnessPanRecognizer velocityInView:self.hostView];
        return fabs(vel.y) > fabs(vel.x) * 1.2;
    }

    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    if (gestureRecognizer == self.brightnessPanRecognizer) {
        return NO;
    }
    (void)otherGestureRecognizer;
    return NO;
}

- (void)handleTap:(UITapGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateEnded) return;
    CGPoint pt = [gr locationInView:self.hostView];
    CGFloat w = CGRectGetWidth(self.hostView.bounds);
    if (w <= 1.0) return;

    CGFloat frac = pt.x / w;
    if (frac < 0.25) {
        if (self.rightToLeft) {
            [self.delegate readerChromeDidRequestNextPage:self];
        } else {
            [self.delegate readerChromeDidRequestPreviousPage:self];
        }
    } else if (frac > 0.75) {
        if (self.rightToLeft) {
            [self.delegate readerChromeDidRequestPreviousPage:self];
        } else {
            [self.delegate readerChromeDidRequestNextPage:self];
        }
    } else {
        [self toggleHUDAnimated:YES];
    }
}

- (void)handleSwipeLeft:(UISwipeGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateEnded) return;
    if (self.rightToLeft) {
        [self.delegate readerChromeDidRequestPreviousPage:self];
    } else {
        [self.delegate readerChromeDidRequestNextPage:self];
    }
}

- (void)handleSwipeRight:(UISwipeGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateEnded) return;
    if (self.rightToLeft) {
        [self.delegate readerChromeDidRequestNextPage:self];
    } else {
        [self.delegate readerChromeDidRequestPreviousPage:self];
    }
}

- (void)handleBrightnessPan:(UIPanGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateBegan) {
        self.brightnessStartValue = [UIScreen mainScreen].brightness;
        [self showBrightnessOSD:self.brightnessStartValue];
    } else if (gr.state == UIGestureRecognizerStateChanged) {
        CGPoint trans = [gr translationInView:self.hostView];
        CGFloat span = MAX(220.0, CGRectGetHeight(self.hostView.bounds) * 0.55);
        CGFloat delta = -trans.y / span;
        CGFloat nextVal = self.brightnessStartValue + delta;
        if (nextVal < 0.02) nextVal = 0.02;
        if (nextVal > 1.0) nextVal = 1.0;
        [UIScreen mainScreen].brightness = nextVal;
        [self showBrightnessOSD:nextVal];
    } else if (gr.state == UIGestureRecognizerStateEnded ||
               gr.state == UIGestureRecognizerStateCancelled ||
               gr.state == UIGestureRecognizerStateFailed) {
        [self scheduleHideBrightnessOSD];
    }
}

#pragma mark - Button, Theme Pill & Slider Actions

- (void)handleBack {
    [self.delegate readerChromeDidTapBack:self];
}

- (void)handleHighlight {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapHighlight:)]) {
        [self.delegate readerChromeDidTapHighlight:self];
    }
}

- (void)handleSearch {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapSearch:)]) {
        [self.delegate readerChromeDidTapSearch:self];
    }
}

- (void)handleDictionary {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapDictionary:)]) {
        [self.delegate readerChromeDidTapDictionary:self];
    }
}

- (void)handleBookmark {
    [self.delegate readerChromeDidTapBookmark:self];
}

- (void)handleTOC {
    [self.delegate readerChromeDidTapTOC:self];
}

- (void)handleSettings {
    [self.delegate readerChromeDidTapSettings:self];
}

- (void)handleSync {
    [self.delegate readerChromeDidTapSync:self];
}

- (void)handleGoToPage {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidRequestGoToPage:)]) {
        [self.delegate readerChromeDidRequestGoToPage:self];
    }
}

- (void)handleThemePillTapped:(UIButton *)sender {
    K93ThemeMode mode = (K93ThemeMode)sender.tag;
    if ([self.delegate respondsToSelector:@selector(readerChrome:didSelectThemeMode:)]) {
        [self.delegate readerChrome:self didSelectThemeMode:mode];
    }
}

- (void)updateScrubPreviewForPageIndex:(NSInteger)idx {
    NSInteger clamped = MAX(0, MIN(idx, MAX(0, self.totalPageCount - 1)));
    double pct = (self.totalPageCount > 0) ? ((double)(clamped + 1) * 100.0 / (double)self.totalPageCount) : 0.0;
    NSString *approx = self.totalPagesApproximate ? @"~" : @"";
    self.scrubPreviewPageLabel.text = [NSString stringWithFormat:@"Page %ld of %@%ld (%.0f%%)",
                                       (long)(clamped + 1), approx, (long)self.totalPageCount, pct];

    NSString *sub = nil;
    if ([self.delegate respondsToSelector:@selector(readerChrome:previewSubtitleForPageIndex:)]) {
        sub = [self.delegate readerChrome:self previewSubtitleForPageIndex:clamped];
    }
    self.scrubPreviewChapterLabel.text = sub.length > 0 ? sub : @"";
    [self.pageJumpButton setTitle:[self formattedPageRatioForIndex:clamped] forState:UIControlStateNormal];
    [self positionScrubPreviewPill];
}

- (void)handleSliderBegan:(UISlider *)slider {
    self.isScrubbing = YES;
    NSInteger idx = (NSInteger)llroundf(slider.value);
    [self updateScrubPreviewForPageIndex:idx];
    [self.hostView bringSubviewToFront:self.scrubPreviewPill];
    [UIView animateWithDuration:0.15 animations:^{
        self.scrubPreviewPill.alpha = 1.0;
    }];
}

- (void)handleSliderChanged:(UISlider *)slider {
    NSInteger idx = (NSInteger)llroundf(slider.value);
    [self updateScrubPreviewForPageIndex:idx];
    if (self.scrubPreviewPill.alpha < 0.99) {
        self.isScrubbing = YES;
        [UIView animateWithDuration:0.12 animations:^{
            self.scrubPreviewPill.alpha = 1.0;
        }];
    }
}

- (void)handleSliderFinished:(UISlider *)slider {
    self.isScrubbing = NO;
    NSInteger idx = (NSInteger)llroundf(slider.value);
    [UIView animateWithDuration:0.18 animations:^{
        self.scrubPreviewPill.alpha = 0.0;
    }];
    [self.delegate readerChrome:self didScrubToPageIndex:idx];
}

@end
