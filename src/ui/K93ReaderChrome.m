#import "K93ReaderChrome.h"

static const CGFloat kK93TopBarHeight     = 64.0;
static const CGFloat kK93ScrubBarHeight   = 54.0;
static const CGFloat kK93FooterHeight     = 24.0;
static const CGFloat kK93LeftEdgeFraction = 0.18;

@interface K93ReaderChrome ()
@property (nonatomic, weak) UIView *hostView;
@property (nonatomic, assign, readwrite, getter=isHUDVisible) BOOL hudVisible;

@property (nonatomic, strong, readwrite) UIView *topBar;
@property (nonatomic, strong) UIView *topBorder;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *highlightButton;
@property (nonatomic, strong) UIButton *bookmarkButton;
@property (nonatomic, strong) UIButton *tocButton;
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UIButton *syncButton;

@property (nonatomic, strong, readwrite) UIView *bottomScrubBar;
@property (nonatomic, strong) UIView *scrubBorder;
@property (nonatomic, strong) UISlider *pageSlider;
@property (nonatomic, strong) UILabel *scrubPageLabel;

@property (nonatomic, strong, readwrite) UIView *footerBar;
@property (nonatomic, strong) UIView *footerBorder;
@property (nonatomic, strong) UILabel *footerChapterLabel;
@property (nonatomic, strong) UILabel *footerStatusLabel;

@property (nonatomic, strong) UILabel *pillHUD;
@property (nonatomic, strong, readwrite, nullable) UITapGestureRecognizer *tapRecognizer;
@property (nonatomic, strong) UISwipeGestureRecognizer *swipeLeftRecognizer;
@property (nonatomic, strong) UISwipeGestureRecognizer *swipeRightRecognizer;
@property (nonatomic, strong) UIPanGestureRecognizer *brightnessPanRecognizer;

@property (nonatomic, assign) CGFloat brightnessStartValue;
@property (nonatomic, assign) NSInteger currentPageIndex;
@property (nonatomic, assign) NSInteger totalPageCount;
@property (nonatomic, copy) NSString *currentChapterTitle;
@property (nonatomic, strong, nullable) NSTimer *clockTimer;
@property (nonatomic, strong) NSDateFormatter *timeFormatter;
@property (nonatomic, strong) K93Theme *theme;
@end

@implementation K93ReaderChrome

- (instancetype)init {
    self = [super init];
    if (self) {
        _footerVisible = YES;
        _hudVisible = NO;
        _theme = [K93Theme themeForMode:K93ThemeModeDay];
        _timeFormatter = [[NSDateFormatter alloc] init];
        _timeFormatter.dateFormat = @"HH:mm";
        _currentChapterTitle = @"";
    }
    return self;
}

- (void)dealloc {
    [self detach];
}

