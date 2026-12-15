#import "K93ReaderChrome.h"
#import <CoreText/CoreText.h>
#import <math.h>

NSString *const K93TapProfileDidChangeNotification = @"K93TapProfileDidChangeNotification";
NSString *const K93RightEdgeGestureDidChangeNotification = @"K93RightEdgeGestureDidChangeNotification";

static const CGFloat kK93TopBarHeight     = 68.0;
static const CGFloat kK93ScrubBarHeight   = 112.0;
static const CGFloat kK93FooterHeight     = 24.0;
static const CGFloat kK93LeftEdgeFraction = 0.16;

static CGFloat k93_onePixel(void) {
    CGFloat s = [UIScreen mainScreen].scale;
    return (s > 1.0) ? (1.0 / s) : 1.0;
}

static UIFont *k93_tabularSystemFont(CGFloat size) {
    UIFont *base = [UIFont systemFontOfSize:size];
    NSDictionary *feature = @{
        UIFontFeatureTypeIdentifierKey: @(kNumberSpacingType),
        UIFontFeatureSelectorIdentifierKey: @(kMonospacedNumbersSelector)
    };
    UIFontDescriptor *desc = [base.fontDescriptor fontDescriptorByAddingAttributes:@{
        UIFontDescriptorFeatureSettingsAttribute: @[feature]
    }];
    UIFont *tabular = [UIFont fontWithDescriptor:desc size:size];
    return tabular ?: base;
}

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

    CGContextMoveToPoint(ctx, 13.5, 3.5);
    CGContextAddLineToPoint(ctx, 18.0, 8.0);
    CGContextAddLineToPoint(ctx, 8.5, 17.5);
    CGContextAddLineToPoint(ctx, 4.0, 17.5);
    CGContextAddLineToPoint(ctx, 4.0, 13.0);
    CGContextClosePath(ctx);
    CGContextStrokePath(ctx);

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

    CGContextMoveToPoint(ctx, 11.0, 6.0);
    CGContextAddLineToPoint(ctx, 3.0, 4.5);
    CGContextAddLineToPoint(ctx, 3.0, 16.5);
    CGContextAddLineToPoint(ctx, 11.0, 18.0);
    CGContextAddLineToPoint(ctx, 19.0, 16.5);
    CGContextAddLineToPoint(ctx, 19.0, 4.5);
    CGContextAddLineToPoint(ctx, 11.0, 6.0);
    CGContextStrokePath(ctx);

    CGContextMoveToPoint(ctx, 11.0, 6.0);
    CGContextAddLineToPoint(ctx, 11.0, 18.0);
    CGContextStrokePath(ctx);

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

    CGContextAddArc(ctx, 11.0, 11.0, 6.5, (CGFloat)(-M_PI * 0.85), (CGFloat)(-M_PI * 0.10), 0);
    CGContextStrokePath(ctx);
    CGContextMoveToPoint(ctx, 15.0, 6.2);
    CGContextAddLineToPoint(ctx, 17.5, 8.8);
    CGContextAddLineToPoint(ctx, 18.8, 5.4);
    CGContextStrokePath(ctx);

    CGContextAddArc(ctx, 11.0, 11.0, 6.5, (CGFloat)(M_PI * 0.15), (CGFloat)(M_PI * 0.90), 0);
    CGContextStrokePath(ctx);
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

#pragma mark - 2px Progress Track with 4px Level-1 Chapter Ticks (1x Pixel-Snapped)

@interface K93ChapterTickProgressView : UIView
@property (nonatomic, assign) CGFloat progressFraction;
@property (nonatomic, copy) NSArray<NSNumber *> *chapterTickPositions;
@property (nonatomic, strong) UIColor *trackColor;
@property (nonatomic, strong) UIColor *fillColor;
@property (nonatomic, strong) UIColor *passedTickColor;
@property (nonatomic, strong) UIColor *unpassedTickColor;
@end

@implementation K93ChapterTickProgressView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = NO;
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        self.contentMode = UIViewContentModeRedraw;
        _chapterTickPositions = @[];
    }
    return self;
}

- (void)setProgressFraction:(CGFloat)progressFraction {
    CGFloat clamped = MAX(0.0, MIN(1.0, progressFraction));
    if (fabs(_progressFraction - clamped) > 0.0001) {
        _progressFraction = clamped;
        [self setNeedsDisplay];
    }
}

- (void)setChapterTickPositions:(NSArray<NSNumber *> *)chapterTickPositions {
    _chapterTickPositions = chapterTickPositions ? [chapterTickPositions copy] : @[];
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    (void)rect;
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    if (w <= 1.0 || h < 4.0) return;

    CGFloat px = k93_onePixel();
    CGFloat trackH = 2.0 * px;
    CGFloat tickH = 4.0 * px;
    CGFloat trackY = floor((h - trackH) * 0.5);
    CGFloat tickY = trackY - px;

    /* 1. Unfilled 2px progress track */
    UIColor *trackCol = self.trackColor ?: [UIColor lightGrayColor];
    CGContextSetFillColorWithColor(ctx, trackCol.CGColor);
    CGContextFillRect(ctx, CGRectMake(0.0, trackY, w, trackH));

    /* 2. Filled progress bar */
    CGFloat filledW = round(w * self.progressFraction);
    if (filledW > 0.0) {
        UIColor *fillCol = self.fillColor ?: [UIColor darkGrayColor];
        CGContextSetFillColorWithColor(ctx, fillCol.CGColor);
        CGContextFillRect(ctx, CGRectMake(0.0, trackY, filledW, trackH));
    }

    /* 3. Level-1 TOC chapter ticks (4px height spanning 1px above/below 2px bar) */
    UIColor *passedCol = self.passedTickColor ?: [UIColor whiteColor];
    UIColor *unpassedCol = self.unpassedTickColor ?: [UIColor grayColor];

    for (NSNumber *num in self.chapterTickPositions) {
        double frac = [num doubleValue];
        if (frac <= 0.0005 || frac >= 0.9995) {
            continue;
        }
        CGFloat tickX = floor((CGFloat)frac * w);
        if (tickX < px) tickX = px;
        if (tickX > w - 2.0 * px) tickX = w - 2.0 * px;

        /* Invert passed ticks (tick_x < filled) to canvas color */
        BOOL passed = (tickX < filledW);
        CGContextSetFillColorWithColor(ctx, (passed ? passedCol : unpassedCol).CGColor);
        CGContextFillRect(ctx, CGRectMake(tickX, tickY, px, tickH));
    }
}

@end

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
        self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.92];
        self.layer.cornerRadius = 22.0;
        self.layer.borderWidth = k93_onePixel();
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
        _percentLabel.font = k93_tabularSystemFont(13.0);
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
@property (nonatomic, strong, readwrite, nullable) UIButton *audioButton;
@property (nonatomic, strong, readwrite, nullable) UIButton *settingsButton;

@property (nonatomic, strong, readwrite) UIView *bottomScrubBar;
@property (nonatomic, strong) UIView *scrubBorder;
@property (nonatomic, strong) UISlider *pageSlider;
@property (nonatomic, strong) UIButton *pageJumpButton;
@property (nonatomic, strong) NSMutableArray<UIButton *> *themeQuickButtons;

@property (nonatomic, strong) UIView *scrubPreviewPill;
@property (nonatomic, strong) UILabel *scrubPreviewPageLabel;
@property (nonatomic, strong) UILabel *scrubPreviewChapterLabel;
@property (nonatomic, assign) BOOL isScrubbing;

@property (nonatomic, strong, readwrite) UIView *footerBar;
@property (nonatomic, strong) K93ChapterTickProgressView *chapterProgressView;
@property (nonatomic, strong) UILabel *footerChapterLabel;
@property (nonatomic, strong) UILabel *footerPagePercentLabel;
@property (nonatomic, strong) UILabel *footerClockBatteryLabel;

@property (nonatomic, copy, readwrite) NSArray<NSNumber *> *chapterTickPositions;
@property (nonatomic, assign) CGFloat customColumnInset;
@property (nonatomic, assign) CGFloat customColumnWidth;
@property (nonatomic, assign, readwrite) CGFloat footerColumnInset;
@property (nonatomic, assign, readwrite) CGFloat footerColumnWidth;

@property (nonatomic, strong) UILabel *pillHUD;
@property (nonatomic, strong) K93BrightnessOSDView *brightnessOSD;

