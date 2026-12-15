#import "K93LineGuideOverlayView.h"
#import "K93OverlayViewController.h"
#import <math.h>

NSString * const K93LineGuideLevelDidChangeNotification = @"K93LineGuideLevelDidChangeNotification";
static NSString * const kK93LineGuideDefaultsKey = @"K93PrefLineGuideLevel";

@interface K93LineGuideOverlayView () <UIGestureRecognizerDelegate>
@property (nonatomic, strong, readwrite) UIView *topDimView;
@property (nonatomic, strong, readwrite) UIView *bottomDimView;
@property (nonatomic, strong) UIView *topSlitHairline;
@property (nonatomic, strong) UIView *bottomSlitHairline;
@property (nonatomic, strong, readwrite) UIView *dragHandleView;
@property (nonatomic, strong) UIView *dragHandlePill;
@property (nonatomic, strong) UIView *dragGripTop;
@property (nonatomic, strong) UIView *dragGripMid;
@property (nonatomic, strong) UIView *dragGripBot;
@property (nonatomic, strong) UIPanGestureRecognizer *handlePanRecognizer;
@property (nonatomic, strong) UITapGestureRecognizer *marginTapRecognizer;
@property (nonatomic, assign) CGFloat dragStartCenterY;
@property (nonatomic, assign) BOOL hasExplicitCenterY;
@property (nonatomic, strong) K93Theme *theme;
@end

@implementation K93LineGuideOverlayView

+ (K93LineGuideLevel)normalizeLevel:(NSInteger)rawLevel {
    if (rawLevel == (NSInteger)K93LineGuideLevelLow) return K93LineGuideLevelLow;
    if (rawLevel == (NSInteger)K93LineGuideLevelMedium) return K93LineGuideLevelMedium;
    if (rawLevel == (NSInteger)K93LineGuideLevelHigh) return K93LineGuideLevelHigh;
    return K93LineGuideLevelOff;
}

+ (CGFloat)alphaForLevel:(K93LineGuideLevel)level {
    switch (level) {
        case K93LineGuideLevelLow:    return 0.22f;
        case K93LineGuideLevelMedium: return 0.48f;
        case K93LineGuideLevelHigh:   return 0.72f;
        case K93LineGuideLevelOff:
        default:                      return 0.0f;
    }
}

+ (NSString *)displayNameForLevel:(K93LineGuideLevel)level {
    switch (level) {
        case K93LineGuideLevelLow:    return @"Low";
        case K93LineGuideLevelMedium: return @"Medium";
        case K93LineGuideLevelHigh:   return @"High";
        case K93LineGuideLevelOff:
        default:                      return @"Off";
    }
}

+ (NSString *)shortDisplayNameForLevel:(K93LineGuideLevel)level {
    switch (level) {
        case K93LineGuideLevelLow:    return @"Low";
        case K93LineGuideLevelMedium: return @"Med";
        case K93LineGuideLevelHigh:   return @"High";
        case K93LineGuideLevelOff:
        default:                      return @"Off";
    }
}

+ (K93LineGuideLevel)savedLineGuideLevel {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:kK93LineGuideDefaultsKey] == nil) {
        return K93LineGuideLevelOff;
    }
    return [self normalizeLevel:[ud integerForKey:kK93LineGuideDefaultsKey]];
}

+ (void)setSavedLineGuideLevel:(K93LineGuideLevel)level {
    K93LineGuideLevel norm = [self normalizeLevel:(NSInteger)level];
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)norm forKey:kK93LineGuideDefaultsKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:K93LineGuideLevelDidChangeNotification
                                                        object:nil
                                                      userInfo:@{ @"level": @((NSInteger)norm) }];
}

