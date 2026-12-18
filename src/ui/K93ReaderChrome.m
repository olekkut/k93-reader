#import "K93ReaderChrome.h"
#import "K93GlassAssetFactory.h"
#import <CoreText/CoreText.h>
#import <math.h>

NSString *const K93TapProfileDidChangeNotification = @"K93TapProfileDidChangeNotification";
NSString *const K93RightEdgeGestureDidChangeNotification = @"K93RightEdgeGestureDidChangeNotification";

static const CGFloat kK93TopButtonY       = 28.0;
static const CGFloat kK93CornerButtonSize = 44.0;
static const CGFloat kK93FooterHeight     = 24.0;
static const CGFloat kK93ProgressPillH    = 40.0;
static const CGFloat kK93ScrubberCardW    = 542.0;
static const CGFloat kK93ScrubberCardH    = 56.0;
static const CGFloat kK93LeftEdgeFraction = 0.16;

static UIFont *k93_rcFontRegular(CGFloat size) {
    return [UIFont fontWithName:@"HelveticaNeue" size:size] ?: [UIFont systemFontOfSize:size];
}

static UIFont *k93_rcFontMedium(CGFloat size) {
    return [UIFont fontWithName:@"HelveticaNeue-Medium" size:size] ?: [UIFont boldSystemFontOfSize:size];
}

static UIFont *k93_rcFontBold(CGFloat size) {
    return [UIFont fontWithName:@"HelveticaNeue-Bold" size:size] ?: [UIFont boldSystemFontOfSize:size];
}

static UIFont *k93_tabularSystemFont(CGFloat size) {
    UIFont *base = k93_rcFontRegular(size);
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

#pragma mark - Pass-Through Container (Floating HUD Never Blocks Page Taps)

@interface K93PassThroughView : UIView
@end

@implementation K93PassThroughView
- (nullable UIView *)hitTest:(CGPoint)point withEvent:(nullable UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self) ? nil : hit;
}
@end

#pragma mark - Crisp 1x CoreGraphics Vector Icons (20x20 inside 44x44)

static UIImage *k93_iconCloseX(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.9);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextMoveToPoint(ctx, 4.5, 4.5);
    CGContextAddLineToPoint(ctx, 15.5, 15.5);
    CGContextMoveToPoint(ctx, 15.5, 4.5);
    CGContextAddLineToPoint(ctx, 4.5, 15.5);
    CGContextStrokePath(ctx);
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconMoreDots(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGFloat xs[3] = { 4.0, 10.0, 16.0 };
    for (int i = 0; i < 3; i++) {
        CGContextFillEllipseInRect(ctx, CGRectMake(xs[i] - 1.75, 10.0 - 1.75, 3.5, 3.5));
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconBookmark(BOOL filled) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.7);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    CGMutablePathRef path = CGPathCreateMutable();
    CGPathMoveToPoint(path, NULL, 5.0, 2.5);
    CGPathAddLineToPoint(path, NULL, 15.0, 2.5);
    CGPathAddLineToPoint(path, NULL, 15.0, 17.5);
    CGPathAddLineToPoint(path, NULL, 10.0, 13.5);
    CGPathAddLineToPoint(path, NULL, 5.0, 17.5);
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

static UIImage *k93_iconJumpBackArrow(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.8);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    /* Curved U-turn return arrow */
    CGContextMoveToPoint(ctx, 8.0, 5.0);
    CGContextAddLineToPoint(ctx, 4.0, 8.5);
    CGContextAddLineToPoint(ctx, 8.0, 12.0);
    CGContextStrokePath(ctx);

    CGContextMoveToPoint(ctx, 4.5, 8.5);
    CGContextAddLineToPoint(ctx, 12.0, 8.5);
    CGContextAddArc(ctx, 12.0, 12.0, 3.5, (CGFloat)(-M_PI * 0.5), (CGFloat)(M_PI * 0.5), 0);
    CGContextAddLineToPoint(ctx, 7.0, 15.5);
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconHeadphones(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetFillColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.7);
    CGContextSetLineCap(ctx, kCGLineCapRound);

    CGContextAddArc(ctx, 10.0, 10.5, 6.5, (CGFloat)M_PI, 0.0, 0);
    CGContextStrokePath(ctx);

    CGContextFillRect(ctx, CGRectMake(3.0, 10.5, 3.0, 6.0));
    CGContextFillRect(ctx, CGRectMake(14.0, 10.5, 3.0, 6.0));

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconInkPen(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.65);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    CGContextMoveToPoint(ctx, 3.5, 16.5);
    CGContextAddLineToPoint(ctx, 5.2, 11.8);
    CGContextAddLineToPoint(ctx, 13.8, 3.2);
    CGContextAddLineToPoint(ctx, 16.8, 6.2);
    CGContextAddLineToPoint(ctx, 8.2, 14.8);
    CGContextClosePath(ctx);
    CGContextStrokePath(ctx);

    CGContextMoveToPoint(ctx, 11.6, 5.4);
    CGContextAddLineToPoint(ctx, 14.6, 8.4);
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_iconSun(CGFloat size) {
    CGFloat s = floor(size);
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(s, s), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(ctx, [UIColor whiteColor].CGColor);
    CGContextSetStrokeColorWithColor(ctx, [UIColor whiteColor].CGColor);
    CGContextSetLineWidth(ctx, 1.7);
    CGContextSetLineCap(ctx, kCGLineCapRound);

    CGFloat c = s * 0.5;
    CGFloat r = s * 0.20;
    CGContextFillEllipseInRect(ctx, CGRectMake(c - r, c - r, r * 2.0, r * 2.0));

    CGFloat innerR = s * 0.30;
    CGFloat outerR = s * 0.43;
    for (int i = 0; i < 8; i++) {
        CGFloat angle = (CGFloat)i * (CGFloat)(M_PI / 4.0);
        CGContextMoveToPoint(ctx, c + cos(angle) * innerR, c + sin(angle) * innerR);
        CGContextAddLineToPoint(ctx, c + cos(angle) * outerR, c + sin(angle) * outerR);
    }
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

#pragma mark - 2px Progress Track with 4px Level-1 Chapter Ticks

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

    CGFloat trackH = 2.0;
    CGFloat tickH = 4.0;
    CGFloat trackY = floor((h - trackH) * 0.5);
    CGFloat tickY = trackY - 1.0;

    UIColor *trackCol = self.trackColor ?: [UIColor lightGrayColor];
    CGContextSetFillColorWithColor(ctx, trackCol.CGColor);
    CGContextFillRect(ctx, CGRectMake(0.0, trackY, w, trackH));

    CGFloat filledW = round(w * self.progressFraction);
    if (filledW > 0.0) {
        UIColor *fillCol = self.fillColor ?: [UIColor darkGrayColor];
        CGContextSetFillColorWithColor(ctx, fillCol.CGColor);
        CGContextFillRect(ctx, CGRectMake(0.0, trackY, filledW, trackH));
    }

    UIColor *passedCol = self.passedTickColor ?: [UIColor whiteColor];
    UIColor *unpassedCol = self.unpassedTickColor ?: [UIColor grayColor];

    for (NSNumber *num in self.chapterTickPositions) {
        double frac = [num doubleValue];
        if (frac <= 0.0005 || frac >= 0.9995) continue;
        CGFloat tickX = floor((CGFloat)frac * w);
        if (tickX < 1.0) tickX = 1.0;
        if (tickX > w - 2.0) tickX = w - 2.0;
        BOOL passed = (tickX < filledW);
        CGContextSetFillColorWithColor(ctx, (passed ? passedCol : unpassedCol).CGColor);
        CGContextFillRect(ctx, CGRectMake(tickX, tickY, 1.0, tickH));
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
        self.layer.borderWidth = 1.0;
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
    self.sunIconView.frame = CGRectMake(14.0, floor((h - 22.0) * 0.5), 22.0, 22.0);
    CGFloat lblW = 42.0;
    self.percentLabel.frame = CGRectMake(w - lblW - 14.0, 0.0, lblW, h);
    CGFloat trackX = CGRectGetMaxX(self.sunIconView.frame) + 10.0;
    CGFloat trackW = MAX(40.0, CGRectGetMinX(self.percentLabel.frame) - trackX - 10.0);
    self.trackView.frame = CGRectMake(trackX, floor((h - 6.0) * 0.5), trackW, 6.0);
    CGFloat clamped = MAX(0.0, MIN(1.0, self.value));
    self.fillView.frame = CGRectMake(0.0, 0.0, floor(trackW * clamped), 6.0);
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
@property (nonatomic, assign, readwrite, getter=isScrubberExpanded) BOOL scrubberExpanded;

/* Transparent floating HUD containers */
@property (nonatomic, strong, readwrite) UIView *topBar;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UIButton *jumpBackCircleButton;
@property (nonatomic, strong, readwrite, nullable) UIButton *audioButton;
@property (nonatomic, strong, readwrite, nullable) UIButton *inkButton;
@property (nonatomic, strong) UIButton *bookmarkButton;
@property (nonatomic, strong, readwrite, nullable) UIButton *moreButton;
@property (nonatomic, strong, readwrite, nullable) UIButton *syncButton;
@property (nonatomic, strong, readwrite, nullable) UIButton *dictionaryButton;

@property (nonatomic, strong, readwrite) UIView *bottomScrubBar;
@property (nonatomic, strong, readwrite, nullable) UIButton *settingsButton;

/* Floating Progress Pill (40px) <-> Expanding Chapter Scrubber (542x56px) */
@property (nonatomic, strong) UIButton *progressPillButton;
@property (nonatomic, strong) UIView *scrubberCard;
@property (nonatomic, strong) UIImageView *scrubberCardBg;
@property (nonatomic, strong) UIButton *prevChapterButton;
@property (nonatomic, strong) UIButton *nextChapterButton;
@property (nonatomic, strong) UISlider *pageSlider;
@property (nonatomic, strong) UIButton *pageJumpButton;
@property (nonatomic, strong) UIButton *scrubberCloseButton;

@property (nonatomic, strong) UIView *scrubPreviewPill;
@property (nonatomic, strong) UIImageView *scrubPreviewBg;
@property (nonatomic, strong) UILabel *scrubPreviewPageLabel;
@property (nonatomic, strong) UILabel *scrubPreviewChapterLabel;
@property (nonatomic, assign) BOOL isScrubbing;

/* 24pt Chapter-Tick Reading Footer */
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

/* Jump-Back Return Pill (visible even when HUD is hidden) */
@property (nonatomic, strong) UIView *jumpBackPill;
@property (nonatomic, strong) UIImageView *jumpBackPillBg;
@property (nonatomic, strong) UIButton *jumpBackActionButton;
@property (nonatomic, strong) UIView *jumpBackDivider;
@property (nonatomic, strong) UIButton *jumpBackDismissButton;
@property (nonatomic, assign, readwrite, getter=isJumpBackPillVisible) BOOL jumpBackPillVisible;
@property (nonatomic, assign, readwrite) NSInteger jumpBackTargetPageIndex;
@property (nonatomic, copy, nullable) void (^jumpBackActionHandler)(void);

/* Upgraded Floating Vertical Selection Action Menu */
@property (nonatomic, strong) UIView *selectionBar;
@property (nonatomic, strong) UIImageView *selectionBarBg;
@property (nonatomic, strong) NSMutableArray<UIButton *> *selectionSwatchButtons;
@property (nonatomic, strong) NSMutableArray<UIView *> *selectionSwatchDots;
@property (nonatomic, strong) UIView *selectionSwatchDivider;
@property (nonatomic, strong) UIButton *selectionNoteButton;
@property (nonatomic, strong) UIButton *selectionSentenceButton;
@property (nonatomic, strong) UIButton *selectionRangeButton;
@property (nonatomic, strong) UIButton *selectionDefineButton;
@property (nonatomic, strong) UIButton *selectionCopyButton;
@property (nonatomic, strong) UIButton *selectionDeleteButton;
@property (nonatomic, strong) NSMutableArray<UIView *> *selectionRowDividers;
@property (nonatomic, assign, readwrite, getter=isSelectionBarVisible) BOOL selectionBarVisible;
@property (nonatomic, assign) CGRect selectionAnchorRect;
@property (nonatomic, assign) BOOL selectionShowDefine;
@property (nonatomic, assign) BOOL selectionExistingHighlight;
@property (nonatomic, assign) NSInteger selectionActiveColorIndex;

/* Two-Tap Range Selection Banner */
@property (nonatomic, strong) UIView *rangeBanner;
@property (nonatomic, strong) UIImageView *rangeBannerBg;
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
@property (nonatomic, assign) NSInteger currentChapterNumber;
@property (nonatomic, copy) NSString *bookTitleString;
@property (nonatomic, copy) NSString *currentChapterTitle;
@property (nonatomic, strong, nullable) NSTimer *clockTimer;
@property (nonatomic, strong) NSDateFormatter *timeFormatter;
@property (nonatomic, strong) K93Theme *theme;
- (void)refreshFooterStatusText;
@end

@interface K93ReaderChromeTimerProxy : NSObject
@property (nonatomic, weak, nullable) K93ReaderChrome *target;
- (void)tick:(NSTimer *)timer;
@end

@implementation K93ReaderChromeTimerProxy
- (void)tick:(NSTimer *)timer {
    K93ReaderChrome *t = self.target;
    if (t) {
        [t refreshFooterStatusText];
    } else {
        [timer invalidate];
    }
}
@end

@implementation K93ReaderChrome

+ (K93TapProfile)savedTapProfile {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *key = @K93_TAP_PROFILE_DEFAULTS_KEY;
    if ([ud objectForKey:key] == nil) return K93TapProfileClassic;
    return k93_tap_profile_normalize((int)[ud integerForKey:key]);
}

+ (void)setSavedTapProfile:(K93TapProfile)profile {
    K93TapProfile norm = k93_tap_profile_normalize((int)profile);
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)norm forKey:@K93_TAP_PROFILE_DEFAULTS_KEY];
    [[NSNotificationCenter defaultCenter] postNotificationName:K93TapProfileDidChangeNotification
                                                        object:nil
                                                      userInfo:@{ @"profile": @((NSInteger)norm) }];
}

+ (K93RightEdgeGesture)savedRightEdgeGesture {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *key = @K93_RIGHT_EDGE_GESTURE_DEFAULTS_KEY;
    if ([ud objectForKey:key] == nil) return K93RightEdgeGestureOff;
    return k93_right_edge_gesture_normalize((int)[ud integerForKey:key]);
}

+ (void)setSavedRightEdgeGesture:(K93RightEdgeGesture)mode {
    K93RightEdgeGesture norm = k93_right_edge_gesture_normalize((int)mode);
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)norm forKey:@K93_RIGHT_EDGE_GESTURE_DEFAULTS_KEY];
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
        _showInkButton = NO;
        _inkModeActive = NO;
        _showDocumentTools = NO;
        _horizontalSwipesEnabled = YES;
        _lineGuideLevel = [K93LineGuideOverlayView savedLineGuideLevel];
        _tapProfile = [K93ReaderChrome savedTapProfile];
        _rightEdgeGesture = [K93ReaderChrome savedRightEdgeGesture];
        _hudVisible = NO;
        _scrubberExpanded = NO;
        _theme = [K93Theme themeForMode:K93ThemeModeDay];
        _timeFormatter = [[NSDateFormatter alloc] init];
        _timeFormatter.dateFormat = @"HH:mm";
        _bookTitleString = @"";
        _currentChapterTitle = @"";
        _chapterTickPositions = @[];
        _selectionSwatchButtons = [NSMutableArray array];
        _selectionSwatchDots = [NSMutableArray array];
        _selectionRowDividers = [NSMutableArray array];
        _jumpBackTargetPageIndex = -1;
        _selectionActiveColorIndex = -1;
    }
    return self;
}