/* v0.6.0 Jump-Back Pill */
@property (nonatomic, strong) UIView *jumpBackPill;
@property (nonatomic, strong) UIButton *jumpBackActionButton;
@property (nonatomic, strong) UIView *jumpBackDivider;
@property (nonatomic, strong) UIButton *jumpBackDismissButton;
@property (nonatomic, assign, readwrite, getter=isJumpBackPillVisible) BOOL jumpBackPillVisible;
@property (nonatomic, assign, readwrite) NSInteger jumpBackTargetPageIndex;
@property (nonatomic, copy, nullable) void (^jumpBackActionHandler)(void);

/* v0.6.0 Calm Selection Action Bar */
@property (nonatomic, strong) UIView *selectionBar;
@property (nonatomic, strong) NSMutableArray<UIButton *> *selectionSwatchButtons;
@property (nonatomic, strong) NSMutableArray<UIView *> *selectionSwatchDots;
@property (nonatomic, strong) UIView *selectionSwatchDivider;
@property (nonatomic, strong) UIButton *selectionNoteButton;
@property (nonatomic, strong) UIButton *selectionSentenceButton;
@property (nonatomic, strong) UIButton *selectionRangeButton;
@property (nonatomic, strong) UIButton *selectionDefineButton;
@property (nonatomic, strong) UIButton *selectionCopyButton;
@property (nonatomic, strong) UIButton *selectionDeleteButton;
@property (nonatomic, assign, readwrite, getter=isSelectionBarVisible) BOOL selectionBarVisible;
@property (nonatomic, assign) CGRect selectionAnchorRect;
@property (nonatomic, assign) BOOL selectionShowDefine;
@property (nonatomic, assign) BOOL selectionExistingHighlight;
@property (nonatomic, assign) NSInteger selectionActiveColorIndex;

/* v0.6.0 Two-Tap Range Selection Banner */
@property (nonatomic, strong) UIView *rangeBanner;
@property (nonatomic, strong) UILabel *rangeBannerLabel;
@property (nonatomic, strong) UIView *rangeBannerDivider;
@property (nonatomic, strong) UIButton *rangeBannerCancelButton;
@property (nonatomic, assign, readwrite, getter=isRangeBannerVisible) BOOL rangeBannerVisible;

@property (nonatomic, strong, readwrite, nullable) UITapGestureRecognizer *tapRecognizer;
@property (nonatomic, strong) UISwipeGestureRecognizer *swipeLeftRecognizer;
@property (nonatomic, strong) UISwipeGestureRecognizer *swipeRightRecognizer;
@property (nonatomic, strong) UIPanGestureRecognizer *brightnessPanRecognizer;
@property (nonatomic, strong) UIPanGestureRecognizer *rightEdgePanRecognizer;

@property (nonatomic, assign) CGFloat brightnessStartValue;
@property (nonatomic, assign) NSInteger rightEdgeLastFontStep;
@property (nonatomic, assign) NSInteger rightEdgeStartPage;
@property (nonatomic, assign) NSInteger rightEdgeTargetPage;
@property (nonatomic, assign) BOOL isRightEdgeScrubbing;
@property (nonatomic, assign) NSInteger currentPageIndex;
@property (nonatomic, assign) NSInteger totalPageCount;
@property (nonatomic, copy) NSString *bookTitleString;
@property (nonatomic, copy) NSString *currentChapterTitle;
@property (nonatomic, strong, nullable) NSTimer *clockTimer;
@property (nonatomic, strong) NSDateFormatter *timeFormatter;
@property (nonatomic, strong) K93Theme *theme;
@end

@implementation K93ReaderChrome

+ (K93TapProfile)savedTapProfile {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *key = @K93_TAP_PROFILE_DEFAULTS_KEY;
    if ([ud objectForKey:key] == nil) {
        return K93TapProfileClassic;
    }
    return k93_tap_profile_normalize((int)[ud integerForKey:key]);
}

+ (void)setSavedTapProfile:(K93TapProfile)profile {
    K93TapProfile norm = k93_tap_profile_normalize((int)profile);
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:(NSInteger)norm forKey:@K93_TAP_PROFILE_DEFAULTS_KEY];
    [[NSNotificationCenter defaultCenter] postNotificationName:K93TapProfileDidChangeNotification
                                                        object:nil
                                                      userInfo:@{ @"profile": @((NSInteger)norm) }];
}

+ (K93RightEdgeGesture)savedRightEdgeGesture {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *key = @K93_RIGHT_EDGE_GESTURE_DEFAULTS_KEY;
    if ([ud objectForKey:key] == nil) {
        return K93RightEdgeGestureOff;
    }
    return k93_right_edge_gesture_normalize((int)[ud integerForKey:key]);
}

+ (void)setSavedRightEdgeGesture:(K93RightEdgeGesture)mode {
    K93RightEdgeGesture norm = k93_right_edge_gesture_normalize((int)mode);
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:(NSInteger)norm forKey:@K93_RIGHT_EDGE_GESTURE_DEFAULTS_KEY];
    [[NSNotificationCenter defaultCenter] postNotificationName:K93RightEdgeGestureDidChangeNotification
                                                        object:nil
                                                      userInfo:@{ @"mode": @((NSInteger)norm) }];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _footerVisible = YES;
        _footerDisplayMode = K93FooterDisplayModeFull;
        _showProgressBar = YES;
        _showSyncButton = YES;
        _showAudioButton = NO;
        _tapProfile = [K93ReaderChrome savedTapProfile];
        _rightEdgeGesture = [K93ReaderChrome savedRightEdgeGesture];
        _hudVisible = NO;
        _theme = [K93Theme themeForMode:K93ThemeModeDay];
        _timeFormatter = [[NSDateFormatter alloc] init];
        _timeFormatter.dateFormat = @"HH:mm";
        _bookTitleString = @"";
        _currentChapterTitle = @"";
        _chapterTickPositions = @[];
        _themeQuickButtons = [NSMutableArray array];
        _selectionSwatchButtons = [NSMutableArray array];
        _selectionSwatchDots = [NSMutableArray array];
        _jumpBackTargetPageIndex = -1;
        _selectionActiveColorIndex = -1;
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
    btn.contentEdgeInsets = UIEdgeInsetsMake(10.0, 10.0, 10.0, 10.0);
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (UIButton *)makeSelectionTextButtonWithTitle:(NSString *)title actionTag:(K93SelectionAction)actionTag {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.tag = (NSInteger)actionTag;
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:13.5];
    btn.contentEdgeInsets = UIEdgeInsetsMake(0.0, 8.0, 0.0, 8.0);
    [btn addTarget:self action:@selector(handleSelectionActionButton:) forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)applySurfacePaletteForTheme:(K93Theme *)theme {
    UIColor *barSurface = UIAccessibilityIsReduceTransparencyEnabled()
        ? theme.elevatedColor
        : theme.elevatedSurface95Color;
    self.topBar.backgroundColor = barSurface;
    self.bottomScrubBar.backgroundColor = barSurface;
    self.jumpBackPill.backgroundColor = barSurface;
    self.selectionBar.backgroundColor = barSurface;
    self.rangeBanner.backgroundColor = barSurface;
}