+ (K93ThemedMenuController *)presentLevelMenuFrom:(UIViewController *)presenter
                                     currentLevel:(K93LineGuideLevel)currentLevel
                                       sourceView:(nullable UIView *)sourceView
                                       sourceRect:(CGRect)sourceRect
                                            theme:(nullable K93Theme *)theme
                                         onSelect:(void (^)(K93LineGuideLevel level))onSelect {
    K93Theme *resolved = theme ?: [K93Theme currentGlobalTheme];
    NSArray<K93MenuAction *> *actions = @[
        [K93MenuAction actionWithTitle:@"High"
                              subtitle:@"72% background dimming"
                                 style:K93MenuActionStyleDefault
                               checked:(currentLevel == K93LineGuideLevelHigh)
                               handler:^{
            [K93LineGuideOverlayView setSavedLineGuideLevel:K93LineGuideLevelHigh];
            if (onSelect) onSelect(K93LineGuideLevelHigh);
        }],
        [K93MenuAction actionWithTitle:@"Medium"
                              subtitle:@"48% background dimming"
                                 style:K93MenuActionStyleDefault
                               checked:(currentLevel == K93LineGuideLevelMedium)
                               handler:^{
            [K93LineGuideOverlayView setSavedLineGuideLevel:K93LineGuideLevelMedium];
            if (onSelect) onSelect(K93LineGuideLevelMedium);
        }],
        [K93MenuAction actionWithTitle:@"Low"
                              subtitle:@"22% background dimming"
                                 style:K93MenuActionStyleDefault
                               checked:(currentLevel == K93LineGuideLevelLow)
                               handler:^{
            [K93LineGuideOverlayView setSavedLineGuideLevel:K93LineGuideLevelLow];
            if (onSelect) onSelect(K93LineGuideLevelLow);
        }],
        [K93MenuAction actionWithTitle:@"Off"
                              subtitle:@"Disable Line Guide"
                                 style:K93MenuActionStyleDefault
                               checked:(currentLevel == K93LineGuideLevelOff)
                               handler:^{
            [K93LineGuideOverlayView setSavedLineGuideLevel:K93LineGuideLevelOff];
            if (onSelect) onSelect(K93LineGuideLevelOff);
        }]
    ];
    return [K93ThemedMenuController presentMenuFrom:presenter
                                              title:@"Line Guide"
                                            message:@"Background Dimming"
                                            actions:actions
                                         sourceView:sourceView
                                         sourceRect:sourceRect
                                              theme:resolved];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        _theme = [K93Theme currentGlobalTheme];
        _level = K93LineGuideLevelOff;
        _lineHeight = 27.0;
        _stepHeight = 27.0;
        _slitCenterY = CGRectGetHeight(frame) > 40.0 ? floor(CGRectGetHeight(frame) * 0.34) : 260.0;

        /* Zero-RAM plain UIView masks (strictly userInteractionEnabled = NO) */
        _topDimView = [[UIView alloc] initWithFrame:CGRectZero];
        _topDimView.userInteractionEnabled = NO;
        [self addSubview:_topDimView];

        _bottomDimView = [[UIView alloc] initWithFrame:CGRectZero];
        _bottomDimView.userInteractionEnabled = NO;
        [self addSubview:_bottomDimView];

        _topSlitHairline = [[UIView alloc] initWithFrame:CGRectZero];
        _topSlitHairline.userInteractionEnabled = NO;
        [self addSubview:_topSlitHairline];

        _bottomSlitHairline = [[UIView alloc] initWithFrame:CGRectZero];
        _bottomSlitHairline.userInteractionEnabled = NO;
        [self addSubview:_bottomSlitHairline];

        /* 44x44 right-margin drag handle */
        _dragHandleView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 44.0, 44.0)];
        _dragHandleView.backgroundColor = [UIColor clearColor];
        _dragHandleView.accessibilityLabel = @"Line Guide drag handle";
        [self addSubview:_dragHandleView];

        _dragHandlePill = [[UIView alloc] initWithFrame:CGRectMake(14.0, 8.0, 22.0, 28.0)];
        _dragHandlePill.layer.cornerRadius = 11.0;
        _dragHandlePill.layer.borderWidth = 1.0;
        _dragHandlePill.userInteractionEnabled = NO;
        [_dragHandleView addSubview:_dragHandlePill];

        _dragGripTop = [[UIView alloc] initWithFrame:CGRectMake(6.0, 9.0, 10.0, 1.0)];
        _dragGripMid = [[UIView alloc] initWithFrame:CGRectMake(6.0, 13.0, 10.0, 1.0)];
        _dragGripBot = [[UIView alloc] initWithFrame:CGRectMake(6.0, 17.0, 10.0, 1.0)];
        _dragGripTop.userInteractionEnabled = NO;
        _dragGripMid.userInteractionEnabled = NO;
        _dragGripBot.userInteractionEnabled = NO;
        [_dragHandlePill addSubview:_dragGripTop];
        [_dragHandlePill addSubview:_dragGripMid];
        [_dragHandlePill addSubview:_dragGripBot];

        _handlePanRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDragPan:)];
        _handlePanRecognizer.maximumNumberOfTouches = 1;
        [_dragHandleView addGestureRecognizer:_handlePanRecognizer];

        _marginTapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleMarginTap:)];
        _marginTapRecognizer.delegate = self;
        [self addGestureRecognizer:_marginTapRecognizer];

        [self applyTheme:_theme];
        [self updateVisibilityAndColors];
    }
    return self;
}