- (void)dealloc {
    [self detach];
}

- (UIButton *)makeCircleGlassButtonWithImage:(nullable UIImage *)image
                                       title:(nullable NSString *)title
                                      action:(SEL)action
                          accessibilityLabel:(NSString *)label {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    if (image) {
        [btn setImage:image forState:UIControlStateNormal];
    }
    if (title) {
        [btn setTitle:title forState:UIControlStateNormal];
    }
    btn.accessibilityLabel = label;
    btn.adjustsImageWhenHighlighted = YES;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (UIButton *)makeSelectionRowButtonWithTitle:(NSString *)title actionTag:(K93SelectionAction)actionTag {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.tag = (NSInteger)actionTag;
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = k93_rcFontMedium(14.5);
    btn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    btn.contentEdgeInsets = UIEdgeInsetsMake(0.0, 16.0, 0.0, 16.0);
    [btn addTarget:self action:@selector(handleSelectionActionButton:) forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

#pragma mark - Attach / Detach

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

    /* Top Floating Corner Controls Container (transparent, pass-through) */
    self.topBar = [[K93PassThroughView alloc] initWithFrame:CGRectZero];
    self.topBar.backgroundColor = [UIColor clearColor];
    self.topBar.alpha = 0.0;
    self.topBar.hidden = YES;

    self.closeButton = [self makeCircleGlassButtonWithImage:k93_iconCloseX()
                                                      title:nil
                                                     action:@selector(handleBack)
                                         accessibilityLabel:@"Close book"];
    self.jumpBackCircleButton = [self makeCircleGlassButtonWithImage:k93_iconJumpBackArrow()
                                                               title:nil
                                                              action:@selector(handleJumpBackTapped)
                                                  accessibilityLabel:@"Return to previous page"];
    self.jumpBackCircleButton.hidden = YES;

    self.audioButton = [self makeCircleGlassButtonWithImage:k93_iconHeadphones()
                                                      title:nil
                                                     action:@selector(handleAudio)
                                         accessibilityLabel:@"Paired Audiobook"];
    self.audioButton.hidden = !self.showAudioButton;

    self.inkButton = [self makeCircleGlassButtonWithImage:k93_iconInkPen()
                                                    title:nil
                                                   action:@selector(handleInk)
                                       accessibilityLabel:@"Draw vector ink"];
    self.inkButton.hidden = !self.showInkButton;

    self.bookmarkButton = [self makeCircleGlassButtonWithImage:k93_iconBookmark(self.currentPageBookmarked)
                                                         title:nil
                                                        action:@selector(handleBookmark)
                                            accessibilityLabel:@"Bookmark page"];

    self.moreButton = [self makeCircleGlassButtonWithImage:k93_iconMoreDots()
                                                     title:nil
                                                    action:@selector(handleMoreTapped)
                                        accessibilityLabel:@"More"];

    /* Legacy anchor aliases point safely to moreButton */
    self.syncButton = self.moreButton;
    self.dictionaryButton = self.moreButton;

    [self.topBar addSubview:self.closeButton];
    [self.topBar addSubview:self.jumpBackCircleButton];
    [self.topBar addSubview:self.audioButton];
    [self.topBar addSubview:self.inkButton];
    [self.topBar addSubview:self.bookmarkButton];
    [self.topBar addSubview:self.moreButton];

    /* Bottom Floating HUD Controls Container (transparent, pass-through) */
    self.bottomScrubBar = [[K93PassThroughView alloc] initWithFrame:CGRectZero];
    self.bottomScrubBar.backgroundColor = [UIColor clearColor];
    self.bottomScrubBar.alpha = 0.0;
    self.bottomScrubBar.hidden = YES;

    /* Floating 40px Progress Pill ("Ch 3 | p. 42 of 318 | 13%") */
    self.progressPillButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.progressPillButton.titleLabel.font = k93_rcFontMedium(12.5);
    self.progressPillButton.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.progressPillButton.contentEdgeInsets = UIEdgeInsetsMake(0.0, 18.0, 0.0, 18.0);
    self.progressPillButton.accessibilityLabel = @"Reading progress scrubber";
    [self.progressPillButton addTarget:self action:@selector(handleProgressPillTapped) forControlEvents:UIControlEventTouchUpInside];

    UISwipeGestureRecognizer *pillSwipeL = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(handleProgressPillSwipeLeft)];
    pillSwipeL.direction = UISwipeGestureRecognizerDirectionLeft;
    [self.progressPillButton addGestureRecognizer:pillSwipeL];
    UISwipeGestureRecognizer *pillSwipeR = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(handleProgressPillSwipeRight)];
    pillSwipeR.direction = UISwipeGestureRecognizerDirectionRight;
    [self.progressPillButton addGestureRecognizer:pillSwipeR];
    [self.bottomScrubBar addSubview:self.progressPillButton];

    /* Expanded 542x56px Floating Chapter Scrubber Capsule */
    self.scrubberCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.scrubberCard.backgroundColor = [UIColor clearColor];
    self.scrubberCard.hidden = YES;
    self.scrubberCard.alpha = 0.0;
    [self.bottomScrubBar addSubview:self.scrubberCard];

    self.scrubberCardBg = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.scrubberCardBg.userInteractionEnabled = NO;
    [self.scrubberCard addSubview:self.scrubberCardBg];

    self.prevChapterButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.prevChapterButton setTitle:@"|<" forState:UIControlStateNormal];
    self.prevChapterButton.titleLabel.font = k93_rcFontBold(12.5);
    self.prevChapterButton.accessibilityLabel = @"Previous chapter";
    [self.prevChapterButton addTarget:self action:@selector(handlePrevChapterTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.scrubberCard addSubview:self.prevChapterButton];

    self.nextChapterButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.nextChapterButton setTitle:@">|" forState:UIControlStateNormal];
    self.nextChapterButton.titleLabel.font = k93_rcFontBold(12.5);
    self.nextChapterButton.accessibilityLabel = @"Next chapter";
    [self.nextChapterButton addTarget:self action:@selector(handleNextChapterTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.scrubberCard addSubview:self.nextChapterButton];

    self.pageSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.pageSlider.minimumValue = 0.0f;
    self.pageSlider.maximumValue = 1.0f;
    self.pageSlider.continuous = YES;
    [self.pageSlider addTarget:self action:@selector(handleSliderBegan:) forControlEvents:UIControlEventTouchDown];
    [self.pageSlider addTarget:self action:@selector(handleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [self.pageSlider addTarget:self action:@selector(handleSliderFinished:)
              forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self.scrubberCard addSubview:self.pageSlider];

    self.pageJumpButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.pageJumpButton.titleLabel.font = k93_tabularSystemFont(12.5);
    self.pageJumpButton.layer.cornerRadius = 10.0;
    self.pageJumpButton.layer.borderWidth = 1.0;
    self.pageJumpButton.contentEdgeInsets = UIEdgeInsetsMake(0.0, 8.0, 0.0, 8.0);
    self.pageJumpButton.accessibilityLabel = @"Go to page";
    [self.pageJumpButton addTarget:self action:@selector(handleGoToPage) forControlEvents:UIControlEventTouchUpInside];
    [self.scrubberCard addSubview:self.pageJumpButton];

    self.scrubberCloseButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.scrubberCloseButton setImage:k93_iconCloseX() forState:UIControlStateNormal];
    self.scrubberCloseButton.accessibilityLabel = @"Collapse scrubber";
    [self.scrubberCloseButton addTarget:self action:@selector(handleScrubberCollapseTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.scrubberCard addSubview:self.scrubberCloseButton];

    /* Bottom-right Circular 44x44 Aa Settings Button */
    self.settingsButton = [self makeCircleGlassButtonWithImage:nil
                                                         title:@"Aa"
                                                        action:@selector(handleSettings)
                                            accessibilityLabel:@"Themes and Settings"];
    self.settingsButton.titleLabel.font = [UIFont fontWithName:@"Georgia-Bold" size:16.0] ?: k93_rcFontBold(16.0);
    [self.bottomScrubBar addSubview:self.settingsButton];

    /* Live Floating Scrubber Preview Tooltip Pill */
    self.scrubPreviewPill = [[UIView alloc] initWithFrame:CGRectZero];
    self.scrubPreviewPill.backgroundColor = [UIColor clearColor];
    self.scrubPreviewPill.alpha = 0.0;
    self.scrubPreviewPill.userInteractionEnabled = NO;

    self.scrubPreviewBg = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.scrubPreviewBg.userInteractionEnabled = NO;
    [self.scrubPreviewPill addSubview:self.scrubPreviewBg];

    self.scrubPreviewPageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.scrubPreviewPageLabel.font = k93_rcFontBold(13.0);
    self.scrubPreviewPageLabel.textAlignment = NSTextAlignmentCenter;
    [self.scrubPreviewPill addSubview:self.scrubPreviewPageLabel];

    self.scrubPreviewChapterLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.scrubPreviewChapterLabel.font = k93_rcFontRegular(11.0);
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
    self.pillHUD.font = k93_rcFontBold(13.5);
    self.pillHUD.textAlignment = NSTextAlignmentCenter;
    self.pillHUD.layer.cornerRadius = 17.0;
    self.pillHUD.clipsToBounds = YES;
    self.pillHUD.alpha = 0.0;
    self.pillHUD.userInteractionEnabled = NO;

    /* Brightness Drag Visual OSD Pill */
    self.brightnessOSD = [[K93BrightnessOSDView alloc] initWithFrame:CGRectZero];
    self.brightnessOSD.alpha = 0.0;

    /* Compact Jump-Back Return Pill (visible even when HUD is hidden) */
    self.jumpBackPill = [[UIView alloc] initWithFrame:CGRectZero];
    self.jumpBackPill.backgroundColor = [UIColor clearColor];
    self.jumpBackPill.alpha = 0.0;
    self.jumpBackPill.hidden = YES;

    self.jumpBackPillBg = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.jumpBackPillBg.userInteractionEnabled = NO;
    [self.jumpBackPill addSubview:self.jumpBackPillBg];

    self.jumpBackActionButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.jumpBackActionButton.titleLabel.font = k93_rcFontBold(13.0);
    self.jumpBackActionButton.contentEdgeInsets = UIEdgeInsetsMake(0.0, 14.0, 0.0, 10.0);
    [self.jumpBackActionButton addTarget:self action:@selector(handleJumpBackTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.jumpBackPill addSubview:self.jumpBackActionButton];

    self.jumpBackDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.jumpBackPill addSubview:self.jumpBackDivider];

    self.jumpBackDismissButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.jumpBackDismissButton setTitle:@"x" forState:UIControlStateNormal];
    self.jumpBackDismissButton.titleLabel.font = k93_rcFontBold(13.0);
    self.jumpBackDismissButton.accessibilityLabel = @"Dismiss return button";
    [self.jumpBackDismissButton addTarget:self action:@selector(handleJumpBackDismissed) forControlEvents:UIControlEventTouchUpInside];
    [self.jumpBackPill addSubview:self.jumpBackDismissButton];

    /* Upgraded Floating Vertical CoreText Selection Action Menu */
    self.selectionBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.selectionBar.backgroundColor = [UIColor clearColor];
    self.selectionBar.alpha = 0.0;
    self.selectionBar.hidden = YES;

    self.selectionBarBg = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.selectionBarBg.userInteractionEnabled = NO;
    [self.selectionBar addSubview:self.selectionBarBg];

    [self.selectionSwatchButtons removeAllObjects];
    [self.selectionSwatchDots removeAllObjects];
    [self.selectionRowDividers removeAllObjects];

    for (NSInteger i = 0; i < 4; i++) {
        UIButton *swBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        swBtn.tag = i;
        swBtn.accessibilityLabel = [NSString stringWithFormat:@"Highlight color %ld", (long)(i + 1)];
        [swBtn addTarget:self action:@selector(handleSelectionActionButton:) forControlEvents:UIControlEventTouchUpInside];

        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(11.0, 11.0, 22.0, 22.0)];
        dot.layer.cornerRadius = 11.0;
        dot.layer.borderWidth = 1.0;
        dot.userInteractionEnabled = NO;
        [swBtn addSubview:dot];

        [self.selectionBar addSubview:swBtn];
        [self.selectionSwatchButtons addObject:swBtn];
        [self.selectionSwatchDots addObject:dot];
    }

    self.selectionSwatchDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.selectionBar addSubview:self.selectionSwatchDivider];

    self.selectionNoteButton = [self makeSelectionRowButtonWithTitle:@"Add Note" actionTag:K93SelectionActionNote];
    self.selectionSentenceButton = [self makeSelectionRowButtonWithTitle:@"Select Sentence" actionTag:K93SelectionActionSentence];
    self.selectionRangeButton = [self makeSelectionRowButtonWithTitle:@"Extend Range" actionTag:K93SelectionActionRange];
    self.selectionDefineButton = [self makeSelectionRowButtonWithTitle:@"Define" actionTag:K93SelectionActionDefine];
    self.selectionCopyButton = [self makeSelectionRowButtonWithTitle:@"Copy" actionTag:K93SelectionActionCopy];
    self.selectionDeleteButton = [self makeSelectionRowButtonWithTitle:@"Remove Highlight" actionTag:K93SelectionActionDelete];

    NSArray<UIButton *> *rows = @[
        self.selectionNoteButton,
        self.selectionSentenceButton,
        self.selectionRangeButton,
        self.selectionDefineButton,
        self.selectionCopyButton,
        self.selectionDeleteButton
    ];
    for (NSUInteger i = 0; i < rows.count; i++) {
        [self.selectionBar addSubview:rows[i]];
        UIView *div = [[UIView alloc] initWithFrame:CGRectZero];
        [self.selectionBar addSubview:div];
        [self.selectionRowDividers addObject:div];
    }

    /* Two-Tap Range Selection Banner */
    self.rangeBanner = [[UIView alloc] initWithFrame:CGRectZero];
    self.rangeBanner.backgroundColor = [UIColor clearColor];
    self.rangeBanner.alpha = 0.0;
    self.rangeBanner.hidden = YES;

    self.rangeBannerBg = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.rangeBannerBg.userInteractionEnabled = NO;
    [self.rangeBanner addSubview:self.rangeBannerBg];

    self.rangeBannerLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.rangeBannerLabel.font = k93_rcFontBold(13.5);
    self.rangeBannerLabel.textAlignment = NSTextAlignmentCenter;
    self.rangeBannerLabel.text = @"Tap ending word";
    [self.rangeBanner addSubview:self.rangeBannerLabel];

    self.rangeBannerDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.rangeBanner addSubview:self.rangeBannerDivider];

    self.rangeBannerCancelButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.rangeBannerCancelButton setTitle:@"Cancel" forState:UIControlStateNormal];
    self.rangeBannerCancelButton.titleLabel.font = k93_rcFontMedium(13.5);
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

    /* Gestures: Tap Zones, Swipes, Left-Edge Brightness Drag, Right-Edge Gesture */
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

    K93ReaderChromeTimerProxy *timerProxy = [[K93ReaderChromeTimerProxy alloc] init];
    timerProxy.target = self;
    self.clockTimer = [NSTimer scheduledTimerWithTimeInterval:30.0
                                                       target:timerProxy
                                                     selector:@selector(tick:)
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

#pragma mark - Notifications & State Setters

- (void)handleReduceTransparencyChanged {
    [self applyTheme:self.theme];
}

- (void)handleTapProfileDidChange:(NSNotification *)note {
    NSNumber *num = note.userInfo[@"profile"];
    self.tapProfile = num ? k93_tap_profile_normalize((int)num.integerValue) : [K93ReaderChrome savedTapProfile];
}

- (void)handleRightEdgeGestureDidChange:(NSNotification *)note {
    NSNumber *num = note.userInfo[@"mode"];
    self.rightEdgeGesture = num ? k93_right_edge_gesture_normalize((int)num.integerValue) : [K93ReaderChrome savedRightEdgeGesture];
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
    if (self.hostView) [self layoutInBounds:self.hostView.bounds];
}

- (void)setFooterDisplayMode:(K93FooterDisplayMode)footerDisplayMode {
    _footerDisplayMode = footerDisplayMode;
    [self updateFooterModeVisibility];
    if (self.hostView) [self layoutInBounds:self.hostView.bounds];
}

- (void)cycleFooterDisplayMode {
    K93FooterDisplayMode nextMode;
    switch (self.footerDisplayMode) {
        case K93FooterDisplayModeFull:    nextMode = K93FooterDisplayModeBarOnly; break;
        case K93FooterDisplayModeBarOnly: nextMode = K93FooterDisplayModeHidden; break;
        case K93FooterDisplayModeHidden:
        default:                          nextMode = K93FooterDisplayModeFull; break;
    }
    self.footerDisplayMode = nextMode;
    if ([self.delegate respondsToSelector:@selector(readerChrome:didChangeFooterDisplayMode:)]) {
        [self.delegate readerChrome:self didChangeFooterDisplayMode:nextMode];
    }
}

- (void)setShowProgressBar:(BOOL)showProgressBar {
    _showProgressBar = showProgressBar;
    [self updateFooterModeVisibility];
    if (self.hostView) [self layoutInBounds:self.hostView.bounds];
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
    if (self.hostView) [self layoutInBounds:self.hostView.bounds];
}

- (void)setShowAudioButton:(BOOL)showAudioButton {
    _showAudioButton = showAudioButton;
    self.audioButton.hidden = !showAudioButton;
    if (self.hostView) [self layoutInBounds:self.hostView.bounds];
}

- (void)setShowInkButton:(BOOL)showInkButton {
    _showInkButton = showInkButton;
    self.inkButton.hidden = !showInkButton;
    if (self.hostView) [self layoutInBounds:self.hostView.bounds];
}

- (void)setInkModeActive:(BOOL)inkModeActive {
    _inkModeActive = inkModeActive;
    self.inkButton.tintColor = inkModeActive ? self.theme.accentOnGlassColor : self.theme.primaryOnGlassColor;
}

- (void)setCurrentPageBookmarked:(BOOL)currentPageBookmarked {
    _currentPageBookmarked = currentPageBookmarked;
    [self.bookmarkButton setImage:k93_iconBookmark(currentPageBookmarked) forState:UIControlStateNormal];
    self.bookmarkButton.tintColor = currentPageBookmarked ? self.theme.accentOnGlassColor : self.theme.primaryOnGlassColor;
}

#pragma mark - Layout (Strict Integer Snapping, Portrait 768x1024 & Landscape 1024x768)

- (void)layoutInBounds:(CGRect)bounds {
    CGFloat w = floor(CGRectGetWidth(bounds));
    CGFloat h = floor(CGRectGetHeight(bounds));
    if (w < 100.0 || h < 100.0) return;

    CGFloat sideM = (w > 800.0) ? 20.0 : 16.0;
    CGFloat btnSz = kK93CornerButtonSize; /* 44x44 */
    CGFloat btnGap = 10.0;

    /* Top floating corner cluster container */
    self.topBar.frame = CGRectMake(0.0, 0.0, w, kK93TopButtonY + btnSz + 8.0);
    self.closeButton.frame = CGRectMake(sideM, kK93TopButtonY, btnSz, btnSz);

    CGFloat rx = w - sideM - btnSz;
    self.moreButton.frame = CGRectMake(rx, kK93TopButtonY, btnSz, btnSz);
    rx -= (btnSz + btnGap);
    self.bookmarkButton.frame = CGRectMake(rx, kK93TopButtonY, btnSz, btnSz);

    self.inkButton.hidden = !self.showInkButton;
    if (self.showInkButton) {
        rx -= (btnSz + btnGap);
        self.inkButton.frame = CGRectMake(rx, kK93TopButtonY, btnSz, btnSz);
    }

    self.audioButton.hidden = !self.showAudioButton;
    if (self.showAudioButton) {
        rx -= (btnSz + btnGap);
        self.audioButton.frame = CGRectMake(rx, kK93TopButtonY, btnSz, btnSz);
    }

    self.jumpBackCircleButton.hidden = !self.jumpBackPillVisible;
    if (self.jumpBackPillVisible) {
        rx -= (btnSz + btnGap);
        self.jumpBackCircleButton.frame = CGRectMake(rx, kK93TopButtonY, btnSz, btnSz);
    }

    /* Fixed-Width 24pt Chapter-Tick Reading Footer */
    self.footerBar.frame = CGRectMake(0.0, h - kK93FooterHeight, w, kK93FooterHeight);

    CGFloat colX;
    CGFloat colW;
    if (self.customColumnWidth > 1.0) {
        colX = MAX(8.0, MIN(round(self.customColumnInset), w - 60.0));
        colW = MAX(120.0, MIN(round(self.customColumnWidth), w - colX - 8.0));
    } else if (w > 800.0) {
        colX = 56.0;
        colW = MAX(200.0, w - 112.0);
    } else {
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

    /* Bottom Floating HUD Container (floating Progress Pill / 542px Scrubber + bottom-right Aa circle) */
    CGFloat bottomMargin = self.footerVisible ? (kK93FooterHeight + 12.0) : 16.0;
    CGFloat containerH = kK93ScrubberCardH + 16.0;
    CGFloat containerY = floor(h - bottomMargin - containerH);
    self.bottomScrubBar.frame = CGRectMake(0.0, containerY, w, containerH);

    /* Bottom-right circular 44x44 Aa button */
    CGFloat aaY = floor(containerH - btnSz);
    self.settingsButton.frame = CGRectMake(w - sideM - btnSz, aaY, btnSz, btnSz);

    /* Floating 40px Progress Pill centered horizontally */
    CGSize pillFit = [self.progressPillButton sizeThatFits:CGSizeMake(w - 156.0, kK93ProgressPillH)];
    CGFloat pillW = floor(MAX(160.0, MIN(pillFit.width, w - (sideM + btnSz + 16.0) * 2.0)));
    CGFloat pillX = floor((w - pillW) * 0.5);
    CGFloat pillY = floor(containerH - kK93ProgressPillH - 2.0);
    self.progressPillButton.frame = CGRectMake(pillX, pillY, pillW, kK93ProgressPillH);

    /* Expanded 542x56px Floating Chapter Scrubber Capsule */
    CGFloat maxScrubW = w - (sideM + btnSz + 14.0) - sideM;
    CGFloat scrubW = floor(MIN(kK93ScrubberCardW, MAX(280.0, maxScrubW)));
    CGFloat scrubX = floor((w - scrubW) * 0.5);
    if (scrubX + scrubW > CGRectGetMinX(self.settingsButton.frame) - 10.0) {
        scrubX = floor(MAX(sideM, CGRectGetMinX(self.settingsButton.frame) - 10.0 - scrubW));
    }
    CGFloat scrubY = floor(containerH - kK93ScrubberCardH);
    self.scrubberCard.frame = CGRectMake(scrubX, scrubY, scrubW, kK93ScrubberCardH);
    self.scrubberCardBg.frame = self.scrubberCard.bounds;

    BOOL showChapBtns = ([self.delegate respondsToSelector:@selector(readerChromeDidRequestPreviousChapter:)] ||
                         [self.delegate respondsToSelector:@selector(readerChromeDidRequestNextChapter:)]);
    self.prevChapterButton.hidden = !showChapBtns;
    self.nextChapterButton.hidden = !showChapBtns;

    CGFloat sx = 10.0;
    if (showChapBtns) {
        self.prevChapterButton.frame = CGRectMake(sx, 6.0, 34.0, 44.0);
        sx += 36.0;
    }
    CGFloat closeW = 36.0;
    CGFloat jumpW = 86.0;
    CGFloat nextW = showChapBtns ? 34.0 : 0.0;
    CGFloat rightEdge = scrubW - 8.0 - closeW;
    self.scrubberCloseButton.frame = CGRectMake(rightEdge, 6.0, closeW, 44.0);
    rightEdge -= (jumpW + 6.0);
    self.pageJumpButton.frame = CGRectMake(rightEdge, 10.0, jumpW, 36.0);
    if (showChapBtns) {
        rightEdge -= (nextW + 4.0);
        self.nextChapterButton.frame = CGRectMake(rightEdge, 6.0, nextW, 44.0);
    }
    CGFloat sliderW = MAX(60.0, rightEdge - sx - 8.0);
    self.pageSlider.frame = CGRectMake(sx, 6.0, sliderW, 44.0);

    [self positionScrubPreviewPill];

    /* Centered Status Toast Pill */
    CGFloat toastW = floor(MIN(280.0, w - 40.0));
    CGFloat toastH = 34.0;
    self.pillHUD.frame = CGRectMake(floor((w - toastW) * 0.5), kK93TopButtonY + btnSz + 12.0, toastW, toastH);

    /* Brightness OSD Pill */
    CGFloat osdW = 224.0;
    CGFloat osdH = 44.0;
    self.brightnessOSD.frame = CGRectMake(floor((w - osdW) * 0.5), kK93TopButtonY + btnSz + 12.0, osdW, osdH);

    [self layoutJumpBackPillInBounds:bounds];
    [self layoutSelectionBarInBounds:bounds];
    [self layoutRangeBannerInBounds:bounds];
}

- (void)layoutJumpBackPillInBounds:(CGRect)bounds {
    CGFloat w = floor(CGRectGetWidth(bounds));
    CGFloat h = floor(CGRectGetHeight(bounds));
    CGFloat pillH = 40.0;
    CGFloat dismissW = 36.0;
    NSString *title = [self.jumpBackActionButton titleForState:UIControlStateNormal] ?: @"< Return";
    CGSize titleSz = [title sizeWithAttributes:@{NSFontAttributeName: self.jumpBackActionButton.titleLabel.font}];
    CGFloat actionW = ceil(titleSz.width) + 26.0;
    CGFloat pillW = floor(MIN(MAX(140.0, actionW + 1.0 + dismissW), MAX(140.0, w - 32.0)));
    actionW = MAX(80.0, pillW - 1.0 - dismissW);

    CGFloat bottomAnchor = self.hudVisible
        ? (CGRectGetMinY(self.bottomScrubBar.frame) - 8.0)
        : (self.footerVisible ? (h - kK93FooterHeight - 12.0) : (h - 16.0));
    CGFloat sideM = (w > 800.0) ? 20.0 : 16.0;
    CGFloat pillY = floor(MAX(kK93TopButtonY + kK93CornerButtonSize + 12.0, bottomAnchor - pillH));
    self.jumpBackPill.frame = CGRectMake(sideM, pillY, pillW, pillH);
    self.jumpBackPillBg.frame = self.jumpBackPill.bounds;
    self.jumpBackActionButton.frame = CGRectMake(0.0, 0.0, actionW, pillH);
    self.jumpBackDivider.frame = CGRectMake(actionW, 8.0, 1.0, pillH - 16.0);
    self.jumpBackDismissButton.frame = CGRectMake(actionW + 1.0, 0.0, dismissW, pillH);
}

- (void)layoutSelectionBarInBounds:(CGRect)bounds {
    /* Upgraded Floating Vertical CoreText Selection Action Menu (Sheet 06 style) */
    CGFloat w = floor(CGRectGetWidth(bounds));
    CGFloat h = floor(CGRectGetHeight(bounds));
    CGFloat menuW = 216.0;
    CGFloat swatchRowH = 48.0;
    CGFloat rowH = 42.0;

    self.selectionDefineButton.hidden = !self.selectionShowDefine;
    self.selectionDeleteButton.hidden = !self.selectionExistingHighlight;
    [self.selectionNoteButton setTitle:(self.selectionExistingHighlight ? @"Edit Note" : @"Add Note")
                              forState:UIControlStateNormal];

    CGFloat swW = floor((menuW - 16.0) / 4.0);
    for (NSUInteger i = 0; i < self.selectionSwatchButtons.count; i++) {
        UIButton *sw = self.selectionSwatchButtons[i];
        sw.frame = CGRectMake(8.0 + (CGFloat)i * swW, 2.0, swW, 44.0);
        if (i < self.selectionSwatchDots.count) {
            self.selectionSwatchDots[i].frame = CGRectMake(floor((swW - 22.0) * 0.5), 11.0, 22.0, 22.0);
        }
    }
    self.selectionSwatchDivider.frame = CGRectMake(0.0, swatchRowH, menuW, 1.0);

    NSArray<UIButton *> *rows = @[
        self.selectionNoteButton,
        self.selectionSentenceButton,
        self.selectionRangeButton,
        self.selectionDefineButton,
        self.selectionCopyButton,
        self.selectionDeleteButton
    ];
    CGFloat y = swatchRowH + 1.0;
    NSUInteger visibleRemaining = 0;
    for (UIButton *b in rows) {
        if (!b.hidden) visibleRemaining++;
    }
    for (NSUInteger i = 0; i < rows.count; i++) {
        UIButton *btn = rows[i];
        UIView *div = (i < self.selectionRowDividers.count) ? self.selectionRowDividers[i] : nil;
        if (btn.hidden) {
            btn.frame = CGRectZero;
            div.hidden = YES;
            continue;
        }
        visibleRemaining--;
        btn.frame = CGRectMake(0.0, y, menuW, rowH);
        y += rowH;
        if (div) {
            div.hidden = (visibleRemaining == 0);
            div.frame = CGRectMake(14.0, y, menuW - 28.0, 1.0);
            if (visibleRemaining > 0) y += 1.0;
        }
    }
    CGFloat menuH = y + 4.0;

    CGFloat anchorMidX = CGRectIsEmpty(self.selectionAnchorRect)
        ? (w * 0.5)
        : CGRectGetMidX(self.selectionAnchorRect);
    CGFloat menuX = floor(anchorMidX - menuW * 0.5);
    menuX = MAX(12.0, MIN(menuX, w - menuW - 12.0));

    CGFloat topLimit = self.hudVisible ? (kK93TopButtonY + kK93CornerButtonSize + 12.0) : 28.0;
    CGFloat footerSpace = self.footerVisible ? kK93FooterHeight : 0.0;
    CGFloat bottomLimit = h - footerSpace - menuH - 12.0;

    CGFloat menuY;
    if (CGRectIsEmpty(self.selectionAnchorRect)) {
        menuY = floor((h - menuH) * 0.5);
    } else if (CGRectGetMaxY(self.selectionAnchorRect) + 14.0 + menuH <= h - footerSpace - 12.0) {
        menuY = CGRectGetMaxY(self.selectionAnchorRect) + 14.0;
    } else if (CGRectGetMinY(self.selectionAnchorRect) - 14.0 - menuH >= topLimit) {
        menuY = CGRectGetMinY(self.selectionAnchorRect) - 14.0 - menuH;
    } else {
        /* Place to right or left of selection if vertical space is tight */
        menuY = MAX(topLimit, MIN(floor(CGRectGetMidY(self.selectionAnchorRect) - menuH * 0.5), bottomLimit));
        if (CGRectGetMaxX(self.selectionAnchorRect) + 16.0 + menuW <= w - 12.0) {
            menuX = floor(CGRectGetMaxX(self.selectionAnchorRect) + 16.0);
        } else if (CGRectGetMinX(self.selectionAnchorRect) - 16.0 - menuW >= 12.0) {
            menuX = floor(CGRectGetMinX(self.selectionAnchorRect) - 16.0 - menuW);
        }
    }
    menuY = MAX(topLimit, MIN(floor(menuY), MAX(topLimit, bottomLimit)));
    self.selectionBar.frame = CGRectMake(menuX, menuY, menuW, menuH);
    self.selectionBarBg.frame = self.selectionBar.bounds;
}

- (void)layoutRangeBannerInBounds:(CGRect)bounds {
    CGFloat w = floor(CGRectGetWidth(bounds));
    CGFloat bannerH = 44.0;
    CGFloat cancelW = 78.0;
    NSString *msg = self.rangeBannerLabel.text ?: @"Tap ending word";
    CGSize msgSz = [msg sizeWithAttributes:@{NSFontAttributeName: self.rangeBannerLabel.font}];
    CGFloat labelW = MAX(150.0, ceil(msgSz.width) + 28.0);
    CGFloat bannerW = floor(MIN(labelW + 1.0 + cancelW, MAX(220.0, w - 32.0)));
    labelW = MAX(100.0, bannerW - 1.0 - cancelW);

    CGFloat bannerY = self.hudVisible ? (kK93TopButtonY + kK93CornerButtonSize + 12.0) : 28.0;
    self.rangeBanner.frame = CGRectMake(floor((w - bannerW) * 0.5), bannerY, bannerW, bannerH);
    self.rangeBannerBg.frame = self.rangeBanner.bounds;
    self.rangeBannerLabel.frame = CGRectMake(0.0, 0.0, labelW, bannerH);
    self.rangeBannerDivider.frame = CGRectMake(labelW, 8.0, 1.0, bannerH - 16.0);
    self.rangeBannerCancelButton.frame = CGRectMake(labelW + 1.0, 0.0, cancelW, bannerH);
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
    CGFloat w = floor(CGRectGetWidth(self.hostView.bounds));
    CGFloat pillW = floor(MIN(260.0, w - 32.0));
    BOOL hasSub = (self.scrubPreviewChapterLabel.text.length > 0);
    CGFloat pillH = hasSub ? 50.0 : 36.0;

    CGRect sliderInHost = [self.scrubberCard convertRect:self.pageSlider.frame toView:self.hostView];
    CGFloat frac = 0.0;
    if (self.pageSlider.maximumValue > self.pageSlider.minimumValue) {
        frac = (self.pageSlider.value - self.pageSlider.minimumValue) /
               (self.pageSlider.maximumValue - self.pageSlider.minimumValue);
    }
    CGFloat thumbX = CGRectGetMinX(sliderInHost) + 14.0 + frac * MAX(0.0, CGRectGetWidth(sliderInHost) - 28.0);
    CGFloat pillX = floor(MAX(16.0, MIN(thumbX - pillW * 0.5, w - pillW - 16.0)));
    CGFloat pillY = floor(CGRectGetMinY(self.bottomScrubBar.frame) - pillH - 8.0);

    self.scrubPreviewPill.frame = CGRectMake(pillX, pillY, pillW, pillH);
    self.scrubPreviewBg.frame = self.scrubPreviewPill.bounds;
    if (hasSub) {
        self.scrubPreviewPageLabel.frame = CGRectMake(12.0, 7.0, pillW - 24.0, 18.0);
        self.scrubPreviewChapterLabel.frame = CGRectMake(12.0, 26.0, pillW - 24.0, 16.0);
    } else {
        self.scrubPreviewPageLabel.frame = CGRectMake(12.0, 0.0, pillW - 24.0, pillH);
        self.scrubPreviewChapterLabel.frame = CGRectZero;
    }
}

#pragma mark - Theme Styling (Pre-Baked 9-Slice Specular Glass)

- (void)applyTheme:(K93Theme *)theme {
    if (!theme) return;
    self.theme = theme;

    UIImage *circleBg = [K93GlassAssetFactory circleButtonImageForTheme:theme];
    UIImage *capsuleBg = [K93GlassAssetFactory capsulePillImageForTheme:theme];
    UIImage *popoverBg = [K93GlassAssetFactory popoverCardImageForTheme:theme];

    NSArray *circleButtons = @[
        self.closeButton ?: [NSNull null],
        self.jumpBackCircleButton ?: [NSNull null],
        self.audioButton ?: [NSNull null],
        self.inkButton ?: [NSNull null],
        self.bookmarkButton ?: [NSNull null],
        self.moreButton ?: [NSNull null],
        self.settingsButton ?: [NSNull null]
    ];
    for (id obj in circleButtons) {
        if ([obj isKindOfClass:[UIButton class]]) {
            UIButton *b = (UIButton *)obj;
            [b setBackgroundImage:circleBg forState:UIControlStateNormal];
            b.tintColor = theme.primaryOnGlassColor;
            [b setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];
        }
    }
    self.bookmarkButton.tintColor = self.currentPageBookmarked ? theme.accentOnGlassColor : theme.primaryOnGlassColor;
    self.inkButton.tintColor = self.inkModeActive ? theme.accentOnGlassColor : theme.primaryOnGlassColor;
    self.jumpBackCircleButton.tintColor = theme.accentOnGlassColor;
    self.audioButton.tintColor = theme.accentOnGlassColor;

    /* Progress Pill & Expanded Scrubber Capsule */
    [self.progressPillButton setBackgroundImage:capsuleBg forState:UIControlStateNormal];
    [self.progressPillButton setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];

    self.scrubberCardBg.image = capsuleBg;
    [self.prevChapterButton setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];
    [self.nextChapterButton setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];
    self.scrubberCloseButton.tintColor = theme.secondaryOnGlassColor;

    self.pageSlider.minimumTrackTintColor = theme.accentOnGlassColor;
    self.pageSlider.maximumTrackTintColor = theme.outerBorderColor;

    self.pageJumpButton.backgroundColor = theme.activePillFillColor;
    self.pageJumpButton.layer.borderColor = theme.outerBorderColor.CGColor;
    [self.pageJumpButton setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];

    /* Scrub Preview Tooltip */
    self.scrubPreviewBg.image = popoverBg;
    self.scrubPreviewPageLabel.textColor = theme.primaryOnGlassColor;
    self.scrubPreviewChapterLabel.textColor = theme.secondaryOnGlassColor;

    /* 24pt Reading Footer */
    self.chapterProgressView.trackColor = theme.hairlineColor;
    self.chapterProgressView.fillColor = theme.accentColor;
    self.chapterProgressView.passedTickColor = theme.canvasColor;
    self.chapterProgressView.unpassedTickColor = theme.mutedColor;
    [self.chapterProgressView setNeedsDisplay];
    [self updateFooterModeVisibility];

    self.footerChapterLabel.textColor = theme.mutedColor;
    self.footerPagePercentLabel.textColor = theme.mutedColor;
    self.footerClockBatteryLabel.textColor = theme.mutedColor;

    /* Jump-Back Return Pill */
    self.jumpBackPillBg.image = capsuleBg;
    self.jumpBackDivider.backgroundColor = theme.outerBorderColor;
    [self.jumpBackActionButton setTitleColor:theme.accentOnGlassColor forState:UIControlStateNormal];
    [self.jumpBackDismissButton setTitleColor:theme.secondaryOnGlassColor forState:UIControlStateNormal];

    /* Vertical Selection Menu */
    self.selectionBarBg.image = popoverBg;
    self.selectionSwatchDivider.backgroundColor = theme.outerBorderColor;
    for (UIView *div in self.selectionRowDividers) {
        div.backgroundColor = theme.outerBorderColor;
    }
    [self updateSelectionSwatchStylesForTheme:theme];
    NSArray<UIButton *> *selBtns = @[
        self.selectionNoteButton,
        self.selectionSentenceButton,
        self.selectionRangeButton,
        self.selectionDefineButton,
        self.selectionCopyButton
    ];
    for (UIButton *b in selBtns) {
        [b setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];
    }
    [self.selectionDeleteButton setTitleColor:theme.destructiveOnGlassColor forState:UIControlStateNormal];

    /* Range Selection Banner */
    self.rangeBannerBg.image = capsuleBg;
    self.rangeBannerLabel.textColor = theme.primaryOnGlassColor;
    self.rangeBannerDivider.backgroundColor = theme.outerBorderColor;
    [self.rangeBannerCancelButton setTitleColor:theme.accentOnGlassColor forState:UIControlStateNormal];
}

- (void)updateSelectionSwatchStylesForTheme:(K93Theme *)theme {
    NSArray<UIColor *> *colors = theme.highlightColors;
    for (NSUInteger i = 0; i < self.selectionSwatchDots.count; i++) {
        UIView *dot = self.selectionSwatchDots[i];
        dot.backgroundColor = (i < colors.count) ? colors[i] : theme.highlightColor;
        BOOL selected = ((NSInteger)i == self.selectionActiveColorIndex);
        dot.layer.borderWidth = selected ? 2.0 : 1.0;
        dot.layer.borderColor = selected ? theme.primaryOnGlassColor.CGColor : theme.outerBorderColor.CGColor;
    }
}

#pragma mark - Page & Progress Formatting (Plain ASCII '|')

- (void)setBookTitle:(NSString *)title {
    self.bookTitleString = title ?: @"";
}

- (NSString *)formattedPageRatioForIndex:(NSInteger)idx {
    if (self.totalPagesApproximate) {
        return [NSString stringWithFormat:@"%ld / ~%ld", (long)(idx + 1), (long)self.totalPageCount];
    }
    return [NSString stringWithFormat:@"%ld / %ld", (long)(idx + 1), (long)self.totalPageCount];
}

- (NSString *)formattedProgressPillText {
    NSInteger dispPage = MIN(self.currentPageIndex + 1, MAX(1, self.totalPageCount));
    double pct = (self.totalPageCount > 0) ? ((double)dispPage * 100.0 / (double)self.totalPageCount) : 0.0;
    NSString *approx = self.totalPagesApproximate ? @"~" : @"";
    if (self.currentChapterNumber > 0) {
        return [NSString stringWithFormat:@"Ch %ld | p. %ld of %@%ld | %.0f%%",
                (long)self.currentChapterNumber, (long)dispPage, approx, (long)self.totalPageCount, pct];
    }
    return [NSString stringWithFormat:@"p. %ld of %@%ld | %.0f%%",
            (long)dispPage, approx, (long)self.totalPageCount, pct];
}

- (void)updatePageIndex:(NSInteger)pageIndex
             totalPages:(NSInteger)totalPages
           chapterTitle:(nullable NSString *)chapterTitle {
    [self updatePageIndex:pageIndex
               totalPages:totalPages
            isApproximate:self.totalPagesApproximate
            chapterNumber:self.currentChapterNumber
             chapterTitle:chapterTitle];
}

- (void)updatePageIndex:(NSInteger)pageIndex
             totalPages:(NSInteger)totalPages
          isApproximate:(BOOL)approximate
           chapterTitle:(nullable NSString *)chapterTitle {
    [self updatePageIndex:pageIndex
               totalPages:totalPages
            isApproximate:approximate
            chapterNumber:self.currentChapterNumber
             chapterTitle:chapterTitle];
}

- (void)updatePageIndex:(NSInteger)pageIndex
             totalPages:(NSInteger)totalPages
          isApproximate:(BOOL)approximate
          chapterNumber:(NSInteger)chapterNumber
           chapterTitle:(nullable NSString *)chapterTitle {
    self.currentPageIndex = MAX(0, pageIndex);
    self.totalPageCount = MAX(1, totalPages);
    self.totalPagesApproximate = approximate;
    self.currentChapterNumber = chapterNumber;
    self.currentChapterTitle = chapterTitle ?: @"";

    self.pageSlider.minimumValue = 0.0f;
    self.pageSlider.maximumValue = (float)MAX(0, self.totalPageCount - 1);
    if (!self.isScrubbing) {
        self.pageSlider.value = (float)MIN(self.currentPageIndex, self.totalPageCount - 1);
    }

    [self.pageJumpButton setTitle:[self formattedPageRatioForIndex:self.currentPageIndex]
                         forState:UIControlStateNormal];
    [self.progressPillButton setTitle:[self formattedProgressPillText]
                             forState:UIControlStateNormal];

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
        self.footerPagePercentLabel.text = [NSString stringWithFormat:@"%ld / %@%ld  %.0f%%",
                                            (long)dispPage, totalPrefix, (long)self.totalPageCount, pct];
    }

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

#pragma mark - HUD & Scrubber Expansion

- (CGRect)settingsButtonRectInHostView {
    if (!self.hostView || !self.settingsButton) {
        CGFloat w = self.hostView ? CGRectGetWidth(self.hostView.bounds) : 768.0;
        CGFloat h = self.hostView ? CGRectGetHeight(self.hostView.bounds) : 1024.0;
        return CGRectMake(w - 60.0, h - 72.0, 44.0, 44.0);
    }
    return [self.bottomScrubBar convertRect:self.settingsButton.frame toView:self.hostView];
}

- (CGRect)moreButtonRectInHostView {
    if (!self.hostView || !self.moreButton) {
        CGFloat w = self.hostView ? CGRectGetWidth(self.hostView.bounds) : 768.0;
        return CGRectMake(w - 60.0, kK93TopButtonY, 44.0, 44.0);
    }
    return [self.topBar convertRect:self.moreButton.frame toView:self.hostView];
}

- (void)setScrubberExpanded:(BOOL)expanded animated:(BOOL)animated {
    _scrubberExpanded = expanded;
    if (expanded) {
        self.scrubberCard.hidden = NO;
    } else {
        self.progressPillButton.hidden = NO;
        self.scrubPreviewPill.alpha = 0.0;
    }
    void (^changes)(void) = ^{
        self.scrubberCard.alpha = expanded ? 1.0 : 0.0;
        self.progressPillButton.alpha = expanded ? 0.0 : 1.0;
    };
    void (^done)(BOOL) = ^(BOOL finished) {
        (void)finished;
        self.scrubberCard.hidden = !self.scrubberExpanded;
        self.progressPillButton.hidden = self.scrubberExpanded;
    };
    if (animated) {
        [UIView animateWithDuration:0.18 animations:changes completion:done];
    } else {
        changes();
        done(YES);
    }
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
        if (self.scrubberExpanded) {
            [self setScrubberExpanded:NO animated:NO];
        }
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
        [UIView animateWithDuration:0.18 animations:changes completion:done];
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

#pragma mark - Built-In More Menu (K93ThemedMenuController)

- (void)handleMoreTapped {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapMore:)]) {
        [self.delegate readerChromeDidTapMore:self];
        return;
    }
    UIViewController *presenter = self.presenterViewController;
    if (!presenter) {
        /* Fallback to TOC if presenter not configured */
        [self.delegate readerChromeDidTapTOC:self];
        return;
    }

    NSMutableArray<K93MenuAction *> *actions = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;

    [actions addObject:[K93MenuAction actionWithTitle:@"Contents & Bookmarks"
                                             iconName:@"toc"
                                                style:K93MenuActionStyleDefault
                                              handler:^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s.delegate readerChromeDidTapTOC:s];
    }]];

    if (self.showSearchButton || [self.delegate respondsToSelector:@selector(readerChromeDidTapSearch:)]) {
        [actions addObject:[K93MenuAction actionWithTitle:@"Search in Book"
                                                 iconName:@"search"
                                                    style:K93MenuActionStyleDefault
                                                  handler:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s && [s.delegate respondsToSelector:@selector(readerChromeDidTapSearch:)]) {
                [s.delegate readerChromeDidTapSearch:s];
            }
        }]];
    }

    if (self.showHighlightButton || [self.delegate respondsToSelector:@selector(readerChromeDidTapHighlightsList:)]) {
        [actions addObject:[K93MenuAction actionWithTitle:@"Highlights & Notes"
                                                 iconName:@"highlights"
                                                    style:K93MenuActionStyleDefault
                                                  handler:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            if ([s.delegate respondsToSelector:@selector(readerChromeDidTapHighlightsList:)]) {
                [s.delegate readerChromeDidTapHighlightsList:s];
            } else if ([s.delegate respondsToSelector:@selector(readerChromeDidTapHighlight:)]) {
                [s.delegate readerChromeDidTapHighlight:s];
            }
        }]];
    }

    if (self.showInkButton && [self.delegate respondsToSelector:@selector(readerChromeDidTapInk:)]) {
        [actions addObject:[K93MenuAction actionWithTitle:@"Draw / Vector Ink"
                                                 subtitle:nil
                                               detailText:(self.inkModeActive ? @"Active" : nil)
                                                 iconName:@"draw"
                                                    style:K93MenuActionStyleDefault
                                                  checked:self.inkModeActive
                                                  handler:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s.delegate readerChromeDidTapInk:s];
        }]];
    }

    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapLineGuide:)]) {
        NSString *lgSub = [K93LineGuideOverlayView displayNameForLevel:self.lineGuideLevel];
        [actions addObject:[K93MenuAction actionWithTitle:@"Line Guide"
                                                 subtitle:nil
                                               detailText:lgSub
                                                 iconName:@"lineguide"
                                                    style:K93MenuActionStyleDefault
                                                  checked:(self.lineGuideLevel != K93LineGuideLevelOff)
                                                  handler:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s.delegate readerChromeDidTapLineGuide:s];
        }]];
    }

    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapBookDetails:)]) {
        [actions addObject:[K93MenuAction actionWithTitle:@"Book Details"
                                                 iconName:@"info"
                                                    style:K93MenuActionStyleDefault
                                                  handler:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s.delegate readerChromeDidTapBookDetails:s];
        }]];
    }

    if (self.showDictionaryButton && [self.delegate respondsToSelector:@selector(readerChromeDidTapDictionary:)]) {
        [actions addObject:[K93MenuAction actionWithTitle:@"Dictionaries (WikDict)"
                                                 iconName:@"dictionary"
                                                    style:K93MenuActionStyleDefault
                                                  handler:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s.delegate readerChromeDidTapDictionary:s];
        }]];
    }

    if (self.showDocumentTools) {
        if ([self.delegate respondsToSelector:@selector(readerChromeDidTapManualCrop:)]) {
            [actions addObject:[K93MenuAction actionWithTitle:@"Manual Crop"
                                                     iconName:@"grid"
                                                        style:K93MenuActionStyleDefault
                                                      handler:^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s) [s.delegate readerChromeDidTapManualCrop:s];
            }]];
        }
        if ([self.delegate respondsToSelector:@selector(readerChromeDidTapArticleFlow:)]) {
            [actions addObject:[K93MenuAction actionWithTitle:@"Article Flow"
                                                     iconName:@"book"
                                                        style:K93MenuActionStyleDefault
                                                      handler:^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s) [s.delegate readerChromeDidTapArticleFlow:s];
            }]];
        }
        if ([self.delegate respondsToSelector:@selector(readerChromeDidTapScanEnhance:)]) {
            [actions addObject:[K93MenuAction actionWithTitle:@"Scan Enhance"
                                                     iconName:@"theme"
                                                        style:K93MenuActionStyleDefault
                                                      handler:^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s) [s.delegate readerChromeDidTapScanEnhance:s];
            }]];
        }
    }

    if (self.showSyncButton) {
        [actions addObject:[K93MenuAction actionWithTitle:@"KOReader Sync"
                                                 iconName:@"sync"
                                                    style:K93MenuActionStyleDefault
                                                  handler:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s.delegate readerChromeDidTapSync:s];
        }]];
    }

    CGRect anchor = [self moreButtonRectInHostView];
    [K93ThemedMenuController presentMenuFrom:presenter
                                       title:(self.bookTitleString.length > 0 ? self.bookTitleString : @"Reader Menu")
                                     message:(self.currentChapterTitle.length > 0 ? self.currentChapterTitle : nil)
                                     actions:actions
                                  sourceView:self.hostView
                                  sourceRect:anchor
                                       theme:self.theme];
}