- (void)attachToView:(UIView *)hostView {
    [self detach];
    self.hostView = hostView;

    [UIDevice currentDevice].batteryMonitoringEnabled = YES;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleReduceTransparencyChanged)
                                                 name:UIAccessibilityReduceTransparencyStatusDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleTapProfileDidChange:)
                                                 name:K93TapProfileDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleRightEdgeGestureDidChange:)
                                                 name:K93RightEdgeGestureDidChangeNotification
                                               object:nil];
    self.tapProfile = [K93ReaderChrome savedTapProfile];
    self.rightEdgeGesture = [K93ReaderChrome savedRightEdgeGesture];

    /* Top HUD Bar (calibrated 95%-alpha elevated surface + exact 1px hairline) */
    self.topBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.topBar.clipsToBounds = YES;

    self.topBorder = [[UIView alloc] initWithFrame:CGRectZero];
    [self.topBar addSubview:self.topBorder];

    self.backButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.backButton setImage:k93_iconBackChevron() forState:UIControlStateNormal];
    [self.backButton setTitle:@" Library" forState:UIControlStateNormal];
    self.backButton.titleLabel.font = [UIFont systemFontOfSize:15.0];
    self.backButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    self.backButton.contentEdgeInsets = UIEdgeInsetsMake(8.0, 4.0, 8.0, 6.0);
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

    self.audioButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.audioButton setTitle:@"Audio" forState:UIControlStateNormal];
    self.audioButton.titleLabel.font = [UIFont boldSystemFontOfSize:12.5];
    self.audioButton.accessibilityLabel = @"Paired Audiobook";
    self.audioButton.layer.cornerRadius = 6.0;
    self.audioButton.layer.borderWidth = k93_onePixel();
    self.audioButton.contentEdgeInsets = UIEdgeInsetsMake(6.0, 6.0, 6.0, 6.0);
    [self.audioButton addTarget:self action:@selector(handleAudio) forControlEvents:UIControlEventTouchUpInside];

    self.settingsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.settingsButton setTitle:@"Aa" forState:UIControlStateNormal];
    UIFont *aaFont = [UIFont fontWithName:@"Georgia-Bold" size:16.5] ?: [UIFont boldSystemFontOfSize:16.5];
    self.settingsButton.titleLabel.font = aaFont;
    self.settingsButton.accessibilityLabel = @"Appearance and Layout";
    self.settingsButton.contentEdgeInsets = UIEdgeInsetsMake(8.0, 8.0, 8.0, 8.0);
    [self.settingsButton addTarget:self action:@selector(handleSettings) forControlEvents:UIControlEventTouchUpInside];

    [self.topBar addSubview:self.backButton];
    [self.topBar addSubview:self.titleLabel];
    [self.topBar addSubview:self.subtitleLabel];
    [self.topBar addSubview:self.highlightButton];
    [self.topBar addSubview:self.audioButton];
    [self.topBar addSubview:self.dictionaryButton];
    [self.topBar addSubview:self.searchButton];
    [self.topBar addSubview:self.tocButton];
    [self.topBar addSubview:self.bookmarkButton];
    [self.topBar addSubview:self.syncButton];
    [self.topBar addSubview:self.settingsButton];
    self.topBar.alpha = 0.0;
    self.topBar.hidden = YES;

    /* Bottom Scrubber Bar (calibrated 95%-alpha elevated surface + exact 1px hairline) */
    self.bottomScrubBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.bottomScrubBar.clipsToBounds = YES;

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
    self.pageJumpButton.titleLabel.font = k93_tabularSystemFont(13.0);
    self.pageJumpButton.layer.cornerRadius = 10.0;
    self.pageJumpButton.layer.borderWidth = k93_onePixel();
    self.pageJumpButton.contentEdgeInsets = UIEdgeInsetsMake(8.0, 10.0, 8.0, 10.0);
    [self.pageJumpButton addTarget:self action:@selector(handleGoToPage) forControlEvents:UIControlEventTouchUpInside];

    [self.bottomScrubBar addSubview:self.pageSlider];
    [self.bottomScrubBar addSubview:self.pageJumpButton];

    /* 5 Calibrated Theme quick-pills inside bottom HUD bar (>= 44pt height) */
    [self.themeQuickButtons removeAllObjects];
    NSArray<K93Theme *> *allThemes = [K93Theme allThemes];
    for (K93Theme *t in allThemes) {
        UIButton *pill = [UIButton buttonWithType:UIButtonTypeCustom];
        pill.tag = (NSInteger)t.mode;
        [pill setTitle:t.shortDisplayName forState:UIControlStateNormal];
        [pill setTitleColor:t.inkColor forState:UIControlStateNormal];
        pill.backgroundColor = t.canvasColor;
        pill.titleLabel.font = [UIFont boldSystemFontOfSize:12.5];
        pill.layer.cornerRadius = 10.0;
        pill.layer.borderWidth = 1.0;
        [pill addTarget:self action:@selector(handleThemePillTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.bottomScrubBar addSubview:pill];
        [self.themeQuickButtons addObject:pill];
    }

    self.bottomScrubBar.alpha = 0.0;
    self.bottomScrubBar.hidden = YES;

    /* Live Floating Scrubber Preview Tooltip Pill */
    self.scrubPreviewPill = [[UIView alloc] initWithFrame:CGRectZero];
    self.scrubPreviewPill.layer.cornerRadius = 4.0;
    self.scrubPreviewPill.layer.borderWidth = k93_onePixel();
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

    /* Fixed-Width 24pt Chapter-Tick Reading Footer */
    self.footerBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.footerBar.clipsToBounds = YES;

    self.chapterProgressView = [[K93ChapterTickProgressView alloc] initWithFrame:CGRectZero];
    self.chapterProgressView.chapterTickPositions = self.chapterTickPositions;
    [self.footerBar addSubview:self.chapterProgressView];

    UIFont *tabFont = k93_tabularSystemFont(11.0);

    self.footerChapterLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.footerChapterLabel.font = tabFont;
    self.footerChapterLabel.textAlignment = NSTextAlignmentLeft;
    self.footerChapterLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.footerPagePercentLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.footerPagePercentLabel.font = tabFont;
    self.footerPagePercentLabel.textAlignment = NSTextAlignmentRight;
    self.footerPagePercentLabel.lineBreakMode = NSLineBreakByClipping;

    self.footerClockBatteryLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.footerClockBatteryLabel.font = tabFont;
    self.footerClockBatteryLabel.textAlignment = NSTextAlignmentRight;
    self.footerClockBatteryLabel.lineBreakMode = NSLineBreakByClipping;

    [self.footerBar addSubview:self.footerChapterLabel];
    [self.footerBar addSubview:self.footerPagePercentLabel];
    [self.footerBar addSubview:self.footerClockBatteryLabel];
    self.footerBar.hidden = !self.footerVisible;

    /* Translucent Status Toast Pill */
    self.pillHUD = [[UILabel alloc] initWithFrame:CGRectZero];
    self.pillHUD.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.90];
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

    /* v0.6.0 Jump-Back Pill ("< Return to p. X", flat 1px border, zero blur) */
    self.jumpBackPill = [[UIView alloc] initWithFrame:CGRectZero];
    self.jumpBackPill.layer.cornerRadius = 18.0;
    self.jumpBackPill.layer.borderWidth = k93_onePixel();
    self.jumpBackPill.alpha = 0.0;
    self.jumpBackPill.hidden = YES;

    self.jumpBackActionButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.jumpBackActionButton.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    self.jumpBackActionButton.contentEdgeInsets = UIEdgeInsetsMake(0.0, 12.0, 0.0, 10.0);
    [self.jumpBackActionButton addTarget:self action:@selector(handleJumpBackTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.jumpBackPill addSubview:self.jumpBackActionButton];

    self.jumpBackDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.jumpBackPill addSubview:self.jumpBackDivider];

    self.jumpBackDismissButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.jumpBackDismissButton setTitle:@"x" forState:UIControlStateNormal];
    self.jumpBackDismissButton.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    self.jumpBackDismissButton.accessibilityLabel = @"Dismiss return button";
    [self.jumpBackDismissButton addTarget:self action:@selector(handleJumpBackDismissed) forControlEvents:UIControlEventTouchUpInside];
    [self.jumpBackPill addSubview:self.jumpBackDismissButton];

    /* v0.6.0 Calm Floating Selection Action Bar (flat 1px hairline, 95%-alpha surface) */
    self.selectionBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.selectionBar.layer.cornerRadius = 6.0;
    self.selectionBar.layer.borderWidth = k93_onePixel();
    self.selectionBar.alpha = 0.0;
    self.selectionBar.hidden = YES;

    [self.selectionSwatchButtons removeAllObjects];
    [self.selectionSwatchDots removeAllObjects];
    for (NSInteger i = 0; i < 4; i++) {
        UIButton *swBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        swBtn.tag = i;
        swBtn.accessibilityLabel = [NSString stringWithFormat:@"Highlight color %ld", (long)(i + 1)];
        [swBtn addTarget:self action:@selector(handleSelectionActionButton:) forControlEvents:UIControlEventTouchUpInside];

        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(6.0, 11.0, 22.0, 22.0)];
        dot.layer.cornerRadius = 11.0;
        dot.layer.borderWidth = k93_onePixel();
        dot.userInteractionEnabled = NO;
        [swBtn addSubview:dot];

        [self.selectionBar addSubview:swBtn];
        [self.selectionSwatchButtons addObject:swBtn];
        [self.selectionSwatchDots addObject:dot];
    }

    self.selectionSwatchDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.selectionBar addSubview:self.selectionSwatchDivider];

    self.selectionNoteButton = [self makeSelectionTextButtonWithTitle:@"Note" actionTag:K93SelectionActionNote];
    self.selectionSentenceButton = [self makeSelectionTextButtonWithTitle:@"Sentence" actionTag:K93SelectionActionSentence];
    self.selectionRangeButton = [self makeSelectionTextButtonWithTitle:@"Range" actionTag:K93SelectionActionRange];
    self.selectionDefineButton = [self makeSelectionTextButtonWithTitle:@"Define" actionTag:K93SelectionActionDefine];
    self.selectionCopyButton = [self makeSelectionTextButtonWithTitle:@"Copy" actionTag:K93SelectionActionCopy];
    self.selectionDeleteButton = [self makeSelectionTextButtonWithTitle:@"Remove" actionTag:K93SelectionActionDelete];

    [self.selectionBar addSubview:self.selectionNoteButton];
    [self.selectionBar addSubview:self.selectionSentenceButton];
    [self.selectionBar addSubview:self.selectionRangeButton];
    [self.selectionBar addSubview:self.selectionDefineButton];
    [self.selectionBar addSubview:self.selectionCopyButton];
    [self.selectionBar addSubview:self.selectionDeleteButton];

    /* v0.6.0 Two-Tap Range Selection Banner ("Tap ending word") */
    self.rangeBanner = [[UIView alloc] initWithFrame:CGRectZero];
    self.rangeBanner.layer.cornerRadius = 6.0;
    self.rangeBanner.layer.borderWidth = k93_onePixel();
    self.rangeBanner.alpha = 0.0;
    self.rangeBanner.hidden = YES;

    self.rangeBannerLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.rangeBannerLabel.font = [UIFont boldSystemFontOfSize:13.5];
    self.rangeBannerLabel.textAlignment = NSTextAlignmentCenter;
    self.rangeBannerLabel.text = @"Tap ending word";
    [self.rangeBanner addSubview:self.rangeBannerLabel];

    self.rangeBannerDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.rangeBanner addSubview:self.rangeBannerDivider];

    self.rangeBannerCancelButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.rangeBannerCancelButton setTitle:@"Cancel" forState:UIControlStateNormal];
    self.rangeBannerCancelButton.titleLabel.font = [UIFont systemFontOfSize:13.5];
    [self.rangeBannerCancelButton addTarget:self action:@selector(handleRangeCancelTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.rangeBanner addSubview:self.rangeBannerCancelButton];

    [hostView addSubview:self.footerBar];
    [hostView addSubview:self.bottomScrubBar];
    [hostView addSubview:self.topBar];
    [hostView addSubview:self.scrubPreviewPill];
    [hostView addSubview:self.jumpBackPill];
    [hostView addSubview:self.selectionBar];
    [hostView addSubview:self.rangeBanner];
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

    self.rightEdgePanRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleRightEdgePan:)];
    self.rightEdgePanRecognizer.maximumNumberOfTouches = 1;
    self.rightEdgePanRecognizer.delegate = self;
    [hostView addGestureRecognizer:self.rightEdgePanRecognizer];

    [self applyTheme:self.theme];
    [self updateFooterModeVisibility];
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
        if (self.rightEdgePanRecognizer) [self.hostView removeGestureRecognizer:self.rightEdgePanRecognizer];
    }

    [self.topBar removeFromSuperview];
    [self.bottomScrubBar removeFromSuperview];
    [self.scrubPreviewPill removeFromSuperview];
    [self.footerBar removeFromSuperview];
    [self.jumpBackPill removeFromSuperview];
    [self.selectionBar removeFromSuperview];
    [self.rangeBanner removeFromSuperview];
    [self.pillHUD removeFromSuperview];
    [self.brightnessOSD removeFromSuperview];
    self.jumpBackActionHandler = nil;
    self.jumpBackPillVisible = NO;
    self.selectionBarVisible = NO;
    self.rangeBannerVisible = NO;
    self.hostView = nil;
}