- (CGFloat)slitHeight {
    CGFloat lh = (self.lineHeight > 10.0) ? self.lineHeight : 27.0;
    CGFloat h = round(1.35 * lh);
    return MAX(24.0, MIN(96.0, h));
}

- (CGRect)slitRect {
    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    CGFloat sh = self.slitHeight;
    CGFloat half = floor(sh * 0.5);
    CGFloat minCY = half + 16.0;
    CGFloat maxCY = MAX(minCY, h - half - 28.0);
    CGFloat cy = MAX(minCY, MIN(self.slitCenterY, maxCY));
    CGFloat topY = floor(cy - half);
    return CGRectMake(0.0, topY, w, sh);
}

- (void)setLevel:(K93LineGuideLevel)level {
    _level = [K93LineGuideOverlayView normalizeLevel:(NSInteger)level];
    [self updateVisibilityAndColors];
    [self setNeedsLayout];
}

- (void)setLineHeight:(CGFloat)lineHeight {
    _lineHeight = (lineHeight > 10.0) ? lineHeight : 27.0;
    [self setNeedsLayout];
}

- (void)setLineHeight:(CGFloat)lineHeight stepHeight:(CGFloat)stepHeight {
    _lineHeight = (lineHeight > 10.0) ? lineHeight : 27.0;
    _stepHeight = (stepHeight > 10.0) ? stepHeight : _lineHeight;
    [self setNeedsLayout];
}

- (void)setSlitCenterY:(CGFloat)slitCenterY {
    _slitCenterY = floor(slitCenterY);
    _hasExplicitCenterY = YES;
    [self layoutMaskFramesOnly];
}

- (void)stepByLines:(NSInteger)lineDelta {
    if (lineDelta == 0) return;
    CGFloat step = (self.stepHeight > 10.0) ? self.stepHeight : 27.0;
    CGFloat h = CGRectGetHeight(self.bounds);
    CGFloat half = floor(self.slitHeight * 0.5);
    CGFloat minCY = half + 16.0;
    CGFloat maxCY = MAX(minCY, h - half - 28.0);
    CGFloat nextCY = MAX(minCY, MIN(floor(self.slitCenterY + (CGFloat)lineDelta * step), maxCY));
    _slitCenterY = nextCY;
    _hasExplicitCenterY = YES;
    [self layoutMaskFramesOnly];
    if (self.onSlitMoved) {
        self.onSlitMoved(_slitCenterY);
    }
}

- (void)applyTheme:(K93Theme *)theme {
    if (!theme) return;
    self.theme = theme;
    [self updateVisibilityAndColors];
}

- (void)updateVisibilityAndColors {
    BOOL active = (self.level != K93LineGuideLevelOff);
    self.hidden = !active;
    if (!active) return;

    CGFloat alpha = [K93LineGuideOverlayView alphaForLevel:self.level];
    UIColor *maskColor = [self.theme lineGuideMaskColorWithAlpha:alpha];
    self.topDimView.backgroundColor = maskColor;
    self.bottomDimView.backgroundColor = maskColor;

    UIColor *hairline = [self.theme.outerBorderColor colorWithAlphaComponent:self.theme.isDark ? 0.30f : 0.14f];
    self.topSlitHairline.backgroundColor = hairline;
    self.bottomSlitHairline.backgroundColor = hairline;

    self.dragHandlePill.backgroundColor = self.theme.prefersOpaqueChrome
        ? self.theme.reduceTransparencyFillColor
        : self.theme.capsuleFillColor;
    self.dragHandlePill.layer.borderColor = self.theme.outerBorderColor.CGColor;
    UIColor *gripCol = self.theme.secondaryOnGlassColor;
    self.dragGripTop.backgroundColor = gripCol;
    self.dragGripMid.backgroundColor = gripCol;
    self.dragGripBot.backgroundColor = gripCol;
}