#pragma mark - Toast & Brightness OSD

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

#pragma mark - Jump-Back, Selection Menu & Range Banner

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
    self.jumpBackCircleButton.hidden = NO;
    if (self.hostView) {
        [self layoutInBounds:self.hostView.bounds];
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
    self.jumpBackCircleButton.hidden = YES;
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
    if (self.hostView) [self layoutInBounds:self.hostView.bounds];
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
    if (handler) handler();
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

#pragma mark - Themed Go-to-Page Prompt (K93ThemedPromptController)

+ (K93ThemedPromptController *)presentGoToPagePromptFrom:(UIViewController *)presenter
                                             currentPage:(NSInteger)currentPage
                                              totalPages:(NSInteger)totalPages
                                                   theme:(nullable K93Theme *)theme
                                               onConfirm:(void (^)(NSInteger pageIndex))onConfirm {
    NSInteger safeTotal = MAX(1, totalPages);
    NSString *msg = [NSString stringWithFormat:@"Enter a page number between 1 and %ld.", (long)safeTotal];
    NSString *placeholder = [NSString stringWithFormat:@"%ld", (long)(currentPage + 1)];
    return [K93ThemedPromptController presentPromptFrom:presenter
                                                  title:@"Go to Page"
                                                message:msg
                                            placeholder:placeholder
                                            initialText:nil
                                           keyboardType:UIKeyboardTypeNumberPad
                                           confirmTitle:@"Jump"
                                                  theme:(theme ?: [K93Theme currentGlobalTheme])
                                               onSubmit:^(NSString *value) {
        NSInteger entered = [value integerValue];
        if (entered >= 1) {
            NSInteger idx = MAX(0, MIN(entered - 1, safeTotal - 1));
            if (onConfirm) onConfirm(idx);
        }
    }];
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
    if (self.inkModeActive) {
        return NO;
    }
    if ((gestureRecognizer == self.swipeLeftRecognizer || gestureRecognizer == self.swipeRightRecognizer) &&
        !self.horizontalSwipesEnabled) {
        return NO;
    }

    CGPoint pt = [gestureRecognizer locationInView:self.hostView];
    if (self.hudVisible) {
        CGRect scrubFrame = [self.bottomScrubBar convertRect:(self.scrubberExpanded ? self.scrubberCard.frame : self.progressPillButton.frame)
                                                      toView:self.hostView];
        CGRect aaFrame = [self.bottomScrubBar convertRect:self.settingsButton.frame toView:self.hostView];
        if (CGRectContainsPoint(scrubFrame, pt) || CGRectContainsPoint(aaFrame, pt)) {
            return NO;
        }
    }
    if (self.jumpBackPillVisible && CGRectContainsPoint(self.jumpBackPill.frame, pt)) return NO;
    if (self.selectionBarVisible && CGRectContainsPoint(self.selectionBar.frame, pt)) return NO;
    if (self.rangeBannerVisible && CGRectContainsPoint(self.rangeBanner.frame, pt)) return NO;
    if (self.selectionBarVisible || self.rangeBannerVisible) {
        if (gestureRecognizer != self.tapRecognizer) return NO;
    }

    if ([self.delegate respondsToSelector:@selector(readerChromeShouldHandleGestures:)]) {
        if (![self.delegate readerChromeShouldHandleGestures:self]) {
            return (gestureRecognizer == self.tapRecognizer);
        }
    }

    if (gestureRecognizer == self.brightnessPanRecognizer) {
        CGFloat edgeWidth = CGRectGetWidth(self.hostView.bounds) * kK93LeftEdgeFraction;
        if (pt.x > edgeWidth) return NO;
        CGPoint vel = [self.brightnessPanRecognizer velocityInView:self.hostView];
        return fabs(vel.y) > fabs(vel.x) * 1.2;
    }

    if (gestureRecognizer == self.rightEdgePanRecognizer) {
        if (self.rightEdgeGesture == K93RightEdgeGestureOff) return NO;
        if (self.rightEdgeGesture == K93RightEdgeGestureFontSize &&
            ![self.delegate respondsToSelector:@selector(readerChrome:didStepFontSize:)]) {
            return NO;
        }
        CGFloat w = CGRectGetWidth(self.hostView.bounds);
        if (pt.x < w * (1.0 - kK93LeftEdgeFraction)) return NO;
        CGPoint vel = [self.rightEdgePanRecognizer velocityInView:self.hostView];
        return fabs(vel.y) > fabs(vel.x) * 1.2;
    }

    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    (void)gestureRecognizer;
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

    BOOL gesturesAllowed = ![self.delegate respondsToSelector:@selector(readerChromeShouldHandleGestures:)] ||
                           [self.delegate readerChromeShouldHandleGestures:self];

    K93TapAction action = k93_tap_zone_resolve(self.tapProfile,
                                               (double)pt.x,
                                               (double)pt.y,
                                               (double)w,
                                               (double)h,
                                               self.rightToLeft ? 1 : 0);
    switch (action) {
        case K93TapActionPrev:
            if (gesturesAllowed) {
                [self.delegate readerChromeDidRequestPreviousPage:self];
            }
            break;
        case K93TapActionNext:
            if (gesturesAllowed) {
                [self.delegate readerChromeDidRequestNextPage:self];
            }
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
        CGFloat nextVal = MAX(0.02, MIN(1.0, self.brightnessStartValue - trans.y / span));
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
                                                     kK93TopButtonY + kK93CornerButtonSize + 12.0,
                                                     pillW,
                                                     pillH);
            self.scrubPreviewBg.frame = self.scrubPreviewPill.bounds;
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
                                                     kK93TopButtonY + kK93CornerButtonSize + 12.0,
                                                     pillW,
                                                     pillH);
            self.scrubPreviewBg.frame = self.scrubPreviewPill.bounds;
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

#pragma mark - Button & Scrubber Actions

- (void)handleBack {
    [self.delegate readerChromeDidTapBack:self];
}

- (void)handleBookmark {
    [self.delegate readerChromeDidTapBookmark:self];
}

- (void)handleSettings {
    [self.delegate readerChromeDidTapSettings:self];
}

- (void)handleAudio {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapAudio:)]) {
        [self.delegate readerChromeDidTapAudio:self];
    }
}