- (UIButton *)makeHUDButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont boldSystemFontOfSize:14.0];
    btn.contentEdgeInsets = UIEdgeInsetsMake(4.0, 8.0, 4.0, 8.0);
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)attachToView:(UIView *)hostView {
    [self detach];
    self.hostView = hostView;

    [UIDevice currentDevice].batteryMonitoringEnabled = YES;

    /* Top HUD Bar */
    self.topBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.topBorder = [[UIView alloc] initWithFrame:CGRectZero];
    [self.topBar addSubview:self.topBorder];

    self.backButton = [self makeHUDButtonWithTitle:@"< Library" action:@selector(handleBack)];
    self.backButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.highlightButton = [self makeHUDButtonWithTitle:@"Mark" action:@selector(handleHighlight)];
    self.bookmarkButton = [self makeHUDButtonWithTitle:@"BM" action:@selector(handleBookmark)];
    self.tocButton = [self makeHUDButtonWithTitle:@"TOC" action:@selector(handleTOC)];
    self.settingsButton = [self makeHUDButtonWithTitle:@"Aa" action:@selector(handleSettings)];
    self.syncButton = [self makeHUDButtonWithTitle:@"Sync" action:@selector(handleSync)];

    [self.topBar addSubview:self.backButton];
    [self.topBar addSubview:self.titleLabel];
    [self.topBar addSubview:self.highlightButton];
    [self.topBar addSubview:self.bookmarkButton];
    [self.topBar addSubview:self.tocButton];
    [self.topBar addSubview:self.settingsButton];
    [self.topBar addSubview:self.syncButton];
    self.topBar.alpha = 0.0;
    self.topBar.hidden = YES;

    /* Bottom Scrubber Bar */
    self.bottomScrubBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.scrubBorder = [[UIView alloc] initWithFrame:CGRectZero];
    [self.bottomScrubBar addSubview:self.scrubBorder];

    self.pageSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.pageSlider.minimumValue = 0.0f;
    self.pageSlider.maximumValue = 1.0f;
    self.pageSlider.continuous = YES;
    [self.pageSlider addTarget:self action:@selector(handleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [self.pageSlider addTarget:self action:@selector(handleSliderFinished:)
              forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];

    self.scrubPageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.scrubPageLabel.font = [UIFont systemFontOfSize:13.0];
    self.scrubPageLabel.textAlignment = NSTextAlignmentRight;

    [self.bottomScrubBar addSubview:self.pageSlider];
    [self.bottomScrubBar addSubview:self.scrubPageLabel];
    self.bottomScrubBar.alpha = 0.0;
    self.bottomScrubBar.hidden = YES;

    /* Slim KOReader Footer Bar */
    self.footerBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.footerBorder = [[UIView alloc] initWithFrame:CGRectZero];
    [self.footerBar addSubview:self.footerBorder];

    self.footerChapterLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.footerChapterLabel.font = [UIFont systemFontOfSize:11.0];
    self.footerChapterLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.footerStatusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.footerStatusLabel.font = [UIFont systemFontOfSize:11.0];
    self.footerStatusLabel.textAlignment = NSTextAlignmentRight;

    [self.footerBar addSubview:self.footerChapterLabel];
    [self.footerBar addSubview:self.footerStatusLabel];
    self.footerBar.hidden = !self.footerVisible;

    /* Translucent Brightness / Status Pill */
    self.pillHUD = [[UILabel alloc] initWithFrame:CGRectZero];
    self.pillHUD.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.84];
    self.pillHUD.textColor = [UIColor whiteColor];
    self.pillHUD.font = [UIFont boldSystemFontOfSize:14.0];
    self.pillHUD.textAlignment = NSTextAlignmentCenter;
    self.pillHUD.layer.cornerRadius = 16.0;
    self.pillHUD.clipsToBounds = YES;
    self.pillHUD.alpha = 0.0;
    self.pillHUD.userInteractionEnabled = NO;

    [hostView addSubview:self.footerBar];
    [hostView addSubview:self.bottomScrubBar];
    [hostView addSubview:self.topBar];
    [hostView addSubview:self.pillHUD];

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
    [self.footerBar removeFromSuperview];
    [self.pillHUD removeFromSuperview];
    self.hostView = nil;
}

- (void)setFooterVisible:(BOOL)footerVisible {
    _footerVisible = footerVisible;
    self.footerBar.hidden = !footerVisible;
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

- (void)setCurrentPageBookmarked:(BOOL)currentPageBookmarked {
    _currentPageBookmarked = currentPageBookmarked;
    [self.bookmarkButton setTitle:(currentPageBookmarked ? @"★ BM" : @"☆ BM") forState:UIControlStateNormal];
}

- (void)layoutInBounds:(CGRect)bounds {
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat h = CGRectGetHeight(bounds);
    CGFloat statusInset = 20.0;

    /* Top HUD Bar */
    self.topBar.frame = CGRectMake(0.0, 0.0, w, kK93TopBarHeight);
    self.topBorder.frame = CGRectMake(0.0, kK93TopBarHeight - 0.5, w, 0.5);

    CGFloat btnY = statusInset + 4.0;
    CGFloat btnH = kK93TopBarHeight - statusInset - 8.0;
    self.backButton.frame = CGRectMake(10.0, btnY, 92.0, btnH);

    CGFloat rightX = w - 10.0;
    CGFloat syncW = 54.0;
    rightX -= syncW;
    self.syncButton.frame = CGRectMake(rightX, btnY, syncW, btnH);

    CGFloat settingsW = 46.0;
    rightX -= (settingsW + 4.0);
    self.settingsButton.frame = CGRectMake(rightX, btnY, settingsW, btnH);

    CGFloat tocW = 52.0;
    rightX -= (tocW + 4.0);
    self.tocButton.frame = CGRectMake(rightX, btnY, tocW, btnH);

    CGFloat bmW = 58.0;
    rightX -= (bmW + 4.0);
    self.bookmarkButton.frame = CGRectMake(rightX, btnY, bmW, btnH);

    self.highlightButton.hidden = !self.showHighlightButton;
    if (self.showHighlightButton) {
        CGFloat hlW = 56.0;
        rightX -= (hlW + 4.0);
        self.highlightButton.frame = CGRectMake(rightX, btnY, hlW, btnH);
    }

    CGFloat titleX = CGRectGetMaxX(self.backButton.frame) + 8.0;
    CGFloat titleW = MAX(40.0, rightX - titleX - 8.0);
    self.titleLabel.frame = CGRectMake(titleX, btnY, titleW, btnH);

    /* Footer Bar */
    self.footerBar.frame = CGRectMake(0.0, h - kK93FooterHeight, w, kK93FooterHeight);
    self.footerBorder.frame = CGRectMake(0.0, 0.0, w, 0.5);
    CGFloat statusW = MIN(310.0, w * 0.58);
    self.footerStatusLabel.frame = CGRectMake(w - statusW - 14.0, 2.0, statusW, kK93FooterHeight - 4.0);
    self.footerChapterLabel.frame = CGRectMake(14.0, 2.0, MAX(40.0, w - statusW - 36.0), kK93FooterHeight - 4.0);

    /* Bottom Scrubber Bar */
    CGFloat scrubBottom = self.footerVisible ? (h - kK93FooterHeight) : h;
    self.bottomScrubBar.frame = CGRectMake(0.0, scrubBottom - kK93ScrubBarHeight, w, kK93ScrubBarHeight);
    self.scrubBorder.frame = CGRectMake(0.0, 0.0, w, 0.5);
    CGFloat lblW = 110.0;
    self.scrubPageLabel.frame = CGRectMake(w - lblW - 16.0, 12.0, lblW, 30.0);
    self.pageSlider.frame = CGRectMake(18.0, 11.0, MAX(80.0, w - lblW - 44.0), 32.0);

    /* Centered Pill HUD */
    CGFloat pillW = 210.0;
    CGFloat pillH = 34.0;
    self.pillHUD.frame = CGRectMake((w - pillW) * 0.5, kK93TopBarHeight + 18.0, pillW, pillH);
}

- (void)applyTheme:(K93Theme *)theme {
    self.theme = theme;
    self.topBar.backgroundColor = theme.chromeBackgroundColor;
    self.bottomScrubBar.backgroundColor = theme.chromeBackgroundColor;
    self.footerBar.backgroundColor = theme.backgroundColor;

    self.topBorder.backgroundColor = theme.borderColor;
    self.scrubBorder.backgroundColor = theme.borderColor;
    self.footerBorder.backgroundColor = theme.borderColor;

    self.titleLabel.textColor = theme.textColor;
    self.scrubPageLabel.textColor = theme.textColor;
    self.footerChapterLabel.textColor = theme.secondaryTextColor;
    self.footerStatusLabel.textColor = theme.secondaryTextColor;

    NSArray<UIButton *> *buttons = @[
        self.backButton, self.highlightButton, self.bookmarkButton,
        self.tocButton, self.settingsButton, self.syncButton
    ];
    for (UIButton *b in buttons) {
        [b setTitleColor:theme.accentColor forState:UIControlStateNormal];
    }
    self.pageSlider.tintColor = theme.accentColor;
}

- (void)setBookTitle:(NSString *)title {
    self.titleLabel.text = title ?: @"";
}

- (void)updatePageIndex:(NSInteger)pageIndex
             totalPages:(NSInteger)totalPages
           chapterTitle:(nullable NSString *)chapterTitle {
    self.currentPageIndex = MAX(0, pageIndex);
    self.totalPageCount = MAX(1, totalPages);
    self.currentChapterTitle = chapterTitle ?: @"";

    self.pageSlider.minimumValue = 0.0f;
    self.pageSlider.maximumValue = (float)MAX(0, self.totalPageCount - 1);
    self.pageSlider.value = (float)MIN(self.currentPageIndex, self.totalPageCount - 1);

    self.scrubPageLabel.text = [NSString stringWithFormat:@"%ld / %ld",
                                (long)(self.currentPageIndex + 1), (long)self.totalPageCount];
    self.footerChapterLabel.text = self.currentChapterTitle;
    [self refreshFooterStatusText];
}

- (void)refreshFooterStatusText {
    NSInteger dispPage = MIN(self.currentPageIndex + 1, self.totalPageCount);
    double pct = (self.totalPageCount > 0) ? ((double)dispPage * 100.0 / (double)self.totalPageCount) : 0.0;
    NSString *clock = [self.timeFormatter stringFromDate:[NSDate date]] ?: @"";

    float bat = [UIDevice currentDevice].batteryLevel;
    NSString *batStr = (bat >= 0.0f) ? [NSString stringWithFormat:@"%d%%", (int)roundf(bat * 100.0f)] : @"--";

    self.footerStatusLabel.text = [NSString stringWithFormat:@"Page %ld / %ld (%.0f%%) · %@ · Bat %@",
                                   (long)dispPage, (long)self.totalPageCount, pct, clock, batStr];
}

- (void)setHUDVisible:(BOOL)visible animated:(BOOL)animated {
    self.hudVisible = visible;
    if (visible) {
        self.topBar.hidden = NO;
        self.bottomScrubBar.hidden = NO;
        [self.hostView bringSubviewToFront:self.footerBar];
        [self.hostView bringSubviewToFront:self.bottomScrubBar];
        [self.hostView bringSubviewToFront:self.topBar];
        [self.hostView bringSubviewToFront:self.pillHUD];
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
    [self.hostView bringSubviewToFront:self.pillHUD];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hidePillHUD) object:nil];
    [UIView animateWithDuration:0.15 animations:^{
        self.pillHUD.alpha = 1.0;
    }];
    [self performSelector:@selector(hidePillHUD) withObject:nil afterDelay:1.1];
}

- (void)hidePillHUD {
    [UIView animateWithDuration:0.25 animations:^{
        self.pillHUD.alpha = 0.0;
    }];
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
    } else if (gr.state == UIGestureRecognizerStateChanged) {
        CGPoint trans = [gr translationInView:self.hostView];
        CGFloat span = MAX(220.0, CGRectGetHeight(self.hostView.bounds) * 0.55);
        CGFloat delta = -trans.y / span;
        CGFloat nextVal = self.brightnessStartValue + delta;
        if (nextVal < 0.02) nextVal = 0.02;
        if (nextVal > 1.0) nextVal = 1.0;
        [UIScreen mainScreen].brightness = nextVal;
        [self showToastMessage:[NSString stringWithFormat:@"Brightness %d%%", (int)round(nextVal * 100.0)]];
    }
}

#pragma mark - Button & Slider Actions

- (void)handleBack {
    [self.delegate readerChromeDidTapBack:self];
}

- (void)handleHighlight {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapHighlight:)]) {
        [self.delegate readerChromeDidTapHighlight:self];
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

- (void)handleSliderChanged:(UISlider *)slider {
    NSInteger idx = (NSInteger)llroundf(slider.value);
    self.scrubPageLabel.text = [NSString stringWithFormat:@"%ld / %ld",
                                (long)(idx + 1), (long)self.totalPageCount];
}

- (void)handleSliderFinished:(UISlider *)slider {
    NSInteger idx = (NSInteger)llroundf(slider.value);
    [self.delegate readerChrome:self didScrubToPageIndex:idx];
}

@end