- (void)layoutMaskFramesOnly {
    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    if (w < 10.0 || h < 10.0) return;

    if (!self.hasExplicitCenterY) {
        _slitCenterY = floor(h * 0.34);
    }

    CGRect slit = self.slitRect;
    CGFloat topH = MAX(0.0, CGRectGetMinY(slit));
    CGFloat botY = CGRectGetMaxY(slit);
    CGFloat botH = MAX(0.0, h - botY);

    self.topDimView.frame = CGRectMake(0.0, 0.0, w, topH);
    self.bottomDimView.frame = CGRectMake(0.0, botY, w, botH);
    self.topSlitHairline.frame = CGRectMake(0.0, MAX(0.0, topH - 1.0), w, 1.0);
    self.bottomSlitHairline.frame = CGRectMake(0.0, botY, w, 1.0);

    CGFloat handleY = floor(CGRectGetMidY(slit) - 22.0);
    handleY = MAX(12.0, MIN(handleY, h - 56.0));
    self.dragHandleView.frame = CGRectMake(floor(w - 44.0), handleY, 44.0, 44.0);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self layoutMaskFramesOnly];
}

#pragma mark - Zero-Conflict Hit-Testing (Pass-Through Inside Slit & Text Column)

- (nullable UIView *)hitTest:(CGPoint)point withEvent:(nullable UIEvent *)event {
    if (self.hidden || self.level == K93LineGuideLevelOff || self.alpha < 0.01) {
        return nil;
    }
    /* 1. 44x44 right-margin drag handle always receives drags */
    if (CGRectContainsPoint(self.dragHandleView.frame, point)) {
        return self.dragHandleView;
    }
    /* 2. Right-margin strip above or below the slit receives 1-line step taps */
    CGFloat w = CGRectGetWidth(self.bounds);
    CGRect slit = self.slitRect;
    if (point.x >= (w - 48.0) && !CGRectContainsPoint(slit, point)) {
        return self;
    }
    /* 3. Entire open slit and main text area pass straight through to CoreText selection & reader */
    (void)event;
    return nil;
}

#pragma mark - Drag & Margin-Tap Actions

- (void)handleDragPan:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.dragStartCenterY = self.slitCenterY;
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint trans = [pan translationInView:self];
        CGFloat h = CGRectGetHeight(self.bounds);
        CGFloat half = floor(self.slitHeight * 0.5);
        CGFloat minCY = half + 16.0;
        CGFloat maxCY = MAX(minCY, h - half - 28.0);
        _slitCenterY = MAX(minCY, MIN(floor(self.dragStartCenterY + trans.y), maxCY));
        _hasExplicitCenterY = YES;
        [self layoutMaskFramesOnly];
    } else if (pan.state == UIGestureRecognizerStateEnded) {
        if (self.onSlitMoved) {
            self.onSlitMoved(self.slitCenterY);
        }
    }
}

- (void)handleMarginTap:(UITapGestureRecognizer *)tap {
    if (tap.state != UIGestureRecognizerStateEnded) return;
    CGPoint pt = [tap locationInView:self];
    CGRect slit = self.slitRect;
    if (pt.y < CGRectGetMinY(slit)) {
        [self stepByLines:-1];
    } else if (pt.y > CGRectGetMaxY(slit)) {
        [self stepByLines:1];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == self.marginTapRecognizer) {
        CGPoint pt = [touch locationInView:self];
        if (CGRectContainsPoint(self.dragHandleView.frame, pt)) {
            return NO;
        }
    }
    return YES;
}

@end