- (void)handleInk {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidTapInk:)]) {
        [self.delegate readerChromeDidTapInk:self];
    }
}

- (void)handleProgressPillTapped {
    [self setScrubberExpanded:YES animated:YES];
}

- (void)handleScrubberCollapseTapped {
    [self setScrubberExpanded:NO animated:YES];
}

- (void)handleProgressPillSwipeLeft {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidRequestNextChapter:)]) {
        [self.delegate readerChromeDidRequestNextChapter:self];
    }
}

- (void)handleProgressPillSwipeRight {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidRequestPreviousChapter:)]) {
        [self.delegate readerChromeDidRequestPreviousChapter:self];
    }
}

- (void)handlePrevChapterTapped {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidRequestPreviousChapter:)]) {
        [self.delegate readerChromeDidRequestPreviousChapter:self];
    }
}

- (void)handleNextChapterTapped {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidRequestNextChapter:)]) {
        [self.delegate readerChromeDidRequestNextChapter:self];
    }
}

- (void)handleGoToPage {
    if ([self.delegate respondsToSelector:@selector(readerChromeDidRequestGoToPage:)]) {
        [self.delegate readerChromeDidRequestGoToPage:self];
    }
}

- (void)updateScrubPreviewForPageIndex:(NSInteger)idx {
    NSInteger clamped = MAX(0, MIN(idx, MAX(0, self.totalPageCount - 1)));
    double pct = (self.totalPageCount > 0) ? ((double)(clamped + 1) * 100.0 / (double)self.totalPageCount) : 0.0;
    NSString *approx = self.totalPagesApproximate ? @"~" : @"";
    self.scrubPreviewPageLabel.text = [NSString stringWithFormat:@"Page %ld of %@%ld | %.0f%%",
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