- (void)handleReduceTransparencyChanged {
    [self applySurfacePaletteForTheme:self.theme];
}

- (void)handleTapProfileDidChange:(NSNotification *)note {
    NSNumber *num = note.userInfo[@"profile"];
    if (num != nil) {
        self.tapProfile = k93_tap_profile_normalize((int)num.integerValue);
    } else {
        self.tapProfile = [K93ReaderChrome savedTapProfile];
    }
}

- (void)handleRightEdgeGestureDidChange:(NSNotification *)note {
    NSNumber *num = note.userInfo[@"mode"];
    if (num != nil) {
        self.rightEdgeGesture = k93_right_edge_gesture_normalize((int)num.integerValue);
    } else {
        self.rightEdgeGesture = [K93ReaderChrome savedRightEdgeGesture];
    }
}

- (void)setRepaginating:(BOOL)repaginating {
    if (_repaginating != repaginating) {
        _repaginating = repaginating;
        [self refreshFooterStatusText];
    }
}

- (void)updateFooterModeVisibility {
    BOOL showTrack = self.showProgressBar && (self.footerDisplayMode != K93FooterDisplayModeHidden);
    BOOL showLabels = (self.footerDisplayMode == K93FooterDisplayModeFull);
    self.chapterProgressView.hidden = !showTrack;
    self.footerChapterLabel.hidden = !showLabels;
    self.footerPagePercentLabel.hidden = !showLabels;
    self.footerClockBatteryLabel.hidden = !showLabels;
    self.footerBar.backgroundColor = (self.footerDisplayMode == K93FooterDisplayModeHidden)
        ? [UIColor clearColor]
        : self.theme.canvasColor;
}

- (void)setFooterVisible:(BOOL)footerVisible {
    _footerVisible = footerVisible;
    self.footerBar.hidden = !footerVisible;
    if (footerVisible && self.footerDisplayMode == K93FooterDisplayModeHidden) {
        _footerDisplayMode = K93FooterDisplayModeFull;
    }
    [self updateFooterModeVisibility];
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (void)setFooterDisplayMode:(K93FooterDisplayMode)footerDisplayMode {
    _footerDisplayMode = footerDisplayMode;
    [self updateFooterModeVisibility];
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (void)cycleFooterDisplayMode {
    K93FooterDisplayMode nextMode;
    switch (self.footerDisplayMode) {
        case K93FooterDisplayModeFull:
            nextMode = K93FooterDisplayModeBarOnly;
            break;
        case K93FooterDisplayModeBarOnly:
            nextMode = K93FooterDisplayModeHidden;
            break;
        case K93FooterDisplayModeHidden:
        default:
            nextMode = K93FooterDisplayModeFull;
            break;
    }
    self.footerDisplayMode = nextMode;
    if ([self.delegate respondsToSelector:@selector(readerChrome:didChangeFooterDisplayMode:)]) {
        [self.delegate readerChrome:self didChangeFooterDisplayMode:nextMode];
    }
}

- (void)setShowProgressBar:(BOOL)showProgressBar {
    _showProgressBar = showProgressBar;
    [self updateFooterModeVisibility];
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (void)setChapterTickPositions:(nullable NSArray<NSNumber *> *)fractions {
    NSMutableArray<NSNumber *> *clean = [NSMutableArray arrayWithCapacity:fractions.count];
    for (NSNumber *n in fractions) {
        if ([n isKindOfClass:[NSNumber class]]) {
            double v = [n doubleValue];
            if (!isnan(v) && !isinf(v) && v > 0.0 && v < 1.0) {
                [clean addObject:@(v)];
            }
        }
    }
    [clean sortUsingSelector:@selector(compare:)];
    _chapterTickPositions = [clean copy];
    self.chapterProgressView.chapterTickPositions = _chapterTickPositions;
}

- (void)setFooterColumnHorizontalInset:(CGFloat)inset width:(CGFloat)width {
    self.customColumnInset = MAX(0.0, inset);
    self.customColumnWidth = MAX(0.0, width);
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

- (void)setShowAudioButton:(BOOL)showAudioButton {
    _showAudioButton = showAudioButton;
    self.audioButton.hidden = !showAudioButton;
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (void)setCurrentPageBookmarked:(BOOL)currentPageBookmarked {
    _currentPageBookmarked = currentPageBookmarked;
    [self.bookmarkButton setImage:k93_iconBookmark(currentPageBookmarked) forState:UIControlStateNormal];
    self.bookmarkButton.tintColor = currentPageBookmarked ? self.theme.accentColor : self.theme.inkColor;
}

- (BOOL)effectiveSearchButtonVisible {
    if (self.showSearchButton) return YES;
    return [self.delegate respondsToSelector:@selector(readerChromeDidTapSearch:)];
}

- (void)layoutInBounds:(CGRect)bounds {
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat h = CGRectGetHeight(bounds);
    CGFloat statusInset = 20.0;
    CGFloat px = k93_onePixel();

    /* Top HUD Bar */
    self.topBar.frame = CGRectMake(0.0, 0.0, w, kK93TopBarHeight);
    self.topBorder.frame = CGRectMake(0.0, kK93TopBarHeight - px, w, px);

    CGFloat btnH = 44.0;
    CGFloat btnY = statusInset + floor((kK93TopBarHeight - statusInset - btnH) * 0.5);
    self.backButton.frame = CGRectMake(12.0, btnY, 96.0, btnH);

    CGFloat rightX = w - 12.0;
    CGFloat iconW = 44.0;
    CGFloat gap = 2.0;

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

    self.audioButton.hidden = !self.showAudioButton;
    if (self.showAudioButton) {
        CGFloat audioW = 52.0;
        rightX -= (audioW + gap + 2.0);
        self.audioButton.frame = CGRectMake(rightX, btnY, audioW, btnH);
    }

    /* Centered book title + subtle chapter subtitle */
    CGFloat leftLimit = CGRectGetMaxX(self.backButton.frame) + 10.0;
    CGFloat rightLimit = rightX - 10.0;
    CGFloat availW = MAX(40.0, rightLimit - leftLimit);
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

    /* Fixed-Width 24pt Chapter-Tick Reading Footer aligned to text column */
    self.footerBar.frame = CGRectMake(0.0, h - kK93FooterHeight, w, kK93FooterHeight);

    CGFloat colX;
    CGFloat colW;
    if (self.customColumnWidth > 1.0) {
        colX = MAX(8.0, MIN(round(self.customColumnInset), w - 60.0));
        colW = MAX(120.0, MIN(round(self.customColumnWidth), w - colX - 8.0));
    } else if (w > 800.0) {
        /* Landscape 2-col alignment: x=56 .. 968 => 912pt on 1024pt iPad 2 */
        colX = 56.0;
        colW = MAX(200.0, w - 112.0);
    } else {
        /* Portrait alignment: x=72 .. 696 => 624pt exact on 768pt iPad 2 */
        colX = 72.0;
        colW = MAX(200.0, w - 144.0);
    }
    self.footerColumnInset = colX;
    self.footerColumnWidth = colW;

    CGFloat trackViewH = 6.0;
    CGFloat trackViewY = (self.footerDisplayMode == K93FooterDisplayModeBarOnly)
        ? floor((kK93FooterHeight - trackViewH) * 0.5)
        : 1.0;
    self.chapterProgressView.frame = CGRectMake(colX, trackViewY, colW, trackViewH);
    [self updateProgressBarFill];

    /* Tabular 11pt metadata row below track, separated purely by 12pt whitespace */
    CGFloat textY = 7.0;
    CGFloat textH = 15.0;
    CGFloat sepGap = 12.0;

    CGFloat clockW = ceil([self.footerClockBatteryLabel sizeThatFits:CGSizeMake(140.0, textH)].width);
    CGFloat pageW = ceil([self.footerPagePercentLabel sizeThatFits:CGSizeMake(200.0, textH)].width);
    CGFloat colRight = colX + colW;

    CGFloat clockX = colRight - clockW;
    CGFloat pageX = clockX - (clockW > 0.0 ? sepGap : 0.0) - pageW;
    CGFloat chapterMaxW = MAX(40.0, pageX - sepGap - colX);

    self.footerClockBatteryLabel.frame = CGRectMake(clockX, textY, clockW, textH);
    self.footerPagePercentLabel.frame = CGRectMake(pageX, textY, pageW, textH);
    self.footerChapterLabel.frame = CGRectMake(colX, textY, chapterMaxW, textH);

    /* Bottom Scrubber Bar */
    CGFloat scrubBottom = self.footerVisible ? (h - kK93FooterHeight) : h;
    self.bottomScrubBar.frame = CGRectMake(0.0, scrubBottom - kK93ScrubBarHeight, w, kK93ScrubBarHeight);
    self.scrubBorder.frame = CGRectMake(0.0, 0.0, w, px);

    CGFloat jumpW = 112.0;
    self.pageJumpButton.frame = CGRectMake(w - jumpW - 18.0, 8.0, jumpW, 44.0);
    self.pageSlider.frame = CGRectMake(20.0, 8.0, MAX(80.0, w - jumpW - 52.0), 44.0);

    /* 5 Theme quick-pills centered in row 2 (>= 44pt touch height) */
    NSUInteger pillCount = self.themeQuickButtons.count;
    if (pillCount > 0) {
        CGFloat pillGap = 8.0;
        CGFloat maxRowW = MIN(w - 36.0, 440.0);
        CGFloat pillW = floor((maxRowW - pillGap * (CGFloat)(pillCount - 1)) / (CGFloat)pillCount);
        CGFloat totalRowW = pillW * (CGFloat)pillCount + pillGap * (CGFloat)(pillCount - 1);
        CGFloat startX = floor((w - totalRowW) * 0.5);
        for (NSUInteger i = 0; i < pillCount; i++) {
            self.themeQuickButtons[i].frame = CGRectMake(startX + (CGFloat)i * (pillW + pillGap), 58.0, pillW, 44.0);
        }
    }

    [self positionScrubPreviewPill];

    /* Centered Status Toast Pill */
    CGFloat pillW = MIN(260.0, w - 40.0);
    CGFloat pillH = 34.0;
    self.pillHUD.frame = CGRectMake((w - pillW) * 0.5, kK93TopBarHeight + 16.0, pillW, pillH);

    /* Brightness OSD Pill */
    CGFloat osdW = 224.0;
    CGFloat osdH = 44.0;
    self.brightnessOSD.frame = CGRectMake((w - osdW) * 0.5, kK93TopBarHeight + 16.0, osdW, osdH);

    [self layoutJumpBackPillInBounds:bounds];
    [self layoutSelectionBarInBounds:bounds];
    [self layoutRangeBannerInBounds:bounds];
}

- (void)layoutJumpBackPillInBounds:(CGRect)bounds {
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat h = CGRectGetHeight(bounds);
    CGFloat px = k93_onePixel();
    CGFloat pillH = 38.0;
    CGFloat dismissW = 36.0;
    NSString *title = [self.jumpBackActionButton titleForState:UIControlStateNormal] ?: @"< Return";
    CGSize titleSz = [title sizeWithAttributes:@{NSFontAttributeName: self.jumpBackActionButton.titleLabel.font}];
    CGFloat actionW = ceil(titleSz.width) + 24.0;
    CGFloat pillW = MIN(MAX(140.0, actionW + px + dismissW), MAX(140.0, w - 32.0));
    actionW = MAX(80.0, pillW - px - dismissW);

    CGFloat bottomAnchor = self.hudVisible
        ? CGRectGetMinY(self.bottomScrubBar.frame)
        : (self.footerVisible ? (h - kK93FooterHeight) : h);
    CGFloat pillX = MAX(16.0, self.footerColumnInset);
    if (pillX + pillW > w - 16.0) {
        pillX = MAX(16.0, w - pillW - 16.0);
    }
    CGFloat pillY = MAX(kK93TopBarHeight + 12.0, bottomAnchor - pillH - 12.0);
    self.jumpBackPill.frame = CGRectMake(floor(pillX), floor(pillY), pillW, pillH);
    self.jumpBackActionButton.frame = CGRectMake(0.0, 0.0, actionW, pillH);
    self.jumpBackDivider.frame = CGRectMake(actionW, 7.0, px, pillH - 14.0);
    self.jumpBackDismissButton.frame = CGRectMake(actionW + px, 0.0, dismissW, pillH);
}

- (void)layoutSelectionBarInBounds:(CGRect)bounds {
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat h = CGRectGetHeight(bounds);
    CGFloat px = k93_onePixel();
    CGFloat barH = 44.0;
    CGFloat x = 8.0;

    for (NSUInteger i = 0; i < self.selectionSwatchButtons.count; i++) {
        UIButton *sw = self.selectionSwatchButtons[i];
        sw.frame = CGRectMake(x, 0.0, 34.0, barH);
        if (i < self.selectionSwatchDots.count) {
            self.selectionSwatchDots[i].frame = CGRectMake(6.0, floor((barH - 22.0) * 0.5), 22.0, 22.0);
        }
        x += 34.0;
    }

    x += 4.0;
    self.selectionSwatchDivider.frame = CGRectMake(x, 9.0, px, barH - 18.0);
    x += px + 4.0;

    self.selectionDefineButton.hidden = !self.selectionShowDefine;
    self.selectionDeleteButton.hidden = !self.selectionExistingHighlight;

    NSArray<UIButton *> *textButtons = @[
        self.selectionNoteButton,
        self.selectionSentenceButton,
        self.selectionRangeButton,
        self.selectionDefineButton,
        self.selectionCopyButton,
        self.selectionDeleteButton
    ];
    for (UIButton *btn in textButtons) {
        if (btn.hidden) {
            btn.frame = CGRectZero;
            continue;
        }
        CGSize fit = [btn sizeThatFits:CGSizeMake(140.0, barH)];
        CGFloat bw = MAX(46.0, ceil(fit.width));
        btn.frame = CGRectMake(x, 0.0, bw, barH);
        x += bw;
    }

    CGFloat barW = MIN(x + 8.0, MAX(200.0, w - 24.0));
    CGFloat anchorMidX = CGRectIsEmpty(self.selectionAnchorRect)
        ? (w * 0.5)
        : CGRectGetMidX(self.selectionAnchorRect);
    CGFloat barX = floor(anchorMidX - barW * 0.5);
    barX = MAX(12.0, MIN(barX, w - barW - 12.0));

    CGFloat topLimit = self.hudVisible ? (kK93TopBarHeight + 10.0) : 28.0;
    CGFloat footerSpace = self.footerVisible ? kK93FooterHeight : 0.0;
    CGFloat bottomLimit = h - footerSpace - barH - 12.0;

    CGFloat barY;
    if (CGRectIsEmpty(self.selectionAnchorRect)) {
        barY = topLimit + 16.0;
    } else if (CGRectGetMinY(self.selectionAnchorRect) - barH - 10.0 >= topLimit) {
        barY = CGRectGetMinY(self.selectionAnchorRect) - barH - 10.0;
    } else {
        barY = CGRectGetMaxY(self.selectionAnchorRect) + 10.0;
    }
    barY = MAX(topLimit, MIN(barY, bottomLimit));
    self.selectionBar.frame = CGRectMake(barX, floor(barY), barW, barH);
}

- (void)layoutRangeBannerInBounds:(CGRect)bounds {
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat px = k93_onePixel();
    CGFloat bannerH = 44.0;
    CGFloat cancelW = 74.0;
    NSString *msg = self.rangeBannerLabel.text ?: @"Tap ending word";
    CGSize msgSz = [msg sizeWithAttributes:@{NSFontAttributeName: self.rangeBannerLabel.font}];
    CGFloat labelW = MAX(140.0, ceil(msgSz.width) + 28.0);
    CGFloat bannerW = MIN(labelW + px + cancelW, MAX(220.0, w - 32.0));
    labelW = MAX(100.0, bannerW - px - cancelW);

    CGFloat bannerY = self.hudVisible ? (kK93TopBarHeight + 12.0) : 28.0;
    self.rangeBanner.frame = CGRectMake(floor((w - bannerW) * 0.5), bannerY, bannerW, bannerH);
    self.rangeBannerLabel.frame = CGRectMake(0.0, 0.0, labelW, bannerH);
    self.rangeBannerDivider.frame = CGRectMake(labelW, 8.0, px, bannerH - 16.0);
    self.rangeBannerCancelButton.frame = CGRectMake(labelW + px, 0.0, cancelW, bannerH);
}

- (void)updateProgressBarFill {
    if (self.totalPageCount <= 0) {
        self.chapterProgressView.progressFraction = 0.0;
        return;
    }
    CGFloat frac = (CGFloat)(self.currentPageIndex + 1) / (CGFloat)MAX(1, self.totalPageCount);
    self.chapterProgressView.progressFraction = MAX(0.0, MIN(1.0, frac));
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
    [self applySurfacePaletteForTheme:theme];

    self.topBorder.backgroundColor = theme.hairlineColor;
    self.scrubBorder.backgroundColor = theme.hairlineColor;

    self.chapterProgressView.trackColor = theme.hairlineColor;
    self.chapterProgressView.fillColor = theme.accentColor;
    self.chapterProgressView.passedTickColor = theme.canvasColor;
    self.chapterProgressView.unpassedTickColor = theme.mutedColor;
    [self.chapterProgressView setNeedsDisplay];

    [self updateFooterModeVisibility];

    self.titleLabel.textColor = theme.inkColor;
    self.subtitleLabel.textColor = theme.mutedColor;
    self.footerChapterLabel.textColor = theme.mutedColor;
    self.footerPagePercentLabel.textColor = theme.mutedColor;
    self.footerClockBatteryLabel.textColor = theme.mutedColor;

    self.backButton.tintColor = theme.accentColor;
    [self.backButton setTitleColor:theme.accentColor forState:UIControlStateNormal];

    self.settingsButton.tintColor = theme.inkColor;
    [self.settingsButton setTitleColor:theme.inkColor forState:UIControlStateNormal];

    self.audioButton.tintColor = theme.accentColor;
    [self.audioButton setTitleColor:theme.accentColor forState:UIControlStateNormal];
    self.audioButton.backgroundColor = theme.canvasColor;
    self.audioButton.layer.borderColor = theme.hairlineColor.CGColor;

    NSArray<UIButton *> *iconButtons = @[
        self.highlightButton, self.dictionaryButton, self.searchButton, self.tocButton, self.syncButton
    ];
    for (UIButton *b in iconButtons) {
        b.tintColor = theme.inkColor;
    }
    self.bookmarkButton.tintColor = self.currentPageBookmarked ? theme.accentColor : theme.inkColor;

    self.pageSlider.minimumTrackTintColor = theme.accentColor;
    self.pageSlider.maximumTrackTintColor = theme.hairlineColor;

    self.pageJumpButton.backgroundColor = theme.canvasColor;
    self.pageJumpButton.layer.borderColor = theme.hairlineColor.CGColor;
    [self.pageJumpButton setTitleColor:theme.inkColor forState:UIControlStateNormal];

    for (UIButton *pill in self.themeQuickButtons) {
        BOOL sel = (pill.tag == (NSInteger)theme.mode);
        pill.layer.borderWidth = sel ? 2.0 : k93_onePixel();
        pill.layer.borderColor = sel ? theme.accentColor.CGColor : theme.hairlineColor.CGColor;
    }

    self.scrubPreviewPill.backgroundColor = theme.elevatedColor;
    self.scrubPreviewPill.layer.borderColor = theme.hairlineColor.CGColor;
    self.scrubPreviewPageLabel.textColor = theme.inkColor;
    self.scrubPreviewChapterLabel.textColor = theme.mutedColor;

    /* v0.6.0 Jump-Back Pill */
    self.jumpBackPill.layer.borderColor = theme.hairlineColor.CGColor;
    self.jumpBackDivider.backgroundColor = theme.hairlineColor;
    [self.jumpBackActionButton setTitleColor:theme.accentColor forState:UIControlStateNormal];
    [self.jumpBackDismissButton setTitleColor:theme.mutedColor forState:UIControlStateNormal];

    /* v0.6.0 Selection Action Bar */
    self.selectionBar.layer.borderColor = theme.hairlineColor.CGColor;
    self.selectionSwatchDivider.backgroundColor = theme.hairlineColor;
    [self updateSelectionSwatchStylesForTheme:theme];
    NSArray<UIButton *> *selBtns = @[
        self.selectionNoteButton,
        self.selectionSentenceButton,
        self.selectionRangeButton,
        self.selectionDefineButton,
        self.selectionCopyButton
    ];
    for (UIButton *b in selBtns) {
        [b setTitleColor:theme.inkColor forState:UIControlStateNormal];
    }
    UIColor *deleteCol = theme.isDark
        ? [UIColor colorWithRed:0.86 green:0.46 blue:0.46 alpha:1.0]
        : [UIColor colorWithRed:0.68 green:0.22 blue:0.22 alpha:1.0];
    [self.selectionDeleteButton setTitleColor:deleteCol forState:UIControlStateNormal];

    /* v0.6.0 Range Selection Banner */
    self.rangeBanner.layer.borderColor = theme.hairlineColor.CGColor;
    self.rangeBannerLabel.textColor = theme.inkColor;
    self.rangeBannerDivider.backgroundColor = theme.hairlineColor;
    [self.rangeBannerCancelButton setTitleColor:theme.accentColor forState:UIControlStateNormal];
}

- (void)updateSelectionSwatchStylesForTheme:(K93Theme *)theme {
    NSArray<UIColor *> *colors = theme.highlightColors;
    for (NSUInteger i = 0; i < self.selectionSwatchDots.count; i++) {
        UIView *dot = self.selectionSwatchDots[i];
        dot.backgroundColor = (i < colors.count) ? colors[i] : theme.highlightColor;
        BOOL selected = ((NSInteger)i == self.selectionActiveColorIndex);
        dot.layer.borderWidth = selected ? 2.0 : k93_onePixel();
        dot.layer.borderColor = selected ? theme.inkColor.CGColor : theme.hairlineColor.CGColor;
    }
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
    if (self.repaginating) {
        self.footerPagePercentLabel.text = @"Updating pages...";
    } else {
        NSInteger dispPage = MIN(self.currentPageIndex + 1, self.totalPageCount);
        double pct = (self.totalPageCount > 0) ? ((double)dispPage * 100.0 / (double)self.totalPageCount) : 0.0;
        NSString *totalPrefix = self.totalPagesApproximate ? @"~" : @"";

        /* Center-right tabular metadata: "142 / 380  37%" (pure whitespace, zero decorative dots/dashes) */
        self.footerPagePercentLabel.text = [NSString stringWithFormat:@"%ld / %@%ld  %.0f%%",
                                            (long)dispPage, totalPrefix, (long)self.totalPageCount, pct];
    }

    /* Far-right tabular metadata: "19:42  84%" */
    NSString *clock = [self.timeFormatter stringFromDate:[NSDate date]] ?: @"";
    float bat = [UIDevice currentDevice].batteryLevel;
    if (bat >= 0.0f) {
        self.footerClockBatteryLabel.text = [NSString stringWithFormat:@"%@  %d%%",
                                             clock, (int)roundf(bat * 100.0f)];
    } else {
        self.footerClockBatteryLabel.text = clock;
    }

    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
    }
}

- (CGRect)settingsButtonRectInHostView {
    if (!self.hostView || !self.settingsButton) {
        CGFloat w = self.hostView ? CGRectGetWidth(self.hostView.bounds) : 768.0;
        return CGRectMake(w - 56.0, 22.0, 44.0, 44.0);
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
        [self.hostView bringSubviewToFront:self.jumpBackPill];
        [self.hostView bringSubviewToFront:self.selectionBar];
        [self.hostView bringSubviewToFront:self.rangeBanner];
        [self.hostView bringSubviewToFront:self.pillHUD];
        [self.hostView bringSubviewToFront:self.brightnessOSD];
    } else {
        self.scrubPreviewPill.alpha = 0.0;
    }

    void (^changes)(void) = ^{
        self.topBar.alpha = visible ? 1.0 : 0.0;
        self.bottomScrubBar.alpha = visible ? 1.0 : 0.0;
        if (self.hostView) {
            [self layoutJumpBackPillInBounds:self.hostView.bounds];
            [self layoutSelectionBarInBounds:self.hostView.bounds];
            [self layoutRangeBannerInBounds:self.hostView.bounds];
        }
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

#pragma mark - v0.6.0 Jump-Back Pill, Selection Bar & Range Banner

- (void)showJumpBackPillForPageIndex:(NSInteger)pageIndex {
    [self showJumpBackPillForPageIndex:pageIndex customTitle:nil actionHandler:nil];
}

- (void)showJumpBackPillForPageIndex:(NSInteger)pageIndex
                         customTitle:(nullable NSString *)customTitle
                       actionHandler:(nullable void (^)(void))actionHandler {
    if (pageIndex < 0) {
        [self hideJumpBackPillAnimated:YES];
        return;
    }
    self.jumpBackTargetPageIndex = pageIndex;
    self.jumpBackActionHandler = actionHandler;
    NSString *title = (customTitle.length > 0)
        ? customTitle
        : [NSString stringWithFormat:@"< Return to p. %ld", (long)(pageIndex + 1)];
    [self.jumpBackActionButton setTitle:title forState:UIControlStateNormal];

    self.jumpBackPillVisible = YES;
    self.jumpBackPill.hidden = NO;
    if (self.hostView) {
        [self layoutJumpBackPillInBounds:self.hostView.bounds];
        [self.hostView bringSubviewToFront:self.jumpBackPill];
    }
    [UIView animateWithDuration:0.16 animations:^{
        self.jumpBackPill.alpha = 1.0;
    }];
}

- (void)hideJumpBackPillAnimated:(BOOL)animated {
    self.jumpBackPillVisible = NO;
    self.jumpBackTargetPageIndex = -1;
    self.jumpBackActionHandler = nil;
    if (animated) {
        [UIView animateWithDuration:0.16 animations:^{
            self.jumpBackPill.alpha = 0.0;
        } completion:^(BOOL finished) {
            (void)finished;
            if (!self.jumpBackPillVisible) {
                self.jumpBackPill.hidden = YES;
            }
        }];
    } else {
        self.jumpBackPill.alpha = 0.0;
        self.jumpBackPill.hidden = YES;
    }
}

- (void)showSelectionBarAnchoredToRect:(CGRect)anchorRectInHostView
                            showDefine:(BOOL)showDefine
                     existingHighlight:(BOOL)isExistingHighlight
                    selectedColorIndex:(NSInteger)selectedColorIndex {
    self.selectionAnchorRect = anchorRectInHostView;
    self.selectionShowDefine = showDefine;
    self.selectionExistingHighlight = isExistingHighlight;
    self.selectionActiveColorIndex = selectedColorIndex;
    [self updateSelectionSwatchStylesForTheme:self.theme];

    self.selectionBarVisible = YES;
    self.selectionBar.hidden = NO;
    if (self.hostView) {
        [self layoutSelectionBarInBounds:self.hostView.bounds];
        [self.hostView bringSubviewToFront:self.selectionBar];
    }
    [UIView animateWithDuration:0.14 animations:^{
        self.selectionBar.alpha = 1.0;
    }];
}

- (void)hideSelectionBarAnimated:(BOOL)animated {
    self.selectionBarVisible = NO;
    self.selectionActiveColorIndex = -1;
    if (animated) {
        [UIView animateWithDuration:0.14 animations:^{
            self.selectionBar.alpha = 0.0;
        } completion:^(BOOL finished) {
            (void)finished;
            if (!self.selectionBarVisible) {
                self.selectionBar.hidden = YES;
            }
        }];
    } else {
        self.selectionBar.alpha = 0.0;
        self.selectionBar.hidden = YES;
    }
}

- (void)showRangeSelectionBannerWithMessage:(nullable NSString *)message {
    self.rangeBannerLabel.text = (message.length > 0) ? message : @"Tap ending word";
    self.rangeBannerVisible = YES;
    self.rangeBanner.hidden = NO;
    if (self.hostView) {
        [self layoutRangeBannerInBounds:self.hostView.bounds];
        [self.hostView bringSubviewToFront:self.rangeBanner];
    }
    [UIView animateWithDuration:0.14 animations:^{
        self.rangeBanner.alpha = 1.0;
    }];
}

- (void)hideRangeSelectionBannerAnimated:(BOOL)animated {
    self.rangeBannerVisible = NO;
    if (animated) {
        [UIView animateWithDuration:0.14 animations:^{
            self.rangeBanner.alpha = 0.0;
        } completion:^(BOOL finished) {
            (void)finished;
            if (!self.rangeBannerVisible) {
                self.rangeBanner.hidden = YES;
            }
        }];
    } else {
        self.rangeBanner.alpha = 0.0;
        self.rangeBanner.hidden = YES;
    }
}

- (void)handleJumpBackTapped {
    void (^handler)(void) = self.jumpBackActionHandler;
    [self hideJumpBackPillAnimated:YES];
    if (handler) {
        handler();
    }
    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapJumpBack:)]) {
        [self.delegate readerChromeDidTapJumpBack:self];
    }
}

- (void)handleJumpBackDismissed {
    [self hideJumpBackPillAnimated:YES];
    if ([self.delegate respondsToSelector:@selector(readerChromeDidDismissJumpBack:)]) {
        [self.delegate readerChromeDidDismissJumpBack:self];
    }
}

- (void)handleSelectionActionButton:(UIButton *)sender {
    K93SelectionAction action = (K93SelectionAction)sender.tag;
    if ([self.delegate respondsToSelector:@selector(readerChrome:didSelectTextAction:)]) {
        [self.delegate readerChrome:self didSelectTextAction:action];
    }
}

- (void)handleRangeCancelTapped {
    [self hideRangeSelectionBannerAnimated:YES];
    if ([self.delegate respondsToSelector:@selector(readerChromeDidCancelRangeSelection:)]) {
        [self.delegate readerChromeDidCancelRangeSelection:self];
    }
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

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    (void)gestureRecognizer;
    UIView *v = touch.view;
    while (v != nil && v != self.hostView) {
        if ([v isKindOfClass:[UIControl class]]) {
            return NO;
        }
        v = v.superview;
    }
    return YES;
}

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
    if (self.jumpBackPillVisible && CGRectContainsPoint(self.jumpBackPill.frame, pt)) {
        return NO;
    }
    if (self.selectionBarVisible && CGRectContainsPoint(self.selectionBar.frame, pt)) {
        return NO;
    }
    if (self.rangeBannerVisible && CGRectContainsPoint(self.rangeBanner.frame, pt)) {
        return NO;
    }
    if (self.selectionBarVisible || self.rangeBannerVisible) {
        if (gestureRecognizer != self.tapRecognizer) {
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

    if (gestureRecognizer == self.rightEdgePanRecognizer) {
        if (self.rightEdgeGesture == K93RightEdgeGestureOff) {
            return NO;
        }
        if (self.rightEdgeGesture == K93RightEdgeGestureFontSize &&
            ![self.delegate respondsToSelector:@selector(readerChrome:didStepFontSize:)]) {
            return NO;
        }
        CGFloat w = CGRectGetWidth(self.hostView.bounds);
        CGFloat edgeStart = w * (1.0 - kK93LeftEdgeFraction);
        if (pt.x < edgeStart) {
            return NO;
        }
        CGPoint vel = [self.rightEdgePanRecognizer velocityInView:self.hostView];
        return fabs(vel.y) > fabs(vel.x) * 1.2;
    }

    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    if (gestureRecognizer == self.brightnessPanRecognizer ||
        gestureRecognizer == self.rightEdgePanRecognizer) {
        return NO;
    }
    (void)otherGestureRecognizer;
    return NO;
}

- (void)handleTap:(UITapGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateEnded) return;
    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapPage:)]) {
        [self.delegate readerChromeDidTapPage:self];
    }
    CGPoint pt = [gr locationInView:self.hostView];
    CGFloat w = CGRectGetWidth(self.hostView.bounds);
    CGFloat h = CGRectGetHeight(self.hostView.bounds);
    if (w <= 1.0) return;

    /* Tapping the 24pt reading footer cycles Full -> Bar Only -> Hidden -> Full */
    if (!self.footerBar.hidden && !self.hudVisible && pt.y >= (h - kK93FooterHeight - 4.0)) {
        [self cycleFooterDisplayMode];
        return;
    }

    K93TapAction action = k93_tap_zone_resolve(self.tapProfile,
                                               (double)pt.x,
                                               (double)pt.y,
                                               (double)w,
                                               (double)h,
                                               self.rightToLeft ? 1 : 0);
    switch (action) {
        case K93TapActionPrev:
            [self.delegate readerChromeDidRequestPreviousPage:self];
            break;
        case K93TapActionNext:
            [self.delegate readerChromeDidRequestNextPage:self];
            break;
        case K93TapActionToggleHUD:
            [self toggleHUDAnimated:YES];
            break;
        case K93TapActionNone:
        default:
            break;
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

- (void)handleRightEdgePan:(UIPanGestureRecognizer *)gr {
    if (self.rightEdgeGesture == K93RightEdgeGestureOff || !self.hostView) return;

    if (self.rightEdgeGesture == K93RightEdgeGestureFontSize) {
        if (gr.state == UIGestureRecognizerStateBegan) {
            self.rightEdgeLastFontStep = 0;
        } else if (gr.state == UIGestureRecognizerStateChanged) {
            CGPoint trans = [gr translationInView:self.hostView];
            NSInteger step = (NSInteger)trunc(-trans.y / 30.0);
            if (step != self.rightEdgeLastFontStep) {
                NSInteger delta = step - self.rightEdgeLastFontStep;
                self.rightEdgeLastFontStep = step;
                if ([self.delegate respondsToSelector:@selector(readerChrome:didStepFontSize:)]) {
                    [self.delegate readerChrome:self didStepFontSize:delta];
                }
            }
        }
        return;
    }

    if (self.rightEdgeGesture == K93RightEdgeGesturePageScrub) {
        NSInteger maxPage = MAX(0, self.totalPageCount - 1);
        if (gr.state == UIGestureRecognizerStateBegan) {
            self.rightEdgeStartPage = self.currentPageIndex;
            self.rightEdgeTargetPage = self.currentPageIndex;
            self.isRightEdgeScrubbing = YES;
            [self updateScrubPreviewForPageIndex:self.rightEdgeTargetPage];
            CGFloat w = CGRectGetWidth(self.hostView.bounds);
            CGFloat pillW = CGRectGetWidth(self.scrubPreviewPill.frame);
            CGFloat pillH = CGRectGetHeight(self.scrubPreviewPill.frame);
            self.scrubPreviewPill.frame = CGRectMake(floor((w - pillW) * 0.5),
                                                     kK93TopBarHeight + 16.0,
                                                     pillW,
                                                     pillH);
            [self.hostView bringSubviewToFront:self.scrubPreviewPill];
            [UIView animateWithDuration:0.12 animations:^{
                self.scrubPreviewPill.alpha = 1.0;
            }];
        } else if (gr.state == UIGestureRecognizerStateChanged && self.isRightEdgeScrubbing) {
            CGPoint trans = [gr translationInView:self.hostView];
            CGFloat dragSpan = MAX(220.0, CGRectGetHeight(self.hostView.bounds) * 0.65);
            NSInteger pageRange = MAX(10, MIN(maxPage, MAX(24, self.totalPageCount / 3)));
            NSInteger deltaPages = (NSInteger)llround((double)(-trans.y / dragSpan) * (double)pageRange);
            NSInteger target = MAX(0, MIN(maxPage, self.rightEdgeStartPage + deltaPages));
            self.rightEdgeTargetPage = target;
            [self updateScrubPreviewForPageIndex:target];
            CGFloat w = CGRectGetWidth(self.hostView.bounds);
            CGFloat pillW = CGRectGetWidth(self.scrubPreviewPill.frame);
            CGFloat pillH = CGRectGetHeight(self.scrubPreviewPill.frame);
            self.scrubPreviewPill.frame = CGRectMake(floor((w - pillW) * 0.5),
                                                     kK93TopBarHeight + 16.0,
                                                     pillW,
                                                     pillH);
        } else if (gr.state == UIGestureRecognizerStateEnded) {
            BOOL active = self.isRightEdgeScrubbing;
            NSInteger target = self.rightEdgeTargetPage;
            self.isRightEdgeScrubbing = NO;
            [UIView animateWithDuration:0.18 animations:^{
                self.scrubPreviewPill.alpha = 0.0;
            }];
            if (active && target != self.currentPageIndex) {
                [self.delegate readerChrome:self didScrubToPageIndex:target];
            }
        } else if (gr.state == UIGestureRecognizerStateCancelled ||
                   gr.state == UIGestureRecognizerStateFailed) {
            self.isRightEdgeScrubbing = NO;
            [UIView animateWithDuration:0.18 animations:^{
                self.scrubPreviewPill.alpha = 0.0;
            }];
        }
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

- (void)handleAudio {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapAudio:)]) {
        [self.delegate readerChromeDidTapAudio:self];
    }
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
